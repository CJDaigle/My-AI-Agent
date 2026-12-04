#!/opt/hermes/.venv/bin/python
"""faster-whisper STT for Hermes' command STT provider.

Hermes calls:  whisper_stt.py --in {input_path} --out {output_path} --language {language}

Why a command provider instead of Hermes' built-in "local" STT: the built-in
availability check reports faster-whisper as unavailable inside the running
gateway even though it is installed. A command provider sidesteps that check.

Audio is decoded with ffmpeg rather than PyAV: faster-whisper 1.2.1 passes
`metadata_errors` to av.open(), which the PyAV version in the image rejects.
"""
import argparse
import subprocess

import numpy as np
from faster_whisper import WhisperModel

p = argparse.ArgumentParser()
p.add_argument("--in", dest="inp", required=True)
p.add_argument("--out", required=True)
p.add_argument("--language", nargs="?", const="", default="en")
p.add_argument("--model", default="small")
a = p.parse_args()

# Decode anything (ogg/opus, wav, m4a...) to 16 kHz mono float32
pcm = subprocess.run(
    ["ffmpeg", "-nostdin", "-loglevel", "error", "-i", a.inp,
     "-f", "s16le", "-ac", "1", "-ar", "16000", "-"],
    capture_output=True, check=True).stdout
audio = np.frombuffer(pcm, np.int16).astype(np.float32) / 32768.0

m = WhisperModel(a.model or "small", device="cpu", compute_type="int8",
                 download_root="/opt/whisper", local_files_only=True,
                 cpu_threads=8)   # ADAPT: CPU threads
segs, _ = m.transcribe(audio, language=a.language or None, beam_size=1, vad_filter=True)
text = " ".join(s.text.strip() for s in segs).strip()
open(a.out, "w", encoding="utf-8").write(text)
