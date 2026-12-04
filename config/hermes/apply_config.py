"""Apply this stack's settings to Hermes' /opt/data/config.yaml (run INSIDE the pod).

Use scripts/hermes-apply-config.sh, which runs this as the hermes user. A
timestamped backup of config.yaml is written first. Only the keys below are
changed; everything else in the file is left alone.

Written with PyYAML on purpose: `hermes config set` silently ignores nested
"providers" keys, so command TTS/STT providers can't be set that way.
"""
import shutil
import time

import yaml

PATH = "/opt/data/config.yaml"

try:
    shutil.copy(PATH, PATH + ".bak-" + time.strftime("%Y%m%d%H%M%S"))
    cfg = yaml.safe_load(open(PATH)) or {}
except FileNotFoundError:
    cfg = {}

# Model: local vLLM (OpenAI-compatible)
model = cfg.setdefault("model", {})
model["provider"] = "custom"
model["base_url"] = "http://vllm:8000/v1"
model["default"] = "qwen3.6-35b"

# Memory: Honcho (connection details live in /opt/data/honcho.json)
cfg.setdefault("memory", {})["provider"] = "honcho"

# Speech-to-text: faster-whisper via a command provider (see whisper_stt.py)
stt = cfg.setdefault("stt", {})
stt["provider"] = "whispercmd"
stt.setdefault("providers", {})["whispercmd"] = {
    "type": "command",
    "command": "/opt/whisper/whisper_stt.py --in {input_path} --out {output_path} --language {language}",
    "timeout": 90,
}

# Text-to-speech: Kokoro via a command provider (see kokoro_say.py)
tts = cfg.setdefault("tts", {})
tts["provider"] = "kokoro"
tts.setdefault("providers", {})["kokoro"] = {
    "type": "command",
    "command": "/opt/kokoro/kokoro_say.py --in {input_path} --out {output_path} --voice {voice} --speed {speed}",
    "voice": "af_heart",
    "output_format": "wav",
    "timeout": 60,
    "voice_compatible": True,
}

yaml.safe_dump(cfg, open(PATH, "w"), sort_keys=False)
print(yaml.safe_dump({k: cfg[k] for k in ("model", "memory", "stt", "tts")}, sort_keys=False))
