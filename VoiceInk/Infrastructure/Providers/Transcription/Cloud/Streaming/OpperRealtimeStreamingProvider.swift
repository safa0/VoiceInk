import Foundation
import SwiftData
import os

/// Streams mic audio to an Opper realtime transcription WebSocket (`wss://api.opper.ai/v3/realtime`).
/// Protocol: https://docs.opper.ai/build/realtime/protocol
final class OpperRealtimeStreamingProvider: StreamingTranscriptionProvider {

    private static let endpoint = "wss://api.opper.ai/v3/realtime"

    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "OpperRealtimeStreamingProvider")
    private let modelContext: ModelContext
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var eventsContinuation: AsyncStream<StreamingTranscriptionEvent>.Continuation?
    /// True while an utterance is open (partial seen, not yet committed). Written by the receive task, read at stop.
    private let hasOpenUtterance = OSAllocatedUnfairLock(initialState: false)

    /// Server VAD (cannot be disabled for Gemini) may already have committed everything; then `audio.commit`
    /// gets no reply (verified live). A real reply to a pending utterance takes ~0.5 s, so wait briefly (default 0.75 s, Settings > Final Text Wait).
    var finalCommitTimeout: TimeInterval {
        hasOpenUtterance.withLock { $0 }
            ? Self.configuredSeconds("StreamingFinalCommitTimeoutSeconds", default: 10)
            : Self.configuredSeconds("OpperIdleFinalCommitTimeoutSeconds", default: 0.75)
    }

    /// Loud PCM bytes sent since the last server event. Gemini Live stops answering after its first VAD commit
    /// even while speech continues (verified live), so a large value at stop means words were lost.
    private let unheardLoudBytes = OSAllocatedUnfairLock(initialState: 0)

    var shouldFallbackToBatch: Bool { unheardLoudBytes.withLock { $0 } > 48_000 }  // 1.5 s of speech

    private(set) var transcriptionEvents: AsyncStream<StreamingTranscriptionEvent>

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
        var continuation: AsyncStream<StreamingTranscriptionEvent>.Continuation!
        transcriptionEvents = AsyncStream { continuation = $0 }
        eventsContinuation = continuation
    }

    deinit {
        receiveTask?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        eventsContinuation?.finish()
    }

    func connect(model: any TranscriptionModel, language: String?) async throws {
        guard let apiKey = APIKeyManager.shared.getAPIKey(forProvider: "Opper"), !apiKey.isEmpty else {
            throw StreamingTranscriptionError.missingAPIKey
        }
        let url = URL(string: Self.endpoint)!

        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let socket = URLSession.shared.webSocketTask(with: request)
        self.socket = socket
        socket.resume()

        var config: [String: Any] = [
            "model": model.name,
            "modalities": ["text"],
            "input_audio_format": "pcm16",
        ]
        if let language, language != "auto", !language.isEmpty {
            config["transcription_language_codes"] = [language]
        }
        let vocabulary = getCustomVocabularyTerms()
        if !vocabulary.isEmpty {
            config["transcription_custom_vocabulary"] = vocabulary
        }
        do {
            try await send(["type": "session.start", "config": config])
            // Audio sent before session.started is dropped, so wait for it here.
            try await Self.waitForSessionStarted(on: socket, timeout: 10)
        } catch {
            socket.cancel(with: .goingAway, reason: nil)
            self.socket = nil
            throw error
        }

        eventsContinuation?.yield(.sessionStarted)
        receiveTask = Task { [weak self] in await self?.receiveLoop() }
    }

    func sendAudioChunk(_ data: Data) async throws {
        if Self.isLoud(data) { unheardLoudBytes.withLock { $0 += data.count } }
        try await send(["type": "audio.append", "audio": data.base64EncodedString()])
    }

    /// Flushes the pending utterance; the final `transcript.committed` follows immediately.
    func commit() async throws {
        try await send(["type": "audio.commit"])
    }

    func disconnect() async {
        receiveTask?.cancel()
        receiveTask = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        eventsContinuation?.finish()
    }

    // MARK: - Private

    private func getCustomVocabularyTerms() -> [String] {
        let descriptor = FetchDescriptor<VocabularyWord>(sortBy: [SortDescriptor(\.word)])
        guard let vocabularyWords = try? modelContext.fetch(descriptor) else {
            return []
        }
        var seen = Set<String>()
        var unique: [String] = []
        for word in vocabularyWords {
            let trimmed = word.word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if !seen.contains(key) {
                seen.insert(key)
                unique.append(trimmed)
            }
        }
        return Array(unique.prefix(100))
    }

    private func send(_ json: [String: Any]) async throws {
        guard let socket else { throw StreamingTranscriptionError.notConnected }
        let data = try JSONSerialization.data(withJSONObject: json)
        do {
            try await socket.send(.string(String(decoding: data, as: UTF8.self)))
        } catch {
            throw StreamingTranscriptionError.connectionFailed(error.localizedDescription)
        }
    }

    private func receiveJSON() async throws -> [String: Any] {
        guard let socket else { throw StreamingTranscriptionError.notConnected }
        return try await Self.receiveJSON(from: socket)
    }

    private static func receiveJSON(from socket: URLSessionWebSocketTask) async throws -> [String: Any] {
        let text: String
        switch try await socket.receive() {
        case .string(let s): text = s
        case .data(let d): text = String(decoding: d, as: UTF8.self)
        @unknown default: return [:]
        }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
    }

    private func receiveLoop() async {
        // Voxtral sends `text.delta` fragments (append); Gemini sends whole-hypothesis `transcript.partial` (replace).
        var pending = ""
        while !Task.isCancelled {
            do {
                let event = try await receiveJSON()
                if ["text.delta", "transcript.partial", "transcript.committed"].contains(event["type"] as? String) {
                    unheardLoudBytes.withLock { $0 = 0 }
                }
                switch event["type"] as? String {
                case "text.delta":
                    pending += event["delta"] as? String ?? ""
                    hasOpenUtterance.withLock { $0 = true }
                    eventsContinuation?.yield(.partial(text: pending))
                case "transcript.partial":
                    pending = event["transcript"] as? String ?? ""
                    hasOpenUtterance.withLock { $0 = true }
                    eventsContinuation?.yield(.partial(text: pending))
                case "transcript.committed":
                    pending = ""
                    hasOpenUtterance.withLock { $0 = false }
                    eventsContinuation?.yield(.committed(text: event["transcript"] as? String ?? ""))
                case "error":
                    eventsContinuation?.yield(.error(StreamingTranscriptionError.serverError(Self.message(of: event))))
                case "session.ended":
                    return
                default:
                    break
                }
            } catch {
                if !Task.isCancelled { eventsContinuation?.yield(.error(error)) }
                return
            }
        }
    }

    /// RMS above about -44 dBFS counts as speech.
    private static func isLoud(_ data: Data) -> Bool {
        let count = data.count / 2
        guard count > 0 else { return false }
        let sum = data.withUnsafeBytes { raw -> Double in
            raw.bindMemory(to: Int16.self).reduce(0.0) { $0 + Double($1) * Double($1) }
        }
        return (sum / Double(count)).squareRoot() > 200
    }

    private static func message(of event: [String: Any]) -> String {
        if let error = event["error"] as? [String: Any], let message = error["message"] as? String { return message }
        return event["message"] as? String ?? (event["error"] as? String ?? "unknown error")
    }

    /// Static and socket-only so the task-group closures capture nothing non-Sendable.
    private static func waitForSessionStarted(on socket: URLSessionWebSocketTask, timeout: Double) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                while true {
                    let event = try await receiveJSON(from: socket)
                    switch event["type"] as? String {
                    case "session.started": return
                    case "error": throw StreamingTranscriptionError.serverError(message(of: event))
                    default: continue
                    }
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                // receive() does not observe task cancellation; closing the socket unblocks the reader.
                socket.cancel(with: .goingAway, reason: nil)
                throw StreamingTranscriptionError.timeout
            }
            try await group.next()
            group.cancelAll()
        }
    }
}
