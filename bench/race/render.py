"""Render 60 fps AVC chapters using a separate process for each active chapter."""

import argparse
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import av
import numpy as np
from art import Art
from results import Race

FPS = 60


def chapter(args):
    out, theme, num, seconds, path = args
    start = time.monotonic()
    race = Race(out)
    art = Art(race, "wide" in theme, "dark" in theme)
    if 0 <= num < 20:
        draw = art.track(num)
    else:
        from titles import opening, podium

        draw = (opening if num < 0 else podium)(art)
    total = round(FPS * seconds)
    tmp = path.with_suffix(".partial.mp4")
    with av.open(str(tmp), "w") as target:
        stream = target.add_stream("libx264", rate=FPS)
        stream.width, stream.height = art.w * art.s, art.h * art.s
        stream.pix_fmt = "yuv420p"
        stream.thread_count = 4
        stream.options = {
            "preset": "ultrafast",
            "crf": "16",
            "tune": "animation",
            "x264-params": "keyint=120:scenecut=0:bframes=0",
        }
        for idx in range(total):
            img = draw(idx / total)
            frame = av.VideoFrame.from_ndarray(np.asarray(img), format="rgb24")
            frame.pts = idx
            for packet in stream.encode(frame):
                target.mux(packet)
        for packet in stream.encode():
            target.mux(packet)
    tmp.replace(path)
    print(theme, num + 1, round(time.monotonic() - start, 1), "s", flush=True)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("out", type=Path)
    p.add_argument("work", type=Path)
    p.add_argument(
        "--themes", nargs="+", default=["portrait-light", "wide-dark", "portrait-dark", "wide-light"]
    )
    p.add_argument("--jobs", type=int, default=4)
    p.add_argument("--tracks", action="store_true")
    p.add_argument("--resume", action="store_true", help="reuse finished chapters in the work directory")
    args = p.parse_args()
    args.work.mkdir(parents=True, exist_ok=True)
    race = Race(args.out)
    race.export()
    queue = []
    for theme in args.themes:
        for i in range(0 if args.tracks else -1, 20 if args.tracks else 21):
            path = args.work / f"{theme}-{i + 1:02d}.mp4"
            if not args.resume or not path.exists():
                queue.append((args.out, theme, i, 8 if i == 20 else 4, path))
    with ProcessPoolExecutor(args.jobs, max_tasks_per_child=3) as pool:
        list(pool.map(chapter, queue))
    if not args.tracks:
        from mix import finish

        finish(args.out, args.work, args.themes)


if __name__ == "__main__":
    main()
