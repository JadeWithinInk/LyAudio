"""Replay identical 48 kHz mono inputs through the offline Speex and Sonora drivers."""

import argparse
import hashlib
import json
import math
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from scipy import signal
from scipy.io import wavfile


RATE = 48_000
FRAME = 480
BACKENDS = ("speex", "sonora", "sonora-wide")
ROOM_TAPS = ((0, 0.53), (319, -0.21), (941, 0.14), (1769, 0.08), (2737, -0.04))


def pcm(x):
    return np.clip(np.rint(x), -32768, 32767).astype("<i2")


def voice(length, seed, pitch):
    rng = np.random.default_rng(seed)
    t = np.arange(length) / RATE
    noise = signal.lfilter([0.36], [1, -0.64], rng.standard_normal(length))
    noise -= signal.lfilter([0.075], [1, -0.925], noise)
    phase = np.cumsum(pitch + 27 * np.sin(t * 6.13) + 11 * np.sin(t * 3.41)) * (2 * np.pi / RATE)
    voiced = np.sin(phase) + 0.47 * np.sin(3 * phase) + 0.22 * np.sin(7 * phase)
    envelope = 0.25 + 0.75 * np.sin(t * pitch / 13 + 0.7 * np.sin(4.7 * t)) ** 2
    return envelope * (noise + 0.16 * voiced)


