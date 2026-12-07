# 05 · Voice

Everything runs on the rig. Discord carries the audio, and no speech service is involved.

```
You speak in a Discord voice channel
  -> Discord voice (TCP WebSocket handshake, UDP audio, DAVE end-to-end encryption)
  -> Hermes gateway (discord.py 2.7 + davey)
  -> whisper_stt.py   faster-whisper "small", int8, CPU        about 2 s
  -> Qwen3.6 on vLLM (both GPUs)
  -> kokoro_say.py    Kokoro v1.0 ONNX, voice af_heart, CPU     about 2 s
  -> spoken back into the voice channel
```

## Two ways to use it

| Mode | How | Playback |
|---|---|---|
| **Voice clips in text chat** | `/voice tts` | Discord posts a voice message, and **you press Play**. Discord has no auto-play for voice messages, and a bot can't force it. |
| **Live voice channel** | Join a voice channel, then `/voice join` | Replies play automatically. Speak, then pause 2–3 s so it knows you're done. `/voice leave` to end. |

## Why each piece is set up the way it is

- **Kokoro instead of NeuTTS.** NeuTTS took about 30 s per reply on this CPU and
  needed gated Hugging Face repos. Kokoro takes about 2 s.
- **TTS and STT are both "command" providers.** Hermes runs a script with
  `{input_path}`/`{output_path}` placeholders. Kokoro has no built-in provider, and
  Hermes' built-in "local" STT wrongly reported faster-whisper as unavailable inside
  the gateway, so STT uses the same command mechanism.
- **ffmpeg decodes audio for Whisper** (not PyAV): faster-whisper 1.2.1 and the
  PyAV version in the image disagree on an `av.open()` argument.
- **Models are baked into the image,** so voice works with no internet access and
  the first reply doesn't stall on a download.

## Network requirements (all in `k8s/41-hermes-netpol.yaml`)

| Traffic | Port | What happens without it |
|---|---|---|
| Discord voice gateway (WebSocket) | **TCP 2053, 2083, 2087, 2096, 8443** (Cloudflare's HTTPS ports; a different one each session) | Voice join times out after about 60 s with an empty `TimeoutError` |
| Voice audio and IP discovery | **UDP 1024–65535** (servers use ports in the 19000s) | Handshake completes, then times out at "IP discovery" |

Watch for drops while testing:

```bash
hermes-drops     # from scripts/bashrc-snippet.sh
```

## Testing the voice tools on their own

```bash
H 'echo "Hello from the AI rig, voice test." > /tmp/t.txt \
   && /opt/kokoro/kokoro_say.py --in /tmp/t.txt --out /tmp/t.wav \
   && /opt/whisper/whisper_stt.py --in /tmp/t.wav --out /tmp/t.out && cat /tmp/t.out; echo'
```

Note that the container's `sh` has no `time` command; use `date +%s` arithmetic instead.

## Testing a raw voice connection (outside Hermes)

If `/voice join` fails, this shows discord.py's own voice log, including close codes:

```bash
kubectl -n ai exec -i deploy/hermes -- su -s /bin/sh hermes -c 'cat > /tmp/vt.py' <<'EOF'
import asyncio, logging, os, discord
logging.basicConfig(level=logging.DEBUG, format="%(asctime)s %(name)s %(levelname)s %(message)s")
for n in ("discord.http", "discord.client", "discord.gateway"):
    logging.getLogger(n).setLevel(logging.INFO)
c = discord.Client(intents=discord.Intents.default())
@c.event
async def on_ready():
    ch = next(ch for g in c.guilds for ch in g.voice_channels if ch.name.lower() == "lounge")  # ADAPT
    try:
        vc = await ch.connect(timeout=30, reconnect=False); print("CONNECTED", flush=True)
        await asyncio.sleep(3); await vc.disconnect()
    except Exception as e:
        print("FAILED", type(e).__name__, repr(e), flush=True)
    await c.close()
c.run(os.environ["DISCORD_BOT_TOKEN"], log_handler=None)
EOF
H '/opt/hermes/.venv/bin/python /tmp/vt.py' 2>&1 | grep -E "CONNECTED|FAILED|voice_state"
H 'rm -f /tmp/vt.py'
```

Next: [06 · Operations](06-operations.md)
