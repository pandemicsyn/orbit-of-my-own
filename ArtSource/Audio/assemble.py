# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy", "soundfile", "imageio-ffmpeg", "pyloudnorm"]
# ///
"""Build an indexed mono AAC bank from selected clean recordings, entirely offline."""

import argparse
import json
import subprocess
import zlib
from pathlib import Path

import imageio_ffmpeg
import numpy as np
import pyloudnorm
import soundfile as sf
from scipy import signal
from scipy.ndimage import uniform_filter1d

RATE = 24_000
METER = pyloudnorm.Meter(RATE, block_size=.2)
ROOT = Path(__file__).resolve().parents[2]
DEST = ROOT / "SpaceTrader/Audio/Radio"


def band(v, lo, hi, order=3):
    return signal.sosfilt(signal.butter(order, (lo, hi), btype="bandpass", fs=RATE, output="sos"), v)


def level(v, target):
    loudness = METER.integrated_loudness(v)
    if not np.isfinite(loudness):
        raise ValueError("Inaudible source")
    return v * min(.85 / np.abs(v).max(), 10 ** ((target - loudness) / 20))


def read(path):
    samples, sr = sf.read(path, always_2d=True)
    v = signal.resample_poly(samples.mean(axis=1), RATE, sr)
    if not np.isfinite(v).all() or np.max(np.abs(v)) < .001:
        raise ValueError(f"Empty or damaged recording {path}")
    # Keep quiet consonants and release tails. No per-word gating.
    energy = uniform_filter1d(v * v, RATE // 100)
    live = np.flatnonzero(energy > max(1e-8, energy.max() * .00006))
    return v[max(0, live[0] - 960):live[-1] + 2400]


def taper(v, attack=.006, release=.021):
    a, b = [min(len(v) // 3, int(RATE * t)) for t in (attack, release)]
    v[:a] *= np.linspace(0, 1, a) ** 2
    v[-b:] *= np.linspace(1, 0, b) ** 2
    return v


def produce(row, path):
    key = row["id"]
    rng = np.random.default_rng(zlib.crc32(key.encode()))
    x = read(path)
    if key.startswith("guide."):
        # A close voice in the cabin, independent of the narrowband receiver.
        voice = level(band(x, 74, 9600), -18)
        return level(taper(np.tanh(1.25 * voice) / 1.25), -21)
    if key.startswith("fx."):
        bed = key == "fx.murmur"
        return level(taper(band(x, 52, 8100), .32 if bed else .004, .45 if bed else .085), -21)
    traffic = key.startswith(("traffic.", "wire."))
    pa = key.startswith("liner.")
    cabin = key.startswith(("guest.", "story."))
    low, high = (145, 5450) if pa else (108, 6950) if cabin else (325, 3180) if traffic else (245, 4090)
    voice = level(band(x, low, high), -18)
    voice = np.tanh(1.45 * voice) / 1.45
    if cabin or pa:
        # A little reflection from the overhead speakers in the passenger cabin.
        if pa:
            dry = np.pad(voice, (0, 2600))
            for delay, gain in [(421, .17), (777, .09), (1555, .06), (2430, .03)]:
                dry[delay:delay + len(voice)] += voice * gain
            voice = dry
        return level(taper(voice), -21)
    # A gated receiver. Keep the hiss within the keying period and round
    # both transients. The interrupted, distant takes also roll off at playback.
    pre, tail = rng.integers(1350, 2350), rng.integers(1400, 2600)
    v = np.pad(taper(voice), (pre, tail))
    hiss = band(rng.normal(size=len(v)), 480, 3390)
    envelope = np.full(len(v), .004 if traffic else .0014)
    envelope[:pre] += .021 * np.exp(-np.arange(pre) / 460)
    envelope[-tail:] += .024 * np.exp(-np.arange(tail) / 720)
    for pos in [0, len(v) - tail]:
        t = np.arange(680) / RATE
        v[pos:pos + len(t)] += .062 * np.sin(2 * np.pi * rng.uniform(500, 890) * t) * np.exp(-180 * t)
    return level(taper(v + hiss * envelope, .002, .012), -21)


def assemble(source, takes, out):
    table = []
    out.mkdir(parents=True, exist_ok=True)
    cursor = 0
    clips = []
    # Silence on both sides of every range protects neighbors from AAC overlap.
    for row in source:
        path = takes / (row["id"] + "-" + str(row["take"]) + ".mp3")
        v = produce(row, path)
        if not RATE * .20 < len(v) <= 30 * RATE:
            raise ValueError(f"Invalid duration for {path}")
        clips.append(np.zeros(2048))
        cursor += 2048
        table.append(dict(id=row["id"], text=row["text"], speaker=row["speaker"], first=cursor, count=len(v)))
        clips.append(v)
        cursor += len(v)
    if len({c["id"] for c in table}) != len(table):
        raise ValueError("Duplicate cue key")
    clips.append(np.zeros(4096))
    pcm = np.rint(np.concatenate(clips) * 32767).astype("<i2")
    subprocess.run([imageio_ffmpeg.get_ffmpeg_exe(), "-loglevel", "error", "-y", "-f", "s16le",
                    "-ar", str(RATE), "-ac", "1", "-i", "pipe:0", "-map_metadata", "-1",
                    "-c:a", "aac", "-b:a", "72k", "-movflags", "+faststart", str(out / "Receiver.m4a")],
                   input=pcm.tobytes(), check=True)
    (out / "Receiver.json").write_text("[\n" + ",\n".join("  " + json.dumps(c, ensure_ascii=False) for c in table) + "\n]\n")
    print(f"{len(table)} clips · {len(pcm) / RATE:.1f} seconds · {out}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("takes", type=Path)
    parser.add_argument("--source", type=Path, default=Path(__file__).with_name("Performances.json"))
    parser.add_argument("--out", type=Path, default=DEST)
    args = parser.parse_args()
    assemble(json.loads(args.source.read_text()), args.takes, args.out)
