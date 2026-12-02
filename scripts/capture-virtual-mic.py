import argparse
import ctypes
import json
import math
import queue
import socket
import subprocess
import sys
import threading
import time
from contextlib import contextmanager
from pathlib import Path

import numpy as np

RATE = 48000
PRODUCT = "LyAudio Microphone"


def endpoints():
    import sounddevice as sd

    api = next(a for a in sd.query_hostapis() if a["name"] == "Windows WASAPI")
    inputs = []
    for index in api["devices"]:
        device = sd.query_devices(index)
        if device["max_input_channels"]:
            inputs.append({"id": index, "name": device["name"]})
    return inputs


def is_product(name):
    return name == PRODUCT or name.endswith(f"({PRODUCT})")


def running(pid):
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.OpenProcess.restype = ctypes.c_void_p
    handle = kernel.OpenProcess(0x00100000, False, pid)
    if not handle:
        return False
    try:
        return kernel.WaitForSingleObject(ctypes.c_void_p(handle), 0) == 258
    finally:
        kernel.CloseHandle(ctypes.c_void_p(handle))


def wait_for_device(pid):
    deadline = time.monotonic() + 75
    listing = ""
    while time.monotonic() < deadline:
        if not running(pid):
            raise RuntimeError("The bridge exited before Windows enumerated the endpoint")
        result = subprocess.run([sys.executable, __file__, "list"], capture_output=True,
                                encoding="utf-8", errors="replace", timeout=15)
        listing = result.stdout if result.returncode == 0 else result.stderr
        if result.returncode == 0 and any(is_product(d["name"]) for d in json.loads(listing)):
            return
        time.sleep(1)
    raise RuntimeError(f"Windows did not enumerate the virtual WASAPI input: {listing}")


def signal_metrics(samples, frequency):
    peak = float(np.max(np.abs(samples)))
    if frequency is None:
        return {"peak": peak}, peak <= 0.002

    window = np.hanning(len(samples))
    spectrum = np.abs(np.fft.rfft(samples * window))
    dominant = np.argmax(spectrum[1:]) + 1
    measured = dominant * RATE / len(samples)
    amplitude = float(2 * spectrum[dominant] / window.sum())
    energy = np.square(spectrum)
    power = max(float(np.sum(energy)), 1e-20)
    purity = float(np.sum(energy[max(0, dominant - 2):dominant + 3]) / power)
    metrics = {"frequency_hz": measured, "amplitude_peak_fs": amplitude,
               "tone_power_fraction": purity, "peak": peak}
    return metrics, abs(measured - frequency) <= 10 and 0.12 <= amplitude <= 0.38 and purity >= 0.9


@contextmanager
def phone(frequency):
    connection = socket.create_connection(("127.0.0.1", 65529), timeout=5)
    with connection:
        connection.sendall(b"ASMIC001")
        if connection.recv(1) != b"\x01":
            raise RuntimeError("Phone handshake did not receive 0x01")
        stopped = threading.Event()
        errors = []

        def stream():
            frame = np.arange(480)
            sample = 0
            start = time.monotonic()
            try:
                while not stopped.is_set():
                    phase = (sample + frame) * (2 * math.pi * frequency / RATE)
                    connection.sendall(np.rint(8192 * np.sin(phase)).astype("<i2").tobytes())
                    sample += len(frame)
                    stopped.wait(max(0, start + sample / RATE - time.monotonic()))
            except OSError as exc:
                errors.append(exc)

        worker = threading.Thread(target=stream, daemon=True)
        worker.start()
        try:
            yield
        finally:
            stopped.set()
            worker.join(timeout=6)
            if worker.is_alive():
                raise RuntimeError("Phone sender did not stop")
            if errors:
                raise RuntimeError("Phone sender failed") from errors[0]


def check_stream(options, report):
    wait_for_device(options.pid)
    import sounddevice as sd

    listing = endpoints()
    report["wasapi_inputs"] = listing
    matches = [d for d in listing if is_product(d["name"])]
    if len(matches) != 1:
        raise RuntimeError(f"Expected one named virtual WASAPI input, found {matches}")
    report["capture_endpoint"] = matches[0]
    blocks = queue.Queue(32)

    def on_samples(data, frames, timestamp, status):
        try:
            blocks.put_nowait((data[:, 0].copy(), bool(status)))
        except queue.Full:
            pass

    def measure(label, hz):
        while not blocks.empty():
            blocks.get_nowait()
        step = {"stage": label, "target_hz": hz, "windows": []}
        report["stages"].append(step)
        hits = 0
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline:
            try:
                samples, xrun = blocks.get(timeout=1)
            except queue.Empty:
                continue
            metrics, passed = signal_metrics(samples, hz)
            stats = {key: round(float(v), 5) for key, v in metrics.items()}
            step["windows"].append(dict(stats, xrun=xrun))
            hits = hits + 1 if passed and not xrun else 0
            if hits >= 4:
                print(label, stats, flush=True)
                return
        raise RuntimeError(f"{label}: no four consecutive valid 100 ms windows")

    with sd.InputStream(device=matches[0]["id"], channels=1, samplerate=RATE, dtype="float32",
                        blocksize=4800, callback=on_samples,
                        extra_settings=sd.WasapiSettings(auto_convert=True)):
        if options.mode == "tone":
            measure("USB test tone", 1000)
        else:
            measure("idle silence", None)
            for hz in (660, 1230):
                with phone(hz):
                    measure(f"phone {hz} Hz", hz)
                measure(f"silence after {hz} Hz disconnect", None)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["list", "tone", "phone", "self-test"])
    parser.add_argument("--pid", type=int)
    parser.add_argument("--report", type=Path)
    options = parser.parse_args()
    if options.mode == "list":
        print(json.dumps(endpoints(), ensure_ascii=True))
        return
    if options.mode == "self-test":
        frames = np.arange(4800) / RATE
        tone = 0.25 * np.sin(2 * math.pi * 1000 * frames)
        assert signal_metrics(tone, 1000)[1]
        assert not signal_metrics(tone, 660)[1]
        assert not signal_metrics(tone * 0.01, 1000)[1]
        assert not signal_metrics(tone, None)[1]
        assert signal_metrics(np.zeros(4800), None)[1]
        return
    if not options.pid or not options.report:
        parser.error("capture requires --pid and --report")
    report = {"mode": options.mode, "rate_hz": RATE, "stages": []}
    try:
        check_stream(options, report)
        report["result"] = "passed"
    except Exception as exc:
        report.update(result="failed", error=str(exc))
        raise
    finally:
        options.report.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")


if __name__ == "__main__":
    main()
