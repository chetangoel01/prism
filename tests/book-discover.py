#!/usr/bin/env python3
"""Discover inside Books, checked on server/helper.py with a fake Hardcover, a fake Shelfmark and a fake Wikidata,
changing nothing real:

    tests/book-discover.py

It makes a temporary state folder (MEDIA_MANAGER_HOME) with a made-up settings.json naming the three fakes, which this
script runs on spare ports, and a made-up library copy, so the helper never asks Audiobookshelf or anything real. The
library, Hardcover's books and the award winners are made up, except Dungeon Crawler Carl's copies, which are
Shelfmark's listings of Dec 8 as it gave them (names, languages, seeders), with the series' real titles: that listing is
what Get must not get wrong. The War of the Worlds' copies are made up in the same shape. Each check is printed with PASS or FAIL, and all of them are saved
in results/book-discover-checks.json; it exits 1 if any fails. Takes about four minutes: Wikidata is asked a minute
apart, as the helper must.

What can go wrong (tests/failure-modes.md, 435 to 450), each checked below:
- Get: the copy sent is this book (no other volume, pack or other title), English, an EPUB for an ebook, with listed
  seeders first, then copies whose source lists none; listed zeros, no English copy and a book already on its way are
  refused with nothing sent; two Gets at once send one download. Choose a Copy's book comes from bookFind on its own.
- Discover: one card per series in Trending, the first trending books with a description featured with their place in
  the month, In Library and requested marks worked out at each call, Next in Your Series (whole numbers first, after
  the person's first book, a .5 only when nothing else is left, newest read first, after matching the library in the
  background). Every card carries its subtitle, null when it has none, so a book's page lays out its first frame whole.
- Hardcover hanging or refusing the token: Discover still answers, without its rows, and asks again after two minutes;
  a book's page says why. Shelfmark and Audiobookshelf not answering leave their marks out.
- Top lists: one winner a year (joint winners: the most read), matched by title and an author in either name order or
  under a pen name, never another author's book of that title; Wikidata asked a minute apart; a list that can't be
  read keeps its last copy; Hardcover asked in batches.
- Genres: only books whose own top three genres hold it.
- Pictures: only Hardcover's own picture folders become a picture ID.
- A book that failed or was cancelled comes with Shelfmark's own words for why, unless they hold a link or a path. Try
  Again has Shelfmark try the same copy, and says so when it can't. Remove leaves it off the list until the book is
  asked for again, and never one still on its way.
- The Hardcover token and Shelfmark's password never show in a reply or the output.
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
import urllib.parse

ROOT = Path(__file__).resolve().parent.parent
HELPER = ROOT / 'server/helper.py'
TOKEN = 'fake-hardcover-token-for-discover-0123456789'
SHELF_PASSWORD = 'fake-shelfmark-password-0123456789'
RESULTS = []

# The library, made up. Signal Fires is book 1 of the Signal Cycle, Harbor book 1 of a series whose only other book is a
# novella, Quill Two book 2 of Quill (the person hasn't book 1), and Tide One and Tide Three of Tide.
LIBRARY = [('aaaaaaaa-0000-4000-8000-000000000001', 'Signal Fires', 'Ada Quill', 400.0, 0),
           ('aaaaaaaa-0000-4000-8000-000000000002', 'Harbor', 'Cy Voss', 300.0, 0),
           ('aaaaaaaa-0000-4000-8000-000000000003', 'Quill Two', 'Bo Mender', 200.0, 900.0),
           ('aaaaaaaa-0000-4000-8000-000000000004', 'Tide One', 'Dee Null', 100.0, 0),
           ('aaaaaaaa-0000-4000-8000-000000000005', 'Tide Three', 'Dee Null', 150.0, 0)]


def cover(id, name='cover.jpg', folder='editions'):
    return {'url': f'https://assets.hardcover.app/{folder}/{id}/{name}'}


def a_book(id, title, author, readers=100, series=None, rating=4.21, year=2019, description=True, genres=('Science Fiction',),
           image=None, isbn=None, subtitle=None):
    """A Hardcover book with every field the helper asks for. `series` is (id, name, position, count)."""
    return {'id': id, 'title': title, 'subtitle': subtitle, 'slug': title.lower().replace(' ', '-'), 'rating': rating,
            'ratings_count': readers * 3, 'reviews_count': readers // 10, 'users_count': readers, 'users_read_count': readers // 2,
            'release_year': year, 'pages': 320,
            'description': f'{title} is a made-up book for the tests, long enough to count as a description.' if description else None,
            'cached_contributors': [{'author': {'name': author}, 'contribution': None}],
            'cached_tags': {'Genre': [{'tag': g, 'count': 9 - i} for i, g in enumerate(genres)], 'Mood': [{'tag': 'hopeful', 'count': 3}]},
            'image': image or cover(id),
            'book_series': [{'featured': True, 'position': series[2], 'series': {'id': series[0], 'name': series[1], 'books_count': series[3] + 2,
                                                                                 'primary_books_count': series[3]}}] if series else [],
            'book_mappings': [], 'default_physical_edition': {'isbn_13': isbn} if isbn else None, 'default_ebook_edition': None}


DCC = (12717, 'Dungeon Crawler Carl', None, 8)
BOOKS = {b['id']: b for b in [
    # The library's books and their series.
    a_book(101, 'Signal Fires', 'Ada Quill', 500, (70, 'Signal Cycle', 1, 3)),
    a_book(111, 'Signal Fires', 'Ada Quill', 2, (70, 'Signal Cycle', 1, 3)),     # A stub at the same place.
    a_book(115, 'Embers', 'Ada Quill', 90, (70, 'Signal Cycle', 1.5, 3)),
    a_book(102, 'Signal Lost', 'Ada Quill', 400, (70, 'Signal Cycle', 2, 3), subtitle='The Second Signal'),
    a_book(121, 'Signal Lost: Special Edition', 'Ada Quill', 3, (70, 'Signal Cycle', 2, 3)),
    a_book(103, 'Signal Found', 'Ada Quill', 300, (70, 'Signal Cycle', 3, 3)),
    a_book(201, 'Harbor', 'Cy Voss', 250, (80, 'Harbor', 1, 1)),
    a_book(215, 'Harbor Lights', 'Cy Voss', 40, (80, 'Harbor', 1.5, 1)),
    a_book(202, 'Harbor Two', 'Cy Voss', 30, (80, 'Harbor', 2, 1), year=None),     # Not out yet.
    a_book(301, 'Quill One', 'Bo Mender', 220, (90, 'Quill', 1, 3)),
    a_book(302, 'Quill Two', 'Bo Mender', 210, (90, 'Quill', 2, 3)),
    a_book(303, 'Quill Three', 'Bo Mender', 200, (90, 'Quill', 3, 3)),
    a_book(401, 'Tide One', 'Dee Null', 120, (95, 'Tide', 1, 4)),
    a_book(402, 'Tide Two', 'Dee Null', 110, (95, 'Tide', 2, 4)),
    a_book(403, 'Tide Three', 'Dee Null', 100, (95, 'Tide', 3, 4)),
    a_book(404, 'Tide Four', 'Dee Null', 90, (95, 'Tide', 4, 4)),
    # Dungeon Crawler Carl, with its real titles.
    a_book(446681, 'Dungeon Crawler Carl', 'Matt Dinniman', 14352, (12717, 'Dungeon Crawler Carl', 1, 8), isbn='9798217287161',
           image=cover(1589497, '2979196565308831-lf%202.jpeg'), genres=('Fantasy', 'LitRPG'), subtitle='A LitRPG/Gamelit Adventure'),
    a_book(2612424, 'Dungeon Crawler Carl: 3 Books Collection Set', 'Matt Dinniman', 59, (12717, 'Dungeon Crawler Carl', 1, 8)),
    a_book(446680, "Carl's Doomsday Scenario", 'Matt Dinniman', 8268, (12717, 'Dungeon Crawler Carl', 2, 8)),
    a_book(446730, "The Dungeon Anarchist's Cookbook", 'Matt Dinniman', 7254, (12717, 'Dungeon Crawler Carl', 3, 8)),
    a_book(446722, 'The Gate of the Feral Gods', 'Matt Dinniman', 6542, (12717, 'Dungeon Crawler Carl', 4, 8)),
    a_book(637867, "The Butcher's Masquerade", 'Matt Dinniman', 6030, (12717, 'Dungeon Crawler Carl', 5, 8)),
    a_book(818989, 'The Eye of the Bedlam Bride', 'Matt Dinniman', 5591, (12717, 'Dungeon Crawler Carl', 6, 8)),
    a_book(1464466, 'This Inevitable Ruin', 'Matt Dinniman', 5157, (12717, 'Dungeon Crawler Carl', 7, 8)),
    a_book(1817542, 'A Parade of Horribles', 'Matt Dinniman', 4377, (12717, 'Dungeon Crawler Carl', 8, 8)),
    a_book(900205, 'The War of the Worlds', 'H. G. Wells', 5260, isbn='9780000000019'),
    # Trending's others: the first has no description, one has a picture from another site, one from Hardcover's
    # author folder, and one a name that tries to leave its folder.
    a_book(501, 'Quiet Orbit', 'Eve Lark', 800, description=False, image={'url': 'https://example.com/editions/1/cover.jpg'}),
    a_book(502, 'Glass Garden', 'Fay Moss', 700, image=cover(5, 'x.jpg', 'author')),
    a_book(503, 'Low Tide Club', 'Gus Rowe', 600, image={'url': 'https://assets.hardcover.app/editions/9/../../x.jpg'}, year=3),
    # Books for the awards and the genres.
    a_book(601, 'The Long Night', 'Ivy Stone', 3000, year=2020),
    a_book(602, 'The Long Night', 'Other Person', 9000, year=1990),     # Another author's book with the title.
    a_book(603, 'Stars Below', 'Cixin Liu', 4000, year=2014, subtitle='A Novel of the Deep'),
    a_book(604, 'Two Rivers', 'Jo Banks', 500, year=2021),
    a_book(605, 'Second River', 'Kim Park', 900, year=2021),
    a_book(606, 'Bone Song', 'T. Pen', 700, year=2022),     # Wikidata names the author's own name.
    a_book(607, 'Searched For: A Novel', 'Lee Moon', 300, year=2016),     # Not Wikidata's title exactly.
    a_book(608, 'Quiet Tide', 'Una Bell', 1, year=2018), a_book(609, 'Quiet tide', 'Una Bell', 5000, year=2018),     # A stray copy.
    a_book(610, 'Old Winner', 'Pat Doe', 50, year=1998, subtitle='Kept Before Subtitles'),     # Only in Pulitzer's saved copy.
    a_book(701, 'This Year One', 'Mo Ray', 900, year=2026, subtitle='A First Year'), a_book(702, 'This Year Two', 'Mo Ray', 800, year=2026),
]}
TRENDING = [501, 446680, 446681, 502, 503, 446722, 101, 201, 900205]
# Genre rows: Fantasy's own top three hold Fantasy for half of them.
GENRE_ROWS = [a_book(800 + n, f'Fantasy Pick {n}', 'Nell Fay', 1000 - n, genres=('Fantasy', 'Adventure') if n % 2 == 0
                     else ('Adventure', 'Classics', 'Humor', 'Fantasy'), subtitle='A Fantasy Pick' if n == 0 else None)
              for n in range(60)]
SEARCHES = {'Searched For Lee Moon': [607], 'Quiet Tide Una Bell': [608, 609]}
# Wikidata's rows for each award: (item, title, year, authors). 2021 has joint winners; the 1990 book with The Long
# Night's title is another author's.
AWARDS = {'Q255032': [('Q1', 'The Long Night', 2021, ['Ivy Stone']), ('Q2', 'Stars Below', 2015, ['Liu Cixin']),
                      ('Q3', 'Two Rivers', 2022, ['Jo Banks']), ('Q4', 'Second River', 2022, ['Kim Park']),
                      ('Q5', 'Bone Song', 2023, ['Real Name']), ('Q6', 'Searched For', 2017, ['Lee Moon']),
                      ('Q7', 'Nowhere At All', 2018, ['No One']), ('Q8', 'Quiet Tide', 2019, ['Una Bell'])] + [(f'Q{100 + n}', f'Not On Hardcover {n}', 1960 + n, ['Some One']) for n in range(6)],
          'Q160082': [(f'Q{200 + n}', 'The Long Night' if n == 0 else f'Booker Miss {n}', 2000 + n, ['Ivy Stone']) for n in range(12)],
          'Q833633': [(f'Q{300 + n}', f'Pulitzer {n}', 1990 + n, ['Pat Doe']) for n in range(12)]}
# Shelfmark: Open Library's books, by query; each book's copies, as listed on Dec 8 where real.
OPEN_LIBRARY = {'9798217287161': [('OL24593432W', 'Dungeon Crawler Carl', ['Matt Dinniman'])],
                '9780000000019': [('OL52114W', 'The War of the Worlds', ['H. G. Wells'])],
                'Signal Found Ada Quill': [('OL2W', 'Signal Found', ['Ada Quill'])],
                'Tide Four Dee Null': [('OL5W', 'Tide Four', ['Dee Null'])],
                'Quill Three Bo Mender': [('OL3W', 'Quill Three', ['Bo Mender'])],
                'Tide Two Dee Null': [('OL4W', 'Tide Two: A Novel', ['Null, Dee'])]}
COPIES = {
    ('OL24593432W', 'ebook'): [('Dungeon Crawler Carl Series (epub)(Fiction)', None, 76),
                               ('The Eye of the Bedlam Bride (Dungeon Crawler Carl, book 6) by Matt Dinniman EPUB', None, 20),
                               ("Dungeon Crawler Carl 03: The Dungeon Anarchist's Cookbook by Matt Dinniman EPUB", None, 16),
                               ('Dungeon Crawler Carl by Matt Dinniman EPUB', None, 7),
                               ("Dungeon Crawler Carl 03: The Dungeon Anarchist's Cookbook by Matt Dinniman EPUB", None, 214),
                               ('The Eye of the Bedlam Bride (Dungeon Crawler Carl, book 6) by Matt Dinniman EPUB', None, 185),
                               ('Dungeon Crawler Carl by Matt Dinniman EPUB', None, 438)],
    ('OL24593432W', 'audiobook'): [('El baile de máscaras del Carnicero, Dungeon Crawler Carl, Vol. 5', 'es', None),
                                   ('Dungeon Crawler Carl', 'fr', None),
                                   ('Season 1-3 Audio Immersion Tunnel - Dungeon Crawler Carl', 'en', None),
                                   ('Dungeon Crawler Carl - Season 3 (Book 3) - Audio Immersion Tunnel [Full Season]', 'en', None),
                                   ('Dungeon Crawler Carl - Season 3 (Book 3) Episodes 1-10 [Chapterised] - Audio Immersion Tunnel', 'en', None),
                                   ('El Portal de los dioses salvajes: Dungeon Crawler Carl, Vol. 4', 'es', None),
                                   ('A Parade of Horribles - Dungeon Crawler Carl, Book 8 - Updated version 14/05/2026', 'en', None),
                                   ('Dungeon Crawler Carl Books 1-8', 'en', None),
                                   ('A Parade of Horribles - Dungeon Crawler Carl Book 8', 'en', None)],
    ('OL52114W', 'ebook'): [('The War of the Worlds by H. G. Wells AZW3', None, 98), ('The War of the Worlds by H. G. Wells EPUB', None, 36),
                            ('The War of the Worlds by H. G. Wells EPUB', None, 24),
                            ('The War of the Worlds by H. G. Wells (.ePUB) (EXAMPLE)', None, 23),
                            ('The War of the Worlds by H. G. Wells EPUB', None, 128), ('The War of the Worlds by H. G. Wells AZW3', None, 126)],
    ('OL52114W', 'audiobook'): [('The Time Machine', 'en', None), ('H. G. Wells - Complete Collection - 3 Novels and 14 Short Stories', 'en', None),
                                ('The War of the Worlds', 'en', None), ('The War of the Worlds', 'en', None),
                                ('The War of the Worlds', 'en', None)],
    ('OL2W', 'ebook'): [('Signal Found EPUB', None, 0), ('Signal Found by Ada Quill EPUB', None, 0)],
    ('OL5W', 'ebook'): [('Tide Four (German edition) EPUB', 'de', 40), ('Tide Four', 'deu', 12)],
    ('OL3W', 'ebook'): [('Quill Three by Bo Mender EPUB', None, 5)],
    ('OL4W', 'ebook'): [('Tide Two by Dee Null EPUB', None, 9)],
}


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': str(detail)})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


def subtitles(cards, expected):
    """Whether every card carries its subtitle, null when the book has none (not left out, which means an older row),
    so a book's page lays out its first frame whole: `expected` is {title: subtitle} of those that have one."""
    return bool(cards) and all('subtitle' in c and c['subtitle'] == expected.get(c['title']) for c in cards)


