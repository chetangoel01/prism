#!/opt/homebrew/bin/python3
"""Checks the helper's text subtitles from picture-based ones on this Mac (it needs Xcode's Swift compiler and
Jellyfin's ffmpeg), with no server: it draws a few made-up lines, encodes them as a DVD's VobSub (720x480, in Matroska as
Jellyfin keeps it) and as a Blu-ray's PGS (1920x1080, a .sup), runs the helper's decoder and Vision reader on them, and
checks each line's text and its start and end to the millisecond, and that a track with no language is taken for English
only when it is. Against a made-up Jellyfin, it checks that the text goes to Jellyfin only once nobody plays the title,
and that a download's subtitles still come right after Jellyfin numbers the title's tracks again; and how the players'
Subtitles menu lists a title's tracks. It writes the cues it read to results/text-subtitles.json; rerun it with the same
command.

    tests/text-subtitles.py [path/to/helper.py]
"""
import importlib.util
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
FFMPEG = '/Applications/Jellyfin.app/Contents/MacOS/ffmpeg'
# Each cue: its lines, start and end in seconds. The dashes, "I'll" and "It" are what Vision tends to misread.
VOBSUB = [(['-I\'ll meet you at the bridge.', '-Don\'t be late!'], 1.0, 3.5), (['The river is rising fast.'], 4.25, 6.0)]
PGS = [(['It was here a moment ago.'], 2.0, 4.5), (['Keep walking, and', 'don\'t look back.'], 5.0, 8.125)]
FRENCH = [(['Le fleuve monte très vite.'], 1.0, 3.0), (['Continue de marcher et', 'ne regarde pas derrière toi.'], 4.0, 6.0)]
DRAW = r'''
import Foundation
import CoreText
// draw WIDTH HEIGHT SIZE "line|line": white Helvetica on black, centred near the bottom, as raw grey bytes.
let a = CommandLine.arguments
let (wide, high, size) = (Int(a[1])!, Int(a[2])!, CGFloat(Double(a[3])!))
let lines = a[4].components(separatedBy: "|")
let context = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
context.setFillColor(gray: 0, alpha: 1)
context.fill(CGRect(x: 0, y: 0, width: wide, height: high))
let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
for (i, text) in lines.enumerated() {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)]))
    let width = CTLineGetBoundsWithOptions(line, []).width
    context.textPosition = CGPoint(x: (CGFloat(wide) - width) / 2, y: size * 1.4 * CGFloat(lines.count - i))
    CTLineDraw(line, context)
}
FileHandle.standardOutput.write(Data(bytes: context.data!, count: wide * high))
'''


def load_helper(path, state):
    """The helper, with its own files in a folder of its own and a settings file with nothing real in it."""
    (state / 'settings.json').write_text(json.dumps({key: {'url': 'http://127.0.0.1:9'} for key in (
        'jellyfin', 'radarr', 'sonarr', 'prowlarr', 'seerr')} | {'media': str(state), 'services': {}}))
    os.environ['MEDIA_MANAGER_HOME'] = str(state)
    spec = importlib.util.spec_from_file_location('helper', path)
    module = importlib.util.module_from_spec(spec)
    sys.dont_write_bytecode = True
    spec.loader.exec_module(module)
    return module


def draw(program, wide, high, size, lines):
    """The lines drawn as pixel values: 0 clear, 1 white, 2 grey (the anti-aliased edge)."""
    grey = subprocess.run([program, str(wide), str(high), str(size), '|'.join(lines)], capture_output=True, check=True).stdout
    return bytes(1 if v > 170 else 2 if v > 85 else 0 for v in grey)


def spu_lines(values, wide, high):
    """A DVD subtitle picture's run lengths, the top field's lines then the bottom's, and where each field starts."""
    fields = []
    for field in (0, 1):
        nibbles = []
        for y in range(field, high, 2):
            row, x = values[y * wide:(y + 1) * wide], 0
            while x < wide:
                run = 1
                while x + run < wide and row[x + run] == row[x] and run < 255:
                    run += 1
                code, x = run << 2 | row[x], x + run
                digits = 1 if code < 0x10 else 2 if code < 0x40 else 3 if code < 0x100 else 4
                nibbles += [code >> 4 * k & 15 for k in reversed(range(digits))]
            if len(nibbles) % 2:
                nibbles.append(0)
        fields.append(bytes(nibbles[i] << 4 | nibbles[i + 1] for i in range(0, len(nibbles), 2)))
    return fields


