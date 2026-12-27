"""Opening lineup and final standings."""

import math
import random

from art import smooth
from results import COLORS, LANGS


def opening(a):
    w, h, wide = a.w, a.h, a.wide
    mid, m = w / 2, a.margin
    bg = a.new(w, h, a.bg)
    a.brand(bg, a.r.cpu + "    /    LINUX")
    a.box(bg, m, 94 if wide else 146, w - 2 * m, 2, a.rule)
    a.text(bg, mid, 243 if wide else 315, "10 contenders", 124 if wide else 126, 800, anchor="mm")
    a.text(bg, mid, 371 if wide else 460, "20 benchmarks", 124 if wide else 126, 800, a.accent, "mm")
    a.text(
        bg, mid, 845 if wide else 1498, "16 races  +  4 bonus tests", 43 if wide else 49, 720, anchor="mm"
    )
    a.text(
        bg,
        mid,
        909 if wide else 1572,
        "First place earns 10 points. Last place earns 1.",
        28 if wide else 33,
        470,
        a.mute,
        "mm",
        w - 2 * m,
    )
    a.text(
        bg,
        mid,
        986 if wide else 1750,
        "COMPUTE     /     TCP     /     HTTP     /     FOOTPRINT",
        22 if wide else 28,
        700,
        a.accent,
        "mm",
    )
    chips = []
    for i, k in enumerate(LANGS):
        chip = a.new(168, 210)
        a.paste(chip, a.logo(k, 111), 84, 81, True)
        a.text(chip, 84, 172, k, 29, 700, anchor="mm")
        x = m + (w - 2 * m) * ((i + 0.5) / 10 if wide else (i % 5 + 0.5) / 5)
        y = 611 if wide else 806 + (i // 5) * 338
        chips.append((x, y, chip))

    def draw(t):
        im = bg.copy()
        for i, (x, y, chip) in enumerate(chips):
            k = LANGS[i]
            # Damped rebound into the lineup, followed by a travelling wave.
            u = max(0, t - 0.018 * i)
            enter = 1 - smooth(u / 0.27)
            dy = 88 * enter - abs(math.sin(20 * u)) * 58 * math.exp(-4 * u)
            dy -= 30 * math.exp(-(((t - 0.52 - 0.036 * i) / 0.066) ** 2))
            dy += 36 * smooth((t - 0.90) / 0.1)
            a.box(im, x - 34, y + 113, 68, 7, COLORS[k], 4)
            a.paste(im, chip, x, y + dy, True)
        return im

    return draw


def podium(a):
    w, h, m, wide = a.w, a.h, a.margin, a.wide
    r = a.r
    order = r.standings(20)
    bg = a.new(w, h, a.bg)
    a.brand(bg, "FINAL STANDINGS")
    a.timeline(bg, 1)
    a.text(bg, m, 160 if wide else 229, "The podium", 77 if wide else 88, 790)
    a.text(
        bg,
        m,
        239 if wide else 321,
        "16 scored races   /   160 points possible",
        29 if wide else 34,
        480,
        a.mute,
    )
    bars = []
    base = 913 if wide else 1038
    col = 336 if wide else (w - 2 * m) / 3
    for j, pos in enumerate([1, 0, 2]):
        k = order[pos]
        height = [341, 238, 188][pos]
        card = a.new(col - 14, height + 270)
        color = ["#ffcf54", "#cad6ec", "#f7b48b"][pos]
        a.box(card, 0, 270, col - 15, height - 1, color, 27)
        a.text(card, (col - 14) / 2, 270 + height / 2, str(pos + 1), 114, 820, "#191c32", "mm")
        a.paste(card, a.logo(k, 114 if pos == 0 else 92), (col - 14) / 2, 88, True)
        a.text(card, (col - 14) / 2, 183, k, 43, 720, anchor="mm")
        a.text(card, (col - 14) / 2, 234, f"{r.points[-1][k]} pts", 34, 610, a.mute, "mm")
        if not pos:
            a.crown(card, (col - 14) / 2, 15, 36)
        bars.append((m + col * (j + 0.5), height, card, pos))
    names = []
    for pos, k in enumerate(order[3:], 4):
        x = 1164 if wide else m
        y = (252 if wide else 1090) + (pos - 4) * (95 if wide else 91)
        width = w - m - x
        row = a.new(width, 80)
        a.box(row, 0, 0, width - 1, 79, a.card, 20)
        a.text(row, 37, 40, str(pos), 27, 650, a.mute, "mm")
        a.paste(row, a.logo(k, 56), 103, 40, True)
        a.text(row, 151, 40, k, 34, 670)
        a.text(row, width - 27, 40, f"{r.points[-1][k]} pts", 32, 690, a.accent, "rm")
        names.append((x, y, row))
    a.text(bg, m, 1009 if wide else 1809, a.r.cpu + "   /   LINUX x86-64", 23, 600, a.mute)
    a.text(bg, w - m, 1009 if wide else 1809, "FULL RESULTS IN CSV", 23, 640, a.accent, "rm")
    rng = random.Random(250)
    papers = [
        (rng.random(), rng.random(), rng.uniform(0.5, 1.3), rng.choice(list(COLORS.values())))
        for _ in range(56)
    ]

    def draw(t):
        im = bg.copy()
        for x, y, speed, colr in papers:
            v = t * speed * 1.8 - y * 0.76
            if 0 < v < 1:
                xx = x * (w if not wide else 1090) + math.sin(v * 16 + x * 10) * 27
                a.box(im, xx, 25 + v * base, 6 + 5 * abs(math.sin(t * 31 + y)), 10, colr, 2)
        for x, height, card, pos in bars:
            f = smooth((t - 0.05 * (2 - pos)) / 0.17)
            visible = round((height + 270) * f * a.s)
            if visible:
                a.paste(
                    im,
                    card.crop((0, 0, card.width, visible)),
                    x - card.width / (2 * a.s),
                    base - visible / a.s,
                )
        for i, (x, y, row) in enumerate(names):
            f = smooth((t - 0.12 - 0.017 * i) / 0.13)
            if f:
                a.paste(im, row, x + (w - x) * (1 - f), y)
        return im

    return draw
