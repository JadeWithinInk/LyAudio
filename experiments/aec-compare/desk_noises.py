"""Prepare two 10-second desk-noise fixtures from four distinct ESC-50 field recordings."""

import argparse
import hashlib
import json
import urllib.request
from pathlib import Path

import numpy as np
from scipy.io import wavfile
from scipy.signal import resample_poly


COMMIT = "33c8ce9eb2cf0b1c2f8bcf322eb349b6be34dbb6"
BASE = f"https://raw.githubusercontent.com/karolpiczak/ESC-50/{COMMIT}"
CLIPS = {
    "keyboard": [
        ("1-137-A-32.wav", "Anton", "CC-BY", "d68e4716f74f073be8f78f5fe8e45daf7c09b0ec0575b21f57989d803536abb3"),
        ("2-109316-A-32.wav", "Ryding", "CC0", "29b85ff0c4551fff8893f1b70faee79f0de8edf383f15877cfdeedb4b9aeabce"),
    ],
    "mouse": [
        ("1-18655-A-31.wav", "Ch0cchi", "CC-BY", "fe84ff9cb5831e21fb8cbcaa56f6e3a477daad8ffe93999e490d442bc0150e45"),
        ("2-119139-A-31.wav", "esperri", "CC0", "ddb156148e7cd6fc096f0d6192f4bfbad9c744be7c98c8021f8767e069c79bbf"),
    ],
}


def prepare(output):
    cache = output / "original"
    cache.mkdir(exist_ok=True, parents=True)
    manifest = {
        "dataset": "ESC-50, Karol J. Piczak",
        "commit": COMMIT,
        "dataset_license": "CC BY-NC 3.0",
        "attributions": f"{BASE}/LICENSE",
        "metadata": f"{BASE}/meta/esc50.csv",
        "processing": "Resample 44.1 kHz to 48 kHz, preserve all silences, concatenate takes.",
        "activity_rule": "20 ms RMS within 25 dB of the loudest frame RMS of the same recording",
        "clips": [],
    }
    signals = {}
    for name, clips in CLIPS.items():
        audio = []
        for index, (filename, creator, license_name, digest) in enumerate(clips):
            path = cache / filename
            url = f"{BASE}/audio/{filename}"
            if path.exists():
                data = path.read_bytes()
            else:
                with urllib.request.urlopen(url, timeout=30) as response:
                    data = response.read(500_000)
            if hashlib.sha256(data).hexdigest() != digest:
                raise ValueError(f"Incorrect SHA-256 for {filename}")
            if not path.exists():
                path.write_bytes(data)
            rate, source = wavfile.read(path)
            if rate != 44_100 or source.shape != (5 * rate,) or source.dtype != np.int16:
                raise ValueError(f"Unexpected ESC-50 WAV format in {filename}")
            samples = resample_poly(source.astype(np.float64), 160, 147)
            power = np.mean(samples.reshape(-1, 960) ** 2, axis=1)
            if not power.max():
                raise ValueError(f"Silent recording: {filename}")
            active = np.flatnonzero(power > power.max() * 10**(-25/10))
            src_id = filename.split("-")[1]
            manifest["clips"].append({
                "filename": filename, "category": "keyboard_typing" if name == "keyboard" else "mouse_click",
                "creator": creator, "source_license_as_listed_by_esc50": license_name,
                "original": f"https://freesound.org/people/{creator}/sounds/{src_id}/",
                "source_wav": url, "sha256": digest,
                "start_in_combined_s": index * 5, "duration_s": 5,
                "active_s": len(active) * 0.02, "first_active_s": int(active[0]) * 0.02,
                "last_active_end_s": (int(active[-1]) + 1) * 0.02,
            })
            audio.append(samples)
        signals[name] = np.concatenate(audio)
    peak = max(np.max(np.abs(s)) for s in signals.values())
    gain = min(1.0, 0.8 * 32767 / peak)
    manifest["common_linear_gain"] = float(gain)
    for name, samples in signals.items():
        wavfile.write(output / f"{name}.wav", 48_000, np.rint(samples * gain).astype("<i2"))
    (output / "sources.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    prepare(parser.parse_args().output)
