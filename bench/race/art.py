"""Artwork and motion for portrait and 4K race films."""

from functools import lru_cache

import numpy as np
from PIL import Image, ImageColor, ImageDraw, ImageFont
from results import COLORS, LANGS, LOGOS, ROUNDS, rank


def smooth(x):
    x = max(0, min(1, x))
    return x * x * (3 - 2 * x)


def mix(a, b, t):
    return tuple(round(x * (1 - t) + y * t) for x, y in zip(ImageColor.getrgb(a), ImageColor.getrgb(b)))


def display(v, unit):
    if v is None:
        return "N/A"
    if unit == "ms":
        return f"{v:.3f} ms" if v < 100 else f"{v:.1f} ms"
    if unit == "MiB":
        return f"{v:.1f} MiB"
    if unit == "B":
        return f"{v:,} B"
    return f"{v:,.0f} /s"


class Art:
    def __init__(self, race, wide=False, dark=False):
        # Keep sprite caches local to the chapter and its resolution.
        self.font = lru_cache(maxsize=128)(self.font)
        self.logo = lru_cache(maxsize=48)(self.logo)
        self.orb = lru_cache(maxsize=256)(self.orb)
        self.r = race
        self.wide, self.dark = wide, dark
        self.assets = race.out / "assets"
        self.s = 2 if wide else 1
        self.w, self.h = (1920, 1080) if wide else (1080, 1920)
        self.bg, self.fg = ("#101522", "#f9faff") if dark else ("#f5f7fc", "#10162a")
        self.card, self.mute = ("#1b2335", "#abb7ce") if dark else ("#ffffff", "#596781")
        self.rule = "#2b354c" if dark else "#dae1ee"
        self.accent = "#b7a8ff" if dark else "#5945ce"
        self.gold = "#ffc83f"
        self.margin = 76 if wide else 52
        self.top, self.pitch = (219, 70) if wide else (330, 124)
        self.col = 562 if wide else 406
        self.rad = 21 if wide else 32
        self.start, self.end = self.col + self.rad + 30, self.w - self.margin - self.rad - 4
        self.rows = [self.top + self.pitch * (j + 0.5) for j in range(10)]

    def new(self, w, h, bg=None):
        return Image.new("RGBA" if bg is None else "RGB", (round(w * self.s), round(h * self.s)), bg)

    def font(self, size, weight):
        f = ImageFont.truetype(str(self.assets / "Outfit.ttf"), round(size * self.s))
        f.set_variation_by_axes([weight])
        return f

    def text(self, im, x, y, label, size, weight=600, fill=None, anchor="lm", limit=None):
        font = self.font(size, weight)
        while limit and font.getlength(label) > limit * self.s:
            size -= 1
            font = self.font(size, weight)
        ImageDraw.Draw(im).text(
            (round(x * self.s), round(y * self.s)), label, font=font, fill=fill or self.fg, anchor=anchor
        )

    def box(self, im, x, y, w, h, fill, radius=0):
        a = [round(n * self.s) for n in (x, y, x + w, y + h)]
        ImageDraw.Draw(im).rounded_rectangle(a, radius=round(radius * self.s), fill=fill)

    def paste(self, im, sprite, x, y, center=False):
        x, y = round(self.s * x), round(self.s * y)
        if center:
            x -= sprite.width // 2
            y -= sprite.height // 2
        im.paste(sprite, (x, y), sprite if sprite.mode == "RGBA" else None)

    def logo(self, k, size):
        s = round(size * self.s)
        im = Image.new("RGBA", (s, s))
        ImageDraw.Draw(im).ellipse((0, 0, s - 1, s - 1), fill="white", outline="#e6e9f2", width=self.s)
        logo = Image.open(self.assets / (LOGOS[k] + ".png")).convert("RGBA")
        edge = round(s * (0.83 if k == "Go" else 0.73))
        logo.thumbnail((edge, edge), Image.Resampling.LANCZOS)
        im.alpha_composite(logo, ((s - logo.width) // 2, (s - logo.height) // 2))
        return im

    def brand(self, im, label):
        m, w = self.margin, self.w
        y = 53 if self.wide else 88
        for i in range(4):
            for j in range(3):
                if (i + j) % 2 == 0:
                    self.box(im, m + 10 * i + (2 - j) * 3, y - 14 + 10 * j, 10, 10, self.accent)
        self.text(im, m + 63, y, "LANGUAGE RACE", 24 if self.wide else 28, 800)
        self.text(im, w - m, y, label, 22 if self.wide else 26, 650, self.accent, "rm")

    def crown(self, im, x, y, size):
        pts = [(0, 0.15), (0.26, 0.47), (0.5, 0), (0.74, 0.47), (1, 0.15), (0.88, 0.84), (0.12, 0.84)]
        ImageDraw.Draw(im).polygon(
            [((x + (a - 0.5) * size) * self.s, (y + (b - 0.4) * size * 0.8) * self.s) for a, b in pts],
            fill=self.gold,
        )
        self.box(im, x - size * 0.37, y + size * 0.4, size * 0.74, size * 0.08, self.gold, 1)

    def orb(self, k, forward, impact=0):
        r = self.rad * self.s
        w, h = 10 * r, 3 * r
        y, x = np.mgrid[:h, :w]
        X, Y = (x - 8 * r) / r, (y - 1.5 * r) / r
        edge = np.clip(1 + X / 8, 0, 1)
        tail = (X < 0) * np.clip((0.8 * edge**0.5 - abs(Y)) * r, 0, 1) * edge**1.6
        c = np.array(ImageColor.getrgb(COLORS[k]))
        rgb = np.zeros((h, w, 4))
        rgb[:, :, :3] = c
        rgb[:, :, 3] = tail * (125 if self.dark else 93)
        v = impact / 10
        X = (X + v * 0.15) / (1 - 0.15 * v)
        Y = Y / (1 + 0.11 * v)
        d = np.sqrt(X * X + Y * Y)
        z = np.sqrt(np.clip(1 - d * d, 0, 1))
        a = np.clip((1 - d) * r, 0, 1)
        light = 0.75 + 0.23 * z - 0.23 * Y
        spec = np.exp(-((X + (0.31 if forward else -0.31)) ** 2 + (Y + 0.45) ** 2) * 9) * 0.59
        color = np.minimum(c[None, None, :] * light[:, :, None], 255)
        color = color + (255 - color) * spec[:, :, None]
        color += 38 * np.exp(-((d - 0.92) ** 2) * 290)[:, :, None]
        rgb[:, :, :3] = np.where((d < 1)[:, :, None], color, rgb[:, :, :3])
        rgb[:, :, 3] = np.maximum(rgb[:, :, 3], 255 * a)
        arr = np.uint8(np.clip(rgb, 0, 255))
        return Image.fromarray(arr if forward else arr[:, ::-1].copy())

    def ball(self, im, k, x, y, forward, size=1):
        r = self.rad
        dist = min(x - self.start, self.end - x)
        impact = max(0, round(10 * (1 - dist / (r * 0.7))))
        orb = self.orb(k, forward, impact)
        a = x - (8 if forward else 2) * r
        x0, x1 = max(a, self.start - r - 3), min(a + 10 * r, self.end + r + 3)
        if x0 > a or x1 < a + 10 * r:
            orb = orb.crop((round((x0 - a) * self.s), 0, round((x1 - a) * self.s), orb.height))
        self.paste(im, orb, x0, y - 1.5 * r)

    def card_row(self, k, j, label):
        wide = self.wide
        width = self.col - self.margin
        height = self.pitch - (6 if wide else 12)
        im = self.new(width, height)
        color = mix(self.card, "#ffca47", 0.18) if j == 0 else self.card
        self.box(im, 0, 0, width - 1, height - 1, color, 14 if wide else 23)
        y = height / 2
        if j == 0:
            self.crown(im, 26 if wide else 28, y - 2, 27 if wide else 30)
        else:
            self.text(
                im,
                26 if wide else 28,
                y,
                "–" if label == "N/A" else str(j + 1),
                20 if wide else 25,
                650,
                self.mute,
                "mm",
            )
        self.paste(im, self.logo(k, 50 if wide else 70), 79 if wide else 93, y, True)
        if wide:
            self.text(im, 122, y, k, 29, 700)
            self.text(im, width - 38, y, label, 25, 600, self.mute, "rm", 184)
        else:
            self.text(im, 147, y - 19, k, 34, 700)
            self.text(im, 147, y + 22, label, 27, 570, self.mute, limit=178)
        self.box(
            im,
            width - 15 if wide else width - 16,
            y - 16 if wide else y - 28,
            6,
            32 if wide else 56,
            COLORS[k],
            3,
        )
        return im

    def back(self, i, done):
        im = self.new(self.w, self.h, self.bg)
        wide, m, w = self.wide, self.margin, self.w
        title, caption, unit = ROUNDS[i]
        category = "COMPUTE" if i < 11 else "NETWORK" if i < 16 else "EXTRA"
        self.brand(im, f"{category}     {i + 1:02d} / 20")
        self.text(im, m, 127 if wide else 195, title, 62 if wide else 82, 760, limit=w - 2 * m)
        self.text(
            im, m, 182 if wide else 270, caption, 26 if wide else 32, 480, self.mute, limit=w - 2 * m
        )
        direction = "Higher wins" if 11 <= i < 16 else "Lower wins"
        summary = "Median" if i not in (17, 18) else "Measured"
        if wide:
            self.text(im, w - m, 129, direction, 31, 680, anchor="rm")
            self.text(
                im,
                w - m,
                181,
                (summary if done else "Running median") + "   /   " + unit,
                24,
                520,
                self.mute,
                "rm",
            )
        for j in range(11):
            y = self.top + j * self.pitch
            self.box(im, self.col + 16, y, self.end + self.rad - self.col - 10, 1, self.rule)
        for j in range(5):
            x = self.start + (self.end - self.start) * j / 4
            for y in range(self.top + 9, self.top + self.pitch * 10 - 4, 13):
                self.box(im, x, y, 1, 3, self.rule)
        y = 944 if wide else 1616
        if not wide:
            self.text(im, m, y, direction + "   /   " + unit, 27, 630)
            self.text(im, w - m, y, summary if done else "Running median", 26, 550, self.mute, "rm")
            y += 74
        else:
            y += 27
        pts = min(i + int(done), 16)
        self.box(im, m, y - 36, w - 2 * m, 78 if wide else 92, self.card, 21)
        self.text(im, m + 24, y + (4 if wide else 10), "OVERALL", 21 if wide else 22, 760, self.accent)
        for j, k in enumerate(self.r.standings(pts)[:3]):
            x = m + (264 + j * 414 if wide else 155 + j * 266)
            self.paste(im, self.logo(k, 46 if wide else 49), x + 23, y + (4 if wide else 10), True)
            self.text(im, x + 60, y + (4 if wide else 10), k, 26 if wide else 27, 680)
            self.text(
                im,
                x + (275 if wide else 232),
                y + (4 if wide else 10),
                str(self.r.points[pts][k]),
                26 if wide else 29,
                680,
                self.mute,
                "rm",
            )
        if wide:
            self.text(im, w - m - 24, y + 4, "POINTS", 20, 700, self.mute, "rm")
        y = 1039 if wide else 1803
        self.text(im, m, y, self.r.cpu + "   /   LINUX x86-64", 18 if wide else 23, 570, self.mute)
        self.text(
            im,
            w - m,
            y,
            "10 TO 1 POINTS" if i < 16 else "UNSCORED",
            18 if wide else 23,
            630,
            self.mute,
            "rm",
        )
        return im

    def track(self, i):
        values = self.r.samples[i]
        n = max(map(len, values.values()))
        steps = [1] if n == 1 else [1, 3, n] if n <= 5 else [1, 3, 5, n]
        stages = []
        for m in steps:
            nums = self.r.partial(i, m / n)
            order = rank(nums, i)
            sprites = {
                k: self.card_row(k, j, display(nums[k], ROUNDS[i][2])) for j, k in enumerate(order)
            }
            stages.append((order, sprites))
        bg, finish = self.back(i, False), self.back(i, True)
        finals = self.r.results[i]
        scores = {k: (v if 11 <= i < 16 else 1 / v) for k, v in finals.items() if v is not None}
        best = max(scores.values())

        def draw(t):
            stage = min(len(steps) - 1, int(t / 0.207))
            order, cards = stages[stage]
            prev = stages[stage - 1][0] if stage else self.r.order[i - 1] if i else LANGS
            f = smooth((t - 0.207 * stage) / (0.136 if stage else 0.17))
            im = (finish if stage == len(steps) - 1 else bg).copy()
            for j in reversed(range(10)):
                k = order[j]
                y = (1 - f) * self.rows[prev.index(k)] + f * self.rows[j]
                self.paste(im, cards[k], self.margin, y - cards[k].height / (2 * self.s))
                if k not in scores:
                    continue
                ratio = scores[k] / best
                speed = 1.05 + 6.3 * ratio**0.47
                phase = (LANGS.index(k) * 0.367 + i * 0.29 + t * speed) % 2
                pos = 1 - abs(phase - 1)
                self.ball(im, k, self.start + pos * (self.end - self.start), y, phase < 1)
            self.timeline(im, (i + t) / 20)
            return im

        return draw

    def timeline(self, im, progress):
        step = (self.w - 2 * self.margin) / 20
        for j in range(20):
            x = self.margin + j * step
            y = 83 if self.wide else 128
            self.box(im, x, y, step - 5, 5, self.rule, 2)
            part = min(1, progress * 20 - j)
            if part > 0:
                self.box(im, x, y, (step - 5) * part, 5, self.accent, 2)