class Fakes:
    """Hardcover, Shelfmark and Wikidata as the helper sees them. Hardcover's `mode` is ok, hang (answers after 10 s,
    past the helper's 8) or refuse (401); Shelfmark's is ok or down; Wikidata's names the awards it fails for."""
    hardcover, shelfmark, wikidata_down = 'ok', 'ok', set()
    log, downloads, tasks, retry = [], [], {}, 200     # `retry`: what Shelfmark answers to a retry.
    lock = threading.Lock()

    @classmethod
    def reset(cls):
        with cls.lock:
            cls.hardcover, cls.shelfmark, cls.wikidata_down = 'ok', 'ok', set()
            cls.log, cls.downloads, cls.retry = [], [], 200
            cls.tasks = {'downloading': {'t1': {'title': 'Signal Lost', 'author': 'Ada Quill', 'content_type': 'ebook',
                                                'progress': 40, 'added_time': time.time() - 60}},
                         'error': {'t2': {'title': 'Signal Found', 'author': 'Ada Quill', 'content_type': 'ebook',
                                          'progress': 0, 'added_time': time.time() - 120}}}

    @classmethod
    def calls(cls, site, kind=None):
        with cls.lock:
            return [c for c in cls.log if c['site'] == site and (kind is None or c['kind'] == kind)]

    @classmethod
    def graphql(cls, query, variables):
        """The answer and a short name for the query."""
        books = lambda ids: [BOOKS[i] for i in ids if i in BOOKS]
        if 'books_trending(' in query:
            return 'trending', {'data': {'books_trending': {'ids': TRENDING}}}
        if 'series(where' in query and 'series(where: {id' in query:
            rows = []
            for sid in variables.get('ids') or []:
                members = [b for b in BOOKS.values() if b['book_series'] and b['book_series'][0]['series']['id'] == sid]
                if members:
                    first = members[0]['book_series'][0]['series']
                    rows.append({'id': sid, 'name': first['name'], 'books_count': first['books_count'],
                                 'primary_books_count': first['primary_books_count'],
                                 'book_series': [{'position': b['book_series'][0]['position'], 'book': b}
                                                 for b in sorted(members, key=lambda b: b['book_series'][0]['position'])]})
            return 'series', {'data': {'series': rows}}
        if 'taggings' in query:
            offset = variables.get('o') or 0
            return 'genre', {'data': {'books': GENRE_ROWS[offset:offset + 60]}}
        if 'title: {_in' in query:
            titles = set(variables.get('t') or [])
            return 'titles', {'data': {'books': sorted((b for b in BOOKS.values() if b['title'] in titles), key=lambda b: -b['users_count'])}}
        if 'release_year: {_eq' in query:
            return 'popular', {'data': {'books': [BOOKS[701], BOOKS[702]] + [a_book(710 + n, f'New {n}', 'Mo Ray', 50, year=2026) for n in range(10)]}}
        if 'search(' in query:
            q = variables.get('q') or ''
            hits = SEARCHES.get(q, [])
            if not hits:     # The library's own books, by "title author".
                hits = [b['id'] for b in BOOKS.values() if q.startswith(b['title'] + ' ') and q.endswith(b['cached_contributors'][0]['author']['name'])
                        and b['users_count'] > 5][:1]
            return 'search', {'data': {'search': {'results': {'hits': [{'document': {
                'id': str(i), 'title': BOOKS[i]['title'], 'author_names': [BOOKS[i]['cached_contributors'][0]['author']['name']],
                'users_count': BOOKS[i]['users_count']}} for i in hits]}}}}
        if 'editions(' in query:
            return 'editions', {'data': {'editions': []}}
        if 'books(where: {id: {_in' in query:
            return 'books', {'data': {'books': books(variables.get('ids') or [])}}
        if 'books(where: {id: {_eq' in query:
            return 'book', {'data': {'books': books([variables.get('id')])}}
        return 'other', {'errors': [{'message': 'unknown query'}]}


