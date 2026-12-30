#!/usr/bin/env python3
"""Draws S3GM's own PlayStation button pictures (no EA art) into
addon/materials/skate3/glyphs/. Each is a 64x64-unit button laid out like the
Skate 3 disc's Xbox ones (the button centred 24 in from the top left, about
25 across), stored at 256x256 so it stays sharp at 4K.

    python3 tools/make_ps_glyphs.py [font.ttf]

The font is only for the L1/R1/L2/R2/L3/R3/OPTIONS/SHARE pills (DejaVu Sans
Bold by default). Needs Pillow.
"""
import math
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

OUT = Path(__file__).resolve().parent.parent / 'addon/materials/skate3/glyphs'
SIZE = 256           # stored size
SS = 4               # drawn this many times bigger, then shrunk (smooth edges)
UNIT = SIZE * SS / 64  # pixels per canvas unit while drawing
CX = CY = 24 * UNIT  # where the Skate 3 button art centres its button
RADIUS = 12.6 * UNIT

# PlayStation's own symbol colours.
SYMBOLS = {
    'cross': (124, 178, 232),
    'circle': (255, 102, 106),
    'square': (240, 128, 220),
    'triangle': (64, 214, 160),
}
FACE = (28, 30, 36)      # the button
RIM = (222, 226, 232)    # its light rim, as the Xbox art's
SHADOW = (0, 0, 0, 120)


def canvas():
    return Image.new('RGBA', (SIZE * SS, SIZE * SS), (0, 0, 0, 0))


def finish(image, name):
    OUT.mkdir(parents=True, exist_ok=True)
    image.resize((SIZE, SIZE), Image.LANCZOS).save(OUT / f'{name}.png', optimize=True)


def shadow(image, offset=0.9, blur=0.9):
    """A soft drop shadow under everything drawn so far."""
    alpha = image.getchannel('A').filter(ImageFilter.GaussianBlur(blur * UNIT))
    under = Image.new('RGBA', image.size, SHADOW[:3] + (0,))
    under.putalpha(alpha.point(lambda a: a * SHADOW[3] // 255))
    out = Image.new('RGBA', image.size, (0, 0, 0, 0))
    out.alpha_composite(under, (0, round(offset * UNIT)))
    out.alpha_composite(image)
    return out


def symbol(draw, shape, cx, cy, size, width, color):
    """A PlayStation symbol, `size` units from the centre to its edge."""
    s, w = size * UNIT, width * UNIT
    if shape == 'cross':
        for a in (45, 135):
            dx, dy = math.cos(math.radians(a)) * s, math.sin(math.radians(a)) * s
            draw.line([(cx - dx, cy - dy), (cx + dx, cy + dy)], fill=color, width=round(w))
            # round ends
            for px, py in ((cx - dx, cy - dy), (cx + dx, cy + dy)):
                draw.ellipse([px - w / 2, py - w / 2, px + w / 2, py + w / 2], fill=color)
    elif shape == 'circle':
        draw.ellipse([cx - s, cy - s, cx + s, cy + s], outline=color, width=round(w))
    elif shape == 'square':
        k = s * 0.82
        draw.rounded_rectangle([cx - k, cy - k, cx + k, cy + k], radius=w * 0.35, outline=color, width=round(w))
    else:
        # equal sides, centred on its own middle, with mitred corners
        r = s * 1.12
        w *= 0.85
        pts = [(cx + r * math.cos(math.radians(a)), cy + r * 0.12 + r * math.sin(math.radians(a))) for a in (-90, 30, 150)]
        draw.polygon(pts, outline=color, width=round(w))
        draw.line(pts + [pts[0], pts[1]], fill=color, width=round(w), joint='curve')


def face_button(shape):
    image = canvas()
    draw = ImageDraw.Draw(image)
    draw.ellipse([CX - RADIUS, CY - RADIUS, CX + RADIUS, CY + RADIUS], fill=RIM)
    inner = RADIUS - 1.7 * UNIT
    draw.ellipse([CX - inner, CY - inner, CX + inner, CY + inner], fill=FACE)
    symbol(draw, shape, CX, CY, 6.6, 2.0, SYMBOLS[shape])
    finish(shadow(image), f'ps_{shape}')
    # The symbol alone (white, for tinting), for the flat menu looks.
    bare = canvas()
    symbol(ImageDraw.Draw(bare), shape, CX, CY, 8, 2.3, (255, 255, 255))
    finish(bare, f'ps_{shape}_bare')


def pill(text, font_path, name, width_units=None):
    """A white rounded tag with dark lettering, like the disc's LB/RB art."""
    image = canvas()
    draw = ImageDraw.Draw(image)
    h = 18 * UNIT
    font = ImageFont.truetype(font_path, round(12.5 * UNIT))
    tw = draw.textlength(text, font=font)
    w = max(width_units * UNIT if width_units else 0, tw + 9 * UNIT, 30 * UNIT)
    if w > 46 * UNIT:  # long words: smaller type so it stays a button
        font = ImageFont.truetype(font_path, round(12.5 * UNIT * 46 * UNIT / w))
        tw = draw.textlength(text, font=font)
        w = 46 * UNIT
    box = [CX - w / 2, CY - h / 2, CX + w / 2, CY + h / 2]
    draw.rounded_rectangle(box, radius=3.4 * UNIT, fill=(244, 244, 238))
    draw.text((CX, CY + 0.4 * UNIT), text, font=font, fill=(34, 36, 42), anchor='mm')
    finish(shadow(image), name)


def main():
    font = sys.argv[1] if len(sys.argv) > 1 else '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf'
    for shape in SYMBOLS:
        face_button(shape)
    for text in ('L1', 'R1', 'L2', 'R2', 'L3', 'R3'):
        pill(text, font, f'ps_{text.lower()}')
    pill('OPTIONS', font, 'ps_options')
    pill('SHARE', font, 'ps_share')
    print(f'wrote {len(list(OUT.glob("*.png")))} pictures to {OUT}')


if __name__ == '__main__':
    main()