def spu(values, wide, high, x, y, seconds):
    """One SPU: the picture at (x, y), shown at once and hidden after `seconds` (in its 1024/90000 s steps)."""
    top, bottom = spu_lines(values, wide, high)
    first = 4 + len(top) + len(bottom)
    shown = bytes([0x01, 0x03, 0x02, 0x10, 0x04, 0x0F, 0xF0,     # colours: clear 0, white 1, grey 2; their opacities
                   0x05, x >> 4, (x & 15) << 4 | (x + wide - 1) >> 8, (x + wide - 1) & 255,
                   y >> 4, (y & 15) << 4 | (y + high - 1) >> 8, (y + high - 1) & 255,
                   0x06]) + struct.pack('>HH', 4, 4 + len(top)) + b'\xff'
    second = first + 4 + len(shown)
    steps = round(seconds * 90000 / 1024)
    body = top + bottom + struct.pack('>HH', 0, second) + shown + struct.pack('>HH', steps, second) + b'\x02\xff'
    return struct.pack('>HH', 4 + len(body), first) + body, steps * 1024 / 90000


def vobsub(cues, program, folder):
    """The cues as a VobSub pair (.idx and .sub), remuxed into Matroska by Jellyfin's ffmpeg: the file and the expected times."""
    sub, index, expected = bytearray(), [], []
    for lines, start, end in cues:
        values = draw(program, 640, 120, 30, lines)
        packet, shown = spu(values, 640, 120, 40, 340, end - start)
        expected.append((lines, start, start + shown))
        index.append(f'timestamp: {int(start // 3600):02}:{int(start // 60 % 60):02}:{int(start % 60):02}:{round(start % 1 * 1000):03}, '
                     f'filepos: {len(sub):09x}')
        pts, first = round(start * 90000), True
        while packet:
            room = 2048 - 14 - 9 - (5 if first else 0) - 1
            take = min(len(packet), room)
            if 0 < room - take < 6:
                take -= 6
            stamp = bytes([0x21 | pts >> 29 & 0x0E, pts >> 22 & 255, pts >> 14 & 0xFE | 1, pts >> 7 & 255, pts << 1 & 0xFE | 1]) if first else b''
            pes = bytes([0x81, 0x80 if first else 0, len(stamp)]) + stamp + b'\x20' + packet[:take]
            pack = b'\x00\x00\x01\xba\x44\x00\x04\x00\x04\x01\x01\x89\xc3\xf8' + b'\x00\x00\x01\xbd' + struct.pack('>H', len(pes)) + pes
            if len(pack) < 2048:
                pack += b'\x00\x00\x01\xbe' + struct.pack('>H', 2048 - len(pack) - 6) + b'\xff' * (2048 - len(pack) - 6)
            sub += pack
            packet, first = packet[take:], False
    palette = ', '.join(['000000', 'ffffff', '808080'] + ['000000'] * 13)
    (folder / 'test.idx').write_text(f'# VobSub index file, v7 (do not modify this line!)\nsize: 720x480\npalette: {palette}\n'
                                     'id: en, index: 0\n' + '\n'.join(index) + '\n')
    (folder / 'test.sub').write_bytes(sub)
    subprocess.run([FFMPEG, '-v', 'error', '-y', '-i', str(folder / 'test.idx'), '-map', '0', '-c', 'copy', '-f', 'matroska', str(folder / 'test.mks')], check=True)
    return folder / 'test.mks', expected


def pgs(cues, program, folder):
    """The cues as a Blu-ray .sup: a display set showing each, and an empty one hiding it."""
    def segment(seconds, kind, body):
        return b'PG' + struct.pack('>IIBH', round(seconds * 90000), 0, kind, len(body)) + body
    out, expected = bytearray(), []
    for number, (lines, start, end) in enumerate(cues):
        wide, high = 1200, 200
        values = draw(program, wide, high, 56, lines)
        rle = bytearray()
        for y in range(high):
            row, x = values[y * wide:(y + 1) * wide], 0
            while x < wide:
                run = 1
                while x + run < wide and row[x + run] == row[x] and run < 16383:
                    run += 1
                value = row[x]
                if value and run < 3:
                    rle += bytes([value]) * run
                else:
                    rle += b'\x00' + (bytes([(0x80 if value else 0) | run]) if run < 64 else
                                      bytes([(0xC0 if value else 0x40) | run >> 8, run & 255])) + (bytes([value]) if value else b'')
                x += run
            rle += b'\x00\x00'
        x, y = 360, 820
        out += segment(start, 0x16, struct.pack('>HHBHBBBB', 1920, 1080, 0x10, number * 2, 0x80, 0, 0, 1) + struct.pack('>HBBHH', 0, 0, 0, x, y))
        out += segment(start, 0x17, struct.pack('>BBHHHH', 1, 0, x, y, wide, high))
        out += segment(start, 0x14, bytes([0, 0]) + bytes([1, 235, 128, 128, 255, 2, 126, 128, 128, 255]))
        out += segment(start, 0x15, struct.pack('>HBB', 0, 0, 0xC0) + (len(rle) + 4).to_bytes(3, 'big') + struct.pack('>HH', wide, high) + rle)
        out += segment(start, 0x80, b'')
        out += segment(end, 0x16, struct.pack('>HHBHBBBB', 1920, 1080, 0x10, number * 2 + 1, 0x00, 0, 0, 0))
        out += segment(end, 0x17, struct.pack('>BBHHHH', 1, 0, x, y, wide, high))
        out += segment(end, 0x80, b'')
        expected.append((lines, start, end))
    (folder / 'test.sup').write_bytes(out)
    return folder / 'test.sup', expected