class Server(http.server.BaseHTTPRequestHandler):
    def reply(self, status, value):
        data = json.dumps(value).encode()
        with contextlib.suppress(OSError):
            self.send_response(status)
            self.send_header('content-type', 'application/json')
            self.send_header('content-length', str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    def note(self, site, kind, **more):
        with Fakes.lock:
            Fakes.log.append({'at': time.time(), 'site': site, 'kind': kind, **more})

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get('content-length') or 0)) or b'{}')
        if self.path == '/v1/graphql':
            kind, answer = Fakes.graphql(body.get('query') or '', body.get('variables') or {})
            self.note('hardcover', kind, variables=body.get('variables'), authorization=self.headers.get('authorization'))
            if Fakes.hardcover == 'hang':
                time.sleep(10)
            if Fakes.hardcover == 'refuse':
                return self.reply(401, {'error': 'invalid_token'})
            return self.reply(200, answer)
        if Fakes.shelfmark == 'down':
            return self.reply(502, {'error': 'down'})
        if self.path == '/api/auth/login':
            self.note('shelfmark', 'login')
            return self.reply(200, {'success': body == {'username': 'reader', 'password': SHELF_PASSWORD}})
        if self.path.startswith('/api/download/') and self.path.endswith('/retry'):
            key = urllib.parse.unquote(self.path.removeprefix('/api/download/').removesuffix('/retry'))
            self.note('shelfmark', 'retry', task=key)
            with Fakes.lock:
                task = next((tasks[key] for tasks in Fakes.tasks.values() if key in tasks), None)
                if Fakes.retry != 200 or task is None:
                    return self.reply(Fakes.retry if task else 404, {'error': 'Download cannot be retried'})
                for tasks in Fakes.tasks.values():
                    tasks.pop(key, None)
                Fakes.tasks.setdefault('queued', {})[key] = task
            return self.reply(200, {'status': 'queued', 'book_id': key})
        if self.path == '/api/releases/download':
            self.note('shelfmark', 'download', release=body)
            with Fakes.lock:
                Fakes.downloads.append(body)
                Fakes.tasks.setdefault('queued', {})[body.get('source_id')] = {
                    'title': body.get('title'), 'author': body.get('author'), 'content_type': body.get('content_type'),
                    'progress': 0, 'added_time': time.time()}
            time.sleep(0.5)
            return self.reply(200, {'status': 'queued'})
        self.reply(404, {})

    def do_GET(self):
        url = urllib.parse.urlsplit(self.path)
        query = dict(urllib.parse.parse_qsl(url.query))
        if url.path == '/sparql':
            award = next((a for a in AWARDS if f'wd:{a} ' in query.get('query', '')), None)
            self.note('wikidata', 'sparql', award=award, people_left_out='FILTER NOT EXISTS { ?work wdt:P31 wd:Q5 }' in query.get('query', ''))
            if award in Fakes.wikidata_down or not award:
                return self.reply(429, {'error': 'rate limited'})
            rows = [{'work': {'value': f'http://www.wikidata.org/entity/{item}'}, 'workLabel': {'value': title},
                     'year': {'value': str(year)}, 'authors': {'value': '|'.join(authors)}} for item, title, year, authors in AWARDS[award]]
            return self.reply(200, {'results': {'bindings': rows}})
        if Fakes.shelfmark == 'down':
            return self.reply(502, {'error': 'down'})
        if url.path == '/api/metadata/search':
            self.note('shelfmark', 'search', query=query.get('query'))
            found = OPEN_LIBRARY.get(query.get('query'), [])
            return self.reply(200, {'books': [{'provider': 'openlibrary', 'provider_id': id, 'title': title, 'authors': authors,
                                               'publish_year': 2020, 'cover_url': None} for id, title, authors in found]})
        if url.path == '/api/releases':
            self.note('shelfmark', 'releases', book=query.get('book_id'), format=query.get('content_type'))
            copies = COPIES.get((query.get('book_id'), query.get('content_type')), [])
            source = 'prowlarr' if query.get('content_type') == 'ebook' else 'audiobookbay'
            return self.reply(200, {'releases': [{'source': source, 'source_id': f'{query.get("book_id")}-{n}', 'title': title,
                                                  'language': language, 'seeders': seeders, 'format': None if source == 'prowlarr' else 'm4b',
                                                  'size': '1 MB', 'indexer': 'Fake'}
                                                 for n, (title, language, seeders) in enumerate(copies)]})
        if url.path == '/api/status':
            self.note('shelfmark', 'status')
            with Fakes.lock:
                return self.reply(200, json.loads(json.dumps(Fakes.tasks)))
        self.reply(404, {})

    def log_message(self, *_):
        pass


