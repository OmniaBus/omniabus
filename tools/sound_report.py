#!/usr/bin/env python3
"""Measures the WAV files of tools/sound_drive.sh, since nobody listens in CI.

    sound_report.py <dir>                    report.md + PNGs for every *.wav in <dir>
    sound_report.py --extract <avi> <wav>    audio track of a Godot Movie Maker AVI -> WAV

Per file: peak (dBFS), clipped samples, worst click (largest second difference against the
local RMS of second differences: steady noise and tones stay below ~12, a step or a cut-off wave
goes far above), integrated loudness (ITU-R BS.1770 K-weighting, ungated -> "LUFS (ungated)"),
loudness per drive phase (from telemetry.json). For the engine stem: a spectrogram with the
firing frequency (rpm / 60 * cylinders / 2) drawn over it, and how well the strongest
low-frequency peak follows it. Needs numpy, scipy and matplotlib.
"""
import json
import struct
import sys
import wave
from pathlib import Path

import numpy as np


def read_wav(path: Path):
	with wave.open(str(path), "rb") as w:
		rate, ch, width, n = w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()
		raw = w.readframes(n)
	if width == 2:
		x = np.frombuffer(raw, dtype="<i2").astype(np.float64) / 32768.0
	elif width == 4:
		x = np.frombuffer(raw, dtype="<i4").astype(np.float64) / 2147483648.0
	else:
		raise SystemExit(f"{path}: {width * 8}-bit samples not supported")
	x = x.reshape(-1, ch)
	return rate, x


def write_wav(path: Path, rate: int, x: np.ndarray):
	x = np.clip(x, -1.0, 32767.0 / 32768.0)
	with wave.open(str(path), "wb") as w:
		w.setnchannels(x.shape[1])
		w.setsampwidth(2)
		w.setframerate(rate)
		w.writeframes((x * 32768.0).astype("<i2").tobytes())


def extract_avi(avi: Path, out: Path):
	"""Audio of an AVI (RIFF): the 'auds' stream's WAVEFORMATEX and its 'NNwb' chunks in order."""
	data = avi.read_bytes()
	fmt = None
	audio_stream = None
	stream_index = -1
	chunks = []

	def walk(start, end):
		nonlocal fmt, audio_stream, stream_index
		pos = start
		pending_type = None
		while pos + 8 <= end:
			cid = data[pos:pos + 4]
			size = struct.unpack_from("<I", data, pos + 4)[0]
			body = pos + 8
			if cid in (b"RIFF", b"LIST"):
				kind = data[body:body + 4]
				if kind == b"strl":
					stream_index += 1
				walk(body + 4, body + size)
			elif cid == b"strh":
				pending_type = data[body:body + 4]
				if pending_type == b"auds":
					audio_stream = stream_index
			elif cid == b"strf" and pending_type == b"auds":
				fmt = struct.unpack_from("<HHIIHH", data, body)
			elif cid[2:4] == b"wb" and audio_stream is not None and int(cid[0:2]) == audio_stream:
				chunks.append(data[body:body + size])
			pos = body + size + (size & 1)

	walk(0, len(data))
	if fmt is None:
		raise SystemExit(f"{avi}: no audio stream")
	tag, channels, rate, _, _, bits = fmt
	raw = b"".join(chunks)
	if tag == 1 and bits == 16:
		x = np.frombuffer(raw, dtype="<i2").astype(np.float64) / 32768.0
	elif tag == 1 and bits == 32:
		x = np.frombuffer(raw, dtype="<i4").astype(np.float64) / 2147483648.0
	elif tag == 3 and bits == 32:
		x = np.frombuffer(raw, dtype="<f4").astype(np.float64)
	else:
		raise SystemExit(f"{avi}: audio format tag {tag}, {bits} bit not supported")
	write_wav(out, rate, x.reshape(-1, channels))
	print(f"{out}: {len(x) // channels / rate:.1f} s, {channels} ch, {rate} Hz")