class Jellyfin:
    """A made-up Jellyfin: the title's tracks as it numbers them, who plays it each time the sessions are asked, and
    every call."""
    def __init__(self, tracks, plays=(), later=None):
        self.tracks, self.plays, self.calls, self.later = tracks, list(plays), [], later

    def __call__(self, path, body=None, token=None, method=None, raw=False, timeout=20, **_):
        self.calls.append((method or 'GET', path.split('?')[0]))
        if path == '/Sessions':
            return [{'NowPlayingItem': {'Id': ID}}] if self.plays and self.plays.pop(0) else [{'NowPlayingItem': None}]
        if path.startswith('/Items'):     # With `later`, the tracks as they are from the second look on.
            tracks, self.tracks = self.tracks, self.later or self.tracks
            return {'Items': [{'MediaSources': [{'Id': ID, 'MediaStreams': tracks}]}]}
        if raw:
            return 'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n' + path + '\n\n'
        return None


ID = '0123456789abcdef0123456789abcdef'


def track(index, kind, language='', codec='', text=None, path=None):
    return {'Index': index, 'Type': kind, 'Language': language, 'Codec': codec, 'IsTextSubtitleStream': text,
            'IsExternal': path is not None, 'Path': path, 'DisplayTitle': f'{language} - {codec}', 'IsForced': False,
            'LocalizedLanguage': {'eng': 'English', 'fre': 'French', 'jpn': 'Japanese'}.get(language, 'Undefined')}


# Before the reader's text goes to Jellyfin: a French text track, and English only as pictures.
BEFORE = [track(0, 'Video'), track(1, 'Audio', 'jpn'), track(2, 'Subtitle', 'eng', 'dvdsub', False),
          track(3, 'Subtitle', 'fre', 'subrip', True)]
# After: Jellyfin lists the external file first and numbers every track in the file one on.
AFTER = [track(0, 'Subtitle', 'eng', 'subrip', True, '/movies/Title.eng.srt')] + [{**t, 'Index': t['Index'] + 1} for t in BEFORE]
# And after another external file, which comes before the first by its name.
LATER = [track(0, 'Subtitle', 'eng', 'subrip', True, '/movies/Title.eng.forced.srt')] + [{**t, 'Index': t['Index'] + 1} for t in AFTER]