class Home:
    def __init__(self, port):
        self.path = Path(tempfile.mkdtemp(prefix='book-discover-check-'))
        nowhere = {'url': 'http://127.0.0.1:9', 'key': 'made-up'}
        self.settings = {'media': str(self.path / 'media'), 'services': {}, 'jellyfin': nowhere, 'radarr': nowhere,
                         'sonarr': nowhere, 'prowlarr': nowhere, 'seerr': nowhere,
                         'audiobookshelf': {'url': 'http://127.0.0.1:9', 'login': {'username': 'x', 'password': 'x'}, 'streamPort': 9},
                         'shelfmark': {'url': f'http://127.0.0.1:{port}', 'login': {'username': 'reader', 'password': SHELF_PASSWORD}},
                         'hardcover': {'token': TOKEN, 'url': f'http://127.0.0.1:{port}/v1/graphql'},
                         'wikidata': f'http://127.0.0.1:{port}/sparql'}
        (self.path / 'settings.json').write_text(json.dumps(self.settings))
        (self.path / 'server.json').write_text(json.dumps({'name': 'test-server'}))
        self.environment = {**{k: v for k, v in os.environ.items() if not k.startswith(('MEDIA_MANAGER_', 'SSH_'))},
                            'MEDIA_MANAGER_HOME': str(self.path)}
        self.library_down = False

    def stamp_library(self):
        """The library as the helper keeps it for two minutes, made fresh before each call; or a failed read."""
        books = [{'id': id, 'items': [id], 'title': title, 'subtitle': '', 'authors': [author], 'year': '2019', 'series': '',
                  'volume': '', 'ebook': {'item': id, 'size': 1000}, 'added': added,
                  'audiobook': {'item': id, 'size': 1, 'duration': 60.0, 'narrators': [], 'place': 0.0, 'finished': False, 'heard': heard} if heard else None,
                  'picture': None} for id, title, author, added, heard in LIBRARY]
        about = {id: {'isbn': ''} for id, *_ in LIBRARY}
        (self.path / 'book-library.json').write_text(json.dumps({'time': time.time(), 'reply': None if self.library_down else {'books': books},
                                                                  'files': {}, 'about': about}))

    def ask(self, action, **fields):
        self.stamp_library()
        started = time.time()
        done = subprocess.run([sys.executable, str(HELPER)], input=json.dumps({'action': action, **fields}).encode(),
                              capture_output=True, timeout=120, env=self.environment)
        took = time.time() - started
        output = done.stdout + done.stderr
        if TOKEN.encode() in output or SHELF_PASSWORD.encode() in output:
            check(f'{action}: no token or password in the reply or output', False)
        try:
            return json.loads(done.stdout), took
        except ValueError:
            return {'ok': False, 'message': 'not JSON: ' + done.stderr.decode()[-500:]}, took

    def start(self, action, **fields):
        """A request left running, for two at once."""
        self.stamp_library()
        process = subprocess.Popen([sys.executable, str(HELPER)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, env=self.environment)
        process.stdin.write(json.dumps({'action': action, **fields}).encode())
        process.stdin.close()
        return process

    def kept(self, name):
        with contextlib.suppress(OSError, ValueError):
            return json.loads((self.path / name).read_text())
        return {}

    def change(self, name, change):
        kept = self.kept(name)
        change(kept)
        (self.path / name).write_text(json.dumps(kept))

    def nothing_secret_written(self):
        return not any(secret in path.read_text(errors='replace') for path in self.path.iterdir()
                       if path.is_file() and path.name != 'settings.json' for secret in (TOKEN, SHELF_PASSWORD))


def wait_for_workers():
    """The helper matches and reads lists in the background: wait until none of its workers runs."""
    for _ in range(3000):
        if subprocess.run(['pgrep', '-f', f'{HELPER} --(hardcover|book-charts)'], capture_output=True).returncode:
            return
        time.sleep(0.1)


def data(reply):
    return reply.get('data') or {}


def main():
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Server)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    home = Home(server.server_address[1])
    try:
        Fakes.reset()
        unfinished(home)
        Fakes.reset()
        get(home)     # While the sweeps its bookBrowse started still ask Hardcover: a page goes before them.
        Fakes.reset()
        browse(home)
        Fakes.reset()
        trouble(home)
        Fakes.reset()
        charts(home)
    except Exception:     # Or the summary below, in `finally`, would end the run as passed.
        check('The checks ran to the end', False, traceback.format_exc(limit=-3))
    finally:
        wait_for_workers()
        server.shutdown()
        check('No file the helper wrote holds the token or the password', home.nothing_secret_written())
        shutil.rmtree(home.path, ignore_errors=True)
        out = ROOT / 'results'
        out.mkdir(exist_ok=True)
        (out / 'book-discover-checks.json').write_text(json.dumps(RESULTS, indent=1))
        failed = [r for r in RESULTS if not r['ok']]
        print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/book-discover-checks.json')
        sys.exit(1 if failed else 0)


