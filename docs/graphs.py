#!/usr/bin/env python3
"""Draws the README's graphs. Needs matplotlib: `uv run --with matplotlib docs/graphs.py`.

Measurements were taken on a MacBook Pro (Mac16,1, M4). beat.json comes from simulate.swift.
"""

import json
import math
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

HERE = Path(__file__).parent


# The same sums as `Player.vibrate` and `Motor.softPulse` in main.swift, at the default strength of 0.44 and 120 Hz.
STRENGTH, CHUNK, FADE = 0.44, 1000 / 120, 60


def soft_pulses(levels):
    """The strength the motor really gets for each pulse: whole steps, with the rounding carried over."""
    leftover = 0.0
    for level in levels:
        wanted = min(30, 208 * level ** 3)
        if wanted < 0.5:
            leftover = 0.0
            yield 0.0
            continue
        steps = min(30, max(1, math.floor(wanted + leftover + 0.5)))
        leftover = min(1, max(-1, wanted + leftover - steps))
        yield (steps / 208) ** (1 / 3)


def buzz(at, ms, strength):
    count = max(1, round(ms / CHUNK))
    fade = max(min(FADE, ms / 3) / CHUNK, 0.5)
    levels = [strength * STRENGTH * min(1, (min(i, count - 1 - i) + 0.5) / fade) for i in range(count)]
    return [(at + i * CHUNK, CHUNK, s) for i, s in enumerate(soft_pulses(levels))]


def click(preset, at):
    hz, cycles, strength = {1: (150, 1, 0.5), 3: (130, 1, 0.6), 4: (110, 1, 0.8), 6: (100, 2, 1)}[preset]
    return [(at + i * 1000 / hz, 1000 / hz, strength * STRENGTH) for i in range(cycles)]



def waveform(t, pulses, bell=True):
    """The shape sent to the motor: a bell 8 ms long, or one cycle of a sine tone, for each pulse."""
    y = np.zeros_like(t)
    for at, wide, strength in pulses:
        if bell:
            y += strength * np.exp(-0.5 * ((t - at - 4) / 1.3) ** 2)
        else:
            inside = (t >= at) & (t < at + wide)
            y[inside] += strength * np.sin(2 * np.pi * (t[inside] - at) / wide)
    return y


def patterns():
    beat = buzz(0, 70, 1) + buzz(190, 90, 0.6)
    rows = [
        ("ring", buzz(0, 1000, 1), True),
        ("notify", buzz(0, 180, 1) + buzz(280, 180, 1), True),
        ("heartbeat", beat + [(t + 900, w, s) for t, w, s in beat], True),
        ("success", click(3, 0) + click(6, 150), False),
        ("error", click(4, 0) + click(4, 90) + click(6, 180) + click(3, 300), False),
        ("selection", [p for i in range(8) for p in click(1, i * 70)], False),
    ]
    fig, axes = plt.subplots(len(rows), 1, figsize=(8, 8), sharex=True)
    t = np.arange(-20, 1200, 0.1)
    for ax, (name, pulses, bell) in zip(axes, rows):
        ax.plot(t, waveform(t, pulses, bell), linewidth=0.8)
        ax.set_ylabel(name)
        ax.set_ylim((-0.05, 0.5) if bell else (-0.5, 0.5))
    axes[0].set_title("Signal sent to the motor, by pattern")
    axes[-1].set_xlabel("Time (ms)")
    return fig


def listen():
    data = json.loads((HERE / "beat.json").read_text())
    fig, (top, bottom) = plt.subplots(2, 1, figsize=(8, 5), sharex=True)
    sound = np.array(data["sound"])
    seconds = np.arange(len(sound)) * data["soundBinMS"] / 1000
    top.fill_between(seconds, -sound, sound, color="C0", linewidth=0)
    top.set_ylabel("Sound")
    top.set_title("bzzt listen: sound in, vibration out")
    # 23 ms later, which is how long macOS takes to hand over the sound.
    t = np.arange(0, 4000, 0.25)
    pulses = [(ms + 23, CHUNK, (steps / 208) ** (1 / 3)) for ms, steps in data["pulses"] if steps]
    bottom.plot(t / 1000, waveform(t, pulses), color="C1", linewidth=0.5)
    bottom.set_ylabel("Vibration strength")
    bottom.set_xlabel("Time (s)")
    return fig


