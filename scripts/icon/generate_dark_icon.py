#!/usr/bin/env python3
"""Generate the LiveStore dark app icon (scheme B: Graphite).

Composition is unchanged from the shipped light icon (measured on
Icon-1024.png): outer background -> LiveContainer rounded-square ring
(bbox 110..913, ~70px stroke) -> inner SideStore tile (bbox 238..785)
-> SS glyph. The glyph mask is extracted from SSAppIcon1024.png (white
on gradient). Scheme B is the Apple dark-icon style chosen by srv:
black/graphite background and ring, dark inner tile, and the SideStore
cyan-to-magenta gradient moved onto the glyph itself.

Renders the 1024 master once and downscales it to every dark size in
Resources/Assets.xcassets/AppIcon.appiconset/. Light icons are never
touched. Requires Pillow.

Usage: python3 scripts/icon/generate_dark_icon.py
"""
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT / "Resources/Assets.xcassets"
APPICONSET = ASSETS / "AppIcon.appiconset"
SS = 4  # supersampling factor for masks
SIZES = (40, 58, 60, 80, 87, 120, 180, 1024)

# Scheme B · Graphite (final; selected from the A/B/C dark previews).
SCHEME = dict(
    bg=("#000000", "#1C1C1E"),
    ring=("#636366", "#3A3A3C"),
    tile=("#232326", "#1A1A1C", "#161618", "#101012"),  # TL TR BL BR
    glyph=("#00D5F5", "#E000F9", "#019EEF", "#A001ED"),  # TL TR BL BR
)


def hx(s):
    return tuple(int(s[i:i + 2], 16) for i in (1, 3, 5))


def lerp(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def vgrad(size, top, bottom):
    w, h = size
    img = Image.new("RGB", (1, h))
    for y in range(h):
        img.putpixel((0, y), lerp(top, bottom, y / max(h - 1, 1)))
    return img.resize((w, h))


def bilinear(size, tl, tr, bl, br):
    w, h = size
    small = Image.new("RGB", (64, 64))
    for y in range(64):
        for x in range(64):
            u, v = x / 63, y / 63
            small.putpixel((x, y), lerp(lerp(tl, tr, u), lerp(bl, br, u), v))
    return small.resize((w, h), Image.BICUBIC)


def rounded_mask(size, box, radius):
    m = Image.new("L", (size * SS, size * SS), 0)
    d = ImageDraw.Draw(m)
    d.rounded_rectangle([c * SS for c in box], radius=radius * SS, fill=255)
    return m.resize((size, size), Image.LANCZOS)


def glyph_mask(tile):
    """White SS glyph alpha, extracted from the original SS icon."""
    ss = Image.open(ASSETS / "SSAppIcon.imageset/SSAppIcon1024.png").convert("RGB")
    ss = ss.resize((tile, tile), Image.LANCZOS)
    px = ss.load()
    mask = Image.new("L", (tile, tile), 0)
    mp = mask.load()
    for y in range(tile):
        for x in range(tile):
            r, g, b = px[x, y]
            # white glyph: bright and unsaturated; gradient is saturated
            sat = max(r, g, b) - min(r, g, b)
            a = max(0, min(255, int((90 - sat) / 90 * 255))) if min(r, g, b) > 150 else 0
            mp[x, y] = a
    return mask


def render_icon(scheme=SCHEME, size=1024):
    s = size / 1024
    img = vgrad((size, size), hx(scheme["bg"][0]), hx(scheme["bg"][1])).convert("RGBA")
    # LC ring: outer bbox 110..913 r~190, inner edge 180..843 r~125
    ring_mask = rounded_mask(size, [110 * s, 110 * s, 914 * s, 914 * s], 190 * s)
    inner_cut = rounded_mask(size, [180 * s, 180 * s, 844 * s, 844 * s], 125 * s)
    # subtract inner cut
    rm, cm = ring_mask.load(), inner_cut.load()
    for y in range(size):
        for x in range(size):
            rm[x, y] = max(0, rm[x, y] - cm[x, y])
    ring = vgrad((size, size), hx(scheme["ring"][0]), hx(scheme["ring"][1]))
    img.paste(ring, (0, 0), ring_mask)
    # SS tile 238..785, radius ~70
    tile_box = [round(238 * s), round(238 * s), round(786 * s), round(786 * s)]
    tw = tile_box[2] - tile_box[0]
    tile = bilinear((tw, tw), *[hx(c) for c in scheme["tile"]])
    tile_mask = rounded_mask(size, tile_box, 70 * s)
    img.paste(tile, (tile_box[0], tile_box[1]),
              tile_mask.crop((tile_box[0], tile_box[1], tile_box[2], tile_box[3])))
    # glyph carries the SS gradient
    gm = glyph_mask(tw)
    glyph = bilinear((tw, tw), *[hx(c) for c in scheme["glyph"]])
    img.paste(glyph, (tile_box[0], tile_box[1]), gm)
    return img.convert("RGB")


def main():
    master = render_icon()
    for size in SIZES:
        icon = master if size == 1024 else master.resize((size, size), Image.LANCZOS)
        path = APPICONSET / f"Icon-{size}-dark.png"
        icon.save(path)
        print("wrote", path.relative_to(ROOT), f"{size}x{size}")


if __name__ == "__main__":
    main()
