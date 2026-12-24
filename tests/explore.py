#!/usr/bin/env python3
"""Explore's lists (`explore`), checked on server/helper.py against a made-up Seerr, changing nothing real:

    tests/explore.py

It loads the helper from this checkout with a temporary state folder (MEDIA_MANAGER_HOME) holding a made-up
settings.json, and takes Seerr's place with a few thousand made-up titles, each with its votes, score, genre and language.
Runs anywhere Python 3 does, in a second. Each check is printed with PASS or FAIL, and all of them are saved in
results/explore-checks.json; it exits 1 if any fails.

What is checked:
- Top Rated leaves out a film with too few votes for its score to mean much, and asks for fewer only where fewer than two
  pages of titles have as many: a small genre, an old decade, another language. Every page asks for the same.
- Popular asks for none, and Newest for a few.
- The streaming services come with the first page alone, and a Seerr that doesn't answer is named.
"""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import types
import urllib.parse

ROOT = Path(__file__).resolve().parent.parent
RESULTS = []
CLOSED = 'http://127.0.0.1:9'
ANIMATION, DOCUMENTARY, DRAMA = 16, 99, 18


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail and not ok else ''), flush=True)


def load(home):
    settings = {'media': home, 'services': {},
                **{name: {'url': CLOSED, 'key': 'made-up'} for name in ('jellyfin', 'radarr', 'sonarr', 'prowlarr', 'seerr')}}
    Path(home, 'settings.json').write_text(json.dumps(settings))
    os.environ['MEDIA_MANAGER_HOME'] = home
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('helper_under_test', ROOT / 'server/helper.py')
    helper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helper)
    return helper


def films():
    """A new animated film its first fans rate highest; many dramas and animations with enough votes; and documentaries
    and Hindi films, which have few."""
    listed = [{'id': 1, 'title': 'New This Year', 'votes': 2400, 'score': 9.4, 'genre': ANIMATION, 'language': 'en'}]
    for genre, count, votes, language in ((DRAMA, 300, 6000, 'en'), (ANIMATION, 60, 5200, 'en'), (DOCUMENTARY, 30, 1600, 'en'),
                                          (DOCUMENTARY, 200, 400, 'en'), (DRAMA, 25, 1100, 'hi'), (DRAMA, 90, 320, 'hi')):
        for n in range(count):
            listed.append({'id': len(listed) + 1, 'title': f'Film {len(listed)}', 'votes': votes + n, 'score': 8.8 - n / 1000,
                           'genre': genre, 'language': language})
    return listed


class Seerr:
    down = False
    asked = []

    def get(self, path):
        if self.down:
            raise self.error(500, 'down')
        path, _, query = path.partition('?')
        query = dict(urllib.parse.parse_qsl(query))
        self.asked.append((path, query))
        found = [f for f in FILMS if f['votes'] >= int(query.get('voteCountGte', 0))
                 and query.get('genre') in (None, str(f['genre'])) and query.get('language') in (None, f['language'])]
        if query['sortBy'].startswith('vote_average'):
            found.sort(key=lambda f: -f['score'])
        page = int(query['page'])
        return {'page': page, 'totalResults': len(found), 'totalPages': -(-len(found) // 20),
                'results': [{'id': f['id'], 'mediaType': 'movie', 'title': f['title'], 'releaseDate': '2001-01-01'}
                            for f in found[(page - 1) * 20:page * 20]]}

    def exchange(self, path):
        return 200, [{'id': 8, 'name': 'Netflix', 'logoPath': '/n.png'}]


FILMS = films()


def main():
    home = tempfile.mkdtemp(prefix='explore-')
    try:
        helper = load(home)
        Seerr.error = helper.ApiError
        helper.seerr = lambda: types.SimpleNamespace(api=Seerr())
        run(helper)
    finally:
        shutil.rmtree(home, ignore_errors=True)
    out = ROOT / 'results/explore-checks.json'
    out.parent.mkdir(exist_ok=True)
    out.write_text(json.dumps(RESULTS, indent=1))
    failed = [r for r in RESULTS if not r['ok']]
    print(f'{len(RESULTS) - len(failed)} passed, {len(failed)} failed')
    return 1 if failed else 0


def run(helper):
    def explore(sort='top', genre=None, language=None, page=1, type='movie'):
        Seerr.asked.clear()
        reply = helper.explore(type, sort, genre, None, None, None, language, page)
        return reply, [query.get('voteCountGte') for _, query in Seerr.asked]

    reply, votes = explore()
    check('Top Rated asks for 5,000 votes, once', votes == ['5000'], str(votes))
    check('a new film its first fans rate highest is not on it', 1 not in [t['id'] for t in reply['results']] and len(reply['results']) == 20)
    check('the services come with the first page', [s['name'] for s in reply['services']] == ['Netflix'])
    reply, votes = explore(genre=ANIMATION)
    check('nor on its genre’s, which has enough films without it', votes == ['5000'] and 1 not in [t['id'] for t in reply['results']], str(votes))
    reply, votes = explore(genre=DOCUMENTARY)
    check('a small genre asks for fewer, until it has two pages', votes == ['5000', '1500', '300'] and len(reply['results']) == 20
          and reply['pages'] == 12, f"{votes} {reply['pages']}")
    again, votes = explore(genre=DOCUMENTARY, page=2)
    check('and its second page for as many as its first', votes == ['5000', '1500', '300']
          and not {t['id'] for t in reply['results']} & {t['id'] for t in again['results']} and 'services' not in again, str(votes))
    reply, votes = explore(language='hi')
    check('another language counts a fifth of that', votes == ['1000', '300'] and reply['pages'] == 6, f"{votes} {reply['pages']}")
    _, votes = explore(sort='popular')
    check('Popular asks for none', votes == [None], str(votes))
    _, votes = explore(sort='new')
    check('Newest asks for a few', votes == ['20'], str(votes))
    Seerr.down = True
    try:
        explore()
        said = ''
    except helper.Refused as error:
        said = str(error)
    finally:
        Seerr.down = False
    check('Seerr not answering is said', said == 'Seerr is not answering.', said)


if __name__ == '__main__':
    raise SystemExit(main())
