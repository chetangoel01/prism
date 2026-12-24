#!/usr/bin/env python3
"""Makes the LG TV app's icons and the mark on its Connect screens from the app's icon, with tv/icon.py's drawing as
googletv/icon.py uses it: the three prisms on the night-blue, from edge to edge, as LG's launcher puts each app's icon on
a tile of its own (appinfo.json's iconColor, the night-blue's top). Needs Pillow. Run it again after the icon changes:

    python3 webos/icon.py
"""
import importlib.util
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'tv'))
import icon as drawing  # noqa: E402  (tv/icon.py)

# googletv/icon.py, under a name of its own, as it imports tv/icon.py as `icon`.
spec = importlib.util.spec_from_file_location('googletv_icon', ROOT / 'googletv/icon.py')
google = importlib.util.module_from_spec(spec)
spec.loader.exec_module(google)

APP = ROOT / 'webos/app'


def main():
    google.prisms(80, 80, 50).convert('RGB').save(APP / 'icon.png')
    google.prisms(130, 130, 82).convert('RGB').save(APP / 'largeIcon.png')
    google.mark(192).save(APP / 'mark.png')
    top, _ = drawing.background()
    print('Wrote icon.png, largeIcon.png and mark.png into', APP, '; the tile colour is', '#%02x%02x%02x' % tuple(top[:3]))


if __name__ == '__main__':
    main()
