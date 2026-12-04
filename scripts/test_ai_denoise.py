"""Compare LyAudioMic's denoising over ASMIC001 and a local USB/IP client. Requires Windows, numpy and scipy."""

import argparse
import base64
import ctypes
import hashlib
import json
import os
import socket
import struct
import subprocess
import tempfile
import threading
import time
import wave
from contextlib import contextmanager
from pathlib import Path

import numpy as np
from scipy import signal as dsp


RATE = 48_000
BLOCK = 1_920


def read_exact(connection, size):
    buf = bytearray()
    while len(buf) < size:
        chunk = connection.recv(size - len(buf))
        if not chunk:
            raise ConnectionError("Unexpected end of USB/IP stream")
        buf.extend(chunk)
    return buf


def read_usb_block(usb, seq, frames=BLOCK):
    if frames <= 0 or frames % 6 or frames // 6 > 1024:
        raise ValueError("Expected 1–1024 six-sample USB microframes")
    packets = frames // 6
    total = frames * 4
    header = struct.pack(">10I8x", 1, seq, 0x10001, 1, 2, 0, total, 0, packets, 0)
    descriptors = b"".join(struct.pack(">4I", offset, 24, 0, 0) for offset in range(0, total, 24))
    usb.sendall(header + descriptors)
    reply = struct.unpack(">10I8x", read_exact(usb, 48))
    if (reply[0], reply[1], reply[5], reply[6], reply[8], reply[9]) != (3, seq, 0, total, packets, 0):
        raise RuntimeError(f"Unexpected capture reply {reply}")
    pcm = np.frombuffer(read_exact(usb, total), dtype="<i4")
    response = np.frombuffer(read_exact(usb, packets * 16), dtype=">u4").reshape(-1, 4)
    if np.any(response[:, 2] != 24) or np.any(response[:, 3]):
        raise RuntimeError("Missing isochronous USB samples")
    return (pcm >> 16).astype("<i2")


@contextmanager
def receiver(exe, flags=()):
    args = [str(Path(exe).resolve()), "start", "--no-attach", "--bind", "127.0.0.1:0",
            "--events-json", "--stop-on-stdin-close", *flags]
    with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        ports = {}
        ready = threading.Event()

        def read_addresses():
            for line in proc.stdout:
                event = json.loads(line)
                if event["event"] == "ready":
                    ports["phone"] = int(event["address"].rsplit(":", 1)[1])
                    ports["usb"] = event["usbPort"]
                    ready.set()
            ready.set()

        worker = threading.Thread(target=read_addresses, daemon=True)
        worker.start()
        try:
            if not ready.wait(8) or len(ports) != 2:
                raise RuntimeError(f"Receiver did not report its loopback ports (exit {proc.poll()})")
            with socket.create_connection(("127.0.0.1", ports["phone"]), 5) as phone, \
                    socket.create_connection(("127.0.0.1", ports["usb"]), 5) as usb:
                for conn in (phone, usb):
                    conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                usb.sendall(struct.pack(">HHI32s", 0x0111, 0x8003, 0, b"1-1"))
                if struct.unpack(">HHI", read_exact(usb, 8)) != (0x0111, 3, 0):
                    raise RuntimeError("USB/IP import rejected")
                read_exact(usb, 312)
                phone.sendall(b"ASMIC001")
                if read_exact(phone, 1) != b"\x01":
                    raise RuntimeError("Phone handshake rejected")
                yield proc, phone, usb
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                raise
            worker.join(timeout=1)
    if proc.returncode:
        raise RuntimeError(f"LyAudioMic exited with code {proc.returncode}")


def process_cpu(proc):
    times = [ctypes.c_uint64() for _ in range(4)]
    if not ctypes.windll.kernel32.GetProcessTimes(ctypes.c_void_p(int(proc._handle)),
                                                 *(ctypes.byref(t) for t in times)):
        raise ctypes.WinError()
    return (times[2].value + times[3].value) * 1e-7


def capture(exe, flags, signal_i16):
    padded = np.pad(np.asarray(signal_i16, dtype="<i2"), (0, -len(signal_i16) % BLOCK))
    out = np.empty_like(padded)
    with receiver(exe, flags) as (proc, phone, usb):
        start_cpu = process_cpu(proc)
        for idx in range(0, len(padded), BLOCK):
            phone.sendall(padded[idx:idx + BLOCK].tobytes())
            if idx == 0:
                time.sleep(0.04)
            out[idx:idx + BLOCK] = read_usb_block(usb, idx // BLOCK + 1)
        cpu = (process_cpu(proc) - start_cpu) * 1000 / (len(padded) / 480)
    return out[:len(signal_i16)], cpu


def synthesize(english=None, chinese=None, *, language=None):
    script = """
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Add-Type -AssemblyName System.Speech
$s = New-Object System.Speech.Synthesis.SpeechSynthesizer
try {
    $voices = @($s.GetInstalledVoices() | Where-Object Enabled | ForEach-Object VoiceInfo | Sort-Object Name)
    $languages = if ($env:LYAUDIO_QA_LANGUAGE) { @($env:LYAUDIO_QA_LANGUAGE) } else { @('en','zh') }
    foreach ($language in $languages) {
        $v = $voices | Where-Object { $_.Culture.TwoLetterISOLanguageName -eq $language } | Select-Object -First 1
        if ($v) { break }
    }
    if (!$v) { throw "Install a SAPI desktop voice for the test language: $languages" }
    $text = 'Maple trees sway in the afternoon wind. Please bring the blue folder to my desk.'
    if ($env:LYAUDIO_QA_ENGLISH) { $text = $env:LYAUDIO_QA_ENGLISH }
    if ($v.Culture.TwoLetterISOLanguageName -eq 'zh') {
        $text = '今天的天气十分晴朗。请把蓝色的文件夹放到我的书桌上。'
        if ($env:LYAUDIO_QA_CHINESE) { $text = $env:LYAUDIO_QA_CHINESE }
    }
    $s.SelectVoice($v.Name)
    $format = New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo(48000, 16, 1)
    $s.SetOutputToWaveFile($env:LYAUDIO_QA_WAVE, $format)
    $s.Speak($text)
    $s.SetOutputToNull()
    Write-Output $v.Name
} finally { $s.Dispose() }
"""
    encoded = base64.b64encode(script.encode("utf-16le")).decode("ascii")
    with tempfile.TemporaryDirectory() as temp:
        wav = Path(temp) / "fixture.wav"
        result = subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded],
                                env=dict(os.environ, LYAUDIO_QA_WAVE=str(wav),
                                         LYAUDIO_QA_ENGLISH=english or "", LYAUDIO_QA_CHINESE=chinese or "",
                                         LYAUDIO_QA_LANGUAGE=language or ""), check=True,
                                stdout=subprocess.PIPE, timeout=30)
        with wave.open(str(wav), "rb") as src:
            if (src.getframerate(), src.getsampwidth(), src.getnchannels()) != (RATE, 2, 1):
                raise ValueError("Unexpected SAPI format")
            speech = np.frombuffer(src.readframes(src.getnframes()), dtype="<i2").astype(float)
    return result.stdout.decode(errors="replace").strip(), speech


