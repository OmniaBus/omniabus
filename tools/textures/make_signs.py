"""Builds the built-in traffic-sign atlas for placed objects (Austrian look, StVO).

Usage: python3 make_signs.py <out dir> [font.ttf]

Writes `atlas.png` (1024x1024 RGBA, 8 x 8 cells of 128 px; alpha = the sign's outline) and
`cells.json` ({cell name: index}, row-major) that the game reads (world/objects/object_styles.gd).
Cells hold signs, the pedestrian-light figures and a plain lamp disc for signal lenses.
Every cell keeps a transparent gutter so mip levels don't bleed into neighbours.
Drawn at 4x and downsampled (anti-aliasing). Deterministic; numbers use a bold sans font
(default Noto Sans Bold, SIL OFL — rendered glyph shapes only). The result is CC0.
"""
import json
import math
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

CELL = 128
GRID = 8
SS = 4  # supersampling
S = CELL * SS
PAD = 6 * SS  # gutter inside each cell
R = S / 2 - PAD  # radius of round signs

RED = (200, 16, 30, 255)
BLUE = (0, 82, 160, 255)
WHITE = (250, 250, 250, 255)
BLACK = (20, 20, 20, 255)
YELLOW = (250, 196, 0, 255)
GREEN = (0, 128, 64, 255)
GREY = (120, 120, 120, 255)

FONT = "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf"
SPEEDS = [10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120, 130]
SPEED_ENDS = [30, 40, 50, 60, 70, 80, 100]
ZONES = [20, 30, 40]


def font(size):
    return ImageFont.truetype(FONT, size)


def new():
    return Image.new("RGBA", (S, S), (0, 0, 0, 0))


def circle(d, r, fill, c=(S / 2, S / 2)):
    d.ellipse((c[0] - r, c[1] - r, c[0] + r, c[1] + r), fill=fill)


def poly(d, pts, fill):
    d.polygon([(S / 2 + x * R, S / 2 + y * R) for x, y in pts], fill=fill)


def regular(n, r, rot):
    return [(r * math.cos(rot + 2 * math.pi * k / n), r * math.sin(rot + 2 * math.pi * k / n)) for k in range(n)]


def text(d, s, size, fill, dy=0.0, cx=0.0):
    f = font(int(size * SS))
    box = d.textbbox((0, 0), s, font=f)
    w, h = box[2] - box[0], box[3] - box[1]
    d.text((S / 2 + cx * R - w / 2 - box[0], S / 2 + dy * R - h / 2 - box[1]), s, font=f, fill=fill)


def line(d, a, b, w, fill):
    d.line((S / 2 + a[0] * R, S / 2 + a[1] * R, S / 2 + b[0] * R, S / 2 + b[1] * R), fill=fill, width=int(w * R))


# --- sign bases ---

def prohibition(d, inner=WHITE):
    circle(d, R, WHITE)
    circle(d, R * 0.95, RED)
    circle(d, R * 0.76, inner)


def mandatory(d):
    circle(d, R, WHITE)
    circle(d, R * 0.94, BLUE)


def warning(d):
    tri = regular(3, 1.0, -math.pi / 2)
    tri = [(x, y + 0.2) for x, y in tri]
    poly(d, tri, WHITE)
    poly(d, [(x * 0.92, (y - 0.2) * 0.92 + 0.2) for x, y in tri], RED)
    poly(d, [(x * 0.66, (y - 0.2) * 0.66 + 0.2) for x, y in tri], WHITE)


def info(d, colour=BLUE):
    m = 0.06
    d.rounded_rectangle((PAD, PAD, S - PAD, S - PAD), radius=int(0.08 * R), fill=WHITE)
    d.rounded_rectangle((PAD + m * R, PAD + m * R, S - PAD - m * R, S - PAD - m * R), radius=int(0.06 * R), fill=colour)


def arrow(d, angle, fill, length=1.1, shaft=0.22, head=0.55, cx=0.0, cy=0.0):
    """Arrow pointing at `angle` (0 = up, clockwise, radians), centred at (cx, cy)."""
    hl = head * 0.8
    pts = [(-shaft / 2, length / 2), (shaft / 2, length / 2), (shaft / 2, -length / 2 + hl),
           (head / 2, -length / 2 + hl), (0, -length / 2), (-head / 2, -length / 2 + hl), (-shaft / 2, -length / 2 + hl)]
    ca, sa = math.cos(angle), math.sin(angle)
    poly(d, [(cx + x * ca - y * sa, cy + x * sa + y * ca) for x, y in pts], fill)


