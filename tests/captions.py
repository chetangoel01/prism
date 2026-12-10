#!/usr/bin/env python3
"""The Mac app with captions set to Always On, on the stand-in: what is on the picture with a stream's text subtitles
and a seek, after a quality step, with subtitles burned in, with none, with On picked in Apple's own Subtitles menu (in a
title with English text, and in one without), and with a download; and a stream's subtitles that still load after a
dropped call. Into results/captions/.

    tests/captions.py               every case
    tests/captions.py text burned   the cases whose names contain these words
    MEDIA_MANAGER_APP=<another build>/Prism.app MEDIA_MANAGER_SHOTS=results/captions-before tests/captions.py text

The app runs as a copy with a bundle ID of its own (the app's, with .captions after it), so the captions setting for
it (Accessibility → Captions, per app: Always On) touches no other app. The setting and the copy's own preferences are
removed at the end. The stand-in streams its test pattern with English speech over it (made with `say`), so what macOS
makes from the sound ("Transcribed") shows on the picture wherever the system draws it. Each case is one launch of the
copy, its window on screen for about 20 seconds; the download case downloads first, in a launch of its own.

checks.txt says what passed. For each case, <case>.png is the window 18 seconds in, and <case>.txt what the app printed
of the picture (Player.captions) 6, 12 and 18 seconds in, the stand-in's calls and the app's subtitles log. Nothing on
the picture may be doubled: Transcribed drawn by the system while the app draws its own, or anything over burned-in
subtitles. Run it on a Mac after ./build.sh. Nothing real changes.
"""
import json
import os
import plistlib
import queue
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parent.parent
APP = Path(os.environ.get('MEDIA_MANAGER_APP', ROOT / 'build/Prism.app'))
OUT = Path(os.environ.get('MEDIA_MANAGER_SHOTS', ROOT / 'results/captions'))
STAND_IN = ROOT / 'tests/fixture/stand-in.py'
if not (APP / 'Contents/Info.plist').exists():
    sys.exit('Build first: ./build.sh')
# The copy's own bundle id, after the app's, which the build gave it from Signing.xcconfig.
BUNDLE = plistlib.loads((APP / 'Contents/Info.plist').read_bytes())['CFBundleIdentifier'] + '.captions'
CAPTIONS = ('com.apple.mediaaccessibility.public', 'MACaptionDisplayTypeForBundleID-' + BUNDLE)
MOVIE = 'play:movie:961'     # The stand-in's first English subtitles are text (index 2), its third burned in (4).
TIMES = (6, 12, 18)
PICK_ON = 'hover:0.5 press:picture:show_legible_media_selection_menu keys:down,return'     # On, in Apple's Subtitles menu.
SPOKEN = ('Somebody has to say something. We are twelve men in a hot room, and we have to decide what happened that '
          'night. Nobody saw the boy do it. Let us go over it once more, slowly, from the start.')
ONE_SET = {'transcribed': 'true', 'hidden': 'true', 'drawn': 'eng', 'line': 'true', 'burned': '-1'}
# name: (the words the app is opened with, what the readouts 12 and 18 seconds in say, the stand-in's <state>-drop)
CASES = {
    'text': (f'{MOVIE} subtitles:1 seek:60', ONE_SET, ''),     # It starts 5 minutes in.
    'quality': (f'{MOVIE} subtitles:1 quality:low', ONE_SET, ''),
    'burned': (f'{MOVIE} subtitles:3', {'menu': 'off', 'drawn': 'off', 'burned': '4'}, ''),
    'none': (MOVIE, {'menu': 'off', 'drawn': 'off', 'burned': '-1'}, ''),
    'picked': (f'{MOVIE} {PICK_ON}', ONE_SET, ''),
    # All Quiet on the Western Front has no English text (tracks.json): what macOS makes from the sound shows, alone.
    'transcribed': (f'play:movie:143 {PICK_ON}', {'transcribed': 'true', 'hidden': 'false', 'drawn': 'off', 'burned': '-1'}, ''),
    # Its subtitles are packed into its file by now: Apple's menu lists them.
    'download': (f'{MOVIE} subtitles:1', {**ONE_SET, 'menu': 'English', 'transcribed': 'false'}, ''),
    'dropped': (f'{MOVIE} subtitles:1', ONE_SET, 'subtitles ping'),
}


