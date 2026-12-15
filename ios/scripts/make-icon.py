#!/usr/bin/env python3
"""Draws the Lancetta icon: a compass that is also a speedometer.

  * Outer bezel: a compass ring with degree ticks and N E S W; N in red.
  * Inside it, the speed gauge: a 270° arc in the Dynamic Island's cool-to-hot colours
    (cyan, green, yellow, orange, red, magenta), its gap at the bottom where S sits.
  * Beneath: a faint compass rose.
  * The needle is a compass needle (red tip, pale tail) pointing north-east, which on
    the gauge is two-thirds of the way up: a bearing and a speed at the same time.

Writes the iOS app icon, the paywall image and the web app icons.
    pip install pillow numpy
    python3 scripts/make-icon.py
"""
import colorsys
import math
import os

import numpy as np
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
IOS = os.path.join(HERE, "..")
WEB = os.path.join(HERE, "..", "..", "icons")

RED = (232, 37, 26)
# Same hue stops as IslandColor in Shared/IslandViews.swift (fraction of the gauge → hue).
STOPS = [(0.0, 0.53), (0.3, 0.36), (0.55, 0.15), (0.75, 0.08), (0.9, 0.0), (1.0, -0.09)]

FONT_PATHS = [
    "/System/Library/Fonts/SFNSRounded.ttf",
    "/usr/share/fonts/opentype/inter/InterDisplay-Bold.otf",
    "/usr/share/fonts/opentype/inter/Inter-Bold.otf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
]


def font(size):
    for p in FONT_PATHS:
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()


def gauge_rgb(f):
    for (fa, ha), (fb, hb) in zip(STOPS, STOPS[1:]):
        if f <= fb:
            h = ha + (hb - ha) * (f - fa) / (fb - fa)
            break
    else:
        h = STOPS[-1][1]
    r, g, b = colorsys.hsv_to_rgb(h % 1, 0.85, 1)
    return int(r * 255), int(g * 255), int(b * 255)


def pt(c, r, deg):
    """Point at radius r, compass bearing deg (0 = up, clockwise)."""
    a = math.radians(deg)
    return c + r * math.sin(a), c - r * math.cos(a)


