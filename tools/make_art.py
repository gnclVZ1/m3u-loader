"""Draws the app's artwork for every platform: the TV banner, the Android icons and the Apple icons.

Usage: python3 tools/make_art.py [font file] [face number]
Needs Pillow. The published pictures were set in Avenir Next Condensed, which comes with macOS.
"""
import sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "android/app/src/main/res"
APPLE = ROOT / "apple/Resources"
FONT = sys.argv[1] if len(sys.argv) > 1 else "/System/Library/Fonts/Avenir Next Condensed.ttc"
FACE = int(sys.argv[2]) if len(sys.argv) > 2 else 8
CYAN, PINK, WHITE = (0, 229, 255), (255, 42, 138), (255, 255, 255)


def backdrop(w, h, grid):
    """Dark, cyan in the top left and pink in the bottom right, with a faint grid."""
    a, b, c = (4, 44, 66), (8, 6, 20), (92, 14, 66)
    small = Image.new("RGB", (64, 64))
    for y in range(64):
        for x in range(64):
            t = (x + y) / 126
            p, q, u = (a, b, t * 2) if t < .5 else (b, c, t * 2 - 1)
            small.putpixel((x, y), tuple(int(p[i] + (q[i] - p[i]) * u) for i in range(3)))
    im = small.resize((w, h), Image.BICUBIC).convert("RGBA")
    lines = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(lines)
    for x in range(grid, w, grid):
        d.line([(x, 0), (x, h)], fill=CYAN + (22,), width=max(1, grid // 24))
    for y in range(grid, h, grid):
        d.line([(0, y), (w, y)], fill=CYAN + (22,), width=max(1, grid // 24))
    return Image.alpha_composite(im, lines)


def glyph(d, cx, cy, u, extra=0.0):
    """A playlist: a play mark beside the first line, and two more lines. u is a tenth of its width."""
    w = (1.0 + extra) * u
    left, right = cx - 5 * u, cx + 5 * u
    for i, y in enumerate((cy - 3.1 * u, cy, cy + 3.1 * u)):
        x0 = cx + 0.6 * u if i < 2 else left
        d.rounded_rectangle([x0 - w / 2, y - w / 2, right + w / 2, y + w / 2], radius=w / 2, fill=CYAN + (255,))
    top = cy - 3.7 * u
    d.polygon([(left - extra * u, top - extra * u), (cx - 0.9 * u + extra * u, top + 2.6 * u), (left - extra * u, top + 5.2 * u + extra * u)], fill=PINK + (255,))


def neon(im, cx, cy, u):
    glow = Image.new("RGBA", im.size, (0, 0, 0, 0))
    glyph(ImageDraw.Draw(glow), cx, cy, u, 0.35)
    im = Image.alpha_composite(im, glow.filter(ImageFilter.GaussianBlur(u * 0.9)))
    top = Image.new("RGBA", im.size, (0, 0, 0, 0))
    glyph(ImageDraw.Draw(top), cx, cy, u)
    return Image.alpha_composite(im, top)


def banner():
    s = 4
    im = neon(backdrop(320 * s, 180 * s, 20 * s), 74 * s, 92 * s, 7.6 * s)
    d = ImageDraw.Draw(im)
    for text, size, y, colour in (("M3U", 60, 88, WHITE), ("LOADER", 40, 130, CYAN)):
        f = ImageFont.truetype(FONT, size * s, index=FACE)
        d.text((136 * s + 2 * s, y * s + 2 * s), text, font=f, fill=PINK + (255,), anchor="ls")
        d.text((136 * s, y * s), text, font=f, fill=colour + (255,), anchor="ls")
    out = RES / "drawable-xhdpi/banner.png"
    out.parent.mkdir(parents=True, exist_ok=True)
    im.convert("RGB").resize((320, 180), Image.LANCZOS).save(out, optimize=True)


def square(px):
    return neon(backdrop(px, px, px // 8), px / 2, px / 2 + px * 0.012, px * 0.062)


def rounded(im, radius):
    s = 4
    mask = Image.new("L", (im.width * s, im.height * s), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, im.width * s - 1, im.height * s - 1], radius=radius * s, fill=255)
    im = im.copy()
    im.putalpha(mask.resize(im.size, Image.LANCZOS))
    return im


def icons():
    big = square(1024)
    for name, px in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
        rounded(big, 1024 * 0.22).resize((px, px), Image.LANCZOS).save(RES / f"mipmap-{name}/ic_launcher.png", optimize=True)
    # iPhone and iPad: square, the system rounds it. Mac: rounded, with the usual margin around it.
    ios = APPLE / "Assets.xcassets/AppIcon.appiconset"
    ios.mkdir(parents=True, exist_ok=True)
    big.convert("RGB").save(ios / "icon-ios-1024.png", optimize=True)
    mac = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    mac.paste(rounded(square(824), 186), (100, 100))
    for px in (16, 32, 64, 128, 256, 512, 1024):
        mac.resize((px, px), Image.LANCZOS).save(ios / f"icon-mac-{px}.png", optimize=True)


banner()
icons()
