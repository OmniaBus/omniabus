"""Builds the foliage atlases for tree crowns from CC0 source leaves.

Usage: python make_foliage.py <LeafSet010 dir> <out dir>

Writes `crown.png` (1024x512 RGBA): left half a broadleaf cluster (twigs + leaves cut from
ambientCG LeafSet010), right half the same twigs without leaves (bare trees in winter, shared
UVs offset by 0.5). Both halves keep a transparent gutter so lower mip levels don't mix them. And `conifer.png` (512x512 RGBA): a drawn spruce branch spray.
Deterministic (fixed seed), so re-running gives the same images.
"""
import math
import random
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

S = 512
# Transparent gutter around each image: mip levels 0-3 (near cards) don't blend the halves.
# Lower mips still bleed slightly at card edges; at those distances that is below a pixel
# line (a UV inset in the shader would fix it but measured ~0.5 ms on the UHD 630).
PAD = 8


def leaves(src: Path) -> list[Image.Image]:
    col = Image.open(src / "LeafSet010_1K-PNG_Color.png").convert("RGB")
    alpha = Image.open(src / "LeafSet010_1K-PNG_Opacity.png").convert("L")
    col.putalpha(alpha)
    out = []
    for qx in (0, 512):
        for qy in (0, 512):
            leaf = col.crop((qx, qy, qx + 512, qy + 512))
            out.append(leaf.crop(leaf.getbbox()))
    return out


def branch(draw: ImageDraw.ImageDraw, rnd: random.Random, x, y, ang, length, width, depth, tips):
    x2 = x + math.cos(ang) * length
    y2 = y + math.sin(ang) * length
    draw.line((x, y, x2, y2), fill=(78, 62, 48, 255), width=max(1, round(width)))
    if depth < 2:
        tips += [(x + (x2 - x) * t, y + (y2 - y) * t) for t in (0.35, 0.7)]
    if depth == 0:
        tips.append((x2, y2))
        return
    for _ in range(rnd.choice((2, 2, 3))):
        branch(draw, rnd, x2, y2, ang + rnd.uniform(-0.6, 0.6), length * rnd.uniform(0.55, 0.72),
               width * 0.65, depth - 1, tips)
    tips.append((x2, y2))


def twigs(rnd: random.Random) -> tuple[Image.Image, list]:
    img = Image.new("RGBA", (S, S), (78, 62, 48, 0))
    draw = ImageDraw.Draw(img)
    tips = []
    # A few main twigs from the lower centre spreading over the card.
    for k in range(5):
        ang = -math.pi / 2 + (k - 2) * 0.42 + rnd.uniform(-0.1, 0.1)
        branch(draw, rnd, S / 2 + rnd.uniform(-15, 15), S * 0.97, ang, S * 0.27, 7, 3, tips)
    return img, tips


def broadleaf(src: Path, rnd: random.Random) -> Image.Image:
    bare, tips = twigs(rnd)
    full = bare.copy()
    pool = leaves(src)
    for _ in range(520):
        tx, ty = rnd.choice(tips)
        leaf = rnd.choice(pool)
        size = rnd.uniform(24, 38)
        leaf = leaf.resize((round(size), round(size * leaf.height / leaf.width)), Image.LANCZOS)
        leaf = leaf.rotate(rnd.uniform(0, 360), resample=Image.BICUBIC, expand=True)
        # Inner leaves are in the crown's own shade.
        shade = rnd.uniform(0.55, 1.0)
        r, g, b, a = leaf.split()
        leaf = Image.merge("RGBA", [c.point(lambda v, s=shade: int(v * s)) for c in (r, g, b)] + [a])
        px = int(tx + rnd.gauss(0, 14) - leaf.width / 2)
        py = int(ty + rnd.gauss(0, 14) - leaf.height / 2)
        full.alpha_composite(leaf, (max(PAD, min(S - PAD - leaf.width, px)),
                                    max(PAD, min(S - PAD - leaf.height, py))))
    atlas = Image.new("RGBA", (2 * S, S))
    atlas.paste(gutter(full), (0, 0))
    atlas.paste(gutter(bare), (S, 0))
    return atlas


def gutter(img: Image.Image) -> Image.Image:
    """Clears the alpha of a PAD-wide border (twigs reaching the edge end there)."""
    mask = Image.new("L", img.size, 0)
    ImageDraw.Draw(mask).rectangle((PAD, PAD, img.width - PAD - 1, img.height - PAD - 1), fill=255)
    r, g, b, a = img.split()
    return Image.merge("RGBA", (r, g, b, Image.composite(a, mask, mask)))


def conifer(rnd: random.Random) -> Image.Image:
    # Drawn at 2x and downsampled for smooth needles. A drooping spruce spray seen from above.
    big = 2 * S
    img = Image.new("RGBA", (big, big), (40, 62, 30, 0))
    draw = ImageDraw.Draw(img)

    def spray(x, y, ang, length, depth):
        n = int(length / 6)
        for i in range(n):
            t = i / n
            px = x + math.cos(ang) * length * t
            py = y + math.sin(ang) * length * t
            for side in (-1, 1):
                a = ang + side * rnd.uniform(0.7, 1.2)
                nl = rnd.uniform(18, 30) * (1.0 - 0.5 * t)
                g = rnd.uniform(0.6, 1.0)
                draw.line((px, py, px + math.cos(a) * nl, py + math.sin(a) * nl),
                          fill=(int(34 * g), int(64 * g), int(30 * g), 255), width=4)
            if depth > 0 and i % 7 == 3:
                spray(px, py, ang + rnd.choice((-1, 1)) * rnd.uniform(0.5, 0.9), length * 0.45, depth - 1)
        draw.line((x, y, x + math.cos(ang) * length, y + math.sin(ang) * length),
                  fill=(70, 52, 38, 255), width=6)

    spray(big / 2, big * 0.98, -math.pi / 2, big * 0.9, 2)
    return img.resize((S, S), Image.LANCZOS).filter(ImageFilter.SMOOTH)


def main() -> None:
    src, out = Path(sys.argv[1]), Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    broadleaf(src, random.Random(38)).save(out / "crown.png")
    conifer(random.Random(33)).save(out / "conifer.png")


if __name__ == "__main__":
    main()