def bent_arrow(d, right, fill, scale=1.0, cx=0.0, cy=0.0):
    """Arrow going up then turning left or right."""
    sgn = 1 if right else -1
    w = 0.2 * scale
    up = [(cx - w / 2 - sgn * 0.15, cy + 0.55 * scale), (cx + w / 2 - sgn * 0.15, cy + 0.55 * scale),
          (cx + w / 2 - sgn * 0.15, cy - 0.15 * scale), (cx - w / 2 - sgn * 0.15, cy - 0.15 * scale)]
    poly(d, up, fill)
    bar_y = cy - 0.15 * scale
    x0 = cx - sgn * 0.15 - sgn * w / 2
    x1 = cx + sgn * 0.25
    poly(d, [(min(x0, x1), bar_y - w), (max(x0, x1), bar_y - w), (max(x0, x1), bar_y), (min(x0, x1), bar_y)], fill)
    tip = cx + sgn * 0.55
    poly(d, [(x1, bar_y - w / 2 - 0.25), (tip, bar_y - w / 2), (x1, bar_y - w / 2 + 0.25)], fill)


def person(d, fill, cx=0.0, cy=0.0, s=1.0, walking=True):
    """A simple pedestrian figure, height ~1.2 * s, feet at cy + 0.6 s."""
    circle(d, 0.13 * s * R, fill, (S / 2 + cx * R, S / 2 + (cy - 0.45 * s) * R))
    poly(d, [(cx - 0.12 * s, cy - 0.28 * s), (cx + 0.12 * s, cy - 0.28 * s),
             (cx + 0.1 * s, cy + 0.12 * s), (cx - 0.1 * s, cy + 0.12 * s)], fill)
    if walking:
        line(d, (cx - 0.05 * s, cy + 0.1 * s), (cx - 0.25 * s, cy + 0.6 * s), 0.1 * s, fill)
        line(d, (cx + 0.05 * s, cy + 0.1 * s), (cx + 0.25 * s, cy + 0.6 * s), 0.1 * s, fill)
        line(d, (cx - 0.1 * s, cy - 0.25 * s), (cx - 0.3 * s, cy + 0.05 * s), 0.08 * s, fill)
        line(d, (cx + 0.1 * s, cy - 0.25 * s), (cx + 0.3 * s, cy + 0.0 * s), 0.08 * s, fill)
    else:
        line(d, (cx - 0.06 * s, cy + 0.1 * s), (cx - 0.07 * s, cy + 0.6 * s), 0.1 * s, fill)
        line(d, (cx + 0.06 * s, cy + 0.1 * s), (cx + 0.07 * s, cy + 0.6 * s), 0.1 * s, fill)
        line(d, (cx - 0.14 * s, cy - 0.25 * s), (cx - 0.16 * s, cy + 0.1 * s), 0.08 * s, fill)
        line(d, (cx + 0.14 * s, cy - 0.25 * s), (cx + 0.16 * s, cy + 0.1 * s), 0.08 * s, fill)


def bus(d, fill, window, cx=0.0, cy=0.0, s=1.0):
    d.rounded_rectangle((S / 2 + (cx - 0.6 * s) * R, S / 2 + (cy - 0.3 * s) * R,
                         S / 2 + (cx + 0.6 * s) * R, S / 2 + (cy + 0.25 * s) * R), radius=int(0.08 * s * R), fill=fill)
    for k in range(4):
        x = cx - 0.5 * s + k * 0.27 * s
        d.rectangle((S / 2 + x * R, S / 2 + (cy - 0.22 * s) * R, S / 2 + (x + 0.2 * s) * R, S / 2 + (cy - 0.02 * s) * R),
                    fill=window)
    for x in (cx - 0.35 * s, cx + 0.35 * s):
        circle(d, 0.12 * s * R, fill, (S / 2 + x * R, S / 2 + (cy + 0.27 * s) * R))


# --- cells ---

