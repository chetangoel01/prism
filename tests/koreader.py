#!/usr/bin/env python3
"""KOReader sync, checked on server/helper.py with a fake KOReader sync server, changing nothing real:

    tests/koreader.py

It makes a temporary state folder (MEDIA_MANAGER_HOME) with a made-up settings.json whose `koreader` names a made-up
login and the address of a small fake KOReader sync server (koreader/kosync's API) this script runs on a spare port,
beside a fake Audiobookshelf on the same port for Keep Audiobooks in Step. The library is two made-up EPUBs it writes
itself, one with a read-along copy whose sentence spans split the original's inline elements, as the aligner's do. It
never uses the real login and never asks the real server. Each check is printed with PASS or FAIL, and all of them are
saved in results/koreader-checks.json; it exits 1 if any fails. Takes about a minute.

What can go wrong, each checked below (tests/failure-modes.md 468 to 489):
- A book's id isn't KOReader's: checked against KOReader's own loop (util.partialMD5, its first shift by -2 coming to
  0) on a file over 1 MB and on one under 4 KB; a changed file gets a new id.
- A server place: a Kindle's xpointer in the original lands on the same words in the read-along copy; DocFragment counts
  every spine item the manifest has, a missing file and a non-linear one too; a text()[n] after an inline element; an
  offset after collapsed whitespace; HTML entities without a DTD.
- A place that doesn't fit: a step that isn't there, text()[n] past the text, an offset past it, DocFragment past the
  spine, a made-up string: the deepest step that fits, else the percentage.
- Saving: the paragraph's start, as KOReader counts it; the percentage; device "Prism" and a device_id stable
  per device, the same as before the rename; places saved as "Media Manager" before it still named; a newer place on the server kept and answered instead; KOReader's headers; the device named back to the
  others and "mine" to itself; Kindle and SoundLeaf named.
- The server hanging (answers in about 6 seconds, nothing saved), refusing the login, and a server without `koreader`.
- Settings' list: read in the background, paced, kept ten minutes, the login state.
- Keep Audiobooks in Step, only forward: reading moves the audiobook (only with it on, only when its own place is
  older and behind the sentence, never in a finished book); a pause in the player moves the server's place (only when
  the server's is older and behind the sentence, by its xpointer or else its percentage).
- Made-up input refused; the key and the user's login in no reply, state file or output.
- helper.py defines no function twice: part 3's `chapter_title` once replaced the book library's.
"""
import ast
import contextlib
import hashlib
import html
import http.server
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import traceback
import zipfile

ROOT = Path(__file__).resolve().parent.parent
HELPER = ROOT / 'server/helper.py'
USER, KEY = 'made-up-reader', hashlib.md5(b'a made-up password for tests').hexdigest()
RESULTS = []

SIGNAL, SIGNAL_AUDIO, HARBOR = ('aaaaaaaa-0000-4000-8000-00000000000' + c for c in '123')
SIGNAL_FILE, HARBOR_FILE = 'media/books/Ada Quill/Signal Fires/Signal Fires.epub', 'media/books/Cy Voss/Harbor/Harbor.epub'
AUDIO_FILE = 'media/books/Ada Quill/Signal Fires/Signal Fires.m4b'

# Signal Fires' chapters. ch2's read-along copy wraps each sentence in a span, splitting the <i>, as the aligner does.
CH1 = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>1</title></head>
<body>
<h1>Chapter One</h1>
<p>The first paragraph has <i>an italic run</i> and then more words after it.</p>
<p>Second&nbsp;paragraph, with an em dash &mdash; and an ampersand &amp; here.</p>
<div><p>Inside a div.</p>
<p>Another <b>bold</b> one, a <a href="#x">link</a>, and the end words.</p></div>
</body></html>'''
CH2 = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>2</title></head>
<body>
<h1>Chapter Two</h1>
<p><i>You are young and life is long. And then one day you find</i> ten years behind you.</p>
<p>A long paragraph
    broken across lines, with spaces   between words, ending here.</p>
</body></html>'''
CH2_ALIGNED = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>2</title></head>
<body>
<h1><span id="c2-s0">Chapter Two</span></h1>
<p><span id="c2-s1"><i>You are young and life is long. </i></span><span id="c2-s2"><i>And then one day you find</i> ten years behind you.</span></p>
<p><span id="c2-s3">A long paragraph
    broken across lines, with spaces   between words, ending here.</span></p>
