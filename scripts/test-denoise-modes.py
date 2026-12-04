"""Compare receiver denoise modes over phone TCP and a local, unattached USB/IP client.

--inputs accepts the 48 kHz mono WAV folder from the DeepFilterNet3 comparison.
The game clips have already passed through Sonora; this test isolates receiver denoising.
Each source gets a fresh session. --reference optionally checks every returned PCM sample.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np
from scipy.io import wavfile

from test_ai_denoise import RATE, align, capture


FRAME = RATE // 100
CLIPS = ("keyboard", "mouse", "voice", "voice-keyboard", "voice-mouse", "onsets",
         "game", "game-only", "game-no-voice")
MODES = {"off": [], "standard": ["--ai-denoise"], "strong": ["--strong-denoise"]}


def read_fixtures(directory):
    clips = {}
    for name in CLIPS:
        rate, samples = wavfile.read(directory / f"{name}.wav")
        if rate != RATE or samples.ndim != 1 or samples.dtype != np.int16 or not len(samples) or len(samples) % FRAME:
            raise ValueError(f"Expected whole 10 ms frames of 48 kHz mono PCM16 in {name}")
        clips[name] = samples
    voice = clips["voice"].astype(float)
    for kind in ("keyboard", "mouse"):
        mixed = clips["voice-" + kind].astype(float)
        loud = np.rint(voice + (mixed - voice) * 10 ** (.5))
        if loud.min() < -32768 or loud.max() > 32767:
            raise ValueError(f"Adding 10 dB to {kind} would clip the fixture")
        clips["voice-" + kind + "-loud"] = loud.astype("<i2")
    return clips


def reduction(before, after):
    before_power = np.sum(np.square(before, dtype=float))
    after_power = np.sum(np.square(after, dtype=float))
    if not before_power:
        raise ValueError("Empty scoring window or silent source")
    return float(10 * np.log10(before_power / after_power)) if after_power else None


def activity(x, span_db):
    power = np.mean(x.astype(float).reshape(-1, FRAME) ** 2, axis=1)
    return np.repeat(power > power.max() * 10 ** (-span_db / 10), FRAME)


def scores(clips, received, lag):
    def out(name, start, end):
        return received[name][start + lag:end + lag].astype(float)

    start, end = RATE, len(clips["voice"]) - RATE
    voice = clips["voice"][start:end].astype(float)
    single = out("voice", start, end)
    speech = activity(voice, 20)
    row = {"lag_samples": lag, "voice_atten_db": reduction(voice[speech], single[speech])}
    listen = []
    for kind in ("keyboard", "mouse"):
        source = clips[kind][start:end]
        active = activity(source, 25)
        overlap = active & speech
        mixed = "voice-" + kind
        delta_in = clips[mixed][start:end].astype(float) - voice
        delta_out = out(mixed, start, end) - single
        row[kind] = {"alone_atten_db": reduction(source[active], out(kind, start, end)[active]),
                     "paired_atten_db": reduction(delta_in[overlap], delta_out[overlap]),
                     "overlap_s": float(overlap.sum() / RATE)}
        loud = mixed + "-loud"
        loud_in = clips[loud][start:end].astype(float) - voice
        loud_out = out(loud, start, end) - single
        row[kind]["loud_paired_atten_db"] = reduction(loud_in[overlap], loud_out[overlap])
        peak = start + int(np.argmax(np.abs(source[:7 * RATE].astype(float))))
        listen.extend((out(kind, peak - RATE // 4, peak + RATE * 3 // 4), np.zeros(RATE // 4)))
    for label, onset in (("onset", RATE), ("quiet_onset", 4 * RATE)):
        stop = onset + round(.12 * RATE)
        row[label + "_atten_db"] = reduction(clips["onsets"][onset:stop], out("onsets", onset, stop))
    start, end = 7 * RATE, 19 * RATE
    row["game_only_extra_atten_db"] = reduction(clips["game-only"][start:end], out("game-only", start, end))
    delta_in = clips["game"][start:end].astype(float) - clips["game-no-voice"][start:end]
    delta_out = out("game", start, end) - out("game-no-voice", start, end)
    row["game_paired_voice_atten_db"] = reduction(delta_in, delta_out)
    listen.extend((out("voice-keyboard", 6 * RATE, 11 * RATE), np.zeros(RATE // 4),
                   out("game", 8 * RATE, 15 * RATE)))
    return row, np.concatenate(listen).astype("<i2")


def run(args):
    clips = read_fixtures(args.inputs)
    args.output.mkdir(parents=True, exist_ok=True)
    observed = {}
    report = {"rate": RATE, "receiver_sha256": hashlib.sha256(args.exe.read_bytes()).hexdigest(),
              "input_sha256": {name: hashlib.sha256(x.tobytes()).hexdigest() for name, x in clips.items()},
              "reference_sha256": hashlib.sha256(args.reference.read_bytes()).hexdigest() if args.reference else None,
              "modes": {}}
    with tempfile.TemporaryDirectory() as tmp, ThreadPoolExecutor(max_workers=args.jobs) as pool:
        path = Path(tmp)
        for mode, flags in MODES.items():
            received = {}
            verified_samples = 0
            captures = {name: pool.submit(capture, args.exe, flags, samples) for name, samples in clips.items()}
            for name, samples in clips.items():
                result, _ = captures[name].result()
                received[name] = result
                if mode == "off":
                    expected = samples
                elif args.reference:
                    samples.tofile(path / "in.pcm")
                    subprocess.run([args.reference, {"standard": "current", "strong": "wet"}[mode],
                                    path / "in.pcm", path / "out.pcm"], check=True, stdout=subprocess.DEVNULL)
                    expected = np.fromfile(path / "out.pcm", dtype="<i2")
                else:
                    continue
                if not np.array_equal(result, expected):
                    raise RuntimeError(f"{mode}/{name}: USB/IP readback differs from reference at "
                                       f"{np.count_nonzero(result != expected)} samples")
                verified_samples += len(result)
            observed[mode] = received
            start = 2 * RATE
            _, lag = align(clips["voice"][start:5 * RATE].astype(float),
                           received["voice"].astype(float), start)
            if lag != (0 if mode == "off" else FRAME):
                raise RuntimeError(f"{mode}: unexpected lag {lag} samples")
            row, listen = scores(clips, received, lag)
            row["verified_samples"] = verified_samples
            report["modes"][mode] = row
            wavfile.write(args.output / f"listen-{mode}.wav", RATE, listen)
            print(f"{mode}: {len(received)} USB/IP recordings, {verified_samples} verified samples", flush=True)
    for name, samples in clips.items():
        dry = np.zeros_like(samples)
        dry[FRAME:] = samples[:-FRAME]
        wet = observed["strong"][name]
        standard = observed["standard"][name]
        rebuilt = np.rint(.8 * wet + .2 * dry)
        if np.max(np.abs(standard - rebuilt)) > 1:
            raise RuntimeError(f"{name}: standard output inconsistent with delayed 80/20 blend")
    report["standard_80_20_within_one_lsb"] = True
    (args.output / "results.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n", encoding="utf-8")
    print(json.dumps(report["modes"], indent=2))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("exe", type=Path, help="Release LyAudioMic.exe")
    parser.add_argument("--inputs", type=Path, required=True, help="48 kHz WAVs from the game/desk denoiser fixture")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--reference", type=Path, help="Optional offline current/wet PCM oracle (dfn-baseline.exe)")
    parser.add_argument("--jobs", type=int, default=4, help="Number of independent receiver sessions to test concurrently")
    run(parser.parse_args())
