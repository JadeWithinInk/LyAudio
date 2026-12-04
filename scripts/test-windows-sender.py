"""Check the Windows sender's WASAPI loopback and Android wire protocol using a test output."""

import argparse
import json
import queue
import select
import socket
import struct
import subprocess
import threading
import time
from pathlib import Path

import numpy as np
import sounddevice as sd


def select_output(executable, speaker):
    endpoints = json.loads(subprocess.check_output([executable, "devices"], timeout=10))
    if speaker:
        matches = [e for e in endpoints if speaker.casefold() in e["name"].casefold()]
    else:
        matches = []
        for name in ["Steam Streaming Speakers", "CABLE Input", "Virtual Audio Cable"]:
            matches = [e for e in endpoints if name.casefold() in e["name"].casefold()]
            if matches:
                break
    if len(matches) != 1:
        names = ", ".join(e["name"] for e in endpoints) or "(none)"
        raise RuntimeError(f"Select a unique test output with --speaker. Available: {names}")
    endpoint = matches[0]
    ports = [i for i, dev in enumerate(sd.query_devices())
             if dev["name"] == endpoint["name"] and dev["max_output_channels"] > 0
             and sd.query_hostapis(dev["hostapi"])["name"] == "Windows WASAPI"]
    if len(ports) != 1:
        raise RuntimeError(f"Cannot uniquely identify WASAPI output {endpoint['name']}")
    return endpoint, ports[0]


def receive(control, count):
    data = bytearray()
    while len(data) < count:
        packet = control.recv(count - len(data))
        if not packet:
            raise EOFError("Sender closed the TCP control connection")
        data.extend(packet)
    return data


def get_format(control):
    control.sendall(struct.pack("<I", 1))
    command, length = struct.unpack("<II", receive(control, 8))
    if command != 1 or not 0 < length <= 4096:
        raise ValueError("Invalid format response")
    fields = {}
    data = iter(receive(control, length))
    for tag in data:
        if tag & 7:
            raise ValueError("Invalid AudioFormat wire type")
        value = 0
        for shift in range(0, 35, 7):
            byte = next(data)
            value |= (byte & 127) << shift
            if byte < 128:
                break
        else:
            raise ValueError("Invalid AudioFormat varint")
        fields[tag >> 3] = value
    encoding, channels, rate = fields[1], fields[2], fields[3]
    if encoding not in range(1, 6) or not 1 <= channels <= 8 or not 4000 <= rate <= 384000:
        raise ValueError(f"Unsupported audio format {fields}")
    return encoding, channels, rate


def mono_pcm(packets, encoding, channels):
    if encoding == 4:
        triplets = np.frombuffer(packets, dtype="u1").reshape(-1, 3).astype("i4")
        signed = (triplets[:, 0] | triplets[:, 1] << 8 | triplets[:, 2] << 16) << 8 >> 8
        samples = signed / 8388608
    else:
        dtype, bias, scale = {1: ("<f4", 0, 1), 2: ("u1", 128, 128),
                              3: ("<i2", 0, 32768), 5: ("<i4", 0, 2147483648)}[encoding]
        samples = (np.frombuffer(packets, dtype=dtype).astype(float) - bias) / scale
    return samples.reshape(-1, channels)[:, 0]


