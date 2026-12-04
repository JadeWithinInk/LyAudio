"""Compare speaker leakage and local desktop noises on identical paired audio."""

import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
from scipy import signal
from scipy.io import wavfile

from game_mix import game_audio

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from test_ai_denoise import synthesize

RATE = 48_000
FRAME = 480
SECONDS = 24
BACKENDS = ("speex", "sonora-wide", "sonora-stereo")


def pcm(x):
    if np.max(np.abs(x)) > 32767.5:
        raise ValueError("Fixture would clip")
    return np.rint(x).astype("<i2")


def gain_db(before, after):
    before_power = np.sum(np.square(before, dtype=float))
    after_power = np.sum(np.square(after, dtype=float))
    return float(10 * np.log10(max(before_power, 1e-12) / max(after_power, 1e-12)))


def magnitude(x):
    frames = np.lib.stride_tricks.sliding_window_view(x, 2 * FRAME)[::FRAME]
    return np.abs(np.fft.rfft(frames * np.hanning(2 * FRAME)))


def fixture(noises):
    _, dialog = synthesize(english="The mountain pass is open. Meet me at the gate. The next checkpoint is across the bridge.", language="en")
    _, chat = synthesize(chinese="我已经拿到钥匙了。我们从左边一起过去吧。你能看到地图上的标记吗？", language="zh")
    _, voice = synthesize(chinese="我这里可以听到你们说话。先等一下，我正在调整电脑的声音。好了，我们一起出发。等会儿到了桥边我再告诉你。", language="zh")
    stems = game_audio(dialog, chat, seconds=SECONDS)
    mix = sum(stems)
    mix *= 11000 / np.max(np.abs(mix))
    stereo = pcm(mix)
    mono = pcm(stereo.mean(axis=1))
    echo = np.zeros(len(stereo))
    for ch, taps in enumerate((((0, .48), (319, -.16), (1147, .11), (2201, .06)),
                               ((108, .30), (754, .13), (1601, -.09), (2977, .05)))):
        for offset, gain in taps:
            lag = 7296 + offset
            echo[lag:] += gain * stereo[:-lag, ch]
    near = np.zeros_like(echo)
    near[6 * RATE:20 * RATE] = np.resize(voice * (10000 / np.max(np.abs(voice))), 14 * RATE)
    desk = {}
    for kind, peak, shift in (("keyboard", 4800, 0), ("mouse", 3400, 17713)):
        rate, samples = wavfile.read(noises / f"{kind}.wav")
        if rate != RATE or samples.ndim != 1 or not samples.any():
            raise ValueError(f"Expected non-silent 48 kHz mono {kind}.wav")
        samples = samples.astype(float)
        desk[kind] = np.roll(np.resize(samples * (peak / np.max(np.abs(samples))), len(echo)), shift)
    return stereo, mono, echo, near, desk


