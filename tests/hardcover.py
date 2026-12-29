#!/usr/bin/env python3
"""Book ratings and reviews from Hardcover, checked on server/helper.py with a fake Hardcover, changing nothing real:

    tests/hardcover.py

It makes a temporary state folder (MEDIA_MANAGER_HOME) with a made-up settings.json, whose `hardcover` names a fake
token and the address of a small fake Hardcover this script runs on a spare port, and a made-up book library copy, so
the helper never asks Audiobookshelf or anything else. Every book, review and name in it is made up. It never uses the
real token and never asks the real Hardcover. Each check is printed with PASS or FAIL, and all of them are saved in
results/hardcover-checks.json; it exits 1 if any fails. Takes about six minutes.

What can go wrong, each checked below:
- An ISBN-10 not found as itself: it is asked for as ISBN-13 too, and the edition found gives the book.
- A Goodreads id that isn't one (Hardcover has ISBNs filed as Goodreads ids): the matched edition's own is used, and
  only 1 to 9 digits count.
- Title matching: a stub record with the same title and author loses to the one with the most readers; a longer title
  ("The Long Quiet Returns"), another author's book and a subtitle after a colon are told apart. "title author" finding
  nothing that fits, the title alone is searched.
- No match: links only, kept a week (no call meanwhile), and tried again after.
- Hardcover not answering (hangs): bookAbout still answers in about 4 seconds, and doesn't wait again for 6 hours.
- A refused token (401): noted in hardcover.json for Settings, links only, and bookReviews says so.
- A 429: waited out and tried once more, not counted as a failure.
- A week-old rating: answered at once as it is, and read again in the background.
- A server without the hardcover part: links only, no call at all, and bookReviews refused, naming the part.
- Pacing: calls from several helpers at once at least 1.1 s apart.
- Reviews: at most ten, a spoiler flagged, a short one kept, a long one cut to 4,000 characters, no rating or date
  allowed, kept a day, the kept copy answering while Hardcover doesn't, and a refusal with nothing kept.
- The token never shows in a reply, a state file or the helper's output, and it is sent as Hardcover wants it.

A token added from the apps (setHardcover), on a server set up without one:
- Hardcover is asked who it belongs to first: one it refuses is turned down, saying so, with nothing kept; an empty one,
  or one with a line break, is refused before Hardcover is asked.
- One it accepts, pasted with `Bearer ` in front as Hardcover's page shows it: kept without it in a file of its own,
  mode 600, never in the reply; the reply lists the hardcover part, the next call is sent with it, and a refusal noted
  for an earlier token is forgotten.

Goodreads' scores, with a fake Goodreads on another spare port beside the fake Hardcover (a fake Hardcover with no fake
Goodreads beside it leaves Goodreads unread, so no test reads the real one):
- A book's page never waits for Goodreads (hanging), and shows its score once read in the background: one decimal, its
  ratings and reviews, Goodreads' link as before. Only `/book/show/<Hardcover's Goodreads id>`, as Safari; a book with
  no Goodreads id, or a worker given anything but 1 to 9 digits, reads nothing.
- Kept: a score a week, no score a day, a failed read (a hang, a 500) 6 hours, keeping the score read before.
- Blocked (a 429 or 403, a challenge page, a redirect to the sign-in page): noted, nothing read for a day, the
  kept scores still answer, and read again after the day.
- A score outside 0 to 5 or with no ratings is none; a score given as text is read.
- Three helpers at once read at least 3 seconds apart; the library sweep reads Goodreads after every Hardcover call and
  stops at a block; Discover's book page starts the read too; three failed reads in a row hold every read 6 hours.
- The Books screen's read-ahead (`screen`) reads its book pages without reading Goodreads (578); the 10-minute
  read-ahead (helper.py --warm) starts the sweep by itself (579).

Goodreads' reviews and the sweep over Discover's books (tests/failure-modes.md 561-576), in a home of their own:
- Reviews from the page read for the score, from its own page data: the ten most liked, each by its own reviewer, markup
  out and <br> breaking paragraphs, the day from milliseconds, 0 or 7 stars none, a spoiler inside one folding it whole,
  a name cut at 60 characters and the text at 2,000, likes given as text 0, entries without text or a reviewer left out.
- The ratings carry the Goodreads id and how many are kept; goodreadsReviews answers from what is kept with Goodreads
  hanging, refuses anything but an id and a server without the hardcover part; a page without its review list, or with
  a broken one, keeps them; an empty one keeps none; the file keeps the 300 books read last, mode 600.
- The sweep: the library's books, then Discover's as it showed them, then the top lists', each once, 3 s apart; their
  Goodreads ids asked together, kept a week, 100 a call, at most 300 books; Hardcover not answering asked again after
  6 hours; a 503 or a hang three times in a row holding every read 6 hours, with bookBrowse answering at once; a block
  stopping it; a slow sweep not holding up a library book's Hardcover match; no library still reading Discover's books.
"""
import contextlib
import http.server
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import traceback

ROOT = Path(__file__).resolve().parent.parent
HELPER = ROOT / 'server/helper.py'
TOKEN = 'fake-hardcover-token-for-tests-0123456789'
ADDED = 'fake-token-added-from-the-apps-9876543210'
RESULTS = []

# The library: four made-up books. Signal Fires has an ISBN-10 Hardcover files only as ISBN-13; The Long Quiet and
# Harbor have no ISBN; Nowhere Book is on no list.
LIBRARY = [('aaaaaaaa-0000-4000-8000-000000000001', 'Signal Fires', ['Ada Quill'], '0-306-40615-2'),
           ('aaaaaaaa-0000-4000-8000-000000000002', 'The Long Quiet', ['Bo Mender'], ''),
           ('aaaaaaaa-0000-4000-8000-000000000003', 'Harbor', ['Cy Voss'], ''),
           ('aaaaaaaa-0000-4000-8000-000000000004', 'Nowhere Book', ['Dee Null'], '9780000000002')]
SIGNAL, QUIET, HARBOR, NOWHERE = (row[0] for row in LIBRARY)


def a_book(id, title, author, readers, rating=4.26, ratings=1234, reviews=56, series=None, mappings=()):
    return {'id': id, 'title': title, 'subtitle': None, 'slug': title.lower().replace(' ', '-').replace(':', ''),
            'rating': rating, 'ratings_count': ratings, 'reviews_count': reviews, 'users_count': readers,
            'users_read_count': readers // 2, 'release_year': 2019, 'pages': 320,
            'description': f'{title} is a made-up book for the tests, long enough to count as a description.',
            'cached_contributors': [{'author': {'name': author}, 'contribution': None}],
            'cached_tags': {'Genre': [{'tag': 'Science Fiction', 'count': 9}, {'tag': 'Fiction', 'count': 4}],
                            'Mood': [{'tag': 'adventurous', 'count': 7}]},
            'image': {'url': f'https://assets.hardcover.app/editions/{id}/cover.jpg'},
            'book_series': series or [], 'book_mappings': [{'external_id': e, 'edition_id': d} for e, d in mappings]}