def sent():
    with Fakes.lock:
        return [d.get('title') + ' · ' + str(d.get('source_id')) for d in Fakes.downloads]


def get(home):
    reply, _ = home.ask('bookFind', hardcover=446681)
    check('bookFind gives Shelfmark\'s book, found by ISBN, for Choose a Copy',
          data(reply).get('id') == 'OL24593432W' and data(reply).get('provider') == 'openlibrary', reply)
    check('bookFind sends nothing', not Fakes.downloads)

    reply, _ = home.ask('bookGet', hardcover=446681, format='ebook')
    check('Dungeon Crawler Carl\'s ebook: the copy of book 1 with the most seeders, not book 3, book 6 or the pack',
          reply.get('ok') and sent() == ['Dungeon Crawler Carl · OL24593432W-6'], (reply, sent()))
    check('Get gives Shelfmark\'s book', data(reply).get('id') == 'OL24593432W', reply)
    order = Fakes.downloads[0] if Fakes.downloads else {}
    check('The copy goes with the book\'s own title, author and format, as the Mac\'s sheet sends it',
          order.get('title') == 'Dungeon Crawler Carl' and order.get('author') == 'Matt Dinniman' and order.get('content_type') == 'ebook', order)

    Fakes.downloads.clear()
    reply, _ = home.ask('bookGet', hardcover=446681, format='audiobook')
    check('Its audiobook: every English copy is another volume or a pack, so it is refused and nothing is sent',
          not reply.get('ok') and 'No English copy' in reply.get('message', '') and not Fakes.downloads, reply)
    check('The refusal points to Choose a Copy', 'Choose a Copy' in reply.get('message', ''))

    reply, _ = home.ask('bookGet', hardcover=900205, format='audiobook')
    check('The War of the Worlds\' audiobook: AudiobookBay lists no seeders, so the first copy of the book is sent, not the collection',
          reply.get('ok') and sent() == ['The War of the Worlds · OL52114W-2'], (reply, sent()))
    Fakes.downloads.clear()
    reply, _ = home.ask('bookGet', hardcover=900205, format='ebook')
    check('Its ebook: the EPUB with the most seeders, not an AZW3 with more', reply.get('ok') and sent() == ['The War of the Worlds · OL52114W-4'],
          (reply, sent()))

    Fakes.downloads.clear()
    reply, _ = home.ask('bookGet', hardcover=103, format='ebook')
    check('Copies listing zero seeders are refused with the spec\'s words', not reply.get('ok') and not Fakes.downloads
          and reply.get('message') == 'No copy has seeders right now. Choose a Copy to see them all.', reply)
    reply, _ = home.ask('bookGet', hardcover=404, format='ebook')
    check('Copies in German only are refused', not reply.get('ok') and 'No English copy' in reply.get('message', '') and not Fakes.downloads, reply)

    reply, _ = home.ask('bookGet', hardcover=446681, format='ebook')
    check('A book already on its way isn\'t sent again', not reply.get('ok') and 'already on its way' in reply.get('message', '')
          and not Fakes.downloads, reply)

    first, second = home.start('bookGet', hardcover=303, format='ebook'), home.start('bookGet', hardcover=303, format='ebook')
    answers = [json.loads(p.communicate(timeout=60)[0]) for p in (first, second)]
    check('Two Gets at once send one download', len(Fakes.downloads) == 1 and sorted(a['ok'] for a in answers) == [False, True],
          (answers, sent()))

    Fakes.downloads.clear()
    reply, _ = home.ask('bookGet', hardcover=402, format='ebook')
    check('Shelfmark\'s book is found by "title author" without an ISBN, with its subtitle and its author\'s name turned round',
          reply.get('ok') and sent() == ['Tide Two: A Novel · OL4W-0'], (reply, sent()))
    reply, _ = home.ask('bookGet', hardcover=601, format='ebook')
    check('A book Shelfmark can\'t find is refused, saying so', not reply.get('ok') and 'Shelfmark can’t find' in reply.get('message', ''), reply)

    Fakes.shelfmark = 'down'
    reply, _ = home.ask('bookGet', hardcover=900205, format='ebook')
    check('Shelfmark not answering: refused in a sentence', not reply.get('ok') and reply.get('message'), reply)


