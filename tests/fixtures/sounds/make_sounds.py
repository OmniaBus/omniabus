#!/usr/bin/env python3
"""Writes tone.ogg, the Ogg Vorbis file of the sound tests (synthesized, no recording).

Usage: tests/fixtures/sounds/make_sounds.py    (needs numpy and soundfile: pip install numpy soundfile)

0.6 s stereo at 32 kHz: 440 Hz at 0.5 left, 660 Hz at 0.25 right, whole periods, so it loops. The WAV
files of the tests are written by the tests themselves.
"""

from pathlib import Path

import numpy as np
import soundfile

RATE = 32000
t = np.arange(int(0.6 * RATE)) / RATE
stereo = np.stack([0.5 * np.sin(2 * np.pi * 440 * t), 0.25 * np.sin(2 * np.pi * 660 * t)], axis=1)
soundfile.write(Path(__file__).with_name("tone.ogg"), stereo, RATE, format="OGG", subtype="VORBIS")