def defaults(*arguments):
    return subprocess.run(['/usr/bin/defaults', *arguments], capture_output=True, text=True)


def idle():
    """Seconds since anyone touched this Mac's keyboard or pointer."""
    out = subprocess.run(['/usr/sbin/ioreg', '-c', 'IOHIDSystem'], capture_output=True, text=True).stdout
    return next((int(line.split()[-1]) / 1e9 for line in out.splitlines() if 'HIDIdleTime' in line), 0)


def main():
    names = sys.argv[1:]
    OUT.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix='captions-'))
    results = []

    def check(name, passed, detail=''):
        results.append(('PASS  ' if passed else 'FAIL  ') + name + ('' if passed else f'\n      {detail}'))
        print(results[-1], flush=True)

    # The copy, under its own bundle ID, and the test pattern with speech, where the stand-in makes its media.
    copy = folder / 'Prism Captions.app'
    shutil.copytree(APP, copy, symlinks=True)
    subprocess.run(['/usr/libexec/PlistBuddy', '-c', f'Set :CFBundleIdentifier {BUNDLE}', '-c', 'Set :CFBundleName Prism Captions',
                    copy / 'Contents/Info.plist'], check=True)
    subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', copy], check=True, capture_output=True)
    media = folder / 'tmp/media-manager-fixture-media'
    media.mkdir(parents=True)
    ffmpeg = shutil.which('ffmpeg') or '/opt/homebrew/bin/ffmpeg'
    subprocess.run(['/usr/bin/say', '-o', folder / 'speech.aiff', SPOKEN], check=True)
    subprocess.run([ffmpeg, '-y', '-loglevel', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=1280x720:rate=30', '-stream_loop', '-1',
                    '-i', folder / 'speech.aiff', '-map', '0:v', '-map', '1:a', '-c:v', 'libx264', '-preset', 'ultrafast',
                    '-pix_fmt', 'yuv420p', '-b:v', '600k', '-c:a', 'aac', '-b:a', '64k', '-t', '600', '-movflags', '+faststart',
                    media / 'picture.mp4'], check=True, timeout=300)
    shutil.copy(media / 'picture.mp4', media / 'picture-eng.mp4')     # For a title in tracks.json in English.
    defaults('write', *CAPTIONS, '-int', '2')

    def launch(state, words):
        defaults('delete', BUNDLE)     # Each case at Automatic quality, as nothing was picked.
        environment = {**os.environ, 'MEDIA_MANAGER_SSH': str(STAND_IN), 'MEDIA_MANAGER_FIXTURE': 'busy',
                       'MEDIA_MANAGER_FIXTURE_STATE': str(state), 'MEDIA_MANAGER_SCREEN': 'Movies',
                       'MEDIA_MANAGER_STATE': f'{words} size:1280x800 look:dark', 'TMPDIR': str(folder / 'tmp') + '/'}
        return subprocess.Popen([copy / 'Contents/MacOS/MediaManager', '-ApplePersistenceIgnoreState', 'YES'], env=environment,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)

    def quit(app):
        app.kill()
        app.wait()

    try:
        for name, (words, wanted, drop) in CASES.items():
            if names and not any(word in name for word in names):
                continue
            state = folder / name / 'state.json'
            state.parent.mkdir()
            if drop:
                state.with_name('state-drop').write_text(drop)
            if name == 'download':
                index = state.parent / 'media-manager-downloaded/index.json'
                app = launch(state, MOVIE.replace('play:', 'download:'))
                try:
                    end = time.time() + 180
                    while time.time() < end and not (index.exists() and '"subtitles"' in index.read_text()):
                        time.sleep(1)
                finally:
                    quit(app)
                check('download: the movie downloads with its subtitles', index.exists(), 'no index.json')
                calls = state.with_name('state-calls.txt')
                before = len(calls.read_text().splitlines())
            if idle() < 120:
                print(f'waiting for two idle minutes before {name} opens a window', flush=True)
                while idle() < 120:
                    time.sleep(5)
            started = time.strftime('%Y-%m-%d %H:%M:%S')
            app = launch(state, f'{words} captions:{",".join(map(str, TIMES))}')
            readouts, lines = {}, queue.Queue()
            threading.Thread(target=lambda out=app.stdout: [lines.put(line) for line in out], daemon=True).start()
            try:
                lines.get(timeout=30)     # The main window's number, then the player's.
                window = lines.get(timeout=30).strip()
                opened = time.time()
                # A build without the readout (MEDIA_MANAGER_APP, for pictures from before) is photographed by the clock.
                while len(readouts) < len(TIMES) and time.time() < opened + TIMES[-1] + (20 if readouts else 0):
                    try:
                        line = lines.get(timeout=1)
                    except queue.Empty:
                        continue
                    if line.startswith('captions '):
                        second, *fields = line.split()[1:]
                        readouts[int(second)] = dict(field.split('=', 1) for field in fields)
                subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', window, OUT / f'{name}.png'])
                pid = app.pid
            finally:
                quit(app)
            calls = [json.loads(line) for line in state.with_name('state-calls.txt').read_text().splitlines()]
            log = subprocess.run(['/usr/bin/log', 'show', '--start', started, '--style', 'compact', '--predicate',
                                  f'subsystem == "{BUNDLE}" AND processIdentifier == {pid}'],
                                 capture_output=True, text=True).stdout
            (OUT / f'{name}.txt').write_text(
                f'{words}\n\n' + ''.join(f'{second}s {" ".join(f"{k}={v}" for k, v in fields.items())}\n' for second, fields in readouts.items())
                + '\nstand-in calls:\n' + ''.join(f'{c["action"]} {"answered" if c["answered"] else "dropped"}\n' for c in calls
                                                  if c['action'] in ('play', 'subtitles', 'ping'))
                + '\nsubtitles log:\n' + ''.join(line + '\n' for line in log.splitlines()[1:]))

            doubled = [second for second, f in readouts.items()
                       if f.get('transcribed') == 'true' and f.get('hidden') == 'false' and f.get('drawn') != 'off'
                       or f.get('burned', '-1') != '-1' and f.get('menu') != 'off']
            check(f'{name}: read out at {", ".join(map(str, TIMES))} seconds', len(readouts) == len(TIMES), f'only {sorted(readouts)}')
            check(f'{name}: nothing doubled on the picture', not doubled, f'doubled at {doubled}: {readouts}')
            late = {second: f for second, f in readouts.items() if second >= TIMES[1]}
            wrong = {second: {k: f.get(k) for k in wanted if f.get(k) != wanted[k]} for second, f in late.items()}
            check(f'{name}: {" ".join(f"{k}={v}" for k, v in wanted.items())}', late and not any(wrong.values()), wrong)
            plays = [c for c in calls if c['action'] == 'play']
            if name == 'quality':
                check('quality: the quality step started a new stream', len(plays) >= 2, f'{len(plays)} plays')
            if name == 'none':
                check('none: the system turned Transcribed on by itself, and it went back', 'by itself: back to Off' in log,
                      'nothing in the subtitles log')
            if name == 'download':
                check('download: it plays from this Mac', not [c for c in calls[before:] if c['action'] == 'play'], 'a play call')
            if name == 'dropped':
                asked = [c['answered'] for c in calls if c['action'] == 'subtitles']
                check('dropped: a dropped subtitles call is asked again and answered', asked[:2] == [False, True], asked)
                # The ping after the dropped call is dropped too, so the app takes the server for gone: it pings again
                # before it asks again, rather than failing the second ask without sending it.
                after = [f'{c["action"]} {c["answered"]}' for c in calls if c['action'] in ('subtitles', 'ping')]
                after = after[after.index('subtitles False'):]
                check('dropped: with the server taken for gone, it is pinged before the second ask',
                      after[:4] == ['subtitles False', 'ping False', 'ping True', 'subtitles True'], after)
                check('dropped: the failure is logged with its error', 'didn’t load, try 1' in log, 'nothing in the subtitles log')
    finally:
        defaults('delete', *CAPTIONS)
        defaults('delete', BUNDLE)
        (Path.home() / f'Library/Preferences/{BUNDLE}.plist').unlink(missing_ok=True)
        shutil.rmtree(folder, ignore_errors=True)
    check('The captions setting for the copy is removed', defaults('read', *CAPTIONS).returncode != 0, 'still set')
    (OUT / 'checks.txt').write_text('\n'.join(results) + '\n')
    sys.exit(1 if any(r.startswith('FAIL') for r in results) else 0)


if __name__ == '__main__':
    main()