def k_weight(x: np.ndarray, rate: int) -> np.ndarray:
	"""ITU-R BS.1770 K-weighting (pre-filter shelf + RLB high-pass), designed for any rate."""
	from scipy.signal import lfilter
	# Stage 1: high shelf (+4 dB above ~1.5 kHz).
	f0, g, q = 1681.974450955533, 3.999843853973347, 0.7071752369554196
	k = np.tan(np.pi * f0 / rate)
	vh = 10 ** (g / 20)
	vb = vh ** 0.4996667741545416
	a0 = 1 + k / q + k * k
	b = [(vh + vb * k / q + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0]
	a = [1.0, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0]
	y = lfilter(b, a, x, axis=0)
	# Stage 2: high-pass ~38 Hz.
	f0, q = 38.13547087602444, 0.5003270373238773
	k = np.tan(np.pi * f0 / rate)
	a0 = 1 + k / q + k * k
	b = [1.0, -2.0, 1.0]
	a = [1.0, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0]
	return lfilter(b, a, y, axis=0)


def lufs(xk: np.ndarray) -> float:
	ms = np.mean(np.sum(xk ** 2, axis=1)) if len(xk) else 0.0
	return -0.691 + 10 * np.log10(ms) if ms > 0 else -np.inf


def worst_click(mono: np.ndarray, rate: int):
	d2 = np.zeros_like(mono)
	d2[2:] = mono[2:] - 2 * mono[1:-1] + mono[:-2]
	w = int(0.01 * rate)
	if len(d2) < 4 * w:
		return 0.0, 0.0
	c = np.concatenate([[0.0], np.cumsum(d2 ** 2)])
	idx = np.arange(w, len(d2) - w)
	local = np.sqrt((c[idx + w] - c[idx - w]) / (2 * w))
	ok = local > 1e-5
	ratio = np.zeros_like(local)
	ratio[ok] = np.abs(d2[idx][ok]) / local[ok]
	i = int(np.argmax(ratio))
	return float(ratio[i]), float(idx[i]) / rate


def db(x):
	return 20 * np.log10(x) if x > 0 else -np.inf


def report(folder: Path):
	tele = None
	tpath = folder / "telemetry.json"
	if tpath.exists():
		tele = json.loads(tpath.read_text())
	lines = ["# Bus sound — measurements", "",
			"Generated by `tools/sound_report.py`. LUFS are ungated (BS.1770 K-weighting, no gate);",
			"click = worst second difference / local RMS of second differences (noise/tones < ~12).", "",
			"| File | Length | Peak dBFS | Clipped | Worst click (at) | LUFS (ungated) |",
			"|------|-------:|----------:|--------:|-----------------:|---------------:|"]
	per_phase = {}
	wavs = sorted(folder.glob("*.wav"))
	for p in wavs:
		rate, x = read_wav(p)
		mono = x.mean(axis=1)
		pk = float(np.max(np.abs(x))) if len(x) else 0.0
		clipped = int(np.sum(np.abs(x) >= 0.999))
		click, at = worst_click(mono, rate)
		xk = k_weight(x, rate)
		lines.append(f"| {p.name} | {len(x) / rate:.1f} s | {db(pk):.1f} | {clipped} | {click:.1f} ({at:.2f} s) | "
				f"{lufs(xk):.1f} |")
		if tele:
			marks = tele["phases"] + [[len(x) / rate, "end"]]
			per_phase[p.name] = [(marks[i][1], lufs(xk[int(marks[i][0] * rate):int(marks[i + 1][0] * rate)]))
					for i in range(len(marks) - 1)]
	if per_phase:
		names = list(per_phase)
		lines += ["", "## Loudness per drive phase (LUFS, ungated)", "",
				"| Phase | start s | " + " | ".join(names) + " |", "|---|---:|" + "---:|" * len(names)]
		for i, (phase, _) in enumerate(per_phase[names[0]]):
			start = tele["phases"][i][0]
			lines.append(f"| {phase} | {start:.1f} | " + " | ".join(
					f"{per_phase[n][i][1]:.1f}" if i < len(per_phase[n]) else "" for n in names) + " |")
	stems = sorted(folder.glob("stem_engine*.wav"))
	if tele and stems:
		lines += ["", "## Engine pitch against the rpm", ""]
		for stem in stems:
			lines += engine_pitch(folder, tele, stem.name)
	(folder / "report.md").write_text("\n".join(lines) + "\n")
	print("\n".join(lines))


def engine_pitch(folder: Path, tele, name: str) -> list[str]:
	import matplotlib
	matplotlib.use("Agg")
	import matplotlib.pyplot as plt
	from scipy.signal import spectrogram
	rate, x = read_wav(folder / name)
	mono = x.mean(axis=1)
	cols = tele["columns"]
	rows = np.array([[r[i] for i in range(len(cols)) if i != 1] for r in tele["rows"]], dtype=float)
	names = [c for c in cols if c != "phase"]
	t = rows[:, names.index("t")]
	rpm = rows[:, names.index("rpm")]
	cylinders = int(tele.get("cylinders", 6))
	fire = rpm / 60.0 * cylinders / 2.0
	f, ts, s = spectrogram(mono, fs=rate, nperseg=8192, noverlap=6144, scaling="spectrum")
	band = (f >= 20) & (f <= 400)
	# Strongest peak near the expected firing frequency (+-35 %) vs elsewhere in 20-400 Hz.
	hits, total = 0, 0
	for j, tj in enumerate(ts):
		ef = np.interp(tj, t, fire)
		near = (f > ef * 0.8) & (f < ef * 1.25)
		if not near.any():
			continue
		total += 1
		col = s[band, j]
		fb = f[band]
		peak = fb[np.argmax(col)]
		# Counts if the strongest band peak is the firing frequency or one of its harmonics/halves.
		ratio = peak / ef
		if min(abs(ratio - h) for h in (0.5, 1, 2, 3, 4)) < 0.12 * max(ratio, 1):
			hits += 1
	fig, ax = plt.subplots(3, 1, figsize=(14, 10), sharex=True, gridspec_kw={"height_ratios": [3, 1, 1]})
	ax[0].pcolormesh(ts, f[f <= 2000], 10 * np.log10(s[f <= 2000] + 1e-12), shading="auto", cmap="magma",
			vmin=-110, vmax=-30)
	ax[0].plot(t, fire, "c-", lw=0.8, label=f"firing frequency (rpm/60 x {cylinders}/2)")
	ax[0].plot(t, 2 * fire, "c--", lw=0.6, label="2nd harmonic")
	ax[0].set_ylabel("Hz")
	ax[0].set_ylim(0, 2000)
	ax[0].legend(loc="upper right")
	ax[0].set_title(name)
	ax[1].plot(t, rpm, "k-", lw=0.8)
	ax[1].set_ylabel("rpm")
	ax[2].plot(t, rows[:, names.index("load")], "r-", lw=0.8, label="load (fuel)")
	ax[2].plot(t, rows[:, names.index("speed")] / 20.0, "b-", lw=0.8, label="speed / 20 m/s")
	ax[2].plot(t, rows[:, names.index("compressor")], "g-", lw=0.8, label="compressor")
	ax[2].legend(loc="upper right")
	ax[2].set_xlabel("s")
	for start, phase in tele["phases"]:
		for a in ax:
			a.axvline(start, color="w" if a is ax[0] else "0.7", lw=0.5)
		ax[1].text(start, ax[1].get_ylim()[1], phase, fontsize=7, rotation=90, va="top")
	fig.tight_layout()
	png = "spectrogram_" + name.removeprefix("stem_").removesuffix(".wav") + ".png"
	fig.savefig(folder / png, dpi=90)
	plt.close(fig)
	return [f"- {name}: strongest 20-400 Hz peak at the firing frequency (or 0.5/2/3/4x) in {hits} of {total} "
			f"spectrogram columns ({100 * hits / max(total, 1):.0f} %). Picture: {png}."]


def main(argv):
	if len(argv) == 4 and argv[1] == "--extract":
		extract_avi(Path(argv[2]), Path(argv[3]))
		return 0
	if len(argv) == 2:
		report(Path(argv[1]))
		return 0
	print(__doc__)
	return 2


if __name__ == "__main__":
	sys.exit(main(sys.argv))