def unfinished(home):
    failed = {'title': 'Harbor One', 'author': 'Cy Voss', 'content_type': 'audiobook', 'progress': 12, 'added_time': time.time() - 90}
    odd = 'prowlarr:https://indexer.example/a b/3?x=1#y'     # An ID as Shelfmark makes them from a release's.
    Fakes.tasks['error'] = {odd: {**failed, 'status_message': 'No seeders for 30 minutes'},
                            't3': {**failed, 'title': 'Harbor Two', 'status_message': 'GET http://prowlarr:9696/1/download?apikey=SECRET failed'},
                            't4': {**failed, 'title': 'Harbor Three', 'status_message': 'Could not move /books/ingest/a.epub'},
                            't5': {**failed, 'title': 'Harbor Four', 'status_message': None},
                            't7': {**failed, 'title': 'Harbor Six', 'status_message': 'indexer.example/dl?passkey=0123SECRET refused'},
                            't8': {**failed, 'title': 'Harbor Seven', 'status_message': "Pool(host='10.0.0.5', port=9696): timed out"}}
    Fakes.tasks['cancelled'] = {'t6': {**failed, 'title': 'Harbor Five', 'status_message': 'Cancelled'}}
    listed = lambda: {b['title']: b for b in data(home.ask('books')[0]).get('books') or []}
    before = listed()
    going, lost = before['Signal Lost'], before['Harbor One']
    check('A failed book comes with why', lost['reason'] == 'No seeders for 30 minutes' and before['Harbor Five']['reason'] == 'Cancelled'
          and going['reason'] == '', [b['reason'] for b in before.values()])
    check('… but never with a link, an address, a path or a key', all(before[f'Harbor {t}']['reason'] == '' for t in ('Two', 'Three', 'Four', 'Six', 'Seven'))
          and 'SECRET' not in json.dumps(before))

    reply, _ = home.ask('bookRetry', id=lost['id'])
    check('Try Again: Shelfmark is asked to try that very one', reply.get('ok') and [c['task'] for c in Fakes.calls('shelfmark', 'retry')] == [odd],
          (reply, Fakes.calls('shelfmark', 'retry')))
    again = {b['id']: b for b in data(home.ask('books')[0])['books']}
    check('… and it is on its way again', again[lost['id']]['state'] == 'queued' and again[lost['id']]['reason'] == '', again[lost['id']])
    reply, _ = home.ask('bookRetry', id=lost['id'])
    check('… once: a second press changes nothing', not reply.get('ok') and 'no longer among the ones that failed' in reply.get('message', '')
          and len(Fakes.calls('shelfmark', 'retry')) == 1, reply)
    for code in (404, 405, 409):
        Fakes.retry = code
        reply, _ = home.ask('bookRetry', id=before['Harbor Four']['id'])
        check(f'… and one Shelfmark can’t try again says what to do ({code})', not reply.get('ok') and 'choose another one' in reply.get('message', '').lower(), reply)
    Fakes.retry = 200

    reply, _ = home.ask('bookRemove', id=before['Harbor Four']['id'])
    now = listed()
    check('Remove: it’s off the list, and only it', reply.get('ok') and 'Harbor Four' not in now and len(now) == len(before) - 1, sorted(now))
    reply, _ = home.ask('bookRemove', id=before['Harbor Five']['id'])
    check('… a second one too, and the first stays off', reply.get('ok') and not {'Harbor Four', 'Harbor Five'} & set(listed()), sorted(listed()))
    check('… for Discover’s requests as well', not {'Harbor Four', 'Harbor Five'} & {r['title'] for r in data(home.ask('bookBrowse')[0]).get('requests') or []})
    reply, _ = home.ask('bookRemove', id=going['id'])
    check('… and one still on its way can’t be removed', not reply.get('ok') and going['title'] in listed(), reply)
    Fakes.tasks['error']['t5']['added_time'] = time.time()
    check('Asked for again, it shows again when it fails again', 'Harbor Four' in listed(), sorted(listed()))
    home.ask('bookRemove', id=before['Harbor Seven']['id'])
    gone = 'Harbor Seven' not in listed()
    home.ask('bookRetry', id=before['Harbor Seven']['id'])     # From another device, whose list still had it.
    Fakes.tasks['error']['t8'] = Fakes.tasks['queued'].pop('t8')     # Shelfmark keeps when it was first asked for.
    check('… and one tried again from another device too', gone and 'Harbor Seven' in listed(), sorted(listed()))
    del Fakes.tasks['cancelled']['t6']
    home.ask('bookRemove', id=before['Harbor Two']['id'])
    check('What Shelfmark no longer lists is forgotten here too', set(home.kept('removed-books.json')) == {before['Harbor Four']['id'], before['Harbor Two']['id']},
          home.kept('removed-books.json'))
    (home.path / 'removed-books.json').write_text('[')
    check('A damaged list hides nothing', 'Harbor Two' in listed())
    refused = [home.ask(action, id=id)[0].get('message', '') for id in ('t5', '', 'A' * 64, None) for action in ('bookRetry', 'bookRemove')]
    check('Anything but a book’s ID is refused', all('not allowed' in words for words in refused), refused)
    Fakes.shelfmark = 'down'
    reply, _ = home.ask('bookRemove', id=before['Harbor Three']['id'])
    check('Shelfmark not answering: Remove says so', not reply.get('ok') and 'did not answer' in reply.get('message', ''), reply)
    Fakes.shelfmark = 'ok'


