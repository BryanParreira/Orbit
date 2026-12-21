#!/usr/bin/env python3
"""Generates Hodor's original gate artwork (logo, wallpaper, boot frames).
Usage: python3 -I make_art.py <output-dir>
The art is drawn in code so it stays original, small and easy to restyle."""
import math, os, sys
from PIL import Image, ImageDraw, ImageFilter

STONE_DARK = (14, 16, 21)
STONE = (38, 41, 49)
STONE_LIGHT = (62, 66, 77)
IRON = (28, 31, 38)
IRON_HI = (84, 90, 104)
WOOD = (58, 38, 26)
WOOD_HI = (86, 57, 38)
GLOW = (255, 179, 71)
EMBER = (255, 124, 31)

def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))

def gate(size, openness, bg=True, glow=True):
    """Square gate scene. openness 0 = closed, 1 = fully open."""
    S = size * 2  # supersample
    img = Image.new("RGBA", (S, S), STONE_DARK + (255,) if bg else (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    cx = S // 2
    # stone wall block
    if bg:
        d.rectangle([0, int(S * 0.12), S, S], fill=STONE)
    # arch opening
    aw = int(S * 0.56)           # arch width
    top = int(S * 0.20)          # arch crown
    base = int(S * 0.90)         # ground
    r = aw // 2
    def arch(pad, fill):
        x0, x1 = cx - r - pad, cx + r + pad
        d.rectangle([x0, top + r, x1, base], fill=fill)
        d.pieslice([x0, top - pad, x1, top + 2 * r + pad], 180, 360, fill=fill)
    arch(int(S * 0.04), STONE_LIGHT)   # outer stone ring
    arch(int(S * 0.02), STONE_DARK)    # inner shadow
    # light behind the doors
    light = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ld = ImageDraw.Draw(light)
    k = openness
    inner = lerp(STONE_DARK, GLOW, min(1, k * 1.2))
    x0, x1 = cx - r, cx + r
    ld.rectangle([x0, top + r, x1, base], fill=inner + (255,))
    ld.pieslice([x0, top, x1, top + 2 * r], 180, 360, fill=inner + (255,))
    if k > 0.05:
        # floor path of light
        ld.polygon([(cx - r * 0.25, base - 4), (cx + r * 0.25, base - 4), (cx + r * 0.9, base), (cx - r * 0.9, base)], fill=GLOW + (200,))
    img.alpha_composite(light)
    # doors: each swings away, narrowing like perspective
    door_w = r * (1 - 0.82 * k)
    def door(side):
        x_edge = cx + side * r          # hinge side
        x_in = x_edge - side * door_w   # free edge
        xa, xb = sorted([x_edge, x_in])
        pts_top = top + r
        dd = ImageDraw.Draw(img)
        def arch_y(x):
            dx = min(abs(x - cx), r)
            return top + r - math.sqrt(max(r * r - dx * dx, 0))
        steps = 24
        xs = [xa + (xb - xa) * i / steps for i in range(steps + 1)]
        poly = [(x, arch_y(x)) for x in xs] + [(xb, base), (xa, base)]
        dd.polygon(poly, fill=WOOD)
        # planks
        planks = 5
        for i in range(1, planks):
            x = xa + (xb - xa) * i / planks
            dd.line([x, pts_top, x, base], fill=WOOD_HI if i % 2 else (40, 26, 18), width=max(1, S // 400))
        # iron bands
        for yf in (0.18, 0.5, 0.82):
            y = pts_top + (base - pts_top) * yf
            dd.rectangle([xa, y - S * 0.012, xb, y + S * 0.012], fill=IRON)
            dd.line([xa, y - S * 0.012, xb, y - S * 0.012], fill=IRON_HI, width=max(1, S // 500))
            for i in range(1, planks):
                x = xa + (xb - xa) * i / planks
                rr = S * 0.006
                dd.ellipse([x - rr, y - rr, x + rr, y + rr], fill=IRON_HI)
    # clip doors to arch shape
    doors = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    saved = d
    tmp = img
    img = doors
    d = ImageDraw.Draw(img)
    door(-1); door(1)
    mask = Image.new("L", (S, S), 0)
    md = ImageDraw.Draw(mask)
    md.rectangle([x0, top + r, x1, base], fill=255)
    md.pieslice([x0, top, x1, top + 2 * r], 180, 360, fill=255)
    doors.putalpha(Image.composite(doors.split()[3], Image.new("L", (S, S), 0), mask))
    img = tmp
    img.alpha_composite(doors)
    d = ImageDraw.Draw(img)
    # keystone and battlement
    d.polygon([(cx - S*0.03, top - S*0.045), (cx + S*0.03, top - S*0.045), (cx + S*0.022, top + S*0.01), (cx - S*0.022, top + S*0.01)], fill=STONE_LIGHT)
    if bg:
        for i in range(-4, 5):
            x = cx + i * S * 0.075
            d.rectangle([x - S*0.025, S*0.07, x + S*0.025, S*0.13], fill=STONE)
    # torches
    for side in (-1, 1):
        tx = cx + side * (r + S * 0.12)
        ty = int(S * 0.52)
        d.rectangle([tx - S*0.006, ty, tx + S*0.006, ty + S*0.1], fill=IRON)
        d.polygon([(tx - S*0.014, ty), (tx + S*0.014, ty), (tx, ty - S*0.05)], fill=lerp(EMBER, GLOW, 0.5))
    if glow:
        halo = Image.new("RGBA", (S, S), (0, 0, 0, 0))
        hd = ImageDraw.Draw(halo)
        for side in (-1, 1):
            tx = cx + side * (r + S * 0.12)
            ty = int(S * 0.5)
            hd.ellipse([tx - S*0.14, ty - S*0.14, tx + S*0.14, ty + S*0.14], fill=EMBER + (90,))
        if k > 0.05:
            hd.ellipse([cx - r, base - r, cx + r, base + r * 0.2], fill=GLOW + (int(70 * k),))
        halo = halo.filter(ImageFilter.GaussianBlur(S // 40))
        img.alpha_composite(halo)
    return img.resize((size, size), Image.LANCZOS)

def wallpaper(w, h, path):
    base = Image.new("RGBA", (w, h), STONE_DARK + (255,))
    g = gate(h, 0.35, bg=False, glow=False)
    # soft vertical gradient behind
    grad = Image.new("RGBA", (w, h))
    gd = ImageDraw.Draw(grad)
    for y in range(h):
        gd.line([0, y, w, y], fill=lerp((10, 11, 15), (30, 24, 22), y / h) + (255,))
    base.alpha_composite(grad)
    base.alpha_composite(g, ((w - h) // 2, 0))
    halo = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    hd = ImageDraw.Draw(halo)
    cx, R = w // 2, int(h * 0.28)
    for side in (-1, 1):
        tx, ty = cx + side * int(h * 0.40), int(h * 0.52)
        hd.ellipse([tx - R, ty - R, tx + R, ty + R], fill=EMBER + (85,))
    hd.ellipse([cx - int(h * 0.3), int(h * 0.75), cx + int(h * 0.3), int(h * 1.05)], fill=GLOW + (60,))
    base.alpha_composite(halo.filter(ImageFilter.GaussianBlur(h // 14)))
    base.convert("RGB").save(path)

def main(out):
    os.makedirs(out, exist_ok=True)
    gate(512, 0.0, bg=False).save(os.path.join(out, "logo.png"))
    gate(512, 1.0, bg=False).save(os.path.join(out, "logo-open.png"))
    wallpaper(2560, 1440, os.path.join(out, "wallpaper.png"))
    gate(1024, 0.0).save(os.path.join(out, "welcome.png"))
    frames = os.path.join(out, "plymouth")
    os.makedirs(frames, exist_ok=True)
    n = 24
    for i in range(n):
        t = i / (n - 1)
        eased = t * t * (3 - 2 * t)
        gate(384, eased).save(os.path.join(frames, "gate-%02d.png" % i))
    print("wrote", out)

if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "out")