def read_voice(path):
    rate, samples = wavfile.read(path)
    values = samples.astype(np.float64)
    if samples.dtype == np.uint8:
        values -= 128
    if values.ndim == 2:
        values = values.mean(axis=1)
    if values.ndim != 1 or not values.size or not np.all(np.isfinite(values)):
        raise ValueError(f"Expected finite mono or multichannel WAV samples in {path}")
    if rate != RATE:
        factor = math.gcd(rate, RATE)
        values = signal.resample_poly(values, RATE // factor, rate // factor)
    return trim_voice(values)


def trim_voice(values):
    audible = np.flatnonzero(np.abs(values) > np.max(np.abs(values)) * 0.015)
    if not audible.size:
        raise ValueError("Silent voice source")
    return values[audible[0]:audible[-1] + 1]


def level_and_repeat(samples, rms, length):
    gain = min(rms / np.sqrt(np.mean(samples ** 2)), 17000 / np.max(np.abs(samples)))
    return pcm(np.resize(samples, length) * gain)


def room(render, delay_ms, drift_ppm=0, jump=None):
    t = np.arange(render.size)
    delay = np.full(render.size, delay_ms * RATE / 1000) + t * drift_ppm / 1e6
    if jump:
        at, to_ms = jump
        delay[round(at * RATE):] = to_ms * RATE / 1000
    direct = t - delay
    return sum(gain * np.interp(direct - lag, t, render, left=0, right=0)
               for lag, gain in ROOM_TAPS)


def cases(far, near):
    render = far[:18 * RATE]
    wanted = np.zeros_like(render)
    wanted[5 * RATE:10 * RATE] = near[:5 * RATE]
    mic = pcm(room(render, 152, jump=(11, 232)) + wanted)
    yield "call", render, mic, wanted, False, [
        ("fixed_152ms", 2.5, 4.9, "echo"),
        ("double_talk", 5.2, 9.8, "double"),
        ("jump_232ms_first_200ms", 11, 11.2, "echo"),
        ("jump_232ms_settled", 13.5, 17.8, "echo")]

    for name, delay, ppm in [("drift_0ppm", 176.78, 0), ("drift_100ppm", 176.78, 100),
                             ("long_600ms", 600, 0)]:
        render = far[:12 * RATE]
        mic = pcm(room(render, delay, drift_ppm=ppm))
        yield name, render, mic, np.zeros_like(render), False, [(name, 3, 11.8, "echo")]

    render = np.zeros(9 * RATE, dtype="<i2")
    render[:4 * RATE] = far[:4 * RATE]
    render[6 * RATE:] = far[:3 * RATE]
    wanted = np.zeros_like(render)
    wanted[4 * RATE:6 * RATE] = near[:2 * RATE]
    onset = round(6.152 * RATE)
    wanted[onset:] = near[:len(wanted) - onset]
    mic = pcm(room(render, 152) + wanted)
    for mode in ("core", "session"):
        yield "pause_" + mode, render, mic, wanted, mode == "session", [
            ("near_during_pause", 5.1, 5.8, "near"),
            ("double_first_190ms", 6.152, 6.342, "double")]

    wanted = near[:4 * RATE]
    yield "near_only", np.zeros_like(wanted), wanted, wanted, False, [
        ("near_only", 0.5, 3.8, "near")]


def run_driver(exe, backend, tmp, mic_length, reset):
    out = tmp / f"{backend}.s16le"
    command = [str(exe), backend, str(tmp / "render.s16le"), str(tmp / "mic.s16le"), str(out)]
    if reset:
        command.append("--reset-on-silence")
    proc = subprocess.run(command, text=True, stdout=subprocess.PIPE, check=True)
    timing = json.loads(proc.stdout)
    for key in ("p50_us", "p95_us", "p99_us"):
        if not np.isfinite(timing[key]) or timing[key] < 0:
            raise ValueError(f"Invalid frame timing: {timing}")
    output = np.fromfile(out, dtype="<i2")
    if output.size != mic_length:
        raise ValueError(f"Expected {mic_length} output samples, got {output.size}")
    return output, timing


def calibrate(exe, tmp):
    probe = pcm(voice(3 * RATE, 1021, 171) * 5000)
    speech_band = signal.butter(4, (300, 4500), btype="bandpass", fs=RATE, output="sos")
    np.zeros_like(probe).tofile(tmp / "render.s16le")
    probe.tofile(tmp / "mic.s16le")
    calibration = {}
    for backend in BACKENDS:
        output, _ = run_driver(exe, backend, tmp, len(probe), False)
        start, end, search = RATE, 2 * RATE, RATE // 10
        ref = signal.sosfilt(speech_band, probe)[start:end]
        out = signal.sosfilt(speech_band, output)[start:end + search]
        corr = signal.correlate(out, ref, mode="valid", method="fft")
        lag = int(np.argmax(corr))
        norm = np.linalg.norm(ref) * np.linalg.norm(out[lag:lag + len(ref)])
        quality = float(corr[lag] / norm) if norm else 0.0
        if quality < 0.50 or lag == search:
            raise ValueError(f"{backend} near-only delay calibration is ambiguous: lag={lag}, r={quality}")
        calibration[backend] = {"samples": lag, "ms": lag / RATE * 1000, "correlation": quality}
    return calibration


def score(mic, output, near, start, end, kind, lag):
    a, b = round(start * RATE), round(end * RATE)
    target = near[a:b].astype(float)
    observed = mic[a:b].astype(float)
    processed = output[a + lag:b + lag].astype(float)
    error_in = np.sum((observed - target) ** 2)
    error_out = np.sum((processed - target) ** 2)
    result = {"t_s": [start, end], "alignment_samples": lag}
    if kind in ("echo", "double"):
        if not error_in:
            raise ValueError(f"No echo energy in scoring window {start}..{end}")
        key = "erle_db" if kind == "echo" else "improvement_db"
        result[key] = float(10 * np.log10(error_in / max(error_out, 1.0)))
    if kind in ("near", "double"):
        energy = np.sum(target ** 2)
        if not energy:
            raise ValueError(f"No near-end energy in scoring window {start}..{end}")
        result["near_gain"] = float(np.sum(processed * target) / energy)
        if kind == "double":
            def magnitude(samples):
                frames = np.lib.stride_tricks.sliding_window_view(samples, 2 * FRAME)[::FRAME]
                return np.abs(np.fft.rfft(frames * np.hanning(2 * FRAME)))

            clean = magnitude(target)
            before = np.sum((magnitude(observed) - clean) ** 2)
            after = np.sum((magnitude(processed) - clean) ** 2)
            result["spectral_improvement_db"] = float(10 * np.log10(before / max(after, 1.0)))
        if kind == "near":
            result["bit_exact"] = bool(np.array_equal(target, processed))
            result["snr_db"] = float(10 * np.log10(energy / error_out)) if error_out else None
            result["rms_gain_db"] = float(10 * np.log10(max(1.0, np.sum(processed ** 2)) / energy))
    return result


def compare(args):
    length = 18 * RATE
    if args.zh_tts:
        from test_ai_denoise import synthesize

        far_text = ("请打开今天的会议记录。我们先核对上周的测试结果，然后讨论这周需要交付的工作。"
                    "下午两点我会把录音和表格一起发给大家。最后请每个人确认下自己的时间安排。")
        near_text = ("我在这里补充一个细节。现场的设备已经准备好了，可以先用电脑音响试一次，再换到另一张桌子。"
                     "请大家听听这一段，尤其注意我开始说话的第一个字。")
        voice_name, far_src = synthesize(chinese=far_text, language="zh")
        _, near_src = synthesize(chinese=near_text, language="zh")
        far_src, near_src = trim_voice(far_src), trim_voice(near_src)
        source = {"tts": voice_name, "far_text": far_text, "near_text": near_text}
    elif args.near_wav:
        far_src, near_src = read_voice(args.far_wav), read_voice(args.near_wav)
        source = {"near_wav": str(args.near_wav), "far_wav": str(args.far_wav)}
    else:
        far_src, near_src = voice(length, 13471, 164.3), voice(length, 46393, 209.7)
        source = {"generated": True, "seeds_far_near": [13471, 46393]}
    far = level_and_repeat(far_src, 4200, length)
    near = level_and_repeat(near_src, 2100, length)
    args.output.mkdir(exist_ok=True, parents=True)
    report = {"sample_rate": RATE, "frame_samples": FRAME, "room_taps_samples_gain": ROOM_TAPS,
              "source": source,
              "cases": {}}
    with tempfile.TemporaryDirectory() as tmp_dir:
        tmp = Path(tmp_dir)
        calibration = calibrate(args.exe.resolve(), tmp)
        report["delay_calibration_band_hz"] = [300, 4500]
        report["output_delay"] = calibration
        for name, render, mic, wanted, reset, windows in cases(far, near):
            render.tofile(tmp / "render.s16le")
            mic.tofile(tmp / "mic.s16le")
            case = {"render_sha256": hashlib.sha256(render).hexdigest(),
                    "mic_sha256": hashlib.sha256(mic).hexdigest(), "reset_on_silence": reset,
                    "backends": {}}
            report["cases"][name] = case
            if args.save_wav:
                audio_dir = args.output / name
                audio_dir.mkdir(exist_ok=True)
                for label, samples in (("render", render), ("mic", mic), ("near", wanted)):
                    wavfile.write(audio_dir / f"{label}.wav", RATE, samples)
            for backend in BACKENDS:
                output, timing = run_driver(args.exe.resolve(), backend, tmp, len(mic), reset)
                metrics = {}
                for label, start, end, kind in windows:
                    lag = 0 if reset and label == "near_during_pause" else calibration[backend]["samples"]
                    metrics[label] = score(mic, output, wanted, start, end, kind, lag)
                case["backends"][backend] = {"timing": timing, "metrics": metrics}
                if args.save_wav:
                    wavfile.write(audio_dir / f"{backend}.wav", RATE, output)
    output_path = args.output / "results.json"
    output_path.write_text(json.dumps(report, indent=2, allow_nan=False) + "\n", encoding="utf-8")
    print(output_path)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("exe", type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--save-wav", action="store_true", help="Save raw input and output WAVs per case")
    parser.add_argument("--zh-tts", action="store_true", help="Use two fixed texts and a local Windows Chinese SAPI voice")
    parser.add_argument("--near-wav", type=Path)
    parser.add_argument("--far-wav", type=Path)
    args = parser.parse_args()
    if bool(args.near_wav) != bool(args.far_wav):
        parser.error("Supply both --near-wav and --far-wav")
    if args.near_wav and args.zh_tts:
        parser.error("Choose either WAV inputs or --zh-tts")
    compare(args)
