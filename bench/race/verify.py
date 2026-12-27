"""Verify scoreboard totals, chapter timing and complete video and audio decodes."""

import csv
import json
import subprocess
import sys
from pathlib import Path

from results import LANGS, Race


def verify(out):
    race = Race(out)
    with (out / "results.csv").open() as f:
        rows = list(csv.DictReader(f))
    assert len(rows) == 200
    assert len(json.loads((out / "checksums.json").read_text())) == 154
    assert sum(race.points[-1].values()) == 880
    for i, row in enumerate(rows):
        j, pos = divmod(i, len(LANGS))
        lang = row["language"]
        assert race.order[j][pos] == lang
        val = race.results[j][lang]
        assert (None if row["median"] == "N/A" else float(row["median"])) == val
        assert int(row["points"]) == (10 - pos if j < 16 else 0)
    videos = list(out.glob("Language-Race-*.mp4"))
    assert videos
    for file in videos:
        info = json.loads(
            subprocess.check_output(
                ["ffprobe", "-v", "error", "-show_streams", "-show_chapters", "-of", "json", file]
            )
        )
        v, a = info["streams"][:2]
        short = file.stem.endswith("-short")
        length = 45 if short else 92
        expected = (3840, 2160) if "wide-" in file.name else (1080, 1920)
        assert (v["width"], v["height"]) == expected
        assert v["codec_name"] == "h264" and a["codec_name"] == "aac"
        assert int(v["nb_frames"]) == 60 * length and v["r_frame_rate"] == "60/1"
        assert abs(float(a["duration"]) - length) < 0.03
        assert len(info["chapters"]) == 22
        for j, entry in enumerate(info["chapters"]):
            assert float(entry["start_time"]) == j * (2 if short else 4)
        subprocess.run(
            [
                "ffmpeg",
                "-v",
                "error",
                "-xerror",
                "-threads",
                "8",
                "-i",
                file,
                "-map",
                "0:v",
                "-map",
                "0:a",
                "-f",
                "null",
                "-",
            ],
            check=True,
        )
        print("PASS", file.name, v["nb_frames"], "frames", flush=True)


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