def jellyfin_checks(helper, folder):
    """The worker waits for the title to stop playing before it gives Jellyfin the text, and a download's subtitle
    numbers mean the same tracks after Jellyfin numbers them again."""
    results, made = [], helper.TEXT_SUBTITLES / ID
    made.mkdir(parents=True, exist_ok=True)
    srt = '1\n00:00:01,000 --> 00:00:02,000\nHello.\n\n'
    helper.jellyfin_key = lambda: 'key'
    helper.PLAYING_CHECK = 0.01

    def check(name, ok, detail=''):
        results.append(name if not ok else None)
        print(('PASS  ' if ok else 'FAIL  ') + name + ('' if ok else f'\n  {detail}'))

    # Played for three looks at the sessions, then stopped: the text goes to Jellyfin after the fourth, not before.
    (made / '1002.srt').write_text(srt)
    helper.jellyfin = fake = Jellyfin(BEFORE, plays=[True, True, True])
    helper.text_subtitles_worker(ID)
    calls = [c for c in fake.calls if c[1] in ('/Sessions', f'/Videos/{ID}/Subtitles')]
    check('The text goes to Jellyfin only once nobody plays the title',
          calls == [('GET', '/Sessions')] * 4 + [('POST', f'/Videos/{ID}/Subtitles')], calls)
    # Played on and on: after the longest wait, it goes anyway.
    (made / '1002.given').unlink()
    helper.PLAYING_WAIT = 0.05
    helper.jellyfin = fake = Jellyfin(BEFORE, plays=[True] * 1000)
    helper.text_subtitles_worker(ID)
    check('Played on past the longest wait, the text goes to Jellyfin then', ('POST', f'/Videos/{ID}/Subtitles') in fake.calls,
          fake.calls[-3:])

    # A download listed before the text went to Jellyfin, its subtitles fetched after.
    listed = [{'title': 'English - DVDSUB', 'index': 2, 'burnIn': True, 'language': 'eng', 'forced': False},
              {'title': 'French - SUBRIP', 'index': 3, 'burnIn': False, 'language': 'fre', 'forced': False}]
    kept = helper.kept_subtitles(ID, {'MediaStreams': BEFORE}, listed, 'jpn')
    check('A download lists the pictures as English text, and each under a number of its own',
          [(k['title'], k['index'], k['burnIn']) for k in kept] == [('English', 1002, False), ('French - SUBRIP', 1003, False)], kept)
    helper.jellyfin = fake = Jellyfin(AFTER)
    french = helper.subtitles(ID, ID, 1003)['text']
    english = helper.subtitles(ID, ID, 1002)['text']
    check('After Jellyfin numbers the tracks again, the French comes from its new number',
          f'/Videos/{ID}/{ID}/Subtitles/4/0/Stream.vtt' in french, french)
    check('…and the English from the text read here', 'Hello.' in english, english)
    # A download listed after: the external file by its name, still found after another comes before it.
    listed = [{'title': 'English - SUBRIP - External', 'index': 0, 'burnIn': False, 'language': 'eng', 'forced': False}]
    number = helper.kept_subtitles(ID, {'MediaStreams': AFTER}, listed, 'jpn')[0]['index']
    helper.jellyfin = fake = Jellyfin(LATER)
    external = helper.subtitles(ID, ID, number)['text']
    check('An external file keeps its number when another comes before it',
          number == 2000 and f'/Videos/{ID}/{ID}/Subtitles/1/0/Stream.vtt' in external, (number, external))
    # A track with no language, in a title with no English: listed as English, for the reader to check.
    listed = [{'title': 'PGSSUB', 'index': 2, 'burnIn': True, 'language': '', 'forced': False}]
    untagged = [{**t, 'Language': ''} if t['Index'] == 2 else t for t in BEFORE if t['Index'] != 3]
    (made / '1002.srt').write_text(srt)     # Read already: no worker starts.
    kept = helper.kept_subtitles(ID, {'MediaStreams': untagged}, listed, 'jpn')
    check('Pictures with no language, in a title with no English, are listed as English',
          [(k['title'], k['language'], k['index']) for k in kept] == [('English', 'eng', 1002)], kept)
    # English text that came while the worker read (Bazarr's, say): the worker's own doesn't go to Jellyfin as well.
    (made / '1002.given').unlink(missing_ok=True)
    helper.jellyfin = fake = Jellyfin(BEFORE, later=AFTER)
    helper.text_subtitles_worker(ID)
    check('English text that came while the worker read wins: nothing more goes to Jellyfin',
          ('POST', f'/Videos/{ID}/Subtitles') not in fake.calls and not (made / '1002.given').exists(), fake.calls)
    return [r for r in results if r]


