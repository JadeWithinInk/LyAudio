"""Manual Windows loopback check. Requires numpy, sounddevice and a designated virtual render endpoint."""

import argparse
import ctypes
import json
from pathlib import Path
import subprocess
import threading
import time

import numpy as np
import sounddevice as sd

from aec_reference import frame_type, load_library


RATE = 48000
FRAME = 480


def check_idle(library, handle):
    original = frame_type(*(i - 240 for i in range(FRAME)))
    for i in range(115):
        near = frame_type.from_buffer_copy(original)
        status = library.lyaec_process(handle, near)
        if i >= 100:
            assert status == 0 and bytes(near) == bytes(original), (i, status)
        time.sleep(.01)


def play_and_measure(library, handle, device, seed):
    samples = np.random.default_rng(seed).normal(size=620 * FRAME)
    far = (0.23 * np.convolve(samples, np.ones(15) / 15, mode="same")).astype("float32")
    pauses = [(250, 270), (425, 453)]
    for first, last in pauses:
        far[first * FRAME:last * FRAME] = 0

    position = 0
    complete = threading.Event()
    errors = []
    measured = []

    def render(output, frames, timing, status):
        nonlocal position
        try:
            assert frames == FRAME
            if position >= len(far):
                output.fill(0)
                raise sd.CallbackStop()
            output[:] = far[position:position + FRAME, None]
            delayed = position - 20 * FRAME
            near = (14745 * far[delayed:delayed + FRAME]).astype("int16") if delayed >= 0 else np.zeros(FRAME, "int16")
            original = near.copy()
            result = library.lyaec_process(handle, near.ctypes.data_as(ctypes.POINTER(ctypes.c_int16)))
            assert result in (0, 1), result
            if result == 0:
                assert np.array_equal(near, original)
            measured.append((result, np.mean(original.astype(float) ** 2), np.mean(near.astype(float) ** 2)))
            position += frames
        except sd.CallbackStop:
            raise
        except Exception as error:
            errors.append(error)
            raise sd.CallbackAbort()

    with sd.OutputStream(device=device, samplerate=RATE, channels=2, blocksize=FRAME,
                         dtype="float32", callback=render, finished_callback=complete.set):
        assert complete.wait(10)
    assert not errors, errors

    rows = np.array(measured)

    def reduction(segment):
        return 10 * np.log10(segment[:, 1].sum() / max(1, segment[:, 2].sum()))

    steady = rows[200:]
    tails = np.vstack([rows[first + 12:first + 19] for first, _ in pauses])
    erle, tail_erle = reduction(steady), reduction(tails)
    print(f"ERLE {erle:.2f} dB, delayed echo during pauses {tail_erle:.2f} dB, "
          f"processed {int(steady[:, 0].sum())}/{len(steady)} frames")
    assert erle > 8 and tail_erle > 5


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary_directory", type=Path)
    parser.add_argument("endpoint_id", help="WASAPI render endpoint ID from as-cmd.exe --list-endpoint-json")
    args = parser.parse_args()
    directory = args.binary_directory.resolve()
    endpoints = json.loads(subprocess.check_output([str(directory / "as-cmd.exe"), "--list-endpoint-json"]))
    selected = next(endpoint for endpoint in endpoints if endpoint["id"] == args.endpoint_id)
    matches = [i for i, info in enumerate(sd.query_devices()) if info["name"] == selected["name"]
               and info["max_output_channels"] >= 2 and sd.query_hostapis(info["hostapi"])["name"] == "Windows WASAPI"]
    assert len(matches) == 1, f"Cannot uniquely select {selected['name']}"
    library = load_library(directory / "lyaudio_aec.dll")
    error = ctypes.create_string_buffer(256)
    handle = library.lyaec_open(args.endpoint_id.encode(), error, len(error))
    assert handle, error.value
    try:
        check_idle(library, handle)
        play_and_measure(library, handle, matches[0], 543)
        check_idle(library, handle)
        play_and_measure(library, handle, matches[0], 2415)
    finally:
        library.lyaec_close(handle)


if __name__ == "__main__":
    main()