# Loudness of 10 averaged swells, weighted for the ear, three rounds each. Strength: (sine, bell pulses).
SWELLS = {0.25: ((22.8, [23, 23, 23]), (13.3, [11, 14, 13])),
          0.35: ((30.9, [30, 31, 31]), (16.2, [15, 16, 18])),
          0.5: ((37.8, [38, 38, 37]), (25.5, [27, 23, 25]))}


def quieter():
    fig, ax = plt.subplots(figsize=(8, 4.5))
    for index, name, marker in ((0, "sine tones", "o"), (1, "soft pulses (bzzt)", "s")):
        middle = np.array([SWELLS[s][index][0] for s in SWELLS])
        rounds = np.array([SWELLS[s][index][1] for s in SWELLS])
        # The rounds were logged as whole dB, so a middle can sit just outside them.
        low, high = np.minimum(rounds.min(axis=1), middle), np.maximum(rounds.max(axis=1), middle)
        ax.errorbar(list(SWELLS), middle, yerr=[middle - low, high - middle], marker=marker, capsize=4, label=name)
    ax.set_xlabel("Strength")
    ax.set_ylabel("Loudness to the ear (dB, relative)")
    ax.set_title("Noise of the same swell")
    ax.grid(True)
    ax.legend()
    return fig


# Loudness to the ear minus loudness of the shake itself, in dB.
BELL = {100: 5.8, 110: -1.7, 120: -15.6, 130: -15.1, 140: -10.6, 150: 1.9}
SINE = {95: 6.4, 100: 16.5, 105: 13.5, 110: 10.2, 115: 5.9, 120: 3.0, 125: 0.9, 130: -1.4, 140: 1.9, 150: 7.7}


def frequency():
    fig, ax = plt.subplots(figsize=(8, 4.5))
    ax.plot(list(SINE), list(SINE.values()), "o-", label="sine tones")
    ax.plot(list(BELL), list(BELL.values()), "s-", label="soft pulses (bzzt)")
    ax.axvline(120, color="k", linestyle="--", linewidth=1, label="bzzt's default")
    ax.set_xlabel("Frequency (Hz)")
    ax.set_ylabel("Noise minus shake (dB)")
    ax.set_title("Noise for the same amount of shake")
    ax.grid(True)
    ax.legend()
    return fig


# One real finger press: (ms from the click, pressure as the trackpad reports it).
PRESS = [(-63, 25), (-55, 31), (-46, 40), (-38, 51), (-30, 66), (-22, 84), (-14, 104), (-6, 124), (2, 124), (11, 124), (19, 136)]


def noticed():
    """When ClickPredictor in predictor.swift would hush the buzz for that press."""
    for (_, before), (ms, now) in zip(PRESS, PRESS[1:]):
        rise = now - before
        if rise >= 25 or (rise >= (6 if now < 60 else 3) and now + rise * 4 > 118 - 13):
            return ms


def clicks():
    hush = noticed()
    fig, (top, bottom) = plt.subplots(2, 1, figsize=(8, 5), sharex=True)
    top.plot(*zip(*PRESS), "o-", markersize=4)
    top.set_ylabel("Finger pressure")
    top.set_title("Making room for a click")
    # A steady buzz at the default strength, then the 110 ms pause and the 25 ms rise from `Feel`.
    before = [(hush - CHUNK * (i + 1), CHUNK, STRENGTH) for i in range(6)]
    rising = [STRENGTH * (1 - math.exp(-CHUNK * (i + 1) / 25)) for i in range(17)]
    after = [(110 + i * CHUNK, CHUNK, s) for i, s in enumerate(soft_pulses(rising))]
    t = np.arange(-70, 250, 0.1)
    bottom.plot(t, waveform(t, before + after), color="C1")
    bottom.set_ylabel("Vibration strength")
    bottom.set_xlabel("Time from the click (ms)")
    for ax in (top, bottom):
        ax.axvline(hush, color="g", linestyle="--", linewidth=1, label="bzzt notices the press")
        ax.axvline(0, color="r", linestyle="--", linewidth=1, label="click")
    top.legend(loc="lower right")
    return fig


for draw in (patterns, listen, quieter, frequency, clicks):
    fig = draw()
    fig.tight_layout()
    fig.savefig(HERE / f"{draw.__name__}.png", dpi=150)