class Fake:
    """Hardcover as the helper sees it: one GraphQL endpoint. `mode` is ok, hang (answers after 10 s, past the
    helper's 8), refuse (401) or 429 (the next call only, then ok). Every call is logged with its time."""
    mode = 'ok'
    log = []
    lock = threading.Lock()
    books = {b['id']: b for b in [
        a_book(101, 'Signal Fires', 'Ada Quill', 500, series=[
            {'featured': False, 'position': 4, 'series': {'id': 90, 'name': 'Quill Omnibus', 'books_count': 9, 'primary_books_count': 9}},
            {'featured': True, 'position': 1, 'series': {'id': 70, 'name': 'Signal Cycle', 'books_count': 5, 'primary_books_count': 3}}],
            mappings=[('1785031139', 9001), ('31337', 9002), ('4242', 9000)]),
        a_book(201, 'The Long Quiet: A Novel', 'Bo Mender', 900, rating=3.94, ratings=310, reviews=12, mappings=[('1785031139', 8000)]),
        a_book(202, 'The Long Quiet', 'Bo Mender', 3, rating=0, ratings=0, reviews=0),     # A stub.
        a_book(203, 'The Long Quiet Returns', 'Bo Mender', 5000),
        a_book(204, 'The Long Quiet', 'Someone Else', 9000),
        a_book(301, 'Harbor', 'Cy Voss', 120, rating=4.05, mappings=[('5150', 7000)]),
        a_book(302, 'Harbor Lights', 'Cy Voss', 800),
        # Discover's: trending or next in a series, and on the top lists. 405's only Goodreads id is an ISBN.
        *[a_book(400 + n, f'Discover Book {n}', 'Eve Lumen', 100 * n, mappings=[(str(7000 + n), 6000 + n)]) for n in range(1, 5)],
        a_book(405, 'Discover Book 5', 'Eve Lumen', 50, mappings=[('1785031139', 6005)])]}
    editions = [{'id': 9000, 'isbn_13': '9780306406157', 'isbn_10': None, 'book': 101},
                {'id': 9003, 'isbn_13': '9781111111113', 'isbn_10': None, 'book': 302}]
    searches = {'The Long Quiet Bo Mender': [204, 203, 202, 201], 'Harbor Cy Voss': [302], 'Harbor': [302, 301]}
    reviews = {101: [{'rating': 4.5, 'review_raw': 'First paragraph.\n\n\n\nSecond   paragraph, after blank lines.',
                      'review_has_spoilers': False, 'likes_count': 40, 'reviewed_at': '2026-03-01T00:00:00',
                      'user': {'username': 'reader_one'}},
                     {'rating': None, 'review_raw': 'Short and sweet!', 'review_has_spoilers': False, 'likes_count': 30,
                      'reviewed_at': None, 'user': {'username': 'reader_two'}},
                     {'rating': 2.0, 'review_raw': 'The ending: the beacon was lit by the narrator all along.',
                      'review_has_spoilers': True, 'likes_count': 20, 'reviewed_at': '2025-11-30T00:00:00',
                      'user': {'username': 'reader_three'}},
                     {'rating': 5.0, 'review_raw': 'word ' * 1000, 'review_has_spoilers': False, 'likes_count': 10,
                      'reviewed_at': '2024-01-02T00:00:00', 'user': {'username': 'reader_four'}}]
               + [{'rating': 3.0, 'review_raw': f'Review number {n}.', 'review_has_spoilers': False, 'likes_count': 5 - n,
                   'reviewed_at': '2023-05-05T00:00:00', 'user': {'username': f'reader_{n + 5}'}} for n in range(8)]}

    @classmethod
    def calls(cls, kind=None):
        with cls.lock:
            return [c for c in cls.log if kind is None or c['kind'] == kind]

    @classmethod
    def reset(cls, mode='ok'):
        with cls.lock:
            cls.mode, cls.log = mode, []

    @classmethod
    def answer(cls, request):
        query, variables = request.get('query') or '', request.get('variables') or {}
        if query.replace(' ', '') == '{me{id}}':     # Whose token it is, asked before an added one is kept.
            return 'me', {'data': {'me': [{'id': 7}]}}
        kind = next(k for k in ('user_books', 'editions', 'search', 'books_trending', 'books', 'other') if k == 'other' or k + '(' in query)
        if kind == 'books_trending':     # Discover's month: two of Discover's books.
            return kind, {'data': {'books_trending': {'ids': [402, 401]}}}
        if kind == 'editions':
            found = [e for e in cls.editions if e['isbn_13'] in (variables.get('i13') or []) or e['isbn_10'] in (variables.get('i10') or [])]
            return kind, {'data': {'editions': [{'id': e['id'], 'book': cls.books[e['book']]} for e in found]}}
        if kind == 'search':
            hits = [{'document': {'id': str(i), 'title': cls.books[i]['title'], 'author_names': [cls.books[i]['cached_contributors'][0]['author']['name']],
                                  'users_count': cls.books[i]['users_count']}} for i in cls.searches.get(variables.get('q'), [])]
            return kind, {'data': {'search': {'results': {'found': len(hits), 'hits': hits}}}}
        if kind == 'books' and 'ids' in variables:     # Discover's books' Goodreads ids, asked together.
            return kind, {'data': {'books': [cls.books[i] for i in variables['ids'] if i in cls.books]}}
        if kind == 'books':
            return kind, {'data': {'books': [cls.books[variables['id']]] if variables.get('id') in cls.books else []}}
        if kind == 'user_books':
            rows = [{**r, 'book': {'slug': cls.books[variables['id']]['slug']}} for r in cls.reviews.get(variables.get('id'), [])]
            return kind, {'data': {'user_books': rows[:10]}}
        return kind, {'errors': [{'message': 'unknown query'}]}


def a_goodreads_page(rating=None, title='A Made-up Book', said=None):
    """A book page as Goodreads serves one: its structured data near the top, with a rating (value, ratings, reviews)
    where it has one, and its own page data with the reviews it shows (`said`: a list, or 'broken' for a list that isn't
    one) where given."""
    book = {'@context': 'https://schema.org', '@type': 'Book', 'name': title, 'bookFormat': 'Hardcover', 'inLanguage': 'English'}
    if rating:
        book['aggregateRating'] = {'@type': 'AggregateRating', 'ratingValue': rating[0], 'ratingCount': rating[1], 'reviewCount': rating[2]}
    data = ''
    if said is not None:
        edges = 'broken' if said == 'broken' else [{'__typename': 'BookReviewsEdge', 'node': {'__ref': f'Review:kca://review/{n}'}}
                                                   for n in range(len(said))]
        apollo = {'ROOT_QUERY': {'__typename': 'Query', 'getReviews': {'__typename': 'BookReviewsConnection', 'edges': edges}},
                  **{f'User:{id}': {'__typename': 'User', 'legacyId': id, 'name': name, 'isAuthor': False} for id, name in PEOPLE.items()}}
        for n, review in enumerate(said if said != 'broken' else []):
            apollo[f'Review:kca://review/{n}'] = {'__typename': 'Review', 'id': f'kca://review/{n}', **review}
        data = f'<script id="__NEXT_DATA__" type="application/json">{json.dumps({"props": {"pageProps": {"apolloState": apollo}}})}</script>'
    return (f'<!DOCTYPE html><html><head><title>{title}</title><script type="application/ld+json">{json.dumps(book)}</script>'
            f'</head><body>{"<div>made up</div>" * 200}{data}</body></html>')


# Goodreads reviewers and reviews, made up. 14's name is far too long; 99 is no one on the page.
PEOPLE = {11: 'Wren Alder', 12: 'Oskar Fenn', 13: 'Mira Quell', 14: 'Tobias ' * 150}
NEW_YEAR = 1_767_225_600_000     # 2026-01-01, in milliseconds, as Goodreads gives times.


def a_review(user, text, rating=4, likes=0, made=NEW_YEAR, spoiler=False):
    return {'creator': {'__ref': f'User:{user}'}, 'text': text, 'rating': rating, 'likeCount': likes, 'createdAt': made,
            'spoilerStatus': spoiler, 'commentCount': 0}


SAID = [a_review(11, 'First paragraph.<br /><br />Second <b>paragraph</b>, with <a href="https://example.com/x">a link</a>.', 5, 40),
        a_review(12, 'Not rated, only words.', 0, 30),
        a_review(13, 'Fine until <input type="checkbox" class="spoiler__control" id="s1" /><label class="spoiler" for="s1">'
                     'the narrator lit the beacon</label>, then great.', 4, 20),
        a_review(11, 'Marked a spoiler as a whole.', 3, 10, spoiler=True),
        a_review(14, 'A name far too long.', 2, 5),
        a_review(12, 'word ' * 1000, 4, 4),
        a_review(13, 'Seven stars is no rating.', 7, 3),
        a_review(12, 'Likes given as text.', 4, '12'),
        a_review(11, 'A time in seconds.', 4, 2, made=1_700_000_000),
        a_review(13, '', 4, 50),                                                     # No text.
        a_review(99, 'Nobody on the page wrote this.', 4, 60),                       # No reviewer.
        {'text': 'No creator at all.', 'rating': 4, 'likeCount': 70, 'createdAt': NEW_YEAR},
        a_review(12, 'The tenth kept.', 4, 1),
        a_review(13, 'The eleventh, left out.', 4, 0)]


CHALLENGE = ('<!DOCTYPE html><html><head><script>window.gokuProps = {"key": "made-up"};</script></head>'
             '<body>Please verify you are a human.</body></html>')


class Goodreads:
    """Goodreads' book pages as the helper reads them. `mode` is ok, hang (answers after 10 s, past the helper's 8),
    challenge (a 202 with a challenge page), signin (a redirect to the sign-in page), or a status: 403, 429, 500 or 503.
    Every request is logged with its time."""
    mode = 'ok'
    log = []
    pages = {}
    lock = threading.Lock()

    @classmethod
    def reset(cls, mode='ok'):
        with cls.lock:
            cls.mode, cls.log = mode, []
            cls.pages = {'4242': a_goodreads_page((4.12, 98765, 4321), 'Signal Fires'), '5150': a_goodreads_page(None, 'Harbor'),
                         '6160': a_goodreads_page((3.5, 10, 2))}

    @classmethod
    def reads(cls):
        """The book pages asked for."""
        with cls.lock:
            return [c for c in cls.log if c['path'].startswith('/book/show/')]


class GoodreadsHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with Goodreads.lock:
            mode, page = Goodreads.mode, Goodreads.pages.get(self.path.removeprefix('/book/show/'))
            Goodreads.log.append({'at': time.time(), 'path': self.path, 'agent': self.headers.get('user-agent') or '', 'mode': mode})
        if mode == 'hang':
            time.sleep(10)
        status, body, more = 200, page, {}
        if self.path == '/user/sign_in':
            body = '<!DOCTYPE html><html><body>Sign in to Goodreads</body></html>'
        elif mode == 'challenge':
            status, body = 202, CHALLENGE
        elif mode == 'signin':
            status, body, more = 302, '', {'location': '/user/sign_in'}
        elif mode in ('403', '429', '500', '503'):
            status, body = int(mode), 'Request refused'
        elif page is None:
            status, body = 404, 'Page not found'
        data = body.encode()
        with contextlib.suppress(OSError):
            self.send_response(status)
            for name, value in {'content-type': 'text/html; charset=utf-8', 'content-length': str(len(data)), **more}.items():
                self.send_header(name, value)
            self.end_headers()
            self.wfile.write(data)

    def log_message(self, *_):
        pass


class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get('content-length') or 0)) or b'{}')
        kind, reply = Fake.answer(body)
        with Fake.lock:
            mode = Fake.mode
            if mode == '429':
                Fake.mode = 'ok'
            Fake.log.append({'at': time.time(), 'kind': kind, 'variables': body.get('variables') or {}, 'mode': mode,
                             'authorization': self.headers.get('authorization'), 'type': self.headers.get('content-type'),
                             'agent': self.headers.get('user-agent'), 'path': self.path})
        if mode == 'hang':
            time.sleep(10)
        status = {'refuse': 401, '429': 429}.get(mode, 200)
        if status == 401:
            reply = {'error': 'invalid_token', 'error_description': 'Token is not associated with a user'}
        elif status == 429:
            reply = {'error': 'Too Many Requests', 'message': 'API rate limit exceeded. Try again in 1 seconds.'}
        data = json.dumps(reply).encode()
        with contextlib.suppress(OSError):
            self.send_response(status)
            self.send_header('content-type', 'application/json')
            self.send_header('content-length', str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    def log_message(self, *_):
        pass


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': str(detail)})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


class Home:
    """The temporary state folder, with or without the hardcover part."""

    def __init__(self, port, hardcover=True, goodreads=None, token=True):
        self.path = Path(tempfile.mkdtemp(prefix='hardcover-check-'))
        nowhere = {'url': 'http://127.0.0.1:9', 'key': 'made-up'}
        settings = {'media': str(self.path / 'media'), 'services': {}, 'jellyfin': nowhere, 'radarr': nowhere,
                    'sonarr': nowhere, 'prowlarr': nowhere, 'seerr': nowhere,
                    'audiobookshelf': {'url': 'http://127.0.0.1:9', 'login': {'username': 'x', 'password': 'x'}, 'streamPort': 9}}
        if hardcover:
            settings['hardcover'] = {'token': TOKEN, 'url': f'http://127.0.0.1:{port}/v1/graphql'}
            if not token:     # Set up without one: setHardcover adds it.
                del settings['hardcover']['token']
        if goodreads:
            settings['goodreads'] = {'url': f'http://127.0.0.1:{goodreads}', 'sweepGap': 4}     # A minute, really.
        (self.path / 'settings.json').write_text(json.dumps(settings))
        (self.path / 'server.json').write_text(json.dumps({'name': 'test-server'}))
        self.environment = {**{k: v for k, v in os.environ.items() if not k.startswith(('MEDIA_MANAGER_', 'SSH_'))},
                            'MEDIA_MANAGER_HOME': str(self.path)}

    def stamp_library(self):
        """The library as the helper keeps it for two minutes, made fresh before each call so it never asks Audiobookshelf."""
        books = [{'id': id, 'items': [id], 'title': title, 'subtitle': '', 'authors': authors, 'year': '2019', 'series': '',
                  'volume': '', 'ebook': {'item': id, 'size': 1000}, 'audiobook': None, 'added': 1.0, 'picture': None}
                 for id, title, authors, _ in LIBRARY]
        about = {id: {'description': '', 'genres': [], 'publisher': '', 'published': '', 'language': 'en', 'isbn': isbn,
                      'asin': '', 'chapters': [], 'audioFiles': 0, 'ebookFormat': 'epub', 'ebook': id, 'audio': None}
                 for id, _, _, isbn in LIBRARY}
        (self.path / 'book-library.json').write_text(json.dumps({'time': time.time(), 'reply': {'books': books}, 'files': {}, 'about': about}))

    def ask(self, action, **fields):
        """One request, as the apps send it: the reply and how long it took."""
        self.stamp_library()
        started = time.time()
        done = subprocess.run([sys.executable, str(HELPER)], input=json.dumps({'action': action, **fields}).encode(),
                              capture_output=True, timeout=60, env=self.environment)
        took = time.time() - started
        if TOKEN.encode() in done.stdout + done.stderr:
            check(f'{action}: the token stays out of the reply and output', False)
        try:
            return json.loads(done.stdout), took
        except ValueError:
            return {'ok': False, 'message': 'not JSON: ' + done.stderr.decode()[-300:]}, took

    def worker(self, *arguments):
        """The helper as a background worker (--goodreads <id>, --hardcover-library), waited for."""
        self.stamp_library()
        subprocess.run([sys.executable, str(HELPER), *arguments], capture_output=True, timeout=120, env=self.environment)

    def kept(self, name='hardcover.json'):
        with contextlib.suppress(OSError, ValueError):
            return json.loads((self.path / name).read_text())
        return {}

    def change(self, name, change):
        kept = self.kept(name)
        change(kept)
        (self.path / name).write_text(json.dumps(kept))

    def forget(self):
        for name in ('hardcover.json', 'hardcover-reviews.json'):
            (self.path / name).unlink(missing_ok=True)

    def no_token_left(self):
        """The token in no file the helper wrote, settings.json aside."""
        return not any(TOKEN in path.read_text(errors='replace') for path in self.path.iterdir()
                       if path.is_file() and path.name != 'settings.json')


def wait_for_workers(most=30):
    """The helper matches and reads Goodreads in the background (helper.py --hardcover, --goodreads): wait until none
    is running, at most `most` seconds."""
    for _ in range(most * 10):
        if subprocess.run(['pgrep', '-f', f'{HELPER} --(hardcover|goodreads)'], capture_output=True).returncode:
            return
        time.sleep(0.1)


def ratings(reply):
    return ((reply.get('data') or {}).get('ratings')) or {}


def main():
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_address[1]
    site = http.server.ThreadingHTTPServer(('127.0.0.1', 0), GoodreadsHandler)
    site.daemon_threads = True
    threading.Thread(target=site.serve_forever, daemon=True).start()
    home = Home(port)
    try:
        run_added(port)
        run(home, port)
        check('Goodreads unread where a fake Hardcover has no fake Goodreads beside it', not (home.path / 'goodreads.json').exists())
        goodreads_home = Home(port, goodreads=site.server_address[1])
        try:
            run_goodreads(goodreads_home)
        finally:
            wait_for_workers()
            check('Goodreads: no file the helper wrote holds the token', goodreads_home.no_token_left())
            shutil.rmtree(goodreads_home.path, ignore_errors=True)
        sweep_home = Home(port, goodreads=site.server_address[1])
        try:
            run_goodreads_reviews(sweep_home, port)
            run_goodreads_sweep(sweep_home)
        finally:
            wait_for_workers(90)
            shutil.rmtree(sweep_home.path, ignore_errors=True)
    except Exception:     # Or the summary below, in `finally`, would end the run as passed.
        check('The checks ran to the end', False, traceback.format_exc(limit=-3))
    finally:
        wait_for_workers()
        server.shutdown()
        site.shutdown()
        check('No file the helper wrote holds the token', home.no_token_left())
        shutil.rmtree(home.path, ignore_errors=True)
        out = ROOT / 'results'
        out.mkdir(exist_ok=True)
        (out / 'hardcover-checks.json').write_text(json.dumps(RESULTS, indent=1))
        failed = [r for r in RESULTS if not r['ok']]
        print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/hardcover-checks.json')
        sys.exit(1 if failed else 0)


def run_added(port):
    """A token added from the apps, on a server set up without one."""
    home = Home(port, token=False)
    try:
        reply, _ = home.ask('serverInfo')
        check('Added token: a server without one lists no hardcover part',
              'hardcover' not in (reply.get('data') or {}).get('parts', ['hardcover']), reply)
        Fake.reset()
        for wrong in ('', '   ', 'line\nbreak'):
            reply, _ = home.ask('setHardcover', token=wrong)
            check(f'Added token: {wrong!r} refused before Hardcover is asked', not reply.get('ok') and not Fake.calls(), reply)
        Fake.reset('refuse')
        reply, _ = home.ask('setHardcover', token='turned-down-token')
        check('Added token: one Hardcover refuses is turned down, saying so',
              not reply.get('ok') and 'didn’t accept that token' in (reply.get('message') or ''), reply)
        check('Added token: nothing kept for one turned down', not (home.path / 'hardcover-token.json').exists())
        reply, _ = home.ask('serverInfo')
        check('Added token: still no hardcover part after one turned down',
              'hardcover' not in (reply.get('data') or {}).get('parts', ['hardcover']), reply)
        home.change('hardcover.json', lambda kept: kept.update(refused=time.time()))
        Fake.reset()
        reply, _ = home.ask('setHardcover', token='Bearer ' + ADDED)
        check('Added token: one Hardcover accepts is kept, and the reply lists the hardcover part',
              reply.get('ok') and 'hardcover' in (reply.get('data') or {}).get('parts', []), reply)
        check('Added token: never in the reply', ADDED not in json.dumps(reply))
        asked = Fake.calls('me')
        check('Added token: Hardcover asked whose it is, sent without the pasted Bearer twice',
              len(asked) == 1 and asked[0]['authorization'] == 'Bearer ' + ADDED, asked)
        kept = home.path / 'hardcover-token.json'
        check('Added token: kept in its own file, mode 600, as pasted less Bearer',
              kept.exists() and kept.stat().st_mode & 0o777 == 0o600 and json.loads(kept.read_text()).get('token') == ADDED,
              oct(kept.stat().st_mode & 0o777) if kept.exists() else 'no file')
        check('Added token: a refusal noted for an earlier token forgotten', 'refused' not in home.kept(), home.kept())
        Fake.reset()
        reply, _ = home.ask('serverInfo')
        check('Added token: the next call lists the hardcover part', 'hardcover' in (reply.get('data') or {}).get('parts', []), reply)
        home.ask('bookAbout', id=SIGNAL)
        wait_for_workers()
        sent = {c['authorization'] for c in Fake.calls()}
        check('Added token: Hardcover asked with it afterwards', sent == {'Bearer ' + ADDED}, sent)
    finally:
        wait_for_workers()
        shutil.rmtree(home.path, ignore_errors=True)


def run(home, port):
    reply, _ = home.ask('serverInfo')
    check('serverInfo lists the hardcover part', 'hardcover' in (reply.get('data') or {}).get('parts', []), reply)

    # By ISBN.
    Fake.reset()
    reply, took = home.ask('bookAbout', id=SIGNAL)
    found = ratings(reply).get('hardcover') or {}
    check('ISBN: bookAbout answers with the Hardcover rating, within 4 s', reply.get('ok') and found.get('id') == 101 and took < 4.5,
          f'{took:.1f} s, {found}')
    check('ISBN: score to one decimal, ratings and reviews counts, the book’s page',
          found.get('score') == 4.3 and found.get('votes') == 1234 and found.get('reviews') == 56
          and found.get('url') == 'https://hardcover.app/books/signal-fires', found)
    check('ISBN: the featured series, as Book 1 of its 3 whole-numbered books',
          found.get('series') == {'name': 'Signal Cycle', 'position': 1, 'count': 3}, found.get('series'))
    calls = Fake.calls()
    check('ISBN: one call, asking for the ISBN-10 as ISBN-13 too', len(calls) == 1 and calls[0]['kind'] == 'editions'
          and calls[0]['variables'].get('i13') == ['9780306406157'] and calls[0]['variables'].get('i10') == ['0306406152'],
          [(c['kind'], c['variables']) for c in calls])
    check('The token goes as Hardcover wants it, with a plain User-Agent',
          calls and calls[0]['authorization'] == 'Bearer ' + TOKEN and calls[0]['type'] == 'application/json'
          and calls[0]['agent'] == 'Prism/1')
    check('Goodreads: the matched edition’s own id, not an ISBN filed as one',
          ratings(reply).get('goodreads', {}).get('url') == 'https://www.goodreads.com/book/show/4242', ratings(reply).get('goodreads'))
    check('StoryGraph: a search for the ISBN, as ISBN-13', ratings(reply).get('storygraph', {}).get('url')
          == 'https://app.thestorygraph.com/browse?search_term=9780306406157', ratings(reply).get('storygraph'))
    check('The rest of bookAbout is as before', all(k in (reply.get('data') or {}) for k in ('description', 'chapters', 'readAlong', 'isbn')))
    wait_for_workers()
    Fake.reset()
    reply, took = home.ask('bookAbout', id=SIGNAL)
    check('A match is kept: no call the second time', (ratings(reply).get('hardcover') or {}).get('id') == 101 and not Fake.calls()
          and took < 2, f'{took:.1f} s, {len(Fake.calls())} calls')

    # By title, a stub losing to the real record.
    Fake.reset()
    reply, took = home.ask('bookAbout', id=QUIET)
    found = ratings(reply).get('hardcover') or {}
    check('Title: the record with the most readers wins over a stub, a longer title and another author’s book',
          found.get('id') == 201 and found.get('score') == 3.9, found)
    check('Title: "title author" searched, then that book read', [c['kind'] for c in Fake.calls()] == ['search', 'books']
          and Fake.calls()[0]['variables'].get('q') == 'The Long Quiet Bo Mender', [(c['kind'], c['variables']) for c in Fake.calls()])
    check('Goodreads: no real id (only an ISBN filed as one), so a search', ratings(reply).get('goodreads', {}).get('url')
          == 'https://www.goodreads.com/search?q=The%20Long%20Quiet%20Bo%20Mender', ratings(reply).get('goodreads'))
    wait_for_workers()

    # Title alone, after "title author" finds nothing that fits.
    Fake.reset()
    reply, took = home.ask('bookAbout', id=HARBOR)
    found = ratings(reply).get('hardcover') or {}
    check('Title alone: found when "title author" has nothing that fits', found.get('id') == 301,
          f'{found}, {[(c["kind"], c["variables"].get("q")) for c in Fake.calls()]}')
    wait_for_workers()

    # No match.
    Fake.reset()
    reply, took = home.ask('bookAbout', id=NOWHERE)
    check('No match: links only, the search links by ISBN', reply.get('ok') and ratings(reply).get('hardcover') is None
          and ratings(reply).get('goodreads', {}).get('url') == 'https://www.goodreads.com/search?q=9780000000002'
          and ratings(reply).get('storygraph', {}).get('url') == 'https://app.thestorygraph.com/browse?search_term=9780000000002',
          ratings(reply))
    check('No match: the ISBN, then "title author", then the title asked for',
          [c['kind'] for c in Fake.calls()] == ['editions', 'search', 'search'], [c['kind'] for c in Fake.calls()])
    wait_for_workers()
    Fake.reset()
    home.ask('bookAbout', id=NOWHERE)
    check('No match is kept: no call the next time', not Fake.calls(), len(Fake.calls()))
    home.change('hardcover.json', lambda kept: kept['matched'][NOWHERE].update(at=time.time() - 8 * 86400))
    home.ask('bookAbout', id=NOWHERE)
    wait_for_workers()
    check('No match is tried again after a week', Fake.calls('editions'), len(Fake.calls()))

    # A week-old rating.
    Fake.books[101]['rating'] = 3.61
    home.change('hardcover.json', lambda kept: kept['books']['101'].update(at=time.time() - 8 * 86400))
    Fake.reset()
    reply, took = home.ask('bookAbout', id=SIGNAL)
    check('A week-old rating is answered at once, as it was', (ratings(reply).get('hardcover') or {}).get('score') == 4.3 and took < 2,
          f'{took:.1f} s, {ratings(reply).get("hardcover")}')
    wait_for_workers()
    reply, _ = home.ask('bookAbout', id=SIGNAL)
    check('…and read again in the background', [c['kind'] for c in Fake.calls()] == ['books']
          and (ratings(reply).get('hardcover') or {}).get('score') == 3.6, f'{[c["kind"] for c in Fake.calls()]}, {ratings(reply).get("hardcover")}')

    # Hardcover not answering.
    home.forget()
    Fake.reset('hang')
    reply, took = home.ask('bookAbout', id=SIGNAL)
    check('Hardcover hanging: bookAbout answers in about 4 s, with the links', reply.get('ok') and took < 5.5
          and ratings(reply).get('hardcover') is None and 'goodreads' in ratings(reply), f'{took:.1f} s')
    wait_for_workers()
    Fake.reset('ok')
    reply, took = home.ask('bookAbout', id=SIGNAL)
    check('A failed call is kept 6 hours: no call and no wait meanwhile', not Fake.calls() and took < 2
          and ratings(reply).get('hardcover') is None, f'{took:.1f} s, {len(Fake.calls())} calls')
    check('A failed call isn’t a refused token', 'refused' not in home.kept(), home.kept().get('refused'))

    # A 429.
    home.forget()
    Fake.reset('429')
    reply, took = home.ask('bookAbout', id=SIGNAL)
    wait_for_workers()
    check('A 429 is waited out and tried once more', len(Fake.calls()) == 2 and Fake.calls()[0]['mode'] == '429'
          and Fake.calls()[1]['at'] - Fake.calls()[0]['at'] >= 1.1 and (home.kept().get('matched', {}).get(SIGNAL) or {}).get('id') == 101,
          [(c['kind'], c['mode']) for c in Fake.calls()])

    # A refused token.
    home.forget()
    Fake.reset('refuse')
    reply, took = home.ask('bookAbout', id=SIGNAL)
    wait_for_workers()
    check('A refused token: links only', reply.get('ok') and ratings(reply).get('hardcover') is None and 'storygraph' in ratings(reply))
    check('A refused token is noted with its time, for Settings', isinstance(home.kept().get('refused'), (int, float)), home.kept())
    reply, _ = home.ask('bookReviews', hardcover=101)
    check('A refused token: bookReviews says so', not reply.get('ok') and 'token' in (reply.get('message') or ''), reply)

    # Reviews.
    home.forget()
    Fake.reset()
    home.ask('bookAbout', id=SIGNAL)
    wait_for_workers()
    Fake.reset()
    reply, took = home.ask('bookReviews', hardcover=101)
    data = reply.get('data') or {}
    reviews = data.get('reviews') or []
    check('Reviews: at most ten, most liked first', reply.get('ok') and len(reviews) == 10 and reviews[0]['user'] == 'reader_one'
          and [r['likes'] for r in reviews] == sorted([r['likes'] for r in reviews], reverse=True), [r.get('user') for r in reviews])
    check('Reviews: the book’s page on Hardcover', data.get('url') == 'https://hardcover.app/books/signal-fires', data.get('url'))
    check('Reviews: paragraphs kept, extra blank lines and spaces gone', reviews and reviews[0]['text'] == 'First paragraph.\n\nSecond paragraph, after blank lines.',
          reviews and reviews[0]['text'])
    check('Reviews: a short one kept, with no rating and no date', len(reviews) > 1 and reviews[1]['text'] == 'Short and sweet!'
          and reviews[1]['rating'] is None and reviews[1]['date'] == '', reviews[1:2])
    check('Reviews: a spoiler flagged, the date as a day', len(reviews) > 2 and reviews[2]['spoiler'] is True and reviews[2]['date'] == '2025-11-30'
          and reviews[0]['spoiler'] is False and reviews[2]['rating'] == 2.0, reviews[2:3])
    check('Reviews: a long one cut to 4,000 characters', len(reviews) > 3 and len(reviews[3]['text']) <= 4000 and reviews[3]['text'].endswith('…'),
          len(reviews[3]['text']) if len(reviews) > 3 else None)
    Fake.reset()
    reply, _ = home.ask('bookReviews', hardcover=101)
    check('Reviews are kept a day: no call the second time', reply.get('ok') and not Fake.calls(), len(Fake.calls()))
    home.change('hardcover-reviews.json', lambda kept: kept['101'].update(at=time.time() - 2 * 86400))
    Fake.reset('hang')
    reply, took = home.ask('bookReviews', hardcover=101)
    check('Reviews: the kept copy answers while Hardcover doesn’t', reply.get('ok') and len((reply.get('data') or {}).get('reviews') or []) == 10,
          f'{took:.1f} s')
    wait_for_workers()
    reply, _ = home.ask('bookReviews', hardcover=202)
    check('Reviews: nothing kept and Hardcover not answering is a refusal', not reply.get('ok') and 'Hardcover' in (reply.get('message') or ''), reply)
    Fake.reset()
    reply, _ = home.ask('bookReviews', hardcover=202)
    check('Reviews: none is an empty list', reply.get('ok') and (reply.get('data') or {}).get('reviews') == [], reply)
    reply, _ = home.ask('bookReviews', hardcover='101')
    check('bookReviews takes a whole number only', not reply.get('ok') and 'not allowed' in (reply.get('message') or ''), reply)

    # Pacing, across helpers asking at once.
    home.forget()
    Fake.reset()
    askers = [threading.Thread(target=home.ask, args=('bookReviews',), kwargs={'hardcover': id}) for id in (101, 201, 301, 302)]
    for one in askers:
        one.start()
    for one in askers:
        one.join()
    times = sorted(c['at'] for c in Fake.calls())
    gaps = [b - a for a, b in zip(times, times[1:])]
    check('Pacing: four helpers at once, each call at least 1.1 s after the last', len(times) == 4 and min(gaps) >= 1.1,
          [round(g, 2) for g in gaps])

    # A server without the hardcover part.
    plain = Home(port, hardcover=False)
    try:
        reply, _ = plain.ask('serverInfo')
        check('Without a token: serverInfo leaves hardcover out', 'hardcover' not in (reply.get('data') or {}).get('parts', ['hardcover']))
        Fake.reset()
        reply, took = plain.ask('bookAbout', id=QUIET)
        check('Without a token: bookAbout has the Goodreads and StoryGraph links alone, at once',
              reply.get('ok') and ratings(reply).get('hardcover') is None and took < 2
              and ratings(reply).get('goodreads', {}).get('url') == 'https://www.goodreads.com/search?q=The%20Long%20Quiet%20Bo%20Mender'
              and ratings(reply).get('storygraph', {}).get('url') == 'https://app.thestorygraph.com/browse?search_term=The%20Long%20Quiet%20Bo%20Mender',
              ratings(reply))
        reply, _ = plain.ask('bookReviews', hardcover=101)
        check('Without a token: bookReviews refused, naming what is missing', not reply.get('ok') and 'Hardcover token' in (reply.get('message') or ''), reply)
        wait_for_workers()
        check('Without a token: no call to Hardcover at all', not Fake.calls(), len(Fake.calls()))
    finally:
        shutil.rmtree(plain.path, ignore_errors=True)



def run_goodreads(home):
    day = 86_400
    goodreads = lambda reply: ratings(reply).get('goodreads') or {}
    paths = lambda: [c['path'] for c in Goodreads.reads()]

    def age(id, by, blocked=False):
        """Makes a book’s Goodreads read `by` seconds older, or the block."""
        def change(kept):
            if blocked:
                kept['blocked'] -= by
            else:
                kept['books'][id].update(at=kept['books'][id].get('at', 0) - by, tried=kept['books'][id]['tried'] - by)
        home.change('goodreads.json', change)

    # The Books screen read ahead: its book pages leave Goodreads to the sweep.
    Fake.reset()
    Goodreads.reset()
    reply, _ = home.ask('screen', names=['books'], fresh=True)
    pages = [a for a in (reply.get('data') or {}).get('answers') or [] if a.get('action') == 'bookAbout']
    wait_for_workers()
    check('Goodreads: the Books screen reads its book pages ahead without reading Goodreads', reply.get('ok') and pages
          and not Goodreads.reads(), f'{len(pages)} pages, {paths()}')

    # Read in the background, then shown.
    Fake.reset()
    Goodreads.reset()
    reply, took = home.ask('bookAbout', id=SIGNAL)
    check('Goodreads: a book’s first page answers without waiting for it, its link by Hardcover’s id', reply.get('ok') and took < 4.5
          and goodreads(reply).get('url') == 'https://www.goodreads.com/book/show/4242', f'{took:.1f} s, {goodreads(reply)}')
    wait_for_workers()
    check('Goodreads: read once in the background, its book page alone, as Safari', paths() == ['/book/show/4242']
          and 'Safari' in Goodreads.reads()[0]['agent'], [(c['path'], c['agent'][:40]) for c in Goodreads.reads()])
    reply, took = home.ask('bookAbout', id=SIGNAL)
    check('Goodreads: its score to one decimal, ratings and reviews, beside Hardcover’s',
          goodreads(reply) == {'url': 'https://www.goodreads.com/book/show/4242', 'score': 4.1, 'votes': 98765, 'reviews': 4321}
          and (ratings(reply).get('hardcover') or {}).get('score'), ratings(reply))
    wait_for_workers()
    check('Goodreads: a score is kept a week, not read again', len(Goodreads.reads()) == 1, paths())

    # No Goodreads id.
    home.ask('bookAbout', id=QUIET)
    wait_for_workers()
    check('Goodreads: a book with no Goodreads id reads nothing, not even its search', len(Goodreads.reads()) == 1, paths())

    # A page without a score.
    home.ask('bookAbout', id=HARBOR)
    wait_for_workers()
    reply, _ = home.ask('bookAbout', id=HARBOR)
    check('Goodreads: a page without a score leaves the row a link', goodreads(reply) == {'url': 'https://www.goodreads.com/book/show/5150'}
          and paths()[-1:] == ['/book/show/5150'] and home.kept('goodreads.json')['books']['5150'].get('score', 0) is None, goodreads(reply))
    wait_for_workers()
    count = len(Goodreads.reads())
    home.ask('bookAbout', id=HARBOR)
    wait_for_workers()
    check('Goodreads: no score is kept a day', len(Goodreads.reads()) == count, paths())
    age('5150', 2 * day)
    home.ask('bookAbout', id=HARBOR)
    wait_for_workers()
    check('…and read again after it', len(Goodreads.reads()) == count + 1, paths())

    # A week-old score.
    Goodreads.pages['4242'] = a_goodreads_page((4.24, 99000, 4400))
    age('4242', 8 * day)
    reply, took = home.ask('bookAbout', id=SIGNAL)
    check('Goodreads: a week-old score is answered at once, as it was', goodreads(reply).get('score') == 4.1 and took < 2, f'{took:.1f} s')
    wait_for_workers()
    reply, _ = home.ask('bookAbout', id=SIGNAL)
    check('…and read again in the background', goodreads(reply).get('score') == 4.2 and goodreads(reply).get('votes') == 99000, goodreads(reply))

    # Goodreads hanging, or failing.
    Goodreads.reset('hang')
    age('4242', 8 * day)
    reply, took = home.ask('bookAbout', id=SIGNAL)
    check('Goodreads hanging: the page doesn’t wait for it', reply.get('ok') and took < 2, f'{took:.1f} s')
    wait_for_workers()
    kept = home.kept('goodreads.json')
    check('Goodreads hanging: the score read before is kept, the failure noted', kept['books']['4242'].get('score') == 4.24
          and kept['books']['4242']['tried'] > kept['books']['4242']['at'] and 'blocked' not in kept, kept['books']['4242'])
    Goodreads.reset()
    home.ask('bookAbout', id=SIGNAL)
    wait_for_workers()
    check('A failed read is kept 6 hours: not read again meanwhile', not Goodreads.reads(), paths())
    Goodreads.reset('500')
    age('4242', 7 * 3600)
    home.worker('--goodreads', '4242')
    kept = home.kept('goodreads.json')
    check('Goodreads: a 500 is a failed read, not a block', paths() == ['/book/show/4242'] and 'blocked' not in kept
          and kept['books']['4242'].get('score') == 4.24, kept)
    Goodreads.reset('503')
    age('4242', 7 * 3600)
    home.worker('--goodreads', '4242')
    kept = home.kept('goodreads.json')
    check('Goodreads: a 503 is a failed read too, tried again after 6 hours', paths() == ['/book/show/4242'] and 'blocked' not in kept
          and kept['books']['4242'].get('score') == 4.24 and kept['books']['4242']['tried'] > kept['books']['4242']['at'], kept)
    check('Goodreads: three failed reads in a row (a hang, a 500, a 503) hold every read for 6 hours',
          isinstance(kept.get('paused'), (int, float)) and not kept.get('failed'), {k: v for k, v in kept.items() if k != 'books'})
    Goodreads.reset()
    age('5150', 2 * day)
    home.worker('--goodreads', '5150')
    check('…another book isn’t read meanwhile', not Goodreads.reads(), paths())
    home.change('goodreads.json', lambda kept: kept.update(paused=kept['paused'] - 7 * 3600))

    # Blocked.
    for mode, what in (('429', 'a 429'), ('403', 'a 403'), ('challenge', 'a challenge page'), ('signin', 'sent to sign in')):
        home.change('goodreads.json', lambda kept: kept.pop('blocked', None))
        age('4242', 8 * day)
        Goodreads.reset(mode)
        home.worker('--goodreads', '4242')
        kept = home.kept('goodreads.json')
        check(f'Goodreads blocking ({what}): noted with its time, the score kept', len(Goodreads.reads()) == 1
              and isinstance(kept.get('blocked'), (int, float)) and kept['books']['4242'].get('score') == 4.24, kept)
    Goodreads.reset()
    age('5150', 2 * day)
    home.worker('--goodreads', '5150')
    reply, _ = home.ask('bookAbout', id=HARBOR)
    wait_for_workers()
    reply, _ = home.ask('bookAbout', id=SIGNAL)
    wait_for_workers()
    check('Goodreads blocking: nothing read for a day, the kept score still shown', not Goodreads.reads()
          and goodreads(reply).get('score') == 4.2, f'{paths()}, {goodreads(reply)}')
    age(None, 25 * 3600, blocked=True)
    home.worker('--goodreads', '5150')
    check('…and read again after the day', paths() == ['/book/show/5150'], paths())

    # A block an older helper kept for a 503 lapses after 6 hours, as a failed read does now; any other holds a day.
    for by, hours, read in (('503', 5, False), ('429', 7, False), ('503', 7, True)):
        Goodreads.reset()
        age('5150', 2 * day)
        home.change('goodreads.json', lambda kept: kept.update(blocked=time.time() - hours * 3600, blockedBy=by))
        home.worker('--goodreads', '5150')
        check(f'A kept block from a {by}, {hours} hours old: ' + ('read again' if read else 'nothing read'),
              paths() == (['/book/show/5150'] if read else []), paths())
    home.change('goodreads.json', lambda kept: (kept.pop('blocked', None), kept.pop('blockedBy', None)))

    # What counts as a score.
    for rating, wanted, what in (((7.5, 100, 3), None, 'a score over 5 is none'), ((4.3, 0, 0), None, 'a score no one gave is none'),
                                 (('4.05', 120, 7), 4.05, 'a score given as text is read')):
        Goodreads.reset()
        Goodreads.pages['4242'] = a_goodreads_page(rating)
        age('4242', 8 * day)
        home.worker('--goodreads', '4242')
        check(f'Goodreads: {what}', home.kept('goodreads.json')['books']['4242'].get('score', 0) == wanted,
              home.kept('goodreads.json')['books']['4242'])

    # Anything but an id.
    Goodreads.reset()
    for given in ('../4242', '04242', '1234567890', 'search?q=x'):
        home.worker('--goodreads', given)
    check('Goodreads: the worker reads nothing for anything but 1 to 9 digits', not Goodreads.log, [c['path'] for c in Goodreads.log])

    # Pacing.
    (home.path / 'goodreads.json').unlink()
    Goodreads.reset()
    workers = [threading.Thread(target=home.worker, args=('--goodreads', id)) for id in ('4242', '5150', '6160')]
    for one in workers:
        one.start()
    for one in workers:
        one.join()
    times = sorted(c['at'] for c in Goodreads.reads())
    gaps = [b - a for a, b in zip(times, times[1:])]
    check('Goodreads pacing: three helpers at once, each read at least 3 s after the last', len(times) == 3 and min(gaps) >= 2.9,
          [round(g, 2) for g in gaps])

    # The library sweep.
    (home.path / 'goodreads.json').unlink()
    home.change('hardcover.json', lambda kept: kept['books']['101'].update(at=time.time() - 8 * day, tried=0))
    Fake.reset()
    Goodreads.reset()
    home.worker('--hardcover-library')
    asked = [c['at'] for c in Fake.calls()]
    check('The library sweep reads each library book’s Goodreads page, after every Hardcover call',
          sorted(paths()) == ['/book/show/4242', '/book/show/5150'] and asked and max(asked) < min(c['at'] for c in Goodreads.reads()),
          f'{paths()}, {len(asked)} Hardcover calls')
    (home.path / 'goodreads.json').unlink()
    Goodreads.reset('429')
    home.worker('--hardcover-library')
    check('The library sweep stops at a block', len(Goodreads.reads()) == 1 and home.kept('goodreads.json').get('blocked'), paths())

    # Discover's book page.
    (home.path / 'goodreads.json').unlink()
    Fake.reset()
    Goodreads.reset()
    reply, took = home.ask('bookDetails', hardcover=301)
    wait_for_workers()
    check('Goodreads: Discover’s book page starts the read too', reply.get('ok') and paths() == ['/book/show/5150']
          and goodreads(reply).get('url') == 'https://www.goodreads.com/book/show/5150', f'{reply.get("message")}, {paths()}')
    (home.path / 'goodreads.json').unlink()
    Goodreads.reset()
    ahead, _ = home.ask('bookDetailsAhead', hardcover=301)
    wait_for_workers()
    check('Goodreads: Discover’s book page read ahead by the apps answers the same, leaving Goodreads to the sweep',
          ahead.get('ok') and (ahead.get('data') or {}).get('title') == (reply.get('data') or {}).get('title') and paths() == [],
          f'{ahead.get("message")}, {paths()}')


def run_goodreads_reviews(home, port):
    """Goodreads' reviews, read from the page read for its score, and goodreadsReviews."""
    day = 86_400
    paths = lambda: [c['path'] for c in Goodreads.reads()]
    Fake.reset()
    Goodreads.reset()
    Goodreads.pages['4242'] = a_goodreads_page((4.12, 98765, 4321), 'Signal Fires', said=SAID)
    home.worker('--hardcover-library')     # The library matched, then its Goodreads pages read.
    check('Reviews: the library sweep reads each library book’s page once, reviews and all', sorted(paths()) == ['/book/show/4242', '/book/show/5150'],
          paths())
    reply, took = home.ask('goodreadsReviews', goodreads='4242')
    said = (reply.get('data') or {}).get('reviews') or []
    by = {r['text'][:12]: r for r in said}
    check('Reviews: ten kept, most liked first, each with its own reviewer', reply.get('ok') and len(said) == 10
          and [r['likes'] for r in said] == [40, 30, 20, 10, 5, 4, 3, 2, 1, 0] and said[0]['user'] == 'Wren Alder'
          and said[1]['user'] == 'Oskar Fenn' and (reply.get('data') or {}).get('url') == 'https://www.goodreads.com/book/show/4242',
          [(r['user'][:12], r['likes']) for r in said])
    check('Reviews: markup taken out, <br> breaks paragraphs, the day from milliseconds, 5 stars',
          said[0]['text'] == 'First paragraph.\n\nSecond paragraph, with a link.' and said[0]['date'] == '2026-01-01' and said[0]['rating'] == 5.0,
          said[0])
    check('Reviews: 0 stars and 7 stars are no rating', by['Not rated, o']['rating'] is None and by['Seven stars ']['rating'] is None,
          [by['Not rated, o'], by['Seven stars ']])
    check('Reviews: a spoiler inside a review folds it whole, as one marked whole does; the rest aren’t',
          by['Fine until t']['spoiler'] is True and by['Marked a spo']['spoiler'] is True
          and not any(r['spoiler'] for k, r in by.items() if k not in ('Fine until t', 'Marked a spo')), [r['spoiler'] for r in said])
    check('Reviews: a name cut at 60 characters, the text at 2,000', len(by['A name far t']['user']) <= 60 and by['A name far t']['user'].startswith('Tobias')
          and len(by['word word wo']['text']) <= 2000 and by['word word wo']['text'].endswith('…'), len(by['word word wo']['text']))
    check('Reviews: likes given as text count 0, a time in seconds gives no day', by['Likes given ']['likes'] == 0
          and by['A time in se']['date'] == '', [by['Likes given '], by['A time in se']])
    check('Reviews: one without text, a reviewer or a creator is left out, and the eleventh',
          not any(t in by for t in ('Nobody on th', 'No creator a', 'The eleventh')) and all(r['text'] for r in said), list(by))
    reply, _ = home.ask('bookAbout', id=SIGNAL)
    goodreads = ratings(reply).get('goodreads') or {}
    check('Reviews: the book’s ratings carry its Goodreads id and how many are kept', goodreads.get('id') == '4242' and goodreads.get('kept') == 10
          and goodreads.get('score') == 4.1, goodreads)
    reply, _ = home.ask('bookAbout', id=HARBOR)
    check('Reviews: a page without them (no review list) adds no id or count', set(ratings(reply).get('goodreads') or {}) == {'url'},
          ratings(reply).get('goodreads'))
    reply, _ = home.ask('goodreadsReviews', goodreads='6160')
    check('goodreadsReviews: a book with none kept answers none', reply.get('ok') and (reply.get('data') or {}).get('reviews') == [], reply)
    refused = [home.ask('goodreadsReviews', goodreads=given)[0] for given in ('04242', '../4242', 4242, '1234567890')]
    check('goodreadsReviews: anything but 1 to 9 digits is refused', not any(r.get('ok') for r in refused), [r.get('message') for r in refused])
    Goodreads.reset('hang')
    reply, took = home.ask('goodreadsReviews', goodreads='4242')
    # A read would hang 8 s; under 6 leaves room for a busy machine.
    check('goodreadsReviews: answers from what is kept, reading nothing, with Goodreads hanging', reply.get('ok') and took < 6
          and len((reply.get('data') or {}).get('reviews') or []) == 10 and not Goodreads.log, f'{took:.1f} s, {paths()}')
    bare = Home(port, hardcover=False)
    try:
        reply, _ = bare.ask('goodreadsReviews', goodreads='4242')
        check('goodreadsReviews: refused on a server without the hardcover part, naming it', not reply.get('ok') and 'hardcover' in (reply.get('message') or '').lower(),
              reply.get('message'))
    finally:
        shutil.rmtree(bare.path, ignore_errors=True)

    def read_again(page):
        Goodreads.reset()
        Goodreads.pages['4242'] = page
        home.change('goodreads.json', lambda kept: kept['books']['4242'].update(at=kept['books']['4242']['at'] - 8 * day,
                                                                                 tried=kept['books']['4242']['tried'] - 8 * day))
        home.worker('--goodreads', '4242')
        return home.kept('goodreads.json')['books']['4242'], home.kept('goodreads-reviews.json')

    book, kept = read_again(a_goodreads_page((4.3, 99000, 4400), 'Signal Fires'))
    check('Reviews: a page without its review list (Goodreads changed it) keeps the reviews kept', book.get('score') == 4.3 and book.get('kept') == 10
          and len(kept.get('4242', {}).get('reviews', [])) == 10, book)
    book, kept = read_again(a_goodreads_page((4.3, 99000, 4400), 'Signal Fires', said='broken'))
    check('Reviews: a review list that isn’t one keeps them too', book.get('kept') == 10 and len(kept['4242']['reviews']) == 10, book)
    book, kept = read_again(a_goodreads_page((4.3, 99000, 4400), 'Signal Fires', said=[]))
    reply, _ = home.ask('bookAbout', id=SIGNAL)
    check('Reviews: an empty list keeps none, and the row offers none', 'kept' not in book and '4242' not in kept
          and 'kept' not in (ratings(reply).get('goodreads') or {}), (book, list(kept)))

    # The 300 books read last.
    old = time.time() - 30 * day
    home.change('goodreads-reviews.json', lambda kept: kept.update(
        {str(9_000_000 + n): {'reviews': [{**SAID_KEPT, 'likes': n}], 'at': old + n} for n in range(300)}))
    home.change('goodreads.json', lambda kept: kept['books'].update(
        {str(9_000_000 + n): {'score': 4.0, 'votes': 10, 'kept': 1, 'at': old + n, 'tried': old + n} for n in range(300)}))
    book, kept = read_again(a_goodreads_page((4.3, 99000, 4400), 'Signal Fires', said=SAID))
    books = home.kept('goodreads.json')['books']
    check('Reviews: the file keeps the 300 books read last; one dropped from it loses its count at once', len(kept) == 300 and '4242' in kept
          and '9000000' not in kept and '9000001' in kept and 'kept' not in books['9000000'] and books['9000001'].get('kept') == 1
          and book.get('kept') == 10, (len(kept), books['9000000']))
    check('Reviews: the file is private (mode 600)', (home.path / 'goodreads-reviews.json').stat().st_mode & 0o777 == 0o600,
          oct((home.path / 'goodreads-reviews.json').stat().st_mode))


SAID_KEPT = {'user': 'Kept Reader', 'rating': 4.0, 'text': 'Kept before.', 'spoiler': False, 'date': '2025-01-01'}


def run_goodreads_sweep(home):
    """Discover's books in the Goodreads sweep, after the library's: in order, paced, at most 300, their Goodreads ids
    asked of Hardcover together; three failed reads in a row pausing it; never on a screen's wait."""
    day, now = 86_400, time.time()
    paths = lambda: [c['path'] for c in Goodreads.reads()]
    asked = lambda: [c['variables']['ids'] for c in Fake.calls('books') if 'ids' in c['variables']]
    home.change('book-browse.json', lambda kept: kept.update(shown=[401, 402]))
    lists = lambda items: home.change('book-charts.json', lambda kept: kept.update(
        tried=now, lists={'popular': {'at': now, 'year': 2026, 'items': [{'hardcover': i} for i in items]}}, books={}, matched={}))
    lists([403, 401, 404, 405])

    def fresh_reads(mode='ok'):
        """Every book's Goodreads page due again, no pause or block, its Discover ids still known."""
        home.change('goodreads.json', lambda kept: (kept.update(books={}, failed=0), kept.pop('paused', None), kept.pop('blocked', None)))
        (home.path / 'goodreads-reviews.json').unlink(missing_ok=True)
        Fake.reset()
        Goodreads.reset(mode)
        Goodreads.pages.update({str(7000 + n): a_goodreads_page((4.0 + n / 10, 100 * n, n)) for n in range(1, 5)})
        Goodreads.pages['7001'] = a_goodreads_page((4.1, 100, 1), said=SAID[:2])

    fresh_reads()
    home.change('goodreads.json', lambda kept: kept.update(ids={}))
    home.worker('--hardcover-library')
    times = [c['at'] for c in Goodreads.reads()]
    check('Sweep: the library’s books first, then Discover’s as it showed them, then the top lists’, each once',
          paths() == ['/book/show/4242', '/book/show/5150', '/book/show/7001', '/book/show/7002', '/book/show/7003', '/book/show/7004'], paths())
    check('Sweep: each read the sweep’s gap after the last (a minute; 4 s in these checks)',
          len(times) == 6 and min(b - a for a, b in zip(times, times[1:])) >= 3.9, [round(b - a, 2) for a, b in zip(times, times[1:])])
    check('Sweep: Discover’s Goodreads ids asked of Hardcover together, once, in order (an ISBN filed as one is none)',
          asked() == [[401, 402, 403, 404, 405]] and home.kept('goodreads.json')['ids']['405']['goodreads'] is None, asked())
    check('Sweep: a Discover book’s reviews come from the same read', [r['user'] for r in home.kept('goodreads-reviews.json')['7001']['reviews']]
          == ['Wren Alder', 'Oskar Fenn'], list(home.kept('goodreads-reviews.json')))
    Fake.reset()
    Goodreads.reset()
    home.worker('--hardcover-library')
    check('Sweep: run again, nothing is read or asked: scores a week, ids a week', not Goodreads.reads() and not asked(), (paths(), asked()))
    home.change('goodreads.json', lambda kept: [entry.update(at=entry['at'] - 8 * day) for entry in kept['ids'].values()])
    home.worker('--hardcover-library')
    check('Sweep: ids a week old are asked again, in one call', asked() == [[401, 402, 403, 404, 405]] and not Goodreads.reads(), asked())

    # The read-ahead (helper.py --warm, every 10 minutes) starts the sweep by itself, before any page is opened.
    fresh_reads()
    home.worker('--warm')
    wait_for_workers(most=120)
    times = [c['at'] for c in Goodreads.reads()]
    check('Sweep: the read-ahead starts it by itself, the library’s books first, at the sweep’s gap',
          paths()[:2] == ['/book/show/4242', '/book/show/5150'] and len(times) >= 2
          and min(b - a for a, b in zip(times, times[1:])) >= 3.9, (paths(), [round(b - a, 2) for a, b in zip(times, times[1:])]))
    home.change('book-browse.json', lambda kept: kept.update(shown=[401, 402]))

    # A page opened during the sweep: read 3 s after the last read, not held to the sweep's gap (12 s here).
    home.change('settings.json', lambda settings: settings['goodreads'].update(sweepGap=12))
    fresh_reads()
    home.change('goodreads.json', lambda kept: kept['books'].update(
        {str(7000 + n): {'score': 4.0, 'votes': 100, 'at': time.time(), 'tried': time.time()} for n in (1, 2, 3)}))
    sweep = threading.Thread(target=home.worker, args=('--hardcover-library',))
    sweep.start()
    for _ in range(300):
        if Goodreads.reads():
            break
        time.sleep(0.1)
    home.worker('--goodreads', '7004')
    sweep.join()
    times = [c['at'] for c in Goodreads.reads()]
    gaps = [round(b - a, 2) for a, b in zip(times, times[1:])]
    check('Sweep: a page opened meanwhile is read 3 s after the last read, and the sweep’s next its gap after that',
          paths() == ['/book/show/4242', '/book/show/7004', '/book/show/5150'] and 2.9 <= gaps[0] < 8 and gaps[1] >= 11.9, f'{paths()}, {gaps}')
    home.change('settings.json', lambda settings: settings['goodreads'].update(sweepGap=4))
    Goodreads.reset()

    # At most 300 books: the library's 3 matched books, Discover's 2, then 295 of the 400 on a list.
    lists(list(range(1000, 1400)))
    Fake.reset()
    home.worker('--hardcover-library')
    check('Sweep: at most 300 books, their ids asked 100 a call', [len(a) for a in asked()] == [100, 100, 95]
          and sum(asked(), []) == list(range(1000, 1295)) and not Goodreads.reads(), [len(a) for a in asked()])

    # Hardcover not answering.
    lists(list(range(2000, 2010)))
    Fake.reset('hang')
    home.worker('--hardcover-library')
    kept = home.kept('goodreads.json')
    check('Sweep: Hardcover not answering the ids is noted, and none kept', isinstance(kept.get('unanswered'), (int, float))
          and '2000' not in kept['ids'], kept.get('unanswered'))
    Fake.reset()
    home.worker('--hardcover-library')
    check('…and not asked again for 6 hours', not asked(), asked())
    home.change('goodreads.json', lambda kept: kept.update(unanswered=kept['unanswered'] - 7 * 3600))
    home.worker('--hardcover-library')
    check('…then asked again', asked() == [list(range(2000, 2010))], asked())
    lists([403, 401, 404, 405])

    # Three failed reads in a row, and a block.
    for mode, what in (('503', 'a 503'), ('hang', 'no answer')):
        fresh_reads(mode)
        started = time.time()
        reply, took = home.ask('bookBrowse')
        wait_for_workers(90)
        kept = home.kept('goodreads.json')
        # Only a hanging Goodreads would show in Discover's time: a 503 answers at once.
        check(f'Sweep ({what} each time): Discover answers' + (' without waiting' if mode == 'hang' else '') + ', then three reads and every read held 6 hours',
              reply.get('ok') and (mode != 'hang' or took < 4) and len(Goodreads.reads()) == 3 and isinstance(kept.get('paused'), (int, float))
              and 'blocked' not in kept, f'{took:.1f} s, {paths()}, {time.time() - started:.0f} s in all')
        if mode == '503':
            shown = home.kept('book-browse.json').get('shown')
            check('Sweep: Discover keeps the books it showed, for the sweep: its featured books and Trending',
                  shown == [402, 401, 402, 401], shown)
        Goodreads.reset()
        home.worker('--hardcover-library')
        check(f'…({what}) the next sweep reads nothing', not Goodreads.reads(), paths())
    fresh_reads('429')
    home.worker('--hardcover-library')
    check('Sweep: a block stops the rest at once', len(Goodreads.reads()) == 1 and home.kept('goodreads.json').get('blocked'), paths())

    # The sweep's own lock.
    fresh_reads('hang')
    first = threading.Thread(target=home.worker, args=('--hardcover-library',))
    first.start()
    time.sleep(3)
    home.change('hardcover.json', lambda kept: kept['books']['101'].update(at=time.time() - 8 * day, tried=0))
    started = time.time()
    home.worker('--hardcover-library')
    took = time.time() - started
    check('Sweep: Goodreads read slowly doesn’t hold up a library book’s Hardcover match', took < 8 and first.is_alive()
          and any(c['kind'] == 'books' and c['variables'].get('id') == 101 for c in Fake.calls()), f'{took:.1f} s, {Fake.calls()[-2:]}')
    first.join()
    fresh_reads()
    (home.path / 'book-library.json').unlink()
    subprocess.run([sys.executable, str(HELPER), '--hardcover-library'], capture_output=True, timeout=120, env=home.environment)
    check('Sweep: a library that can’t be read still leaves Discover’s books read, as Discover showed them',
          paths() == ['/book/show/7002', '/book/show/7001', '/book/show/7003', '/book/show/7004'], paths())


if __name__ == '__main__':
    main()
