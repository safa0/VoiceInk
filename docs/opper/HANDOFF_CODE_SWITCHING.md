# Handoff: mixed English/Persian dictation (code-switching)

Paste this as the first prompt of a new session in this repo.

---

Goal: in VoiceInk (this fork, branch `opper-realtime`), dictation that switches language mid-sentence
(Persian sentences with English words or names in them, and English with Persian phrases) comes out right:
each part in its own script, English terms in Latin letters, live (text within ~1 s of releasing the hotkey).

Read first: `docs/opper/README.md` (what exists, the Opper realtime protocol, model findings).

Constraints:
- Cloud only, through Opper. No local/on-device models (RAM).
- Inside VoiceInk's normal architecture: providers, modes, dictionary, AI enhancement. No shims, no writing
  app prefs behind its back; configuration happens in the app UI.
- The Opper project allows EU-hosted models only (OpenAI, ElevenLabs, Reson8, US Gemini are blocked).

Today: Gemini Live EU with Auto-detect handles pure English and pure Persian well. Mixed speech is untested.

Steps:
1. Record (or ask the user for) 3–5 mixed samples; VoiceInk keeps WAVs in
   `~/Library/Application Support/com.prakashjoshipax.VoiceInk/Recordings/`.
2. Benchmark the live models allowed on Opper (`GET https://api.opper.ai/v3/models`, `type == "realtime"`) on
   them with auto-detect and with `transcription_language_codes: ["fa","en"]`. Check whether a model returns
   mixed scripts correctly.
3. If no live model does, evaluate in this order and stop at the first that works:
   a. Several language codes in `session.start` (VoiceInk passes one language per mode today).
   b. VoiceInk's AI enhancement (provider "Custom", OpenAI-compatible `https://api.opper.ai/v3/compat`) with a
      prompt that fixes script and names; measure the added latency.
   c. A dedicated provider change: e.g. stream live with Gemini and re-transcribe the final segment with a batch
      model that handles code-switching, if latency stays under ~1.5 s.
4. Report: samples, per-model output, latency, and the recommended setup.
