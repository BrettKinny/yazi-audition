#!/usr/bin/env python3
"""Regenerate demo/samples/*.mp3 with audible dynamics.

The waveform previewer is the point of the demo, so each track gets a
distinct envelope shape: pulsing bass groove, tick gaps, a pad swell,
and a riff with rests. Plain numpy -> wav -> ffmpeg (libmp3lame).

Usage: python3 gen-samples.py   (run from the demo/ directory)
"""
import subprocess
import wave
from pathlib import Path

import numpy as np

SR = 44100
OUT = Path(__file__).parent / "samples"


def t(dur):
    return np.arange(int(dur * SR)) / SR


def hit(freq, dur, decay, attack=0.005, harmonics=((1, 1.0), (2, 0.35), (3, 0.12))):
    tt = t(dur)
    sig = sum(a * np.sin(2 * np.pi * freq * m * tt) for m, a in harmonics)
    env = np.exp(-decay * tt)
    env *= np.minimum(tt / attack, 1.0)
    return sig * env


def noise_burst(dur, decay, hp=1):
    tt = t(dur)
    n = np.random.default_rng(42).standard_normal(tt.size)
    if hp:
        n = np.diff(n, prepend=n[0])  # crude high-pass -> tick, not thud
    return n * np.exp(-decay * tt)


def place(buf, sig, at):
    i = int(at * SR)
    j = min(i + sig.size, buf.size)
    buf[i:j] += sig[: j - i]


TITLES = {
    "demo-bass": "Bass Groove",
    "demo-hihat": "Hat Ticks",
    "demo-pad": "Pad Swell",
    "demo-riff": "Riff Phrases",
}


def save(name, sig):
    peak = np.max(np.abs(sig)) or 1.0
    pcm = (sig / peak * 0.85 * 32767).astype("<i2")
    wav = OUT / f"{name}.wav"
    with wave.open(str(wav), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(pcm.tobytes())
    subprocess.run(
        ["ffmpeg", "-y", "-loglevel", "error", "-i", str(wav),
         "-codec:a", "libmp3lame", "-q:a", "4",
         "-metadata", f"title={TITLES[name]}", "-metadata", "artist=Demo Tones",
         str(OUT / f"{name}.mp3")],
        check=True,
    )
    wav.unlink()
    print(f"{name}.mp3  {sig.size / SR:.0f}s")


OUT.mkdir(exist_ok=True)

# --- bass groove: plucky pulses on a beat, with rests in the pattern --------
dur = 84.0
buf = np.zeros(int(dur * SR))
beat = 0.4
notes = [55, 0, 55, 65.4, 55, 0, 73.4, 55]  # 0 = rest
bar = 0.0
while bar < dur:
    for k, f in enumerate(notes):
        at = bar + k * beat
        if f and at < dur:
            place(buf, hit(f, 1.2, 5.0), at)
    bar += len(notes) * beat
save("demo-bass", buf)

# --- hihat: dense ticks with accent gaps ------------------------------------
dur = 62.0
buf = np.zeros(int(dur * SR))
tick = 0.2
at = 0.0
i = 0
while at < dur:
    gap = 0.0 if (i % 16) not in (7, 8, 15) else 0.6  # periodic rest bars
    place(buf, noise_burst(0.25, 28.0), at)
    at += tick + gap
    i += 1
save("demo-hihat", buf)

# --- pad: slow swell in, chord change, fade out -----------------------------
dur = 78.0
tt = t(dur)
buf = np.zeros_like(tt)
for f in (220.0, 277.2, 329.6):
    buf += 0.5 * np.sin(2 * np.pi * f * tt)
buf *= 0.5 + 0.5 * np.sin(2 * np.pi * 0.07 * tt)  # slow breathe
env = np.minimum(tt / 10.0, 1.0) * np.minimum((dur - tt) / 10.0, 1.0)
buf *= env
# second chord after the swell
mid = int(38 * SR)
buf[mid:] *= 0.0
for f in (246.9, 311.1, 370.0):
    seg = 0.5 * np.sin(2 * np.pi * f * tt[mid:])
    seg *= np.minimum(tt[mid:] / 6.0, 1.0) * np.minimum((dur - tt[mid:]) / 8.0, 1.0)
    buf[mid:] += seg * env[mid:]
save("demo-pad", buf)

# --- riff: notes then rests, phrase by phrase -------------------------------
dur = 70.0
buf = np.zeros(int(dur * SR))
phrase = [330.0, 392.0, 440.0, 0.0, 523.3, 440.0, 0.0, 0.0]
at = 0.0
while at < dur:
    for k, f in enumerate(phrase):
        if f:
            place(buf, hit(f, 0.9, 3.5), at + k * 0.3)
    at += len(phrase) * 0.3 + 1.4
save("demo-riff", buf)