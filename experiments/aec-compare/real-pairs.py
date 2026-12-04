"""Replay three fixed ICASSP 2022 real recordings. Requires NumPy and SciPy."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import urllib.request

import numpy as np
from scipy import signal
from scipy.io import wavfile


COMMIT = "8f861f0f8ffca26a3d1d16f17f2594ea89abe7ac"
DATA = f"https://media.githubusercontent.com/media/microsoft/AEC-Challenge/{COMMIT}/datasets/test_set_icassp2022"
RATE = 48_000
PAIRS = [
    ("farend-singletalk", "00113069-3e44-460a-be8d-9c252979a801",
     "2527ef0e49c7e90168728365e388f09e807acc485db1becb7ba7cceba09b736a",
     "352396e01b9b87db4dfeaa6523fe3cd194d0800d4cd656cf76f72cd981bbf0ad"),
    ("farend-singletalk-with-movement", "00dPPLGk2UutnxcOfe5zTw",
     "a8ea00635b9b053d48c5f176359b74c0b247ed14fa6a09f7c08e2c8a73c0983e",
     "f58e4de71adbd9e08a75d85fc50f845f5d071d13db066bf64ceb1d10c9653871"),
    ("doubletalk", "00113069-3e44-460a-be8d-9c252979a801",
     "b8e946385e0c1fa648dc33ba5f166c984bd51ee1de94eb70981e18e9093f1db5",
     "040bdc4a23bff026b3fd1fe53ac309c3a751079b360d997c984fa40cfd97a6b3"),
]


def load_wav(directory, scene, name, digest):
    path = directory / name
    url = f"{DATA}/{scene.split('-with-')[0]}/{name}"
    if path.exists():
        data = path.read_bytes()
    else:
        with urllib.request.urlopen(url, timeout=45) as response:
            data = response.read(4_000_000)
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(f"Incorrect SHA-256 for {name}")
    if not path.exists():
        path.write_bytes(data)
    rate, pcm = wavfile.read(path)
    if rate != RATE or pcm.dtype != np.int16 or pcm.ndim != 1:
        raise ValueError(f"Expected 48 kHz mono PCM16 in {name}")
    return pcm


def activity_mask(render, mic, start):
    # Estimate the acoustic delay only for scoring; engines receive the original pair.
    x = signal.resample_poly(render.astype(float), 1, 12)
    y = signal.resample_poly(mic.astype(float), 1, 12)
    corr = signal.correlate(y, x, mode="full", method="fft")
    lags = signal.correlation_lags(len(y), len(x))
    allowed = np.abs(lags) <= RATE // 12
    lag = int(12 * lags[allowed][np.argmax(np.abs(corr[allowed]))])
    indices = np.arange(len(render)) - lag
    delayed = np.zeros(len(render))
    valid = (indices >= 0) & (indices < len(render))
    delayed[valid] = render[indices[valid]]
    block = RATE // 5
    end = start + (len(render) - start) // block * block
    power = np.mean(delayed[start:end].reshape(-1, block)**2, axis=1)
    active = power > power.max() * 0.01
    if not active.any():
        raise ValueError("No active render windows")
    mask = np.zeros(len(render), dtype=bool)
    mask[start:end] = np.repeat(active, block)
    return lag, mask


def attenuation(mic, output):
    return float(10 * np.log10(np.sum(mic.astype(float)**2) /
                               max(1, np.sum(output.astype(float)**2))))


def run(exe, out):
    results = {}
    for scene, source_id, render_hash, mic_hash in PAIRS:
        directory = out / scene
        directory.mkdir(parents=True, exist_ok=True)
        prefix = f"{source_id}_{scene}"
        render = load_wav(directory, scene, f"{prefix}_lpb.wav", render_hash)
        mic = load_wav(directory, scene, f"{prefix}_mic.wav", mic_hash)
        n = min(len(render), len(mic)) // 480 * 480
        mic, render = mic[:n], render[:n]
        mic.tofile(directory / "mic.s16le")
        render.tofile(directory / "render.s16le")
        start = n // 2 if scene != "doubletalk" else (n + 15 * RATE) // 2
        wavfile.write(directory / "listen-input.wav", RATE, mic[start:])
        row = {"source_id": source_id, "seconds": n / RATE, "rating_start_s": start / RATE}
        if scene != "doubletalk":
            lag, active = activity_mask(render, mic, start)
            row.update(acoustic_lag_ms=lag / 48, active_seconds=active.sum() / RATE)
        for name in ("speex", "sonora", "sonora-wide"):
            destination = directory / f"{name}.s16le"
            proc = subprocess.run([exe, name, directory / "render.s16le", directory / "mic.s16le",
                                   destination], capture_output=True, text=True, check=True)
            output = np.fromfile(destination, dtype="<i2")
            if len(output) != n:
                raise ValueError(f"Expected {n} output samples for {scene}/{name}")
            wavfile.write(directory / f"listen-{name}.wav", RATE, output[start:])
            row[name] = json.loads(proc.stdout)
            if scene != "doubletalk":
                row[name].update(whole_clip_mic_attenuation_db=attenuation(mic, output),
                                 rating_mic_attenuation_db=attenuation(mic[start:], output[start:]),
                                 active_mic_attenuation_db=attenuation(mic[active], output[active]))
        results[scene] = row
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("exe", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    report = {"dataset_commit": COMMIT, "clips": run(args.exe.resolve(), args.output)}
    summary = json.dumps(report, indent=2)
    (args.output / "metrics.json").write_text(summary + "\n", encoding="utf-8")
    print(summary)