def run(args):
    stereo, mono, echo, near, desk = fixture(args.noises)
    noise = desk["keyboard"] + desk["mouse"]
    full = pcm(echo + near + noise)
    args.output.mkdir(parents=True, exist_ok=True)
    listen = slice(8 * RATE, 15 * RATE)
    wavfile.write(args.output / "input.wav", RATE, full[listen])
    wavfile.write(args.output / "near.wav", RATE, pcm(near[listen]))
    wavfile.write(args.output / "speakers.wav", RATE, stereo[listen])
    results = {}
    rng = np.random.default_rng(3409)
    probe = pcm(rng.normal(0, 1500, RATE * 3))
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        for backend in BACKENDS:
            reference = stereo if backend == "sonora-stereo" else mono
            for denoise in (False, True):
                mode = backend + ("-ns" if denoise else "")

                def process(mic, render=None, session=True):
                    render = reference[:len(mic)] if render is None else render
                    render.tofile(tmp / "ref.pcm")
                    pcm(mic).tofile(tmp / "in.pcm")
                    cmd = [args.exe.resolve(), backend, tmp / "ref.pcm", tmp / "in.pcm", tmp / "out.pcm"]
                    if session:
                        cmd.append("--reset-on-silence")
                    if denoise:
                        cmd.append("--ai-denoise")
                    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)
                    output = np.fromfile(tmp / "out.pcm", dtype="<i2").astype(float)
                    if len(output) != len(mic):
                        raise ValueError("Output duration changed")
                    return output

                silent = np.zeros_like(reference)
                # AEC and postfilter have different delays while the AEC session is bypassed.
                def delay(session):
                    observed = process(probe, silent[:len(probe)], session=session)
                    band = signal.butter(4, (300, 4500), fs=RATE, btype="bandpass", output="sos")
                    x = signal.sosfilt(band, probe)[RATE:2 * RATE]
                    y = signal.sosfilt(band, observed)[RATE:2 * RATE + 2000]
                    corr = signal.correlate(y, x, mode="valid", method="fft")
                    lag = int(np.argmax(corr))
                    # The noise suppressor attenuates this probe; lag estimation is scale independent.
                    strength = corr[lag] / max(1, np.linalg.norm(x) * np.linalg.norm(y[lag:lag + len(x)]))
                    if strength < .35 or lag == 2000:
                        raise ValueError(f"Uncertain delay for {mode}: {lag}, r={strength:.3f}")
                    return lag

                lag, idle_lag = delay(False), delay(True)
                def aligned(output, lag):
                    return output[lag:lag + (SECONDS - 1) * RATE]

                out = aligned(process(full), lag)
                echo_out = aligned(process(echo), lag)
                no_desk = aligned(process(echo + near), lag)
                no_echo = aligned(process(near + noise), lag)
                no_voice = aligned(process(echo + noise), lag)
                # Select speech-active 20 ms windows using only the clean local source.
                region = slice(7 * RATE, 19 * RATE)
                y = near[region]
                voice_frames = np.lib.stride_tricks.sliding_window_view(y, 2 * FRAME)[::FRAME]
                power = np.mean(voice_frames ** 2, axis=1)
                talking = power > power.max() * .01
                target = magnitude(y)[talking]
                scale = slice(3 * RATE, 21 * RATE)
                row = {
                    "active_lag_samples": lag, "idle_lag_samples": idle_lag,
                    "game_only_atten_db": gain_db(pcm(echo[scale]), echo_out[scale]),
                    "all_sources_speech_spectrum_improvement_db":
                        gain_db(magnitude(full[region])[talking] - target, magnitude(out[region])[talking] - target),
                    "speech_active_windows": int(talking.sum()),
                }
                talking_samples = np.zeros(len(y), dtype=bool)
                for start in np.flatnonzero(talking) * FRAME:
                    talking_samples[start:start + 2 * FRAME] = True
                speech = y[talking_samples]
                row["input_speech_to_echo_db"] = gain_db(speech, echo[region][talking_samples])
                row["input_speech_to_desk_db"] = gain_db(speech, noise[region][talking_samples])
                row["paired_speech_level_change_db"] = gain_db((out[region] - no_voice[region])[talking_samples], speech)
                row["desk_change_during_speech_db"] = gain_db(
                    (full[region].astype(float) - pcm(echo + near)[region])[talking_samples],
                    (out[region] - no_desk[region])[talking_samples])
                row["game_change_during_speech_db"] = gain_db(
                    (full[region].astype(float) - pcm(near + noise)[region])[talking_samples],
                    (out[region] - no_echo[region])[talking_samples])
                quiet_voice = aligned(process(near, silent), idle_lag)
                for kind, source in desk.items():
                    desk_out = aligned(process(source, silent), idle_lag)
                    original = pcm(source[scale]).astype(float)
                    blocks = original.reshape(-1, FRAME)
                    peaks = np.max(np.abs(blocks), axis=1)
                    active = np.repeat(peaks > peaks.max() * .1, FRAME)
                    row[kind + "_alone_atten_db"] = gain_db(original[active], desk_out[scale][active])
                    row[kind + "_alone_peak_reduction_db"] = gain_db(np.max(np.abs(original)), np.max(np.abs(desk_out[scale])))
                    noisy_voice = aligned(process(near + source, silent), idle_lag)
                    click_peaks = np.max(np.abs(source[region].reshape(-1, FRAME)), axis=1)
                    overlap = talking_samples & np.repeat(click_peaks > peaks.max() * .1, FRAME)
                    if not overlap.any():
                        raise ValueError(f"No {kind} events overlap local speech")
                    row[kind + "_overlap_s"] = float(overlap.sum() / RATE)
                    row[kind + "_change_with_speech_db"] = gain_db(
                        (pcm(near + source)[region].astype(float) - pcm(y))[overlap],
                        (noisy_voice[region] - quiet_voice[region])[overlap])
                wavfile.write(args.output / (mode + ".wav"), RATE, pcm(out[listen]))
                results[mode] = row
    (args.output / "results.json").write_text(json.dumps(results, indent=2, allow_nan=False) + "\n", encoding="utf-8")
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("exe", type=Path)
    parser.add_argument("--noises", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    print(json.dumps(run(parser.parse_args()), indent=2))
