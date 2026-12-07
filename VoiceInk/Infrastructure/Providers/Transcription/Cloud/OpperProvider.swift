import Foundation
import SwiftData

struct OpperProvider: CloudProvider {
    let modelProvider: ModelProvider = .opper
    let providerKey: String = "Opper"
    let languageCodes: [String]? = ["en", "sv", "fa", "de", "fr", "es", "it", "nl", "pt"]
    let includesAutoDetect: Bool = true

    private static let baseURL = "https://api.opper.ai/v3"

    /// Batch twin of each realtime model, used when streaming is unavailable.
    private static let batchModels = [
        "vertexai/gemini-3.5-transcribe-live-eu": "vertexai/gemini-3.5-transcribe-eu",
        "mistral/voxtral-mini-transcribe-realtime-3-0": "mistral/voxtral-mini-transcribe-3-0",
    ]

    var models: [CloudModel] {
        [
            CloudModel(
                name: "vertexai/gemini-3.5-transcribe-live-eu",
                displayName: "Gemini Live EU",
                description: "Google Gemini realtime transcription via Opper (EU)",
                provider: .opper,
                isMultilingual: true,
                supportsStreaming: true,
                supportedLanguages: LanguageDictionary.forProvider(isMultilingual: true, provider: .opper)
            ),
            CloudModel(
                name: "mistral/voxtral-mini-transcribe-realtime-3-0",
                displayName: "Voxtral Realtime",
                description: "Mistral Voxtral realtime transcription via Opper (EU)",
                provider: .opper,
                isMultilingual: true,
                supportsStreaming: true,
                supportedLanguages: LanguageDictionary.forProvider(isMultilingual: true, provider: .opper)
            ),
        ]
    }

    func transcribe(
        audioData: Data, fileName: String, apiKey: String, model: String, language: String?,
        customVocabulary: [String], timeout: TimeInterval
    ) async throws -> String {
        let batchModel = Self.batchModels[model] ?? model
        var body: [String: Any] = [
            "model": batchModel,
            "audio": "data:audio/wav;base64,\(audioData.base64EncodedString())",
        ]
        if let language, language != "auto", !language.isEmpty {
            body["language"] = language
        }
        if !customVocabulary.isEmpty, batchModel.hasPrefix("mistral/voxtral") {
            body["parameters"] = ["context_bias": customVocabulary]
        }

        var request = URLRequest(url: URL(string: "\(Self.baseURL)/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw CloudTranscriptionError.networkError(URLError(.badServerResponse))
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudTranscriptionError.apiRequestFailed(
                statusCode: http.statusCode, message: String(data: data, encoding: .utf8) ?? "No error message")
        }
        guard let text = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["text"] as? String else {
            throw CloudTranscriptionError.noTranscriptionReturned
        }
        return text
    }

    func makeStreamingProvider(modelContext: ModelContext) -> (any StreamingTranscriptionProvider)? {
        OpperRealtimeStreamingProvider(modelContext: modelContext)
    }

    func verifyAPIKey(_ key: String) async -> (isValid: Bool, errorMessage: String?) {
        var request = URLRequest(url: URL(string: "\(Self.baseURL)/files?limit=1")!)
        request.timeoutInterval = 15
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return (false, "Invalid response") }
            if http.statusCode == 200 { return (true, nil) }
            return (false, String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)")
        } catch {
            return (false, error.localizedDescription)
        }
    }
}
