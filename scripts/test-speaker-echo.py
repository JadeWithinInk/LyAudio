"""Exercise the released phone receiver using a selected WASAPI output and synthetic PCM."""
import argparse
import json
import queue
import socket
import subprocess
import threading
import time
from pathlib import Path

import numpy as np
import sounddevice as sd

RATE = 48000
FRAME = 480
DURATION = 20


def signals():
    rng = np.random.default_rng(617)
    t = np.arange(DURATION * RATE) / RATE

    def voice(level):
        excitation = rng.normal(size=t.size)
        # Independently modulated broadband signals give the delay estimator a unique match.
        envelope = np.interp(t, np.arange(0, DURATION + 1, 0.08),
                             rng.uniform(.25, 1., len(np.arange(0, DURATION + 1, .08))))
        y = np.convolve(excitation, np.hanning(23) / np.hanning(23).sum(), mode="same") * envelope
        return (y * level / np.abs(y).max()).astype("float32")

    far = voice(.17)
    far[t >= 16] = 0
    near = voice(.10)
    near[t < 11] = 0
    mic = near.copy()
    for delay, gain in [(0.100, .52), (.123, .19), (.158, -.12)]:
        offset = round(delay * RATE)
        mic[offset:] += gain * far[:-offset]
    return np.column_stack((far, far)), np.rint(32767 * mic).astype("<i2")


def one_run(bundle, endpoint, device, render, microphone, enabled):
    args = [str(bundle / "LyAudioMic.exe"), "start", "--no-attach", "--bind", "127.0.0.1:0",
            "--events-json", "--stop-on-stdin-close"]
    if enabled:
        args += ["--aec-device", endpoint]
    events = []
    ready = queue.Queue()
    with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, encoding="utf-8") as proc:
        def read():
            for line in proc.stdout:
                event = json.loads(line)
                events.append((time.monotonic(), event))
                if event["event"] == "ready":
                    ready.put(int(event["address"].rsplit(":", 1)[1]))

        reader = threading.Thread(target=read, daemon=True)
        reader.start()
        try:
            port = ready.get(timeout=8)
            with socket.create_connection(("127.0.0.1", port), timeout=3) as phone:
                phone.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                phone.sendall(b"ASMIC001")
                if phone.recv(1) != b"\x01":
                    raise RuntimeError("Microphone handshake failed")
                with sd.OutputStream(device=device, samplerate=RATE, channels=2,
                                     blocksize=FRAME, latency="low", dtype="float32") as out:
                    start = time.monotonic()
                    for i in range(0, len(microphone), FRAME):
                        out.write(render[i:i + FRAME])
                        phone.sendall(microphone[i:i + FRAME].tobytes())
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=8)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                raise
            reader.join(timeout=2)
    if proc.returncode:
        raise RuntimeError(f"Receiver exited with {proc.returncode}")
    states = {e.get("state") for _, e in events if e["event"] == "aec"}
    if enabled and "active" not in states:
        raise RuntimeError(f"AEC never locked. States: {states}")
    def median_peak(lo, hi):
        levels = [e["peak"] for ts, e in events if e["event"] == "level" and lo <= ts-start <= hi]
        if len(levels) < 10:
            raise RuntimeError("Missing receiver output levels")
        return float(np.median(levels))
    return [median_peak(7, 10.5), median_peak(12, 15.5), median_peak(17, 19.5)]


