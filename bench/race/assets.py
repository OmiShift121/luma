"""Download versioned Devicon marks and the open-source Outfit typeface."""

import argparse
import subprocess as sp
from pathlib import Path

from results import LOGOS

from build import ROOT


def fetch(out):
    assets = out / "assets"
    assets.mkdir(parents=True, exist_ok=True)

    def get(url, file):
        if not file.exists():
            sp.run(["curl", "-fsSL", "--retry", "3", url, "-o", file], check=True)

    base = "https://cdn.jsdelivr.net/gh/devicons/devicon@v2.16.0"
    get(base + "/LICENSE", assets / "Devicon-LICENSE.txt")
    for icon in LOGOS.values():
        if icon == "luma":
            src = ROOT / "docs/human/website/favicon.svg"
        else:
            src = assets / f"{icon}.svg"
            get(f"{base}/icons/{icon}/{icon}-original.svg", src)
        sp.run(
            ["rsvg-convert", "-w", "180", "-h", "180", "-a", src, "-o", assets / f"{icon}.png"],
            check=True,
        )
    url = "https://raw.githubusercontent.com/google/fonts/main/ofl/outfit/"
    get(url + "Outfit%5Bwght%5D.ttf", assets / "Outfit.ttf")
    get(url + "OFL.txt", assets / "Outfit-OFL.txt")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("out", type=Path)
    fetch(p.parse_args().out)
