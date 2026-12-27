"""Original synthesized score, chapter metadata and final mux."""

import subprocess as sp
import wave

import numpy as np
from results import ROUNDS

RATE = 48000


def score(path, short=False):
    seconds = 45 if short else 92
    bar = 2 if short else 4
    sound = np.zeros((RATE * seconds, 2), np.float32)
    rng = np.random.default_rng(379)
    tau = np.pi * 2

    def voice(start, length, note=60, volume=0.1, pan=0, kind="pluck"):
        idx = round(start * RATE)
        size = min(round(length * RATE), len(sound) - idx)
        if size <= 0:
            return
        t = np.arange(size) / RATE
        hz = 440 * 2 ** ((note - 69) / 12)
        x = tau * t * hz
        env = np.minimum(1, t * 300) * np.minimum(1, (size / RATE - t) * 65)
        if kind == "kick":
            v = np.sin(tau * (49 * t + 2.75 * (1 - np.exp(-44 * t)))) * np.exp(-14 * t)
        elif kind in ("hat", "snap"):
            noise = rng.normal(size=size)
            v = np.diff(noise, prepend=0) * np.exp(-t * (85 if kind == "hat" else 38)) * 0.36
            if kind == "snap":
                v += np.sin(tau * 188 * t) * np.exp(-38 * t) * 0.5
        elif kind == "bass":
            v = (np.sin(x) + 0.27 * np.sin(2 * x) + 0.09 * np.sin(3 * x)) * np.exp(-4 * t)
        elif kind == "pad":
            v = (np.sin(x) + np.sin(x * 1.002)) * 0.48 * np.minimum(1, t * 4) * np.exp(-t * 0.65)
        elif kind == "ping":
            v = np.sin(x + 0.45 * np.sin(2.01 * x)) * np.exp(-t * 14)
        else:
            v = (np.sin(x) + 0.22 * np.sin(2 * x) + 0.12 * np.sin(3 * x)) * np.exp(-7 * t)
        clip = volume * env * v
        sound[idx : idx + size, 0] += clip * np.sqrt(1 - pan)
        sound[idx : idx + size, 1] += clip * np.sqrt(1 + pan)

    chords = [(38, 57, 62, 66, 73), (33, 57, 61, 64, 71), (35, 54, 59, 62, 69), (31, 55, 59, 62, 69)]
    for m in range(21 * bar // 2):
        at = m * 2
        root, *notes = chords[m % 4]
        for p, note in enumerate(notes):
            voice(at, 2.3, note, 0.039, (p - 1.5) * 0.3, "pad")
        for j in [0, 0.75, 1.25, 1.75]:
            voice(at + j, 0.42, root + (12 if j == 1.75 else 0), 0.125, 0, "bass")
        if m:
            for j in [0, 1] + ([1.75] if m % 4 == 3 else []):
                voice(at + j, 0.34, volume=0.29, kind="kick")
            for j in [0.5, 1.5]:
                voice(at + j, 0.17, volume=0.13, kind="snap")
            for q in range(1, 16, 2):
                voice(at + q / 8, 0.082, volume=0.039 if q % 4 == 1 else 0.022, pan=0.27, kind="hat")
        figure = [[0, 1, 2, 1, 3], [2, 3, 1, 2, 1], [1, 2, 3, 0, 2], [0, 2, 1, 3, 1]][m % 4]
        for j, step in enumerate([0, 0.375, 0.75, 1.25, 1.5]):
            if m % 8 in (4, 5) and j % 2:
                continue
            note = notes[figure[j]] + (12 if m % 8 in (2, 3, 7) else 0)
            voice(at + step, 0.57, note, 0.074, (-1) ** j * 0.32)
            voice(at + step + 0.25, 0.36, note, 0.017, (-1) ** (j + 1) * 0.63)
    for i in range(21):
        voice(i * bar, 0.29, 81, 0.092, 0, "ping")
        voice(i * bar + 0.09, 0.28, 88, 0.065, 0.28, "ping")
    beat = bar * 21
    for i, n in enumerate([62, 66, 69, 74, 78, 81, 86]):
        voice(beat + i * 0.15, 0.91, n, 0.096, (i - 3) * 0.16)
    for i, n in enumerate([38, 57, 62, 66, 69, 76]):
        voice(beat, seconds - beat, n, 0.078, (i - 2) * 0.18, "pad")
        voice(beat + bar * 0.64 + i * 0.12, 1, n + 12, 0.085, 0, "ping")
    sound[-RATE:] *= np.linspace(1, 0, RATE)[:, None]
    sound = np.tanh(sound * 1.6)
    pcm = np.int16(sound * (28000 / np.max(np.abs(sound))))
    with wave.open(str(path), "wb") as f:
        f.setparams((2, 2, RATE, 0, "NONE", "NONE"))
        f.writeframes(pcm.tobytes())


def finish(out, work, themes):
    for short in (False, True):
        duration = 45 if short else 92
        step = 2 if short else 4
        song = work / f"score-{duration}.wav"
        score(song, short)
        titles = ["Starting grid", *[v[0] for v in ROUNDS], "Final standings"]
        meta = work / f"chapters-{duration}.txt"
        text = ";FFMETADATA1\n"
        for i, label in enumerate(titles):
            end = step * (i + 1) if i < 21 else duration
            text += (
                f"[CHAPTER]\nTIMEBASE=1/1000\nSTART={step * i * 1000}\nEND={end * 1000}\ntitle={label}\n"
            )
        meta.write_text(text)
        for theme in themes:
            if short and theme != "portrait-light":
                continue
            target = out / ("Language-Race-" + ("short" if short else theme) + ".mp4")
            listing = work / (theme + ".txt")
            listing.write_text("".join(f"file '{theme}-{i:02d}.mp4'\n" for i in range(22)))
            codec = ["-c:v", "copy"]
            if short:
                codec = [
                    "-vf",
                    "setpts=0.5*PTS,fps=60",
                    "-c:v",
                    "libx264",
                    "-threads",
                    "8",
                    "-preset",
                    "veryfast",
                    "-crf",
                    "17",
                    "-pix_fmt",
                    "yuv420p",
                ]
            sp.run(
                [
                    "ffmpeg",
                    "-y",
                    "-hide_banner",
                    "-loglevel",
                    "error",
                    "-f",
                    "concat",
                    "-safe",
                    "0",
                    "-i",
                    listing,
                    "-i",
                    song,
                    "-i",
                    meta,
                    "-map",
                    "0:v:0",
                    "-map",
                    "1:a:0",
                    "-map_chapters",
                    "2",
                    *codec,
                    "-t",
                    str(duration),
                    "-c:a",
                    "aac",
                    "-b:a",
                    "192k",
                    "-metadata",
                    "title=Language Race • 10 contenders, 20 benchmarks",
                    "-movflags",
                    "+faststart",
                    target,
                ],
                check=True,
            )
            print(target, flush=True)