def test_speech(bundle, endpoint, device, sample_dir):
    from scipy import signal
    from scipy.io import wavfile
    from test_ai_denoise import align, measures, read_usb_block, receiver, rms, synthesize

    _, listener = synthesize()
    _, speaker = synthesize("Tomorrow morning we will meet at the station and take the train to the coast.",
                            "明天早上我们在火车站见面，然后一起坐车去海边。")
    duration = 18 * RATE
    near = np.zeros(duration)
    near[7 * RATE:16 * RATE] = np.resize(listener, 9 * RATE) * (1100 / rms(listener))
    far = np.resize(speaker, duration) * (0.12 / rms(speaker))
    far = np.clip(far, -0.90, 0.90)
    far[16 * RATE:] = 0
    echo = np.zeros(duration)
    for msec, gain in [(148, .53), (163, .19), (190, -.10)]:
        lag = RATE * msec // 1000
        echo[lag:] += 32767 * gain * far[:-lag]
    rng = np.random.default_rng(173)
    fan = signal.lfilter([.08], [1, -.92], rng.normal(size=duration))
    fan *= 510 / rms(fan)
    mic = np.clip(np.rint(near + echo + fan), -32768, 32767).astype("<i2")
    stereo = np.column_stack((far, far)).astype("float32")

    def collect(flags):
        from concurrent.futures import ThreadPoolExecutor
        playback = queue.SimpleQueue()
        position = 0

        def render(out, frames, _timing, status):
            nonlocal position
            if status.output_underflow:
                playback.put(RuntimeError("The test playback endpoint underran"))
                raise sd.CallbackAbort
            if position == duration:
                out.fill(0)
                raise sd.CallbackStop
            out[:] = stereo[position:position + frames]
            playback.put((position, frames))
            position += frames

        with receiver(bundle / "LyAudioMic.exe", flags) as (_, phone, usb):
            def drain():
                return np.concatenate([read_usb_block(usb, seq + 1)
                                       for seq in range(duration // (4 * FRAME))])

            with ThreadPoolExecutor(max_workers=1) as pool, sd.OutputStream(
                    device=device, samplerate=RATE, channels=2, blocksize=FRAME,
                    latency=0.03, dtype="float32", callback=render):
                sent = 0
                reading = None
                while sent < duration:
                    item = playback.get(timeout=3)
                    if isinstance(item, Exception):
                        raise item
                    i, frames = item
                    phone.sendall(mic[i:i + frames].tobytes())
                    sent += frames
                    if reading is None and sent >= 3 * FRAME:
                        reading = pool.submit(drain)
                return reading.result(timeout=4)

    aec = ["--aec-device", endpoint]
    outputs = {"original": mic, "aec": collect(aec), "aec-ai": collect([*aec, "--ai-denoise"])}
    start, stop = 7 * RATE, 16 * RATE
    reference = near[start:stop]
    results = {}
    for mode, samples in outputs.items():
        aligned, lag = align(reference, samples.astype(float), start)
        result = measures(reference, aligned)
        results[mode] = result
        print(f"{mode}: double-talk SI-SDR {result['si_sdr_db']:.2f} dB, "
              f"near correlation {result['correlation']:.3f}, gain {result['gain_db']:.2f} dB, lag {lag} samples")
        if sample_dir:
            sample_dir.mkdir(parents=True, exist_ok=True)
            wavfile.write(sample_dir / f"{mode}.wav", RATE, samples)
    if sample_dir:
        wavfile.write(sample_dir / "near-reference.wav", RATE, np.rint(near).astype("<i2"))
    mixed = results["aec-ai"]
    improvement_target = results["original"]["si_sdr_db"] + 3
    if (results["aec"]["si_sdr_db"] < improvement_target or mixed["si_sdr_db"] < improvement_target
            or mixed["correlation"] < .78 or mixed["gain_db"] < -5):
        raise SystemExit("Insufficient duplex speech separation or excessive near-end voice degradation")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path)
    parser.add_argument("--speaker", required=True, help="Unique substring of a test output's name")
    parser.add_argument("--speech-with-ai", action="store_true", help="Test spoken double-talk and fan noise")
    parser.add_argument("--sample-dir", type=Path, help="Save the synthetic speech comparison WAV files")
    args = parser.parse_args()
    bundle = args.bundle.resolve()
    devices = json.loads(subprocess.check_output([str(bundle / "LyAudioMic.exe"), "devices"]))
    endpoints = [e for e in devices if args.speaker.casefold() in e["name"].casefold()]
    if len(endpoints) != 1:
        parser.error("Choose a unique Windows playback endpoint")
    api = next(a for a in sd.query_hostapis() if a["name"] == "Windows WASAPI")
    ports = [i for i in api["devices"] if sd.query_devices(i)["name"] == endpoints[0]["name"]
             and sd.query_devices(i)["max_output_channels"] >= 2]
    if len(ports) != 1:
        parser.error("Cannot identify the same stereo WASAPI test output")
    if args.speech_with_ai:
        test_speech(bundle, endpoints[0]["id"], ports[0], args.sample_dir)
        return
    audio, microphone = signals()
    off, on = [one_run(bundle, endpoints[0]["id"], ports[0], audio, microphone, enabled)
               for enabled in (False, True)]
    gain = 20 * np.log10(np.maximum(on, 1e-7) / np.maximum(off, 1e-7))
    print(f"Output median peak change in dB: echo {gain[0]:.1f}, double-talk {gain[1]:.1f}, near only {gain[2]:.1f}")
    if gain[0] > -6 or abs(gain[2]) > 2:
        raise SystemExit("Insufficient echo attenuation or near-only voice changed")


if __name__ == "__main__":
    main()
