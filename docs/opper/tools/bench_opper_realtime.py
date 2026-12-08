# /// script
# dependencies = ["websockets>=13"]
# ///
"""Benchmark Opper realtime STT models on WAV files (16 kHz mono PCM16), streamed at real-time pace.

Usage: OPPER_API_KEY=... uv run --script bench_opper_realtime.py MODEL[,MODEL...] LANGS VOCAB FILE.wav [...]
  LANGS: comma-separated codes, or "" for auto-detect. VOCAB: "|"-separated terms, or "".
Prints per model and file: seconds from commit to final text, and the transcript.
"""
import asyncio, base64, json, os, sys, time, wave
import websockets
KEY = os.environ["OPPER_API_KEY"]  # export OPPER_API_KEY=...
VOCAB = sys.argv[3].split("|") if len(sys.argv) > 3 and sys.argv[3] else []
LANGS = [l for l in sys.argv[2].split(",") if l]
async def one(model, path):
    w = wave.open(path); pcm = w.readframes(w.getnframes())
    assert w.getframerate() == 16000 and w.getnchannels() == 1, (w.getframerate(), w.getnchannels())
    try:
        async with websockets.connect("wss://api.opper.ai/v3/realtime", additional_headers={"Authorization": f"Bearer {KEY}"}, max_size=None) as ws:
            cfg = {"model": model, "modalities": ["text"]}
            if LANGS: cfg["transcription_language_codes"] = LANGS
            if VOCAB: cfg["transcription_custom_vocabulary"] = VOCAB
            await ws.send(json.dumps({"type": "session.start", "config": cfg}))
            while True:
                ev = json.loads(await asyncio.wait_for(ws.recv(), 15))
                if ev["type"] == "session.started": break
                if ev["type"] == "error": return model, path, None, "ERR " + json.dumps(ev.get("error"))[:160]
            rel = None; texts = []
            async def sender():
                nonlocal rel
                ch = 3200
                for i in range(0, len(pcm), ch):
                    await ws.send(json.dumps({"type": "audio.append", "audio": base64.b64encode(pcm[i:i+ch]).decode()}))
                    await asyncio.sleep(0.1)
                rel = time.time(); await ws.send(json.dumps({"type": "audio.commit"}))
            asyncio.create_task(sender())
            while True:
                ev = json.loads(await asyncio.wait_for(ws.recv(), 25))
                if ev["type"] == "transcript.committed":
                    texts.append(ev.get("transcript", ""))
                    if rel: return model, path, time.time() - rel, " ".join(texts)
                if ev["type"] == "error": return model, path, None, "ERR " + json.dumps(ev.get("error"))[:160]
    except Exception as e:
        return model, path, None, f"EXC {type(e).__name__} {str(e)[:120]}"
async def main():
    models = sys.argv[1].split(",")
    files = sys.argv[4:]
    res = await asyncio.gather(*[one(m, f) for m in models for f in files])
    for m, f, lat, txt in res:
        print(f"## {m} | {os.path.basename(f)[:8]} | {('%.2fs' % lat) if lat else '-'}\n{txt}\n")
asyncio.run(main())
