#!/opt/hermes/.venv/bin/python
"""Kokoro TTS for Hermes' command TTS provider.

Hermes calls:  kokoro_say.py --in {input_path} --out {output_path} --voice {voice} --speed {speed}
Empty --voice / --speed fall back to the defaults. About 2 s per reply on CPU.
"""
import argparse

import soundfile as sf
from kokoro_onnx import Kokoro

p = argparse.ArgumentParser()
p.add_argument("--in", dest="inp", required=True, help="text file to speak")
p.add_argument("--out", required=True, help="output .wav path")
p.add_argument("--voice", nargs="?", const="", default="")
p.add_argument("--speed", nargs="?", const="", default="")
a = p.parse_args()

text = open(a.inp, encoding="utf-8").read().strip()
voice = a.voice or "af_heart"
speed = float(a.speed) if a.speed else 1.0

k = Kokoro("/opt/kokoro/kokoro-v1.0.onnx", "/opt/kokoro/voices-v1.0.bin")
samples, sample_rate = k.create(text, voice=voice, speed=speed, lang="en-us")
sf.write(a.out, samples, sample_rate)