def draw_icon(size, content=1.0):
    """content < 1 shrinks the dial inside the square (for maskable icons)."""
    S = size * 4  # supersample
    c = S / 2
    k = S * content  # scale for the dial

    # Background: dark radial vignette.
    y, x = np.mgrid[0:S, 0:S]
    d = np.sqrt((x - c) ** 2 + (y - c) ** 2) / (S * 0.72)
    inner, outer = np.array([34, 41, 48]), np.array([9, 11, 14])
    t = np.clip(d, 0, 1)[..., None]
    bg = (inner * (1 - t) + outer * t).astype(np.uint8)
    im = Image.fromarray(bg, "RGB")
    dr = ImageDraw.Draw(im)

    # Bezel ring.
    rb_out, rb_in = 0.455 * k, 0.375 * k
    dr.ellipse([c - rb_out, c - rb_out, c + rb_out, c + rb_out], fill=(20, 24, 28))
    dr.ellipse([c - rb_in, c - rb_in, c + rb_in, c + rb_in], fill=(13, 15, 17))
    rim = max(2, int(0.006 * k))
    dr.ellipse([c - rb_out, c - rb_out, c + rb_out, c + rb_out], outline=(70, 79, 88), width=rim)
    dr.ellipse([c - rb_in, c - rb_in, c + rb_in, c + rb_in], outline=(46, 52, 58), width=rim)

    # Degree ticks every 5°, longer every 30°, none where the letters go.
    for deg in range(0, 360, 5):
        if deg % 90 == 0:
            continue
        major = deg % 30 == 0
        r1 = rb_out - 0.012 * k
        r2 = r1 - (0.034 if major else 0.018) * k
        w = int((0.0085 if major else 0.005) * k)
        dr.line([pt(c, r1, deg), pt(c, r2, deg)], fill=(150, 160, 170) if major else (95, 104, 113), width=w)

    # Cardinal letters in the bezel.
    f = font(int(0.068 * k))
    for deg, letter, colour in [(0, "N", RED), (90, "E", (200, 207, 214)),
                                (180, "S", (200, 207, 214)), (270, "W", (200, 207, 214))]:
        x0, y0 = pt(c, (rb_out + rb_in) / 2, deg)
        dr.text((x0, y0), letter, font=f, fill=colour, anchor="mm")

    # Compass rose underneath: four long points, four short, two-tone faces.
    def star_point(bearing, length, half_width, light, dark):
        tip = pt(c, length, bearing)
        left = pt(c, half_width, bearing - 90)
        right = pt(c, half_width, bearing + 90)
        dr.polygon([(c, c), left, tip], fill=light)
        dr.polygon([(c, c), tip, right], fill=dark)

    for b in (45, 135, 225, 315):
        star_point(b, 0.19 * k, 0.03 * k, (40, 46, 52), (30, 35, 40))
    for b in (0, 90, 180, 270):
        star_point(b, 0.30 * k, 0.045 * k, (52, 59, 66), (37, 42, 48))

    # The speed gauge: 270° from bearing 225 (SW) clockwise through N to 135 (SE).
    rg = 0.325 * k
    wg = int(0.042 * k)
    steps = 540
    for i in range(steps):
        f0 = i / steps
        bearing = 225 + 270 * f0
        a0 = bearing - 90 - 0.45  # PIL angles: 0 = 3 o'clock, clockwise
        dr.arc([c - rg, c - rg, c + rg, c + rg], a0, a0 + 270 / steps + 0.9, fill=gauge_rgb(f0), width=wg)
    # Round caps at both ends.
    for f0, bearing in ((0.0, 225), (1.0, 135)):
        x0, y0 = pt(c, rg - wg / 2, bearing)
        rr = wg / 2
        dr.ellipse([x0 - rr, y0 - rr, x0 + rr, y0 + rr], fill=gauge_rgb(f0))

    # Speed ticks just inside the gauge.
    for i in range(11):
        bearing = 225 + 27 * i
        r1 = rg - wg - 0.018 * k
        r2 = r1 - (0.03 if i % 5 == 0 else 0.018) * k
        dr.line([pt(c, r1, bearing), pt(c, r2, bearing)], fill=(225, 230, 235), width=int(0.007 * k))

    # The needle: north-east, two-thirds up the gauge. Split faces for a bit of depth.
    nb = 45
    tip, tail = pt(c, 0.30 * k, nb), pt(c, 0.21 * k, nb + 180)
    hw = 0.036 * k
    left, right = pt(c, hw, nb - 90), pt(c, hw, nb + 90)
    shadow = 0.012 * k
    sh = lambda p: (p[0] + shadow, p[1] + shadow)
    dr.polygon([sh(tip), sh(left), sh(tail), sh(right)], fill=(5, 6, 8))
    dr.polygon([(c, c), left, tip], fill=(255, 72, 58))
    dr.polygon([(c, c), tip, right], fill=(186, 26, 18))
    dr.polygon([(c, c), right, tail], fill=(172, 181, 190))
    dr.polygon([(c, c), tail, left], fill=(236, 240, 243))

    # Hub.
    for r, colour in ((0.058, (13, 15, 17)), (0.046, (242, 244, 245)), (0.022, (13, 15, 17))):
        rr = r * k
        dr.ellipse([c - rr, c - rr, c + rr, c + rr], fill=colour)

    return im.resize((size, size), Image.LANCZOS)


def save(img, path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save(path)
    print("wrote", os.path.relpath(path, os.path.join(HERE, "..", "..")))


if __name__ == "__main__":
    big = draw_icon(1024)
    save(big, os.path.join(IOS, "Speedo/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"))
    save(big.resize((256, 256), Image.LANCZOS),
         os.path.join(IOS, "Speedo/Assets.xcassets/PaywallIcon.imageset/PaywallIcon.png"))
    save(draw_icon(180), os.path.join(WEB, "apple-touch-icon.png"))
    save(draw_icon(192), os.path.join(WEB, "icon-192.png"))
    save(big.resize((512, 512), Image.LANCZOS), os.path.join(WEB, "icon-512.png"))
    # Maskable: Android may crop to a circle, so keep the dial inside the safe zone.
    save(draw_icon(512, content=0.82), os.path.join(WEB, "icon-maskable-512.png"))