def measure(samples, rate, expected):
    size = rate // 4
    if len(samples) < size * 4:
        raise RuntimeError("Less than one second of PCM arrived")
    frames = samples[:len(samples) // size * size].reshape(-1, size)
    spectrum = np.abs(np.fft.rfft(frames * np.hanning(size))) ** 2
    frequencies = np.fft.rfftfreq(size, 1 / rate)
    band = abs(frequencies - expected) <= 12
    ratios = spectrum[:, band].sum(axis=1) / np.maximum(spectrum.sum(axis=1), 1e-20)
    db = 10 * np.log10(np.maximum((frames ** 2).mean(axis=1), 1e-20))
    if np.count_nonzero((ratios > 0.65) & (db > -60)) < 3:
        raise RuntimeError(f"Expected {expected} Hz; median band power {np.median(ratios):.1%}, "
                           f"level {np.median(db):.1f} dBFS")
    print(f"{expected} Hz: {len(samples)} frames, median band power {np.median(ratios):.1%}, "
          f"level {np.median(db):.1f} dBFS", flush=True)


def session(address, expect, device, tone):
    with socket.create_connection(address, timeout=3) as control, socket.socket(
            socket.AF_INET, socket.SOCK_DGRAM) as audio:
        peer = ":".join(map(str, control.getsockname()))
        encoding, channels, rate = get_format(control)
        control.sendall(struct.pack("<I", 2))
        command, session_id = struct.unpack("<Ii", receive(control, 8))
        if command != 2 or session_id <= 0:
            raise ValueError("Invalid start-play response")
        audio.connect(address)
        audio.send(struct.pack("<i", session_id))
        expect("connected", peer)
        position = 0

        def render(out, frames, _timing, _status):
            nonlocal position
            if tone is None:
                out.fill(0)
                return
            phase = (position + np.arange(frames)) * (2 * np.pi * tone / rate)
            out[:] = (0.08 * np.sin(phase))[:, None]
            position += frames

        pcm = bytearray()
        received_frames = 0
        heartbeat = False
        frame_bytes = [0, 4, 1, 2, 3, 4][encoding] * channels
        with sd.OutputStream(device=device, samplerate=rate, channels=min(2, channels),
                             dtype="float32", callback=render):
            end = time.monotonic() + 4
            while time.monotonic() < end:
                ready, _, _ = select.select([control, audio], [], [], 0.2)
                if control in ready:
                    cmd = receive(control, 4)
                    if cmd != struct.pack("<I", 3):
                        raise ValueError("Invalid heartbeat")
                    control.sendall(cmd)
                    heartbeat = True
                if audio in ready:
                    packet = audio.recv(65535)
                    if not packet or len(packet) % frame_bytes:
                        raise ValueError("Invalid PCM datagram")
                    received_frames += len(packet) // frame_bytes
                    if tone is not None:
                        pcm.extend(packet)
        if not heartbeat:
            raise RuntimeError("Missing sender heartbeat")
        if tone is None:
            if received_frames < rate:
                raise RuntimeError("Less than one second of PCM arrived during silent playback")
            print(f"Session {session_id}: {rate} Hz, {channels} channels, encoding {encoding}, "
                  f"{received_frames} frames, heartbeat acknowledged", flush=True)
        else:
            measure(mono_pcm(pcm, encoding, channels), rate, tone)
    expect("disconnected", peer)
    return session_id


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path, help="Path to the built Windows sender")
    parser.add_argument("--speaker", help="Unique name of an output designated for this test")
    parser.add_argument("--silence", action="store_true",
                        help="Render digital silence and count frames without retaining PCM")
    args = parser.parse_args()
    executable = args.executable.resolve()
    endpoint, device = select_output(executable, args.speaker)
    print(f"Using {endpoint['name']}", flush=True)
    command = [executable, "start", "--bind", "127.0.0.1:0", "--endpoint", endpoint["id"],
               "--events-json", "--stop-on-stdin-close"]
    events = queue.Queue()
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          encoding="utf-8") as sender:
        def read_events():
            try:
                for line in sender.stdout:
                    events.put(line)
            finally:
                events.put(None)

        def expect(kind, peer=None):
            end = time.monotonic() + 6
            while True:
                line = events.get(timeout=max(0, end - time.monotonic()))
                if line is None:
                    raise RuntimeError(f"Sender exited before {kind}")
                event = json.loads(line)
                if event["event"] == "error" and event.get("fatal"):
                    raise RuntimeError(event["message"])
                if event["event"] == kind and (peer is None or event.get("peer") == peer):
                    return event

        reader = threading.Thread(target=read_events, daemon=True)
        reader.start()
        try:
            host, port = expect("ready")["address"].rsplit(":", 1)
            tones = (None, None) if args.silence else (997, 1423)
            ids = [session((host, int(port)), expect, device, tone) for tone in tones]
            if ids[0] == ids[1]:
                raise RuntimeError("Reconnect reused a session ID")
        finally:
            sender.stdin.close()
            try:
                sender.wait(timeout=6)
            except subprocess.TimeoutExpired:
                sender.kill()
                sender.wait()
                raise
            reader.join()
        if sender.returncode:
            raise RuntimeError(f"Sender exited with {sender.returncode}")
        expect("stopped")


if __name__ == "__main__":
    main()
