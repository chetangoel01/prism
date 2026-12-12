#!/usr/bin/env python3
"""Stands in for Jellyfin's ffmpeg in tests/away.py: reads the arguments the helper gives an away stream's encoder and
writes what the real one would, in the same way: init.mp4, then each piece from -start_number on, under a .tmp name
until it is whole. Each piece says which it is and where this run started. FAKE_ENCODER_LOG gets a line for each run,
FAKE_ENCODER_DELAY is the seconds a piece takes, FAKE_ENCODER_LAST the last piece of the title."""
import os
from pathlib import Path
import sys
import time

args = sys.argv[1:]


def value(name):
    return args[args.index(name) + 1]


start, first = float(value('-ss')), int(value('-start_number'))
pieces = value('-hls_segment_filename')
folder = Path(args[-1]).parent
with open(os.environ['FAKE_ENCODER_LOG'], 'a') as log:
    log.write(f'{folder.name} {first} {start:.3f} {value("-b:v")} {value("-profile:v:0")}\n')
delay, last = float(os.environ.get('FAKE_ENCODER_DELAY', '0.05')), int(os.environ.get('FAKE_ENCODER_LAST', '100000'))
time.sleep(delay)
(folder / 'init.mp4').write_bytes(b'init ' + value('-profile:v:0').encode())
for piece in range(first, last + 1):
    path = Path(pieces.replace('%d', str(piece)))
    path.with_name(path.name + '.tmp').write_bytes(f'piece {piece} from {first}'.encode())
    os.replace(path.with_name(path.name + '.tmp'), path)
    time.sleep(delay)
