#!/usr/bin/env python3
"""Makes the Apple TV's app icon and Top Shelf pictures from the app's icon (AppIcon.icon), into
tv/PrismTV/Assets.xcassets. tvOS wants its icon as layers the remote's touch tilts apart, at 400x240 and 1280x768, which
Icon Composer's square icon doesn't give, so this draws the same three prisms on the same night-blue as layers of their
own: the background, then the violet, rose and amber prisms, front-most last. Needs Pillow. Run it again after the
icon changes:

    python3 tv/icon.py
"""
import json
import math
import re
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
ICON = ROOT / 'AppIcon.icon'
OUT = ROOT / 'tv/PrismTV/Assets.xcassets'
BRAND = OUT / 'App Icon & Top Shelf Image.brandassets'
INFO = {'info': {'author': 'xcode', 'version': 1}}
LAYERS = ('violet', 'rose', 'amber')     # Back to front.
SUPER = 4     # Drawn this many times larger, then scaled down, for smooth edges.


def arc_points(x1, y1, x2, y2, r, large, sweep):
    """The points along an SVG arc from (x1, y1) to (x2, y2), from the spec's centre parametrisation."""
    dx, dy = (x1 - x2) / 2, (y1 - y2) / 2
    d2 = dx * dx + dy * dy
    r = max(r, math.sqrt(d2))
    coef = math.sqrt(max(r * r * r * r - r * r * d2, 0) / (r * r * d2)) * (1 if large != sweep else -1)
    cx, cy = coef * dy + (x1 + x2) / 2, -coef * dx + (y1 + y2) / 2
    start = math.atan2(y1 - cy, x1 - cx)
    end = math.atan2(y2 - cy, x2 - cx)
    delta = end - start
    if sweep and delta < 0:
        delta += 2 * math.pi
    if not sweep and delta > 0:
        delta -= 2 * math.pi
    steps = 24
    return [(cx + r * math.cos(start + delta * i / steps), cy + r * math.sin(start + delta * i / steps)) for i in range(1, steps + 1)]


def outline(svg):
    """The prism's outline in the icon's 1024-point square: moves, lines and arcs, as AppIcon.icon draws it."""
    path = re.search(r' d="([^"]+)"', svg).group(1)
    tokens = re.findall(r'[MLAZ]|-?[\d.]+', path)
    points, i = [], 0
    while i < len(tokens):
        command = tokens[i]
        if command in ('M', 'L'):
            points.append((float(tokens[i + 1]), float(tokens[i + 2])))
            i += 3
        elif command == 'A':
            r, _, _, large, sweep, x, y = (float(t) for t in tokens[i + 1:i + 8])
            points += arc_points(*points[-1], x, y, r, int(large), int(sweep))
            i += 8
        else:
            i += 1
    return points


def prism(name):
    svg = (ICON / 'Assets' / f'{name}.svg').read_text()
    colour = re.search(r'fill="#([0-9A-Fa-f]{6})"', svg).group(1)
    return outline(svg), tuple(int(colour[k:k + 2], 16) for k in (0, 2, 4))


def background():
    """The icon's dark fill: a night-blue gradient, top to bottom."""
    fills = json.loads((ICON / 'icon.json').read_text())['fill-specializations']
    dark = next(f for f in fills if f.get('appearance') == 'dark')['value']['linear-gradient']
    return [tuple(round(float(v) * 255) for v in c.split(':')[1].split(',')[:3]) for c in dark]


def gradient(width, height, top, bottom):
    image = Image.new('RGB', (width, height))
    draw = ImageDraw.Draw(image)
    for y in range(height):
        t = y / max(height - 1, 1)
        draw.line([(0, y), (width, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    return image


def layer(name, width, height, glyph):
    """One prism, transparent around it, the glyph `glyph` pixels high in the middle of the picture."""
    points, colour = prism(name)
    scale = glyph / 532 * SUPER     # The three prisms together are about 532 points high in the icon.
    image = Image.new('RGBA', (width * SUPER, height * SUPER), (0, 0, 0, 0))
    # The middle of the three prisms together, in the icon's points.
    middle = (508, 490)
    shifted = [((x - middle[0]) * scale + width * SUPER / 2, (y - middle[1]) * scale + height * SUPER / 2) for x, y in points]
    ImageDraw.Draw(image).polygon(shifted, fill=colour + (232,))
    return image.resize((width, height), Image.LANCZOS)


def write(folder, contents):
    folder.mkdir(parents=True, exist_ok=True)
    (folder / 'Contents.json').write_text(json.dumps(contents, indent=2) + '\n')


def imagestack(name, sizes, glyph):
    """An icon as layers: Back, then a prism each. `sizes` are (scale, width, height)."""
    stack = BRAND / f'{name}.imagestack'
    top, bottom = background()
    layers = ['Back'] + [n.title() for n in LAYERS]
    for layer_name in layers:
        images = []
        for scale, width, height in sizes:
            filename = f'{layer_name.lower()}{"" if scale == 1 else f"@{scale}x"}.png'
            folder = stack / f'{layer_name}.imagestacklayer' / 'Content.imageset'
            folder.mkdir(parents=True, exist_ok=True)
            picture = (gradient(width, height, top, bottom) if layer_name == 'Back'
                       else layer(layer_name.lower(), width, height, glyph * scale))
            picture.save(folder / filename)
            images.append({'filename': filename, 'idiom': 'tv', 'scale': f'{scale}x'})
        write(stack / f'{layer_name}.imagestacklayer' / 'Content.imageset', {'images': images} | INFO)
        write(stack / f'{layer_name}.imagestacklayer', INFO)
    write(stack, {'layers': [{'filename': f'{n}.imagestacklayer'} for n in reversed(layers)]} | INFO)


def imageset(name, sizes, glyph):
    """A flat picture: the prisms on the background, for the Top Shelf."""
    folder = BRAND / f'{name}.imageset'
    folder.mkdir(parents=True, exist_ok=True)
    top, bottom = background()
    images = []
    for scale, width, height in sizes:
        picture = gradient(width, height, top, bottom).convert('RGBA')
        for prism_name in LAYERS:
            picture.alpha_composite(layer(prism_name, width, height, glyph * scale))
        filename = f'{name.lower().replace(" ", "-")}{"" if scale == 1 else f"@{scale}x"}.png'
        picture.convert('RGB').save(folder / filename)
        images.append({'filename': filename, 'idiom': 'tv', 'scale': f'{scale}x'})
    write(folder, {'images': images} | INFO)


def main():
    write(OUT, INFO)
    imagestack('App Icon', [(1, 400, 240), (2, 400 * 2, 240 * 2)], 150)
    imagestack('App Icon - App Store', [(1, 1280, 768)], 480)
    imageset('Top Shelf Image', [(1, 1920, 720), (2, 3840, 1440)], 360)
    imageset('Top Shelf Image Wide', [(1, 2320, 720), (2, 4640, 1440)], 360)
    write(BRAND, {'assets': [
        {'filename': 'App Icon - App Store.imagestack', 'idiom': 'tv', 'role': 'primary-app-icon', 'size': '1280x768'},
        {'filename': 'App Icon.imagestack', 'idiom': 'tv', 'role': 'primary-app-icon', 'size': '400x240'},
        {'filename': 'Top Shelf Image Wide.imageset', 'idiom': 'tv', 'role': 'top-shelf-image-wide', 'size': '2320x720'},
        {'filename': 'Top Shelf Image.imageset', 'idiom': 'tv', 'role': 'top-shelf-image', 'size': '1920x720'},
    ]} | INFO)


if __name__ == '__main__':
    main()