def rms(x):
    return float(np.sqrt(np.mean(np.square(x))))


def db(ratio):
    return float(20 * np.log10(max(float(ratio), 1e-10)))


def fixture(speech):
    speech *= 0.085 / rms(speech)
    pad = np.zeros(RATE // 2)
    seconds = 3
    rng = np.random.default_rng(1227)
    t = np.arange(seconds * RATE + len(speech)) / RATE
    noise = dsp.sosfilt(dsp.butter(2, 1400, fs=RATE, output="sos"), rng.normal(size=t.size))
    noise += 0.08 * rng.normal(size=t.size) + 0.14 * np.sin(2*np.pi*123*t) + 0.055 * np.sin(2*np.pi*246*t)
    noise *= rms(speech) / (10**(4/20) * rms(noise[seconds*RATE:]))
    isolated, background = np.split(noise, [seconds*RATE])
    samples = np.concatenate((isolated, pad, speech, pad, background + speech, pad))
    amplitude = 32767 * min(1.0, 0.98 / np.max(np.abs(samples)))
    pcm = np.rint(samples * amplitude).astype("<i2")
    speech_offset = len(isolated) + len(pad)
    mixed_offset = speech_offset + len(speech) + len(pad)
    return pcm, np.rint(speech * amplitude), speech_offset, mixed_offset


def align(speech, captured, offset):
    bound = RATE // 25
    window = captured[offset-bound:offset+len(speech)+bound]
    lag = int(np.argmax(dsp.correlate(window, speech, mode="valid", method="fft")) - bound)
    return captured[offset+lag:offset+lag+len(speech)], lag


def measures(speech, out):
    gain = float(np.dot(speech, out) / np.dot(speech, speech))
    residual = out - gain * speech
    return {"gain_db": db(abs(gain)), "correlation": float(np.corrcoef(speech, out)[0, 1]),
            "snr_db": db(rms(speech) / max(rms(out - speech), 1e-8)),
            "si_sdr_db": db(rms(gain * speech) / max(rms(residual), 1e-8))}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("exe", type=Path)
    parser.add_argument("--language", choices=("en", "zh"), help="Select the installed SAPI voice language")
    parser.add_argument("--strong", action="store_true", help="Test the pure model output instead of the standard mix")
    args = parser.parse_args()
    voice, speech = synthesize(language=args.language)
    pcm, clean, speech_at, mix_at = fixture(speech)
    bypass, off_cpu = capture(args.exe, [], pcm)
    if not np.array_equal(pcm, bypass):
        raise RuntimeError(f"Bypass failed sample-exact validation ({np.count_nonzero(pcm != bypass)} samples differ)")
    enabled, on_cpu = capture(args.exe, ["--strong-denoise" if args.strong else "--ai-denoise"], pcm)
    on = enabled.astype(float)
    noise = slice(RATE, 3 * RATE)
    attenuation = db(rms(bypass[noise].astype(float)) / max(rms(on[noise]), 1e-8))
    clean_out, clean_lag = align(clean, on, speech_at)
    mixed_out, mixed_lag = align(clean, on, mix_at)
    baseline = measures(clean, bypass[mix_at:mix_at+len(clean)].astype(float))
    preserved = measures(clean, clean_out)
    mixed = measures(clean, mixed_out)
    report = dict(voice=voice, strength="strong" if args.strong else "standard",
                  sample_rate=RATE, fixture_sha256=hashlib.sha256(pcm.tobytes()).hexdigest(),
                  bypass_bit_exact=True, noise_only_reduction_db=attenuation,
                  clean_speech=preserved, clean_delay_ms=1000*clean_lag/RATE, mixed_off=baseline, mixed_on=mixed,
                  mixed_delay_ms=1000*mixed_lag/RATE, cpu_ms_per_10ms_off=off_cpu, cpu_ms_per_10ms_on=on_cpu)
    print(json.dumps(report, indent=2), flush=True)
    if (attenuation < 6 or mixed["si_sdr_db"] < baseline["si_sdr_db"] + 2
            or preserved["correlation"] < 0.8 or not -6 <= preserved["gain_db"] <= 3):
        raise SystemExit("Speech preservation or background-noise reduction below acceptance threshold")


if __name__ == "__main__":
    main()