def browse(home):
    reply, took = home.ask('bookBrowse')
    rows = data(reply)
    check('bookBrowse answers', reply.get('ok'), reply.get('message'))
    trending = rows.get('trending') or []
    titles = [b['title'] for b in trending]
    check('Trending: one card per series, its lowest-numbered trending book, where the series first comes',
          titles[:2] == ['Quiet Orbit', 'Dungeon Crawler Carl'] and titles.count('Dungeon Crawler Carl') == 1
          and "Carl's Doomsday Scenario" not in titles and 'The Gate of the Feral Gods' not in titles, titles)
    carl = next((b for b in trending if b['title'] == 'Dungeon Crawler Carl'), {})
    check('A card: score to one decimal, votes, series, place and count, and Hardcover\'s picture with its %-escape kept',
          carl.get('score') == 4.2 and carl.get('votes') == 14352 * 3 and carl.get('series') == 'Dungeon Crawler Carl'
          and carl.get('position') == 1 and carl.get('count') == 8
          and carl.get('picture') == 'hardcover:/editions/1589497/2979196565308831-lf%202.jpeg', carl)
    check('Trending\'s cards carry their subtitle, null when there is none',
          subtitles(trending, {'Dungeon Crawler Carl': 'A LitRPG/Gamelit Adventure'}), [(b['title'], b.get('subtitle', '-')) for b in trending])
    pictures = {b['title']: b['picture'] for b in trending}
    check('Pictures from another site, Hardcover\'s author folder or a name leaving its folder give no picture ID',
          pictures.get('Quiet Orbit') is None and pictures.get('Glass Garden') is None and pictures.get('Low Tide Club') is None, pictures)
    check('A year Hardcover has wrong (3) is left out', next(b for b in trending if b['title'] == 'Low Tide Club')['year'] is None)
    featured = rows.get('featured') or []
    check('Featured: the first trending books with a description, with their place in the month and their ratings',
          [f['title'] for f in featured][:2] == ['Dungeon Crawler Carl', 'Glass Garden'] and featured[0].get('rank') == 3
          and featured[0]['ratings']['hardcover']['series'] == {'name': 'Dungeon Crawler Carl', 'position': 1, 'count': 8}
          and 'isbn' not in featured[0] and '9798217287161' in featured[0]['ratings']['storygraph']['url'], featured[:1])
    check('… and so do the featured books', subtitles(featured, {'Dungeon Crawler Carl': 'A LitRPG/Gamelit Adventure'}),
          [(b['title'], b.get('subtitle', '-')) for b in featured])
    signal = next((b for b in trending if b['title'] == 'Signal Fires'), {})
    harbor = next((b for b in trending if b['title'] == 'Harbor'), {})
    check('A book the person has is In Library, by its title and author before any match', signal.get('library') == LIBRARY[0][0]
          and harbor.get('library') == LIBRARY[1][0], (signal.get('library'), harbor.get('library')))
    check('The requests are Shelfmark\'s, newest first', [r['title'] for r in rows.get('requests') or []] == ['Signal Lost', 'Signal Found'],
          rows.get('requests'))
    check('The genres are the 16 of Browse', len(rows.get('genres') or []) == 16 and rows['genres'][:2] == ['Science Fiction', 'Fantasy'],
          rows.get('genres'))
    check('The library\'s matching doesn\'t hold the reply up', took < 20, took)
    wait_for_workers()
    matched = home.kept('hardcover.json').get('matched') or {}
    check('The library was matched to Hardcover in the background', all((matched.get(id) or {}).get('id') for id, *_ in LIBRARY),
          {k[-2:]: (v or {}).get('id') for k, v in matched.items()})

    before = len(Fakes.calls('hardcover', 'trending'))
    reply, _ = home.ask('bookBrowse')
    rows = data(reply)
    upcoming = [(b['title'], b.get('after'), b.get('position')) for b in rows.get('next') or []]
    check('Next in Your Series: the newest read first; whole numbers after the first book the person has; a .5 only when nothing else is '
          'out yet',
          upcoming == [('Quill Three', 'Quill Two', 3), ('Signal Lost', 'Signal Fires', 2), ('Harbor Lights', 'Harbor', 1.5),
                       ('Tide Two', 'Tide One', 2)], upcoming)
    check('… with their subtitles', subtitles(rows.get('next') or [], {'Signal Lost': 'The Second Signal'}),
          [(b['title'], b.get('subtitle', '-')) for b in rows.get('next') or []])
    lost = next((b for b in rows.get('next') or [] if b['title'] == 'Signal Lost'), {})
    check('A book Shelfmark is getting is marked requested, with its format; a failed request isn\'t',
          lost.get('requested') == ['ebook'] and all(not b.get('requested') for b in rows.get('next') if b['title'] == 'Signal Found'), lost)
    check('Trending isn\'t read again within 30 minutes', len(Fakes.calls('hardcover', 'trending')) == before)

    with Fakes.lock:
        Fakes.tasks.setdefault('queued', {})['t9'] = {'title': 'Quill Three', 'author': 'Bo Mender', 'content_type': 'audiobook',
                                                       'progress': 0, 'added_time': time.time()}
    reply, _ = home.ask('bookBrowse')
    quill = next((b for b in data(reply).get('next') or [] if b['title'] == 'Quill Three'), {})
    check('A Get shows at once in Your Requests and as requested, not after 30 minutes',
          quill.get('requested') == ['audiobook'] and data(reply)['requests'][0]['title'] == 'Quill Three', quill)

    reply, _ = home.ask('bookDetails', hardcover=446681)
    page = data(reply)
    series = [(b['position'], b['title']) for b in page.get('seriesBooks') or []]
    check('A book\'s page: its facts, ISBN, ratings, and its series one book a place (the most read, not a box set)',
          page.get('title') == 'Dungeon Crawler Carl' and page.get('pages') == 320 and page.get('isbn') == '9798217287161'
          and page.get('genres') == ['Fantasy', 'LitRPG'] and page['ratings']['hardcover']['votes'] == 14352 * 3
          and series[:2] == [(1, 'Dungeon Crawler Carl'), (2, "Carl's Doomsday Scenario")] and len(series) == 8, (series, page.get('isbn')))
    check('… its subtitle, and its series\' books\', null where there is none',
          page.get('subtitle') == 'A LitRPG/Gamelit Adventure' and subtitles(page.get('seriesBooks') or [], {'Dungeon Crawler Carl': 'A LitRPG/Gamelit Adventure'}),
          [(b['title'], b.get('subtitle', '-')) for b in page.get('seriesBooks') or []])
    reply, _ = home.ask('bookDetails', hardcover=502)
    check('A book without a subtitle: its page says null', data(reply).get('subtitle', '-') is None, data(reply).get('subtitle', '-'))
    calls = len(Fakes.calls('hardcover'))
    home.ask('bookDetails', hardcover=446681)
    check('A book\'s page is kept a day', len(Fakes.calls('hardcover')) == calls)

    reply, _ = home.ask('bookGenre', genre='Fantasy', page=1)
    genre = data(reply)
    check('A genre: only books whose own top three genres hold it, most read first, and whether there are more',
          [b['title'] for b in genre.get('books') or []][:3] == ['Fantasy Pick 0', 'Fantasy Pick 2', 'Fantasy Pick 4']
          and len(genre['books']) == 30 and genre.get('more') is True, [b['title'] for b in genre.get('books') or []][:4])
    check('… with their subtitles', subtitles(genre.get('books') or [], {'Fantasy Pick 0': 'A Fantasy Pick'}),
          [(b['title'], b.get('subtitle', '-')) for b in (genre.get('books') or [])[:3]])
    reply, _ = home.ask('bookGenre', genre='Made Up', page=1)
    check('A genre that isn\'t one of the 16 is refused', not reply.get('ok'), reply)


def trouble(home):
    home.change('book-browse.json', lambda kept: kept.update(trending={}, details={}))
    Fakes.hardcover = 'hang'
    reply, took = home.ask('bookBrowse')
    check('Hardcover hanging: Discover answers, with the requests and without its rows',
          reply.get('ok') and data(reply).get('trending') == [] and data(reply).get('requests'), (took, reply.get('message')))
    calls = len(Fakes.calls('hardcover', 'trending'))
    reply, _ = home.ask('bookBrowse')
    check('… and doesn\'t ask again within two minutes', len(Fakes.calls('hardcover', 'trending')) == calls)
    Fakes.hardcover = 'ok'
    home.change('book-browse.json', lambda kept: kept['trending'].update(at=time.time() - 130))
    reply, _ = home.ask('bookBrowse')
    check('… then asks again, and the rows come back', len(data(reply).get('trending') or []) > 3)

    Fakes.hardcover = 'refuse'
    reply, _ = home.ask('bookDetails', hardcover=605)
    check('A refused token: a book\'s page says so', not reply.get('ok') and 'refused the token' in reply.get('message', ''), reply)
    Fakes.hardcover = 'ok'

    Fakes.shelfmark = 'down'
    home.library_down = True
    reply, _ = home.ask('bookBrowse')
    check('Shelfmark and Audiobookshelf not answering: Discover answers, without requests or In Library marks',
          reply.get('ok') and data(reply).get('requests') == [] and all(not b.get('library') for b in data(reply).get('trending') or []),
          reply.get('message'))
    home.library_down = False
    Fakes.shelfmark = 'ok'

    calls = len(Fakes.calls('hardcover'))
    settings = dict(home.settings)
    settings.pop('hardcover')
    (home.path / 'settings.json').write_text(json.dumps(settings))
    reply, _ = home.ask('bookBrowse')
    check('Without a Hardcover token: the requests only, and Hardcover never asked',
          reply.get('ok') and data(reply).get('requests') and not data(reply).get('trending') and not data(reply).get('genres')
          and len(Fakes.calls('hardcover')) == calls, reply.get('message'))
    reply, _ = home.ask('bookDetails', hardcover=446681)
    check('… and a book\'s page is refused, naming the part', not reply.get('ok') and 'Hardcover token' in reply.get('message', ''), reply)
    (home.path / 'settings.json').write_text(json.dumps(home.settings))


