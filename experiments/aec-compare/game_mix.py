"""Deterministic stereo game playback for the 48 kHz desktop microphone experiment."""

import numpy as np
from scipy import signal


RATE = 48_000


def _place(track, mono, start, pan):
    first = round(start * RATE)
    length = min(len(mono), len(track) - first)
    if length > 0:
        angle = (pan + 1) * np.pi / 4
        track[first:first + length] += mono[:length, None] * [np.cos(angle), np.sin(angle)]


def _tone(note, duration, decay):
    t = np.arange(round(duration * RATE)) / RATE
    phase = 2 * np.pi * 440 * 2 ** ((note - 69) / 12) * t
    env = np.minimum(t * 120, 1) * np.clip((duration - t) * 40, 0, 1) * np.exp(-t * decay)
    return env * (np.sin(phase) + 0.28 * np.sin(2 * phase) + 0.12 * np.sin(3 * phase))


def _level(track, rms, peak):
    power = np.sqrt(np.mean(track ** 2))
    if power == 0:
        return track
    return track * min(rms / power, peak / np.max(np.abs(track)))


def _voice(track, samples, offset, period, pan, gain):
    voice = np.asarray(samples, dtype=float)
    if voice.ndim != 1 or not len(voice) or not np.isfinite(voice).all():
        raise ValueError("Expected a finite, nonempty 48 kHz mono voice track")
    audible = np.flatnonzero(np.abs(voice) > 0.01 * np.max(np.abs(voice)))
    if not len(audible):
        raise ValueError("Silent voice track")
    voice = _level(voice[audible[0]:audible[-1] + 1], 1, 7)
    cursor = 0
    for i, start in enumerate(np.arange(offset, len(track) / RATE, period)):
        length = min(round((2.25 + 0.45 * (i % 3)) * RATE), len(voice))
        indices = (cursor + np.arange(length)) % len(voice)
        clip = voice[indices].copy()
        fade = min(RATE // 100, length // 2)
        if fade:
            ramp = np.linspace(0, 1, fade)
            clip[:fade] *= ramp
            clip[-fade:] *= ramp[::-1]
        _place(track, gain * clip, start, pan)
        cursor = (cursor + length) % len(voice)


def game_audio(far_dialog, far_chat, seconds=24):
    """Return separate music, remote voices and game effects in stereo PCM16-scale floats."""
    n = round(seconds * RATE)
    if n <= 0:
        raise ValueError("Duration must be positive")
    bgm, voices, fx = (np.zeros((n, 2)) for _ in range(3))
    rng = np.random.default_rng(84371)
    beat = 60 / 114
    roots = (50, 46, 53, 48)
    melody = (12, 19, 22, 17, 15, 19, 17, 14)
    for i, start in enumerate(np.arange(0, seconds, beat)):
        bar = i // 4
        root = roots[bar % 4]
        third = (3, 4, 4, 4)[bar % 4]
        if i % 4 == 0:
            for offset in (0, third, 7):
                _place(bgm, 0.26 * _tone(root + 12 + offset, 3.8 * beat, 1.3),
                       start, -0.62 + offset * 0.04)
        _place(bgm, 0.85 * _tone(root - 12, beat * 0.82, 4), start, 0)
        _place(bgm, 0.46 * _tone(root + melody[i % len(melody)], beat * 0.74, 5),
               start + beat / 2, 0.71)
        t = np.arange(round(0.14 * RATE)) / RATE
        drum = np.exp(-t * 32) * np.sin(2 * np.pi * (48 * t + 1.6 * (1 - np.exp(-55 * t))))
        if i % 2:
            drum = signal.lfilter([1, -0.6], [1], rng.standard_normal(t.size)) * np.exp(-30 * t)
        _place(bgm, 0.37 * drum, start, 0.2 if i % 2 else -0.05)

    _voice(voices, far_dialog, 0.7, 4.7, -0.28, 1.0)
    _voice(voices, far_chat, 2.8, 5.3, 0.14, 0.85)

    for i, start in enumerate(np.arange(0.22, seconds, 0.62)):
        start += rng.uniform(0, 0.19)
        duration = rng.uniform(0.055, 0.32)
        t = np.arange(round(duration * RATE)) / RATE
        if i % 3 == 0:
            effect = signal.chirp(t, 910, duration, 1830) * np.exp(-13 * t)
        else:
            b, a = signal.butter(2, rng.uniform(900, 5800), fs=RATE)
            effect = signal.lfilter(b, a, rng.standard_normal(len(t))) * np.exp(-25 * t)
        effect *= np.minimum(1, t * 450) * np.clip((duration - t) * 100, 0, 1)
        _place(fx, effect, start, rng.uniform(-0.95, 0.95))
    return _level(bgm, 1600, 6500), _level(voices, 1900, 11500), _level(fx, 850, 7500)
