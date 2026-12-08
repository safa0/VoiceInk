# Opper realtime transcription in VoiceInk

This fork adds [Opper](https://opper.ai) as a normal VoiceInk cloud transcription provider, with live (streaming)
dictation. Text is ready about 0.3–0.7 s after you release the hotkey, instead of several seconds for an upload.

## What was added

| File | What it does |
|------|--------------|
| `VoiceInk/Infrastructure/Providers/Transcription/Cloud/OpperProvider.swift` | The provider: two live models, batch fallback, API key check |
| `VoiceInk/Infrastructure/Providers/Transcription/Cloud/Streaming/OpperRealtimeStreamingProvider.swift` | Live streaming over `wss://api.opper.ai/v3/realtime` |
| `ModelProvider.opper`, provider registry, settings list, onboarding | Registration, the same way upstream adds Mistral or Cartesia |

- **Live models:** `vertexai/gemini-3.5-transcribe-live-eu` ("Gemini Live EU") and
  `mistral/voxtral-mini-transcribe-realtime-3-0` ("Voxtral Realtime"). Both are EU-hosted.
- **Vocabulary:** VoiceInk's Dictionary words (at most 100, alphabetical) go to Opper as
  `transcription_custom_vocabulary`. Both live models use them (names such as `safa0` come out spelled right).
- **Batch fallback:** if streaming fails, VoiceInk's normal fallback posts the recording to
  `POST /v3/audio/transcriptions` with the batch twin of the live model (`vertexai/gemini-3.5-transcribe-eu`,
  `mistral/voxtral-mini-transcribe-3-0`).
- **Key check:** `GET /v3/files?limit=1` (`/v3/models` is public and accepts any key).

## Setup (all in the app)

1. Settings → AI Models → Cloud → **Opper**: paste an Opper API key (from https://platform.opper.ai) and verify.
2. Modes → pick a mode → model **Gemini Live EU**, language **Auto-detect**.
3. Dictionary: add names and terms; they are sent to the live model on each dictation.

## Model findings (2026-12-08, own recordings)

| | Voxtral Realtime | Gemini Live EU |
|---|---|---|
| Time from release to text | 0.48–0.70 s | 0.29–0.39 s |
| English with vocabulary | good, a few misses | good, a few misses |
| Persian, language set to Persian | rough | good |
| Persian, auto-detect | fails (detected Norwegian, or empty) | good |
| Persian and English mixed in one dictation | not usable | good (English words inside Persian come out in Persian script) |
| Price on Opper | $0.0088 / audio minute | ~$0.0095 / minute (token priced) |

Recommendation: **Gemini Live EU with Auto-detect** for English and Persian in one mode.
Measured in daily use: text 0.32–0.59 s after release.

Benchmark tool: `docs/opper/tools/bench_opper_realtime.py` (streams WAVs at real-time pace to several models;
VoiceInk keeps recordings in `~/Library/Application Support/com.prakashjoshipax.VoiceInk/Recordings/`).

## Notes from use

- **Word list trade-off:** unclear speech can be turned into a dictionary name (a mumble came out as two names from the dictionary).
  Keep rarely said names out of the dictionary.
- **Auto Learn in terminals:** VoiceInk can read the terminal, but Claude Code's input box redraws pasted text
  (wrapping, prompt characters, right-to-left Persian), so Auto Learn cannot find the pasted range
  (`pasted-range-invalid`) and skips. Use Quick Add to Dictionary there; normal text fields work.

Other Opper live transcription models (OpenAI `gpt-live-transcribe`, ElevenLabs Scribe live, Reson8, US Gemini)
exist but were blocked by our project's EU-only model allowlist; Soniox is not on Opper.

## Opper realtime protocol (as used here)

- Connect `wss://api.opper.ai/v3/realtime` with `Authorization: Bearer <key>`.
- Send `{"type":"session.start","config":{"model":M,"modalities":["text"],"transcription_language_codes":[L],"transcription_custom_vocabulary":[...]}}`, wait for `session.started` (audio sent earlier is dropped).
- Stream `{"type":"audio.append","audio":"<base64 PCM16 16 kHz mono>"}`; on release send `{"type":"audio.commit"}` and read `transcript.committed`.
- In-flight text: Voxtral sends `text.delta` (append), Gemini sends `transcript.partial` (replace).
- Docs: https://docs.opper.ai/build/realtime/protocol.md

## Build and install (local, unsigned)

```
make local                     # needs Xcode 27; output in .local-build/Build/Products/Release/VoiceInk.app
```

A new ad-hoc build loses its macOS permissions (Accessibility, Input Monitoring, Microphone): grant them again
and restart VoiceInk. Do not use the in-app updater on this build.

## Open work

- Language switching inside one sentence (English words in Persian speech): see `HANDOFF_CODE_SWITCHING.md`.