def charts(home):
    wait_for_workers()
    # Pulitzer's list as read before, its cards kept before cards carried a subtitle: Wikidata failing for it keeps
    # this copy.
    kept_before = {'lists': {'pulitzer': {'at': time.time() - 8 * 86400, 'items': [{'hardcover': 604, 'awarded': 1999},
                                                                                    {'hardcover': 610, 'awarded': 1998}]}},
                   'books': {'604': {'hardcover': 604, 'title': 'Two Rivers', 'authors': ['Jo Banks'], 'year': 2021, 'score': 4.2,
                                     'votes': 1500, 'picture': None, 'series': None, 'position': None, 'count': None},
                             '610': {'hardcover': 610, 'title': 'Old Winner', 'authors': ['Pat Doe'], 'year': 1998, 'score': 4.2,
                                     'votes': 150, 'picture': None, 'series': None, 'position': None, 'count': None, 'readers': 50}},
                   'matched': {}}
    (home.path / 'book-charts.json').write_text(json.dumps(kept_before))
    Fakes.wikidata_down = {'Q833633'}
    calls = len(Fakes.calls('hardcover'))
    reply, _ = home.ask('bookBrowse')
    check('Lists not yet read aren\'t offered', [l['id'] for l in data(reply).get('lists') or []] == ['pulitzer'], data(reply).get('lists'))
    reply, _ = home.ask('bookChart', list='hugo')
    check('A list still being put together says so', not reply.get('ok') and 'still being put together' in reply.get('message', ''), reply)
    wait_for_workers()
    asked = Fakes.calls('wikidata')
    gaps = [round(b['at'] - a['at'], 1) for a, b in zip(asked, asked[1:])]
    check('Wikidata is asked once a minute at most, for the three awards, people left out',
          len(asked) == 3 and all(g >= 60.5 for g in gaps) and all(a['people_left_out'] for a in asked), gaps)
    used = Fakes.calls('hardcover')[calls:]
    searched = [c['variables']['q'] for c in used if c['kind'] == 'search']
    check('The weekly read asks Hardcover by title in one batch a list, and searches only the winners the batch missed',
          len([c for c in used if c['kind'] == 'titles']) == 2 and not any(q.startswith(('The Long Night', 'Stars Below', 'Two Rivers',
          'Second River', 'Bone Song')) for q in searched) and {'Searched For Lee Moon', 'Quiet Tide Una Bell'} <= set(searched),
          [c['kind'] for c in used])

    reply, _ = home.ask('bookChart', list='hugo')
    hugo = data(reply)
    rows = [(b['awarded'], b['title'], b['authors'][0]) for b in hugo.get('books') or []]
    check('Hugo: one winner a year, newest first; joint winners give the most read; names in either order and a pen name match; '
          'a title finding only a stray copy is searched for Hardcover\'s own book',
          rows == [(2023, 'Bone Song', 'T. Pen'), (2022, 'Second River', 'Kim Park'), (2021, 'The Long Night', 'Ivy Stone'),
                   (2019, 'Quiet tide', 'Una Bell'), (2017, 'Searched For: A Novel', 'Lee Moon'), (2015, 'Stars Below', 'Cixin Liu')], rows)
    check('… each with its subtitle, null when there is none', subtitles(hugo.get('books') or [], {'Stars Below': 'A Novel of the Deep'}),
          [(b['title'], b.get('subtitle', '-')) for b in hugo.get('books') or []])
    check('… never the other author\'s book of the same title', all(b['hardcover'] != 602 for b in hugo.get('books') or []))
    check('… with its years as the card shows them', hugo.get('range') == '2015 – 2023', hugo.get('range'))
    reply, _ = home.ask('bookChart', list='booker')
    check('Booker: the one winner found on Hardcover', [b['title'] for b in data(reply).get('books') or []] == ['The Long Night'], data(reply))
    reply, _ = home.ask('bookChart', list='pulitzer')
    pulitzer = data(reply)
    check('Wikidata failing for the Pulitzer keeps its last copy', [b['title'] for b in pulitzer.get('books') or []] == ['Two Rivers', 'Old Winner'], pulitzer)
    asked = [c for c in Fakes.calls('hardcover', 'books') if 610 in (c['variables'].get('ids') or [])]
    check('… its cards kept before subtitles read again once, with their subtitles',
          subtitles(pulitzer.get('books') or [], {'Old Winner': 'Kept Before Subtitles'}) and len(asked) == 1
          and home.kept('book-charts.json')['books']['610'].get('readers') == 50,
          ([(b['title'], b.get('subtitle', '-')) for b in pulitzer.get('books') or []], len(asked)))
    reply, _ = home.ask('bookChart', list='popular')
    popular = data(reply)
    check('Most Read This Year: this year\'s books, most read first', [b['title'] for b in popular.get('books') or []][:2] == ['This Year One', 'This Year Two']
          and popular.get('range') == f'Hardcover · {time.localtime().tm_year}', (popular.get('range'), len(popular.get('books') or [])))
    check('… with their subtitles', subtitles(popular.get('books') or [], {'This Year One': 'A First Year'}),
          [(b['title'], b.get('subtitle', '-')) for b in popular.get('books') or []])
    reply, _ = home.ask('bookBrowse')
    lists = {l['id']: l for l in data(reply).get('lists') or []}
    check('Top Lists: every list read, with its name, years and first covers',
          list(lists) == ['popular', 'hugo', 'booker', 'pulitzer'] and lists['hugo']['name'] == 'Hugo Award Winners'
          and lists['hugo']['range'] == '2015 – 2023' and len(lists['hugo']['pictures']) == 4, lists.get('hugo'))
    marked = home.kept('book-charts.json')
    check('A winner matched is kept, so next week asks only for new ones', marked['matched'].get('Q1', {}).get('id') == 601
          and marked['matched'].get('Q7', {}).get('id') == 0, marked['matched'].get('Q7'))


if __name__ == '__main__':
    main()
