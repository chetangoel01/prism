#!/usr/bin/env python3
"""Makes the Google TV app's banner (the picture in the TV's row of apps), its launcher icon and the mark on its Connect
screens from the app's icon, with tv/icon.py's drawing: the three prisms on the night-blue, and on the banner the name
beside them, as Google asks a TV banner to carry it. Needs Pillow and a font file for the name. Run it again after
the icon changes:

    python3 googletv/icon.py /path/to/Inter-SemiBold.otf
"""
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'tv'))
import icon  # noqa: E402  (tv/icon.py)

RES = ROOT / 'googletv/app/src/main/res'


def prisms(width, height, glyph, offset=0):
    """The prisms on the background, `glyph` pixels high, moved `offset` pixels right of the middle."""
    top, bottom = icon.background()
    picture = icon.gradient(width, height, top, bottom).convert('RGBA')
    for name in icon.LAYERS:
        layer = icon.layer(name, width, height, glyph)
        picture.alpha_composite(layer, (offset, 0))
    return picture


def banner(font_path, scale):
    """320 by 180 at xhdpi: the prisms to the left, "Prism" to their right."""
    width, height = 320 * scale, 180 * scale
    picture = prisms(width, height, 92 * scale, offset=-80 * scale)
    font = ImageFont.truetype(font_path, 46 * scale)
    draw = ImageDraw.Draw(picture)
    box = draw.textbbox((0, 0), 'Prism', font=font)
    x = 152 * scale
    y = (height - (box[3] - box[1])) / 2 - box[1]
    draw.text((x, y), 'Prism', font=font, fill=(244, 244, 248))
    return picture.convert('RGB')


def launcher(size):
    """The square launcher icon, for the TV's settings and app lists, with rounded corners."""
    picture = prisms(size, size, round(size * 0.62))
    mask = Image.new('L', (size * 4, size * 4), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size * 4 - 1, size * 4 - 1), radius=size * 4 * 0.2, fill=255)
    picture.putalpha(mask.resize((size, size), Image.LANCZOS))
    return picture


def mark(size):
    """The prisms alone, on nothing, for the Connect screens' heading."""
    picture = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    for name in icon.LAYERS:
        picture.alpha_composite(icon.layer(name, size, size, round(size * 0.86)))
    return picture


def main():
    font_path = sys.argv[1] if len(sys.argv) > 1 else '/usr/share/fonts/opentype/inter/Inter-SemiBold.otf'
    for folder, scale in (('drawable-xhdpi', 1), ('drawable-xxhdpi', 2)):
        (RES / folder).mkdir(parents=True, exist_ok=True)
        banner(font_path, scale).save(RES / folder / 'banner.png')
    for folder, size in (('mipmap-mdpi', 48), ('mipmap-hdpi', 72), ('mipmap-xhdpi', 96), ('mipmap-xxhdpi', 144),
                         ('mipmap-xxxhdpi', 192)):
        (RES / folder).mkdir(parents=True, exist_ok=True)
        launcher(size).save(RES / folder / 'ic_launcher.png')
    (RES / 'drawable-nodpi').mkdir(parents=True, exist_ok=True)
    mark(192).save(RES / 'drawable-nodpi/prism_mark.png')
    print('Wrote the banner and launcher icons into', RES)


if __name__ == '__main__':
    main()