def menu_checks(helper):
    """The players' Subtitles menu: text tracks named by language and kind, plain, then for the deaf, then forced; the
    picture-based ones left out where a text track in the same language covers them (plain and SDH cover each other,
    forced covers forced); every number Jellyfin's own."""
    names = {'eng': 'English', 'fre': 'French'}

    def stream(index, language, codec, text, title=None, forced=False, deaf=False, external=False):
        words = [names[language]] + ['Forced'] * forced + ['Hearing Impaired'] * deaf + [codec.upper()] + ['External'] * external
        return {'Index': index, 'Type': 'Subtitle', 'Language': language, 'Codec': codec, 'IsTextSubtitleStream': text,
                'IsExternal': external, 'Title': title, 'IsForced': forced, 'IsHearingImpaired': deaf,
                'LocalizedLanguage': names[language], 'DisplayTitle': ' - '.join(words)}
    # As Jellyfin lists a film's subtitles once its DVD pictures were read: the text first.
    source = {'MediaStreams': [
        stream(0, 'eng', 'subrip', True, deaf=True, external=True), stream(1, 'eng', 'subrip', True, external=True),
        stream(2, 'eng', 'subrip', True, forced=True, external=True), track(3, 'Video'), track(4, 'Audio', 'jpn'),
        stream(5, 'eng', 'dvdsub', False), stream(6, 'eng', 'dvdsub', False, title='SDH'),
        stream(7, 'eng', 'dvdsub', False, title='Dubbed-Forced'), stream(8, 'fre', 'dvdsub', False),
        stream(9, 'eng', 'subrip', True), stream(10, 'fre', 'subrip', True, title='Canadian'),
        stream(11, 'eng', 'pgssub', False, title='Commentary')]}
    got = [(s['index'], s['title'], s['burnIn']) for s in helper.menu_subtitles(source)]
    want = [(1, 'English', False), (9, 'English 2', False), (10, 'French (Canada)', False), (0, 'English (SDH)', False),
            (2, 'English Forced', False), (8, 'French - DVDSUB', True), (11, 'English - PGSSUB', True)]
    ok = got == want
    print(('PASS  ' if ok else 'FAIL  ') + 'The Subtitles menu names text tracks, orders them and leaves out pictures they cover'
          + ('' if ok else f'\n  got  {got}\n  want {want}'))
    # As 12 Angry Men: English only for the deaf as text, plain English as pictures. And the other way round in French.
    source = {'MediaStreams': [
        stream(0, 'eng', 'subrip', True, deaf=True, external=True), track(1, 'Video'), track(2, 'Audio', 'eng'),
        stream(3, 'eng', 'dvdsub', False), stream(4, 'eng', 'dvdsub', False, forced=True),
        stream(5, 'fre', 'dvdsub', False, deaf=True), stream(6, 'fre', 'subrip', True)]}
    covered = [(s['index'], s['title'], s['burnIn']) for s in helper.menu_subtitles(source)]
    expected = [(6, 'French', False), (0, 'English (SDH)', False), (4, 'English - Forced - DVDSUB', True)]
    print(('PASS  ' if covered == expected else 'FAIL  ') + 'Plain and SDH text cover each other\'s pictures, but not forced ones'
          + ('' if covered == expected else f'\n  got  {covered}\n  want {expected}'))
    return [] if ok and covered == expected else ['Subtitles menu']


def main():
    path = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / 'server/helper.py'
    failures, report = [], {}
    with tempfile.TemporaryDirectory() as temporary:
        folder = Path(temporary)
        helper = load_helper(path, folder)
        (folder / 'draw.swift').write_text(DRAW)
        subprocess.run(['/usr/bin/xcrun', 'swiftc', '-O', 'draw.swift', '-o', 'draw'], cwd=folder, check=True, capture_output=True)
        program = str(folder / 'draw')
        if 'eng' not in helper.vision_languages():
            sys.exit('FAIL  Vision reader: not made, or it reads no English')
        for name, (made, expected), form in (('VobSub 720x480', vobsub(VOBSUB, program, folder), 'mks'),
                                             ('PGS 1920x1080', pgs(PGS, program, folder), 'sup')):
            cues = helper.track_cues(str(made), form)
            made = helper.read_pictures(cues, helper.vision_languages()['eng'], True)
            report[name] = [{k: c[k] for k in ('start', 'end', 'text')} for c in made]
            got = [(c['text'], round(c['start'], 3), round(c['end'], 3)) for c in made]
            want = [('\n'.join(lines), round(start, 3), round(end, 3)) for lines, start, end in expected]
            ok = got == want
            failures += [] if ok else [name]
            print(('PASS  ' if ok else 'FAIL  ') + name + ('' if ok else f'\n  read {got}\n  want {want}'))
            if made:
                srt = helper.as_srt(made)
                ok = helper.as_vtt(srt).count(' --> ') == len(made) and srt.startswith('1\n')
                failures += [] if ok else [name + ' SRT and WebVTT']
                print(('PASS  ' if ok else 'FAIL  ') + name + ' as SRT and WebVTT')
        english = helper.english_pictures(helper.track_cues(str(pgs(PGS, program, folder)[0]), 'sup'))
        french = helper.english_pictures(helper.track_cues(str(pgs(FRENCH, program, folder)[0]), 'sup'))
        ok = english and not french
        failures += [] if ok else ['English told from French']
        print(('PASS  ' if ok else 'FAIL  ') + 'A track with no language is taken for English only when it is'
              + ('' if ok else f'\n  English {english}, French {french}'))
        failures += jellyfin_checks(helper, folder)
        failures += menu_checks(helper)
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/text-subtitles.json').write_text(json.dumps(report, indent=1))
    sys.exit(1 if failures else 0)


if __name__ == '__main__':
    main()