</body></html>'''
CH3 = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>3</title></head>
<body>
<h1>Chapter Three</h1>
<p>Home at last, the last chapter.</p>
<p>
    Indented start, the words after.</p>
</body></html>'''
NOTES = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Notes</title></head><body><p>A note.</p></body></html>'''
NAV = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head>
<body><nav epub:type="toc"><ol><li><a href="text/ch1.xhtml">The Fire</a></li><li><a href="text/ch2.xhtml">The Signal</a></li>
<li><a href="text/ch3.xhtml#top">Home</a></li></ol></nav></body></html>'''
# The spine: ch1, a file the book doesn't have, ch2, the notes (not linear), ch3. KOReader numbers all five.
OPF = '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata/><manifest>
<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
<item id="ghost" href="text/ghost.xhtml" media-type="application/xhtml+xml"/>
<item id="c2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
<item id="notes" href="text/notes.xhtml" media-type="application/xhtml+xml"/>
<item id="c3" href="text/ch3.xhtml" media-type="application/xhtml+xml"/>
<item id="picture" href="picture.bin" media-type="application/octet-stream"/>
</manifest><spine><itemref idref="c1"/><itemref idref="ghost"/><itemref idref="c2"/><itemref idref="notes" linear="no"/>
<itemref idref="c3"/></spine></package>'''
CONTAINER = '''<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>'''


def write_epub(path, chapters, picture=b''):
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, 'w') as book:
        book.writestr('mimetype', 'application/epub+zip', zipfile.ZIP_STORED)
        book.writestr('META-INF/container.xml', CONTAINER)
        book.writestr('OEBPS/content.opf', OPF)
        book.writestr('OEBPS/nav.xhtml', NAV)
        for name, text in chapters.items():
            book.writestr(f'OEBPS/text/{name}.xhtml', text, zipfile.ZIP_DEFLATED)
        if picture:
            book.writestr('OEBPS/picture.bin', picture, zipfile.ZIP_STORED)


def koreader_md5(path):
    """KOReader's util.partialMD5, as its Lua runs: for i = -1 to 10, seek to lshift(1024, 2*i), where LuaJIT masks a
    shift count to 5 bits, so -2 shifts by 30 and comes to 0 in 32 bits; read 1 KB; stop at the end."""
    digest = hashlib.md5()
    with open(path, 'rb') as file:
        for i in range(-1, 11):
            file.seek((1024 << ((2 * i) & 31)) & 0xFFFFFFFF)
            sample = file.read(1024)
            if not sample:
                break
            digest.update(sample)
    return digest.hexdigest()


def body_text(chapter):
    """A chapter's text as the reader has it: everything between <body> and </body>, tags out, entities read."""
    inside = chapter.split('<body>', 1)[1].rsplit('</body>', 1)[0]
    return html.unescape(re.sub(r'<[^>]+>', '', inside))


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': str(detail)})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


class Fake(http.server.BaseHTTPRequestHandler):
    """KOReader sync (/users/auth, /syncs/progress) and the little of Audiobookshelf a book's place needs."""
    places, requests, progress, mode = {}, [], {}, 'ok'

    @classmethod
    def reset(cls, mode='ok'):
        cls.places, cls.requests, cls.mode = {}, [], mode

    @classmethod
    def koreader(cls, method=None):
        return [r for r in cls.requests if r['path'].startswith(('/syncs', '/users')) and (method is None or r['method'] == method)]

    def log_message(self, *args):
        pass

    def reply(self, status, value):
        body = json.dumps(value).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def handle_any(self, method):
        length = int(self.headers.get('Content-Length') or 0)
        body = json.loads(self.rfile.read(length) or b'null') if length else None
        Fake.requests.append({'method': method, 'path': self.path, 'headers': {k.lower(): v for k, v in self.headers.items()},
                              'body': body, 'at': time.time()})
        if self.path.startswith(('/syncs', '/users')):
            return self.kosync(method, body)
        return self.audiobookshelf(method, body)

    def kosync(self, method, body):
        if Fake.mode == 'hang':
            time.sleep(10)
            return
        if Fake.mode == '500':
            return self.reply(500, {})
        if self.headers.get('x-auth-user') != USER or self.headers.get('x-auth-key') != KEY or Fake.mode == 'refuse':
            return self.reply(401, {'code': 2001, 'message': 'Unauthorized'})
        if self.path == '/users/auth' and method == 'GET':
            return self.reply(200, {'authorized': 'OK'})
        if self.path.startswith('/syncs/progress/') and method == 'GET':
            return self.reply(200, Fake.places.get(self.path.rsplit('/', 1)[1], {}))
        if self.path == '/syncs/progress' and method == 'PUT':
            stamp = int(time.time())
            Fake.places[body['document']] = {**body, 'timestamp': stamp}
            return self.reply(200, {'document': body['document'], 'timestamp': stamp})
        return self.reply(404, {})

    def audiobookshelf(self, method, body):
        if self.path == '/login':
            return self.reply(200, {'user': {'accessToken': 'made-up', 'refreshToken': 'made-up'}})
        if self.path == '/logout':
            return self.reply(200, {})
        found = re.fullmatch(r'/api/me/progress/([\w-]+)', self.path)
        if found and method == 'GET':
            return self.reply(200, Fake.progress[found[1]]) if found[1] in Fake.progress else self.reply(404, {})
        if found and method == 'PATCH':
            Fake.progress[found[1]] = {**body, 'lastUpdate': time.time() * 1000}
            return self.reply(200, {})
        if re.fullmatch(r'/api/items/[\w-]+\?expanded=1', self.path):
            return self.reply(200, {'media': {'duration': 5000}})
        if re.fullmatch(r'/api/session/[\w-]+/(sync|close)', self.path):
            return self.reply(200, {})
        return self.reply(404, {})

    def do_GET(self):
        self.handle_any('GET')

    def do_PUT(self):
        self.handle_any('PUT')

    def do_POST(self):
        self.handle_any('POST')

    def do_PATCH(self):
        self.handle_any('PATCH')


class Home:
    """The temporary state folder: its settings, the made-up library and Signal Fires' read-along copy."""

    def __init__(self, port, koreader=True):
        self.path = Path(tempfile.mkdtemp(prefix='koreader-check-'))
        nowhere = {'url': 'http://127.0.0.1:9', 'key': 'made-up'}
        settings = {'media': str(self.path / 'media'), 'services': {}, 'jellyfin': nowhere, 'radarr': nowhere,
                    'sonarr': nowhere, 'prowlarr': nowhere, 'seerr': nowhere,
                    'audiobookshelf': {'url': f'http://127.0.0.1:{port}', 'login': {'username': 'x', 'password': 'x'}, 'streamPort': 9},
                    # A Docker server's, as the library's /data/media/books paths are, with a docker that doesn't
                    # exist, so nothing can reach the real one.
                    'docker': {'cli': str(self.path / 'no-docker'), 'compose': [], 'stack': str(self.path)}}
        if koreader:
            settings['koreader'] = {'url': f'http://127.0.0.1:{port}', 'user': USER, 'key': KEY}
        (self.path / 'settings.json').write_text(json.dumps(settings))
        (self.path / 'server.json').write_text(json.dumps({'name': 'test-server'}))
        self.environment = {**{k: v for k, v in os.environ.items() if not k.startswith(('MEDIA_MANAGER_', 'SSH_'))},
                            'MEDIA_MANAGER_HOME': str(self.path)}
        media = self.path / 'media'
        # Over 1 MB, so all eleven of KOReader's samples count.
        write_epub(media / SIGNAL_FILE, {'ch1': CH1, 'ch2': CH2, 'ch3': CH3, 'notes': NOTES}, picture=os.urandom(1_300_000))
        write_epub(media / HARBOR_FILE, {'ch1': CH1, 'ch2': CH2, 'ch3': CH3, 'notes': NOTES})
        (media / AUDIO_FILE).write_bytes(b'\0' * 4096)
        folder = self.path / 'read-along' / SIGNAL
        folder.mkdir(parents=True)
        write_epub(folder / 'text.epub', {'ch1': CH1, 'ch2': CH2_ALIGNED, 'ch3': CH3, 'notes': NOTES})
        self.time_read_along()

    def time_read_along(self):
        epub, audio = self.path / 'media' / SIGNAL_FILE, self.path / 'media' / AUDIO_FILE
        times = {'OEBPS/text/ch2.xhtml': [['c2-s0', 100.0, 101.5], ['c2-s1', 102.0, 105.0], ['c2-s2', 105.5, 109.0],
                                          ['c2-s3', 110.0, 116.0]]}
        (self.path / 'read-along' / SIGNAL / 'timings.json').write_text(json.dumps(
            {'from': [epub.name, epub.stat().st_size, audio.name, audio.stat().st_size], 'times': times}))

    def stamp_library(self):
        """The library as the helper keeps it for two minutes, made fresh before each call: Signal Fires as an ebook and
        an audiobook (two items), Harbor as an ebook."""
        books = [{'id': SIGNAL, 'items': [SIGNAL, SIGNAL_AUDIO], 'title': 'Signal Fires', 'subtitle': '', 'authors': ['Ada Quill'],
                  'year': '2019', 'series': '', 'volume': '', 'ebook': {'item': SIGNAL, 'size': 1000},
                  'audiobook': {'item': SIGNAL_AUDIO, 'size': 4096, 'duration': 5000, 'narrators': [], 'place': None,
                                'finished': None, 'heard': None}, 'added': 1.0, 'picture': None},
                 {'id': HARBOR, 'items': [HARBOR], 'title': 'Harbor', 'subtitle': '', 'authors': ['Cy Voss'], 'year': '2019',
                  'series': '', 'volume': '', 'ebook': {'item': HARBOR, 'size': 1000}, 'audiobook': None, 'added': 2.0, 'picture': None}]
        files = {SIGNAL: {'ebook': '/data/' + SIGNAL_FILE, 'audio': [], 'language': 'en'},
                 SIGNAL_AUDIO: {'ebook': None, 'audio': ['/data/' + AUDIO_FILE], 'language': 'en'},
                 HARBOR: {'ebook': '/data/' + HARBOR_FILE, 'audio': [], 'language': 'en'}}
        (self.path / 'book-library.json').write_text(json.dumps({'time': time.time(), 'reply': {'books': books}, 'files': files, 'about': {}}))

    def ask(self, action, **fields):
        self.stamp_library()
        started = time.time()
        done = subprocess.run([sys.executable, str(HELPER)], input=json.dumps({'action': action, **fields}).encode(),
                              capture_output=True, timeout=60, env=self.environment)
        took = time.time() - started
        if KEY.encode() in done.stdout + done.stderr or USER.encode() in done.stderr:
            check(f'{action}: the key stays out of the reply and output', False)
        try:
            return json.loads(done.stdout), took
        except ValueError:
            return {'ok': False, 'message': 'not JSON: ' + done.stderr.decode()[-300:]}, took

    def worker(self, *arguments):
        self.stamp_library()
        done = subprocess.run([sys.executable, str(HELPER), *arguments], capture_output=True, timeout=120, env=self.environment)
        if KEY.encode() in done.stdout + done.stderr:
            check(f'{arguments[0]}: the key stays out of the output', False)

    def kept(self, name):
        with contextlib.suppress(OSError, ValueError):
            return json.loads((self.path / name).read_text())
        return {}

    def no_login_left(self):
        """Neither the key nor the user in a file the helper wrote, settings.json aside."""
        return not any(KEY in path.read_text(errors='replace') or USER in path.read_text(errors='replace')
                       for path in self.path.iterdir() if path.is_file() and path.name != 'settings.json')


def wait_for_workers():
    for _ in range(300):
        if subprocess.run(['pgrep', '-f', f'{HELPER} --koreader'], capture_output=True).returncode:
            return
        time.sleep(0.1)


def place(reply):
    return ((reply.get('data') or {}).get('place')) or {}


def main():
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Fake)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_address[1]
    home, bare = Home(port), Home(port, koreader=False)
    try:
        # Part 3's second chapter_title once replaced the book library's, and every fresh read of the library failed.
        names = [n.name for n in ast.parse(HELPER.read_text()).body if isinstance(n, (ast.FunctionDef, ast.ClassDef))]
        check('helper.py defines no function twice, so none replaces another', len(names) == len(set(names)),
              sorted({n for n in names if names.count(n) > 1}))
        run(home)
        run_without(bare)
    except Exception:     # Or the summary below, in `finally`, would end the run as passed.
        check('The checks ran to the end', False, traceback.format_exc(limit=-3))
    finally:
        wait_for_workers()
        server.shutdown()
        check('Neither the key nor the login is in a file the helper wrote', home.no_login_left())
        shutil.rmtree(home.path, ignore_errors=True)
        shutil.rmtree(bare.path, ignore_errors=True)
        out = ROOT / 'results'
        out.mkdir(exist_ok=True)
        (out / 'koreader-checks.json').write_text(json.dumps(RESULTS, indent=1))
        failed = [r for r in RESULTS if not r['ok']]
        print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/koreader-checks.json')
        sys.exit(1 if failed else 0)


def run(home):
    media = home.path / 'media'
    reply, _ = home.ask('serverInfo')
    check('serverInfo lists koreaderSync with a KOReader login in settings.json', 'koreaderSync' in reply['data']['parts'], reply['data']['parts'])

    # Ids.
    Fake.reset()
    reply, _ = home.ask('bookSyncPlace', id=SIGNAL, device='Test Mac')
    docs = home.kept('koreader-docs.json')
    signal_doc, harbor_doc = koreader_md5(media / SIGNAL_FILE), koreader_md5(media / HARBOR_FILE)
    check('A book over 1 MB has KOReader’s id, all eleven samples', docs.get(SIGNAL, {}).get('doc') == signal_doc,
          f"{(media / SIGNAL_FILE).stat().st_size} bytes")
    check('…asked for by it, with KOReader’s headers', [r['path'] for r in Fake.koreader()] == [f'/syncs/progress/{signal_doc}']
          and Fake.requests[-1]['headers'].get('accept') == 'application/vnd.koreader.v1+json', [r['path'] for r in Fake.koreader()])
    check('No place on the server: none', reply.get('ok') and place(reply) == {} and reply['data']['state'] == 'ok', reply)
    home.ask('bookSyncPlace', id=HARBOR, device='Test Mac')
    size = (media / HARBOR_FILE).stat().st_size
    check('A book under 4 KB has KOReader’s id, stopping at the end', size < 4096 and home.kept('koreader-docs.json')[HARBOR]['doc'] == harbor_doc, f'{size} bytes')
    check('The read-along copy isn’t what is hashed', signal_doc != koreader_md5(home.path / 'read-along' / SIGNAL / 'text.epub'))

    # A Kindle's place in the original: DocFragment[3] is ch2 (the missing file counts), the second <i> run's words.
    ch2 = body_text(CH2)
    Fake.places[signal_doc] = {'document': signal_doc, 'progress': '/body/DocFragment[3]/body/p[1]/i/text().32',
                               'percentage': 0.41, 'device': 'KindlePaperWhite4', 'device_id': 'K1', 'timestamp': int(time.time()) - 7200}
    reply, _ = home.ask('bookSyncPlace', id=SIGNAL, device='Test Mac')
    got = place(reply)
    check('A Kindle place lands on its words: chapter by DocFragment, a missing spine file counted', got.get('index') == 1
          and ch2[got.get('offset', 0):].startswith('And then one day'), f"{got}, {ch2[got.get('offset', 0):][:20]!r}")
    check('…named Kindle, with its time, percentage and part of the contents', got.get('device') == 'Kindle' and not got.get('mine')
          and got.get('chapter') == 'The Signal' and got.get('percentage') == 0.41 and got.get('at') == Fake.places[signal_doc]['timestamp'], got)
    check('…and the sentence’s time in the audiobook, from the read-along copy that splits the <i>',
          reply['data'].get('listenAt') == 105.5, reply['data'].get('listenAt'))

    def lands(progress, wanted, what, chapter=1, text=ch2):
        Fake.places[signal_doc] = {**Fake.places[signal_doc], 'progress': progress}
        got = place(home.ask('bookSyncPlace', id=SIGNAL, device='Test Mac')[0])
        target = wanted if isinstance(wanted, int) or wanted is None else text.find(wanted)     # None: the chapter alone.
        check(what, got.get('index') == chapter and (target is None or got.get('offset', -1) == target >= 0),
              f"{progress} → {got.get('index')}, {text[got.get('offset', 0):][:24]!r}")

    lands('/body/DocFragment[3]/body/p[1]/text().1', 'ten years', 'text() after an inline element: the text after it')
    lands('/body/DocFragment[3]/body/p[2]/text().38', 'with spaces', 'An offset past a line break and indent, counted as one space as KOReader does')
    lands('/body/DocFragment[5]/body/p[2]/text().10', 'start', 'A paragraph that starts with a line break: one space, as crengine keeps it',
          chapter=3,
          text=body_text(CH3))
    lands('/body[1]/DocFragment[3]/body[1]/p[2]/text()[1].0', 'A long paragraph', 'Every step with an index, as newer KOReader writes them')
    lands('/body/DocFragment[1]/body/p[2]/text().7', 'paragraph, with', 'HTML entities in a chapter without a DTD', chapter=0, text=body_text(CH1))
    lands('/body/DocFragment[1]/body/div/p[2]/text()[2].1', 'one, a', 'In a div, text()[2] after the bold', chapter=0, text=body_text(CH1))
    lands('/body/DocFragment[3]/body/p[2]/span[4]/text().3', 'A long paragraph', 'A step that isn’t there: the deepest that is, from its start')
    lands('/body/DocFragment[3]/body/p[1]/text()[9].0', 'You are young', 'text()[n] past the text: the paragraph’s start')
    lands('/body/DocFragment[3]/body/p[2]/text().999', ch2.index('ending here.') + 11, 'An offset past the text: its last letter')
    Fake.places[signal_doc] = {**Fake.places[signal_doc], 'percentage': 0.99}
    lands('/body/DocFragment[40]/body/p[1]/text().0', None, 'DocFragment past the spine: by the percentage, the last chapter', chapter=3, text=body_text(CH3))
    Fake.places[signal_doc] = {**Fake.places[signal_doc], 'percentage': 0.0}
    lands('not a place at all', '\nChapter One', 'A made-up string: by the percentage', chapter=0, text=body_text(CH1))

    # Saving: the paragraph's start, as KOReader counts it.
    Fake.reset()
    now = time.time()
    offset = ch2.index('broken across')
    reply, _ = home.ask('setBookSyncPlace', id=SIGNAL, index=1, offset=offset, at=now, device='Test Mac', audio='')
    put = Fake.koreader('PUT')
    body = put[0]['body'] if put else {}
    check('A save names the paragraph’s start in the original', reply['data'].get('saved') is True
          and body.get('progress') == '/body/DocFragment[3]/body/p[2]/text().0', body)
    lengths = [len(body_text(c)) for c in (CH1, CH2, NOTES, CH3)]
    check('…with its percentage of the book’s text, device Prism and a device id', body.get('document') == signal_doc
          and abs(body.get('percentage', 0) - (lengths[0] + offset) / sum(lengths)) < 0.0002 and body.get('device') == 'Prism'
          and re.fullmatch('[0-9A-F]{32}', body.get('device_id', '')), body)
    check('…the device id the same as before the app was named Prism', body.get('device_id')
          == hashlib.sha256(b'media-manager:Test Mac').hexdigest()[:32].upper(), body.get('device_id'))
    check('…the server asked first, then told, with the login', [r['method'] for r in Fake.koreader()] == ['GET', 'PUT']
          and put and put[0]['headers'].get('x-auth-user') == USER and put[0]['headers'].get('x-auth-key') == KEY,
          [r['method'] for r in Fake.koreader()])
    reply, _ = home.ask('setBookSyncPlace', id=SIGNAL, index=1, offset=ch2.index('young'), at=time.time(), device='Test Mac', audio='')
    again = Fake.koreader('PUT')[-1]['body']
    check('A paragraph that starts in an inline element: its element alone', again['progress'] == '/body/DocFragment[3]/body/p[1]', again['progress'])
    check('The same device keeps its device id', again['device_id'] == body.get('device_id'))
    home.ask('setBookSyncPlace', id=SIGNAL, index=0, offset=body_text(CH1).index('end words'), at=time.time(), device='Test iPhone', audio='')
    other = Fake.koreader('PUT')[-1]['body']
    check('Another device has another id; a place in a div’s second paragraph after a bold and a link',
          other['device_id'] != body.get('device_id') and other['progress'] == '/body/DocFragment[1]/body/div/p[2]/text()[1].0', other)
    got = place(home.ask('bookSyncPlace', id=SIGNAL, device='Test Mac')[0])
    check('A place saved by another device is named by that device', got.get('device') == 'Test iPhone' and not got.get('mine'), got)
    got = place(home.ask('bookSyncPlace', id=SIGNAL, device='Test iPhone')[0])
    check('…and is its own to that device', got.get('mine') is True, got)
    check('Each place written resolves back to its paragraph', body_text(CH1)[got.get('offset', 0):].startswith('Another'), got)
    Fake.places[signal_doc] = {**Fake.places[signal_doc], 'device': 'Media Manager'}
    got = place(home.ask('bookSyncPlace', id=SIGNAL, device='Test Mac')[0])
    check('A place the iPhone saved as "Media Manager", before the rename, is still named by it', got.get('device') == 'Test iPhone'
          and not got.get('mine'), got)
    for device, said in (('SoundLeaf', 'SoundLeaf'), ('KindlePaperWhite4', 'Kindle'), ('Prism', 'Prism'), ('Media Manager', 'Prism')):
        Fake.places[signal_doc] = {**Fake.places[signal_doc], 'device': device, 'device_id': 'X'}
        got = place(home.ask('bookSyncPlace', id=SIGNAL, device='Test Mac')[0])
        check(f'{device} is named {said}', got.get('device') == said, got.get('device'))

    # A newer place on the server stays.
    Fake.reset()
    Fake.places[signal_doc] = {'document': signal_doc, 'progress': '/body/DocFragment[5]/body/p/text().0', 'percentage': 0.95,
                               'device': 'KindlePaperWhite4', 'device_id': 'K1', 'timestamp': int(time.time())}
    reply, _ = home.ask('setBookSyncPlace', id=SIGNAL, index=1, offset=10, at=time.time() - 86400, device='Test Mac', audio='')
    check('A place read a day ago, sent now: the Kindle’s newer place stays, and is answered', not Fake.koreader('PUT')
          and reply['data'].get('saved') is False and (reply['data'].get('place') or {}).get('index') == 3, reply['data'])

    # Keep Audiobooks in Step: reading moves the audiobook, only forward and only over an older place.
    Fake.reset()
    Fake.progress.clear()
    hour_ago = (time.time() - 3600) * 1000
    reply, _ = home.ask('setBookSyncPlace', id=SIGNAL, index=1, offset=ch2.index('And then'), at=time.time(), device='Test Mac', audio=SIGNAL_AUDIO)
    check('Keep in Step: reading an audiobook not started moves it to the sentence', (Fake.progress.get(SIGNAL_AUDIO) or {}).get('currentTime') == 105.5, Fake.progress)
    Fake.progress[SIGNAL_AUDIO] = {'currentTime': 101.0, 'lastUpdate': hour_ago}
    home.ask('setBookSyncPlace', id=SIGNAL, index=1, offset=ch2.index('A long'), at=time.time() + 30, device='Test Mac', audio=SIGNAL_AUDIO)
    check('…reading ahead of the audiobook’s place moves it forward to the sentence', Fake.progress[SIGNAL_AUDIO]['currentTime'] == 110.0, Fake.progress[SIGNAL_AUDIO])
    Fake.progress[SIGNAL_AUDIO] = {'currentTime': 4000, 'lastUpdate': hour_ago}
    reply, _ = home.ask('setBookSyncPlace', id=SIGNAL, index=1, offset=ch2.index('And then'), at=time.time() + 60, device='Test Mac', audio=SIGNAL_AUDIO)
    check('…reading behind it saves the reading place but never moves the audiobook back, though the reading is newer',
          reply['data'].get('saved') is True and Fake.progress[SIGNAL_AUDIO]['currentTime'] == 4000, (reply['data'], Fake.progress[SIGNAL_AUDIO]))
    Fake.progress[SIGNAL_AUDIO] = {'currentTime': 0, 'isFinished': True, 'lastUpdate': hour_ago}
    home.ask('setBookSyncPlace', id=SIGNAL, index=1, offset=ch2.index('A long'), at=time.time() + 90, device='Test Mac', audio=SIGNAL_AUDIO)
    check('…nor reopens an audiobook the person finished', Fake.progress[SIGNAL_AUDIO] == {'currentTime': 0, 'isFinished': True, 'lastUpdate': hour_ago}, Fake.progress[SIGNAL_AUDIO])
    Fake.progress[SIGNAL_AUDIO] = {'currentTime': 101.0, 'lastUpdate': (time.time() + 600) * 1000}
    home.ask('setBookSyncPlace', id=SIGNAL, index=1, offset=ch2.index('A long'), at=time.time() + 120, device='Test Mac', audio=SIGNAL_AUDIO)
    check('…nor goes over a newer listening place, though the reading is ahead', Fake.progress[SIGNAL_AUDIO]['currentTime'] == 101.0, Fake.progress[SIGNAL_AUDIO])
    Fake.progress[SIGNAL_AUDIO] = {'currentTime': 101.0, 'lastUpdate': hour_ago}
    home.ask('setBookSyncPlace', id=SIGNAL, index=1, offset=ch2.index('A long'), at=time.time() + 150, device='Test Mac', audio='')
    check('…nor moves when the audiobook plays under the text (no audiobook sent)', Fake.progress[SIGNAL_AUDIO]['currentTime'] == 101.0)
    home.ask('setPreferences', changes={'keepInStep': False})
    home.ask('setBookSyncPlace', id=SIGNAL, index=1, offset=ch2.index('A long'), at=time.time() + 180, device='Test Mac', audio=SIGNAL_AUDIO)
    check('…nor with Keep Audiobooks in Step off', Fake.progress[SIGNAL_AUDIO]['currentTime'] == 101.0)
    reply, _ = home.ask('setBookSyncPlace', id=HARBOR, index=1, offset=3, at=time.time(), device='Test Mac', audio=SIGNAL_AUDIO)
    check('A book without Read Along saves its place and moves no audiobook', reply['data'].get('saved') is True
          and Fake.progress[SIGNAL_AUDIO]['currentTime'] == 101.0, reply)

    # Listening moves the server's place: at a pause, in the background, only forward.
    Fake.reset()
    home.worker('--koreader-listened', SIGNAL_AUDIO, '111.0', 'Test iPhone')
    check('Keep in Step off: a pause moves nothing', not Fake.koreader('PUT'))
    home.ask('setPreferences', changes={'keepInStep': True})
    kindle = {'document': signal_doc, 'device': 'KindlePaperWhite4', 'device_id': 'K1', 'timestamp': int(time.time()) - 3600}
    Fake.places[signal_doc] = {**kindle, 'progress': '/body/DocFragment[5]/body/p/text().0', 'percentage': 0.8}
    home.worker('--koreader-listened', SIGNAL_AUDIO, '111.0', 'Test iPhone')
    check('A pause behind the Kindle’s place (a later chapter) never moves it back, though the pause is newer', not Fake.koreader('PUT')
          and Fake.places[signal_doc]['device'] == 'KindlePaperWhite4', Fake.places[signal_doc])
    Fake.places[signal_doc] = {**kindle, 'progress': 'not an xpointer', 'percentage': 0.9}
    home.worker('--koreader-listened', SIGNAL_AUDIO, '111.0', 'Test iPhone')
    check('…nor behind a place that goes by its percentage', not Fake.koreader('PUT'), Fake.places[signal_doc])
    Fake.places[signal_doc] = {**kindle, 'progress': '/body/DocFragment[3]/body/p[2]/text().0', 'percentage': 0.4}
    home.worker('--koreader-listened', SIGNAL_AUDIO, '103.0', 'Test iPhone')
    check('…nor behind it in the same chapter (an earlier paragraph)', not Fake.koreader('PUT'), Fake.places[signal_doc])
    Fake.places[signal_doc] = {**kindle, 'progress': '/body/DocFragment[3]/body/p[1]/i/text().5', 'percentage': 0.3}
    home.worker('--koreader-listened', SIGNAL_AUDIO, '106.0', 'Test iPhone')
    check('…nor from inside its paragraph back to the paragraph’s start, though the sentence heard is ahead of it',
          not Fake.koreader('PUT'), Fake.places[signal_doc])
    Fake.places[signal_doc] = {**kindle, 'progress': '/body/DocFragment[1]/body/p[1]/text().0', 'percentage': 0.05}
    Fake.requests.clear()
    home.worker('--koreader-listened', SIGNAL_AUDIO, '111.0', 'Test iPhone')
    put = Fake.koreader('PUT')
    check('A pause ahead of the Kindle’s place (an earlier chapter) moves it to the sentence being read', put
          and put[-1]['body']['progress'] == '/body/DocFragment[3]/body/p[2]/text().0', put[-1]['body'] if put else None)
    Fake.places[signal_doc] = {**kindle, 'progress': '/body/DocFragment[3]/body/p[1]', 'percentage': 0.3}
    Fake.requests.clear()
    home.ask('played', what='book', id=SIGNAL_AUDIO, session=SIGNAL_AUDIO, source='', position=111.48366666666667, listened=30,
             paused=True, done=False, device='Test iPhone')
    wait_for_workers()
    put = Fake.koreader('PUT')
    check('…and a pause in the player ahead of it in the same chapter, at a time with many decimals', put
          and put[-1]['body']['progress'] == '/body/DocFragment[3]/body/p[2]/text().0', put[-1]['body'] if put else None)
    Fake.requests.clear()
    home.ask('played', what='book', id=SIGNAL_AUDIO, session=SIGNAL_AUDIO, source='', position=112.0, listened=30, paused=False,
             done=False, device='Test iPhone')
    wait_for_workers()
    check('…a report while playing moves nothing', not Fake.koreader())
    Fake.places[signal_doc] = {**kindle, 'progress': '/body/DocFragment[1]/body/p[1]/text().0', 'percentage': 0.05,
                               'timestamp': int(time.time()) + 3600}
    Fake.requests.clear()
    home.worker('--koreader-listened', SIGNAL_AUDIO, '111.0', 'Test iPhone')
    check('…and a newer reading place on the server stays, though the pause is ahead of it', not Fake.koreader('PUT') and Fake.koreader('GET'))

    # The server hanging, failing, refusing.
    Fake.reset('hang')
    reply, took = home.ask('bookSyncPlace', id=SIGNAL, device='Test Mac')
    check('KOReader hanging: a place is answered as none in about 6 seconds', reply.get('ok') and place(reply) == {}
          and reply['data']['state'] == 'unreachable' and took < 8, f'{took:.1f} s')
    reply, took = home.ask('setBookSyncPlace', id=SIGNAL, index=1, offset=0, at=time.time(), device='Test Mac', audio='')
    check('…and a save says it wasn’t saved, so the app keeps it', reply['data'].get('saved') is False
          and reply['data'].get('state') == 'unreachable' and took < 8, f'{reply}, {took:.1f} s')
    Fake.reset('refuse')
    reply, _ = home.ask('bookSyncPlace', id=SIGNAL, device='Test Mac')
    check('A refused login: no place, and said', place(reply) == {} and reply['data']['state'] == 'refused', reply)

    # Settings: the books with a place, read in the background.
    Fake.reset()
    Fake.places[signal_doc] = {'document': signal_doc, 'progress': '/body/DocFragment[3]/body/p[2]/text().0', 'percentage': 0.4,
                               'device': 'SoundLeaf', 'device_id': 'S1', 'timestamp': int(time.time()) - 60}
    (home.path / 'koreader-places.json').unlink(missing_ok=True)
    reply, took = home.ask('bookSyncState', device='Test Mac')
    data = reply.get('data') or {}
    check('bookSyncState answers at once, the account and no list yet', data.get('user') == USER and data.get('host') == '127.0.0.1'
          and data.get('state') is None and data.get('books') == [] and took < 2, f'{data}, {took:.1f} s')
    wait_for_workers()
    gets = [r for r in Fake.koreader('GET') if r['path'].startswith('/syncs')]
    gaps = [b['at'] - a['at'] for a, b in zip(gets, gets[1:])]
    check('…read in the background: the login, then each library ebook a third of a second apart',
          Fake.koreader()[0]['path'] == '/users/auth' and len(gets) == 2 and all(g >= 0.3 for g in gaps), [r['path'] for r in Fake.koreader()])
    reply, _ = home.ask('bookSyncState', device='Test Mac')
    data = reply['data']
    check('…then lists the books with a place, newest first, with the login state', data['state'] == 'ok'
          and [b['id'] for b in data['books']] == [SIGNAL] and data['books'][0]['device'] == 'SoundLeaf' and data['books'][0]['percentage'] == 0.4, data)
    Fake.requests.clear()
    home.ask('bookSyncState', device='Test Mac')
    wait_for_workers()
    check('…and not again for ten minutes', not Fake.koreader())
    Fake.reset('refuse')
    places = home.kept('koreader-places.json')
    places['checked'] = 0
    (home.path / 'koreader-places.json').write_text(json.dumps(places))
    home.ask('bookSyncState', device='Test Mac')
    wait_for_workers()
    reply, _ = home.ask('bookSyncState', device='Test Mac')
    check('A refused login shows in Settings', reply['data']['state'] == 'refused', reply['data']['state'])

    # A changed file gets a new id.
    Fake.reset()
    write_epub(media / HARBOR_FILE, {'ch1': CH1, 'ch2': CH2, 'ch3': CH3, 'notes': NOTES}, picture=b'changed')
    home.ask('bookSyncPlace', id=HARBOR, device='Test Mac')
    check('A replaced file gets its new id', home.kept('koreader-docs.json')[HARBOR]['doc'] == koreader_md5(media / HARBOR_FILE) != harbor_doc)

    # Made-up input.
    for fields, what in (({'id': 'not-an-item'}, 'an id that isn’t an item'), ({'index': 4}, 'a chapter past the spine'),
                         ({'offset': 10_000}, 'an offset past its text'), ({'at': 99}, 'a time before 2020'),
                         ({'audio': '../x'}, 'an audiobook that isn’t an item'), ({'device': ''}, 'no device')):
        Fake.reset()
        reply, _ = home.ask('setBookSyncPlace', **{'id': SIGNAL, 'index': 1, 'offset': 0, 'at': time.time(), 'device': 'Test Mac',
                                                   'audio': '', **fields})
        check(f'Refused: {what}, and nothing sent', reply.get('ok') is False and not Fake.koreader('PUT'), reply.get('message'))
    reply, _ = home.ask('preferences')
    check('Keep Audiobooks in Step is a synced preference, on by default', reply['data'].get('keepInStep') is True, reply['data'].get('keepInStep'))


def run_without(home):
    Fake.reset()
    reply, _ = home.ask('serverInfo')
    check('Without koreader: no koreaderSync part', 'koreaderSync' not in reply['data']['parts'], reply['data']['parts'])
    for action, fields in (('bookSyncPlace', {'id': SIGNAL, 'device': 'Test Mac'}), ('bookSyncState', {'device': 'Test Mac'}),
                           ('setBookSyncPlace', {'id': SIGNAL, 'index': 1, 'offset': 0, 'at': time.time(), 'device': 'Test Mac', 'audio': ''})):
        reply, _ = home.ask(action, **fields)
        check(f'Without koreader: {action} refused, naming the part', reply.get('ok') is False and 'KOReader' in reply.get('message', ''), reply.get('message'))
    home.ask('played', what='book', id=SIGNAL_AUDIO, session=SIGNAL_AUDIO, source='', position=111.0, listened=30, paused=True,
             done=False, device='Test iPhone')
    wait_for_workers()
    check('Without koreader: no call to a KOReader server, no KOReader file', not Fake.koreader()
          and not list(home.path.glob('koreader*')), [p.name for p in home.path.glob('koreader*')])


if __name__ == '__main__':
    main()