def cells():
    out = {}

    def cell(name):
        def deco(fn):
            out[name] = fn
            return fn
        return deco

    @cell("stop")
    def _(d):
        rot = math.pi / 8
        poly(d, regular(8, 1.0, rot), WHITE)
        poly(d, regular(8, 0.94, rot), RED)
        text(d, "STOP", 30, WHITE)

    @cell("give_way")
    def _(d):
        tri = regular(3, 1.0, math.pi / 2)
        tri = [(x, y - 0.2) for x, y in tri]
        poly(d, tri, WHITE)
        poly(d, [(x * 0.92, (y + 0.2) * 0.92 - 0.2) for x, y in tri], RED)
        poly(d, [(x * 0.62, (y + 0.2) * 0.62 - 0.2) for x, y in tri], WHITE)

    @cell("priority_road")
    def _(d):
        poly(d, regular(4, 1.0, 0), WHITE)
        poly(d, regular(4, 0.9, 0), BLACK)
        poly(d, regular(4, 0.82, 0), WHITE)
        poly(d, regular(4, 0.56, 0), YELLOW)

    @cell("priority_road_end")
    def _(d):
        out["priority_road"](d)
        for k in range(-2, 3):
            line(d, (-0.5 + k * 0.12, 0.5 + k * 0.12), (0.5 + k * 0.12, -0.5 + k * 0.12), 0.04, BLACK)

    @cell("no_entry")
    def _(d):
        circle(d, R, WHITE)
        circle(d, R * 0.95, RED)
        poly(d, [(-0.62, -0.15), (0.62, -0.15), (0.62, 0.15), (-0.62, 0.15)], WHITE)

    @cell("closed")
    def _(d):
        prohibition(d)

    @cell("no_stopping")
    def _(d):
        prohibition(d, BLUE)
        line(d, (-0.55, -0.55), (0.55, 0.55), 0.14, RED)
        line(d, (-0.55, 0.55), (0.55, -0.55), 0.14, RED)

    @cell("no_parking")
    def _(d):
        prohibition(d, BLUE)
        line(d, (-0.55, -0.55), (0.55, 0.55), 0.14, RED)

    for name, angle, right in (("no_left_turn", None, False), ("no_right_turn", None, True)):
        def draw(d, right=right):
            prohibition(d)
            bent_arrow(d, right, BLACK, 0.85)
            line(d, (-0.55, -0.55), (0.55, 0.55), 0.1, RED)
        out[name] = draw

    @cell("no_u_turn")
    def _(d):
        prohibition(d)
        line(d, (0.2, 0.5), (0.2, -0.2), 0.13, BLACK)
        d.arc((S / 2 - 0.2 * R - 0.06 * R, S / 2 - 0.45 * R, S / 2 + 0.2 * R + 0.06 * R, S / 2 + 0.05 * R),
              180, 360, fill=BLACK, width=int(0.13 * R))
        poly(d, [(-0.42, -0.1), (0.02, -0.1), (-0.2, 0.25)], BLACK)
        line(d, (-0.55, -0.55), (0.55, 0.55), 0.1, RED)

    @cell("no_overtaking")
    def _(d):
        prohibition(d)
        for cx, col in ((-0.25, RED), (0.25, BLACK)):
            d.rounded_rectangle((S / 2 + (cx - 0.16) * R, S / 2 - 0.3 * R, S / 2 + (cx + 0.16) * R, S / 2 + 0.25 * R),
                                radius=int(0.05 * R), fill=col)

    @cell("weight_limit")
    def _(d):
        prohibition(d)
        text(d, "t", 50, BLACK)

    @cell("straight")
    def _(d):
        mandatory(d)
        arrow(d, 0.0, WHITE)

    @cell("left")
    def _(d):
        mandatory(d)
        arrow(d, -math.pi / 2, WHITE)

    @cell("right")
    def _(d):
        mandatory(d)
        arrow(d, math.pi / 2, WHITE)

    @cell("keep_right")
    def _(d):
        mandatory(d)
        arrow(d, 3 * math.pi / 4, WHITE)

    @cell("keep_left")
    def _(d):
        mandatory(d)
        arrow(d, -3 * math.pi / 4, WHITE)

    @cell("roundabout")
    def _(d):
        mandatory(d)
        for k in range(3):
            a = -math.pi / 2 + k * 2 * math.pi / 3
            arrow(d, a + math.pi / 2 + 0.5, WHITE, length=0.55, shaft=0.14, head=0.34,
                  cx=0.45 * math.cos(a), cy=0.45 * math.sin(a))

    @cell("bus_lane")
    def _(d):
        mandatory(d)
        bus(d, WHITE, BLUE, s=0.9)

    @cell("pedestrian_crossing")
    def _(d):
        info(d)
        tri = regular(3, 0.8, -math.pi / 2)
        poly(d, [(x, y + 0.12) for x, y in tri], WHITE)
        for k in range(4):
            x = -0.42 + k * 0.24
            d.rectangle((S / 2 + x * R, S / 2 + 0.42 * R, S / 2 + (x + 0.14) * R, S / 2 + 0.5 * R), fill=BLACK)
        person(d, BLACK, 0.0, 0.0, 0.62)

    @cell("one_way")
    def _(d):
        info(d)
        arrow(d, 0.0, WHITE, length=1.3, shaft=0.3, head=0.7)

    @cell("dead_end")
    def _(d):
        info(d)
        d.rectangle((S / 2 - 0.16 * R, S / 2 - 0.35 * R, S / 2 + 0.16 * R, S / 2 + 0.75 * R), fill=WHITE)
        d.rectangle((S / 2 - 0.55 * R, S / 2 - 0.62 * R, S / 2 + 0.55 * R, S / 2 - 0.35 * R), fill=RED)

    @cell("residential")
    def _(d):
        info(d)
        poly(d, [(-0.7, 0.0), (-0.35, -0.35), (0.0, 0.0), (0.0, 0.55), (-0.7, 0.55)], WHITE)
        person(d, WHITE, 0.35, 0.0, 0.7)

    @cell("bus_stop")
    def _(d):
        circle(d, R, GREEN)
        circle(d, R * 0.86, YELLOW)
        text(d, "H", 64, GREEN, dy=0.02)

    @cell("warning")
    def _(d):
        warning(d)
        line(d, (0.0, -0.12), (0.0, 0.38), 0.13, BLACK)
        circle(d, 0.07 * R, BLACK, (S / 2, S / 2 + 0.55 * R))

    @cell("pedestrians")
    def _(d):
        warning(d)
        person(d, BLACK, 0.0, 0.25, 0.55)

    @cell("children")
    def _(d):
        warning(d)
        person(d, BLACK, -0.15, 0.28, 0.5)
        person(d, BLACK, 0.17, 0.35, 0.4)

    @cell("traffic_signals")
    def _(d):
        warning(d)
        d.rounded_rectangle((S / 2 - 0.13 * R, S / 2 - 0.12 * R, S / 2 + 0.13 * R, S / 2 + 0.68 * R),
                            radius=int(0.05 * R), fill=BLACK)
        for k, col in enumerate((RED, YELLOW, GREEN)):
            circle(d, 0.08 * R, col, (S / 2, S / 2 + (0.02 + k * 0.25) * R))

    @cell("crossing")
    def _(d):
        warning(d)
        line(d, (0.0, -0.12), (0.0, 0.62), 0.11, BLACK)
        line(d, (-0.35, 0.25), (0.35, 0.25), 0.11, BLACK)

    @cell("roadworks")
    def _(d):
        warning(d)
        person(d, BLACK, -0.05, 0.25, 0.5)
        line(d, (0.08, 0.05), (0.3, 0.45), 0.06, BLACK)
        poly(d, [(0.15, 0.55), (0.45, 0.55), (0.3, 0.4)], BLACK)

    @cell("panel")
    def _(d):
        d.rectangle((PAD, S * 0.3, S - PAD, S * 0.7), fill=BLACK)
        d.rectangle((PAD + 3 * SS, S * 0.3 + 3 * SS, S - PAD - 3 * SS, S * 0.7 - 3 * SS), fill=WHITE)

    @cell("generic")
    def _(d):
        d.rectangle((PAD, PAD, S - PAD, S - PAD), fill=GREY)
        d.rectangle((PAD + 4 * SS, PAD + 4 * SS, S - PAD - 4 * SS, S - PAD - 4 * SS), fill=WHITE)

    @cell("ped_stand")
    def _(d):
        person(d, WHITE, 0.0, 0.0, 1.3, walking=False)

    @cell("ped_walk")
    def _(d):
        person(d, WHITE, 0.0, 0.0, 1.3, walking=True)

    @cell("lamp")
    def _(d):
        circle(d, R, WHITE)

    @cell("city_limit")
    def _(d):
        d.rectangle((PAD, S * 0.22, S - PAD, S * 0.78), fill=BLACK)
        d.rectangle((PAD + 4 * SS, S * 0.22 + 4 * SS, S - PAD - 4 * SS, S * 0.78 - 4 * SS), fill=WHITE)

    @cell("street_name")
    def _(d):
        d.rectangle((PAD, S * 0.34, S - PAD, S * 0.66), fill=WHITE)
        d.rectangle((PAD + 3 * SS, S * 0.34 + 3 * SS, S - PAD - 3 * SS, S * 0.66 - 3 * SS), fill=BLUE)

    for v in ZONES:
        def draw(d, v=v):
            info(d, WHITE)
            d.rectangle((PAD + 3 * SS, PAD + 3 * SS, S - PAD - 3 * SS, S - PAD - 3 * SS), outline=BLACK, width=3 * SS)
            text(d, "ZONE", 22, BLACK, dy=-0.7)
            circle(d, R * 0.55, RED, (S / 2, S / 2 + 0.12 * R))
            circle(d, R * 0.42, WHITE, (S / 2, S / 2 + 0.12 * R))
            text(d, str(v), 30, BLACK, dy=0.12)
        out["zone_%d" % v] = draw
    for v in SPEEDS:
        def draw(d, v=v):
            prohibition(d)
            text(d, str(v), 46 if v < 100 else 38, BLACK)
        out["speed_%d" % v] = draw
    for v in SPEED_ENDS:
        def draw(d, v=v):
            circle(d, R, GREY)
            circle(d, R * 0.95, WHITE)
            text(d, str(v), 46 if v < 100 else 38, GREY)
            for k in range(-2, 3):
                line(d, (-0.62 + k * 0.1, 0.42 + k * 0.1), (0.42 + k * 0.1, -0.62 + k * 0.1), 0.035, GREY)
        out["speed_end_%d" % v] = draw

    @cell("city_limit_end")  # §53 17b: the town sign with a red bar across the name
    def _(d):
        out["city_limit"](d)
        out["city_limit_bar"](d)

    @cell("city_limit_bar")  # the bar alone, drawn again in front of the town name label
    def _(d):
        line(d, (-0.86, 0.48), (0.86, -0.48), 0.07, RED)
    return out


def main():
    global FONT
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    out_dir = Path(sys.argv[1])
    if len(sys.argv) > 2:
        FONT = sys.argv[2]
    table = cells()
    assert len(table) <= GRID * GRID, len(table)
    atlas = Image.new("RGBA", (CELL * GRID, CELL * GRID), (0, 0, 0, 0))
    index = {}
    for i, (name, draw) in enumerate(table.items()):
        img = new()
        draw(ImageDraw.Draw(img))
        small = img.resize((CELL, CELL), Image.LANCZOS)
        atlas.alpha_composite(small, ((i % GRID) * CELL, (i // GRID) * CELL))
        index[name] = i
    # Transparent texels take the colour of their cell's average so bilinear filtering and mip
    # levels don't pull dark fringes into sign edges.
    px = atlas.load()
    for i in range(len(table)):
        x0, y0 = (i % GRID) * CELL, (i // GRID) * CELL
        acc, n = [0, 0, 0], 0
        for y in range(y0, y0 + CELL):
            for x in range(x0, x0 + CELL):
                r, g, b, a = px[x, y]
                if a > 200:
                    acc[0] += r
                    acc[1] += g
                    acc[2] += b
                    n += 1
        mean = tuple(c // max(n, 1) for c in acc)
        for y in range(y0, y0 + CELL):
            for x in range(x0, x0 + CELL):
                r, g, b, a = px[x, y]
                if a == 0:
                    px[x, y] = (*mean, 0)
    out_dir.mkdir(parents=True, exist_ok=True)
    atlas.save(out_dir / "atlas.png", optimize=True)
    (out_dir / "cells.json").write_text(json.dumps({"grid": GRID, "cells": index}, indent=1) + "\n")
    print("%d cells -> %s" % (len(index), out_dir))


if __name__ == "__main__":
    main()
