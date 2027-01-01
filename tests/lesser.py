#!/usr/bin/env python3
"""Lesser copies and why none was taken, checked on server/helper.py with every service made up, changing nothing real:

    tests/lesser.py

A server's media selector takes the best copy there is: one its usual rules want, else one only fewer people share, else
a small encode, else 720p. It notes a title that came as a lesser copy in settled.json beside its status.json, and a job
that took none says why (`why`). This loads the helper from this checkout with a temporary state folder
(MEDIA_MANAGER_HOME) holding a made-up settings.json and selector folder, and swaps Radarr's and Sonarr's answers for
fakes. Runs anywhere Python 3 does, in a second. Each check is printed with PASS or FAIL, and all of them are saved in
results/lesser-checks.json; it exits 1 if any fails.

What is checked:
- settled.json: read, with anything that isn't a job's entry left out, and nothing at all without a selector.
- The words: a 720p copy, a small 1080p or 4K one, a copy only fewer people shared (no words), and another file.
- The library: a movie's `note` while its file is the one the selector took; a show's season, wholly or partly lesser.
- Downloads: a download that is a lesser copy says so; the others have no `note`.
- What the selector is finding: why it took none; a better copy shows only while it is being worked on, never as a 4K
  copy, and isn't a request.
"""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
RESULTS = []
CLOSED = 'http://127.0.0.1:9'
HASH = 'ab' * 20


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


def load(home):
    selector = Path(home, 'selector')
    selector.mkdir()
    settings = {'media': home, 'services': {}, 'selector': {'status': str(selector / 'status.json'), 'agent': 'made.up'},
                **{name: {'url': CLOSED, 'key': 'made-up'} for name in ('jellyfin', 'radarr', 'sonarr', 'prowlarr', 'seerr')}}
    Path(home, 'settings.json').write_text(json.dumps(settings))
    os.environ['MEDIA_MANAGER_HOME'] = home
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('helper_under_test', ROOT / 'server/helper.py')
    helper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helper)
    return helper, selector


def entry(rules, resolution, file_id=None, hash=HASH, **extra):
    return {'step': 3 if 'quality' in rules else 2 if 'groups' in rules or 'size' in rules else 1, 'rules': rules,
            'resolution': resolution, 'size': 2 * 1024**3, 'group': 'MadeUp', 'seeders': 9, 'pack': False, 'hash': hash,
            'title': 'Made-Up Movie', 'time': time.time(), 'file_id': file_id, **extra}


def movie(id, file_id, resolution=1080):
    return {'id': id, 'tmdbId': 9000 + id, 'title': f'Made-Up Movie {id}', 'year': 2001, 'images': [], 'hasFile': True,
            'movieFile': {'id': file_id, 'size': 2 * 1024**3, 'quality': {'quality': {'name': f'Bluray-{resolution}p', 'resolution': resolution}}}}


def main():
    home = tempfile.mkdtemp(prefix='lesser-checks-')
    try:
        run(*load(home))
    finally:
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/lesser-checks.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/lesser-checks.json')
    sys.exit(1 if failed else 0)


def run(h, selector):
    settled = selector / 'settled.json'
    small = ['groups', 'seeders', 'size']

    # settled.json
    check('Settled: none without the file', h.selector_settled() == {})
    settled.write_text('not json')
    check('Settled: none from a file that isn\'t JSON', h.selector_settled() == {})
    titles = {'movie:1': entry(small, 1080, 11), 'tv:501': entry(small + ['quality'], 720, 51, 'ef' * 20), 'book:3': entry(small, 1080),
              'movie:x': entry(small, 1080), 'movie:2': 'not an entry'}
    settled.write_text(json.dumps({'version': 1, 'updated': time.time(), 'titles': titles}))
    check('Settled: a job\'s entries, nothing else', set(h.selector_settled()) == {'movie:1', 'tv:501'}, str(sorted(h.selector_settled())))
    own = h.SELECTOR
    h.SELECTOR = None
    check('Settled: none without a selector', h.selector_settled() == {})
    h.SELECTOR = own

    # The words.
    check('Words: a small 1080p copy', h.lesser_note(entry(small, 1080)) == 'Only a small 1080p copy was available; still looking for a better one')
    check('Words: a small 4K copy', h.lesser_note(entry(['groups', 'seeders', 'size'], 2160)).startswith('Only a small 4K copy was available'))
    check('Words: a 720p copy', h.lesser_note(entry(small + ['quality'], 720)).startswith('Only a 720p copy was available'))
    check('Words: a small 1080p copy at the 720p step', h.lesser_note(entry(small + ['quality'], 1080)).startswith('Only a small 1080p copy'))
    check('Words: a size it can\'t say', h.lesser_note(entry(small, None)).startswith('Only a small copy was available'))
    check('Words: none for a copy only fewer people shared', h.lesser_note(entry(['seeders'], 1080)) == '')
    check('Words: none for another file than the one it took', h.lesser_note(entry(small, 1080, 11), 12) == '')
    check('Words: for the file it took', h.lesser_note(entry(small, 1080, 11), 11) != '')
    check('Words: not for a library file before the selector noted it (it may be an older one)', h.lesser_note(entry(small, 1080), 12) == '')
    check('Words: without the looking when the selector isn\'t', h.lesser_note(entry(small, 1080, 11), 11, False) == 'Only a small 1080p copy was available')
    now = time.time()
    check('Looking: only a running selector that takes lesser copies', h.selector_looks({'ladder': True, 'updated': now - 30})
          and not h.selector_looks({'ladder': True, 'updated': now - 900}) and not h.selector_looks({'updated': now}) and not h.selector_looks({}))
    check('Words: none for anything that isn\'t an entry', h.lesser_note(None) == '' and h.lesser_note('x') == '')
    check('Words: a download\'s, without the looking', h.lesser_note(entry(small, 1080), looking=False) == 'Only a small 1080p copy was available')

    # The library.
    found = h.selector_settled()
    check('Library: a movie that came as a lesser copy says why', h.library_movie(movie(1, 11), found).get('note', '').startswith('Only a small 1080p'))
    check('Library: once its file is another, it doesn\'t', 'note' not in h.library_movie(movie(1, 12), found))
    check('Library: other movies have no note', 'note' not in h.library_movie(movie(3, 30), found) and 'note' not in h.library_movie(movie(1, 11)))
    check('Library: no "still looking" while the selector isn\'t', h.library_movie(movie(1, 11), found, False)['note'] == 'Only a small 1080p copy was available')
    aired = '2020-01-01T00:00:00Z'
    episodes = [{'id': 500 + n, 'seasonNumber': 1, 'episodeNumber': n, 'hasFile': True, 'episodeFileId': 50 + n, 'airDateUtc': aired}
                for n in range(1, 4)] + [{'id': 600 + n, 'seasonNumber': 2, 'episodeNumber': n, 'hasFile': True, 'episodeFileId': 60 + n,
                                          'airDateUtc': aired} for n in range(1, 3)]
    h.arr = lambda app, path, timeout=5: episodes if path.startswith('episode?seriesId=') else []
    show = {'id': 40, 'tvdbId': 901, 'tmdbId': 900, 'title': 'Made-Up Show', 'year': 2001, 'images': [], 'seasons': []}
    one = {f'tv:{600 + n}': entry(small, 1080, 60 + n) for n in range(1, 3)}
    seasons = {s['number']: s for s in h.library_show(show, {**found, **one})['seasons']}
    check('Library: a season of lesser copies says so', seasons[2].get('note') == 'Only a small 1080p copy was available; still looking for a better one',
          json.dumps(seasons[2]))
    check('Library: a season with one lesser episode says how many', seasons[1].get('note') == '1 episode: only a 720p copy was available; '
          'still looking for a better one', json.dumps(seasons[1]))
    mixed = {**one, 'tv:501': entry(small + ['quality'], 720, 51), 'tv:601': entry(small + ['quality'], 720, 61)}
    seasons = {s['number']: s for s in h.library_show(show, mixed)['seasons']}
    check('Library: a season of different lesser copies', seasons[2].get('note') == '2 episodes: only a lesser copy was available; still looking for a better one',
          json.dumps(seasons[2]))
    check('Library: no note without settled.json', all('note' not in s for s in h.library_show(show)['seasons']))
    # A show from the 1950s: its episodes have aired, so one without a file counts against the season.
    check('Dates: before 1970 too, but not Docker\'s year 1', (h.epoch('1954-10-18T00:00:00Z') or 0) < 0
          and h.epoch('0001-01-01T00:00:00Z') is None, str(h.epoch('1954-10-18T00:00:00Z')))
    old = [{'id': 700 + n, 'seasonNumber': 2, 'episodeNumber': n, 'hasFile': n == 1, 'episodeFileId': 70, 'airDateUtc': '1953-09-0%dT00:00:00Z' % n}
           for n in range(1, 4)]
    h.arr = lambda app, path, timeout=5: old if path.startswith('episode?seriesId=') else []
    library = h.library_show(show)
    check('Library: a 1950s season counts all its aired episodes', (library['owned'], library['total']) == (1, 3)
          and [s['number'] for s in library['seasons']] == [2], json.dumps(library['seasons']))
    h.arr = lambda app, path, timeout=5: episodes if path.startswith('episode?seriesId=') else []
    # The language each was made in, for the TVs' language filters.
    check('Library: a movie\'s original language', h.library_movie({**movie(1, 11), 'originalLanguage': {'id': 26, 'name': 'Hindi'}})['language'] == 'Hindi')
    check('Library: a show\'s original language', h.library_show({**show, 'originalLanguage': {'id': 1, 'name': 'English'}})['language'] == 'English')
    check('Library: none when Radarr doesn\'t know it', h.library_movie(movie(1, 11))['language'] == ''
          and h.library_movie({**movie(1, 11), 'originalLanguage': {'id': 0, 'name': 'Unknown'}})['language'] == ''
          and h.library_movie({**movie(1, 11), 'originalLanguage': 'Hindi'})['language'] == '')

    # Downloads.
    snapshot = {'queues': {}, 'recent': {}, 'errors': [],
                'torrents': {HASH: {'hash': HASH, 'name': 'Made.Up.Movie.2001.1080p', 'category': 'radarr', 'state': 'downloading',
                                    'progress': 0.5, 'size': 1, 'dlspeed': 1, 'eta': 60},
                             'cd' * 20: {'hash': 'cd' * 20, 'name': 'Another.Movie.2001.1080p', 'category': 'radarr', 'state': 'downloading',
                                         'progress': 0.5, 'size': 1, 'dlspeed': 1, 'eta': 60}}}
    listed = {r['hash']: r for r in h.rows(snapshot, {}, h.lesser_notes(found))}
    check('Downloads: a lesser copy says so', listed[HASH].get('note') == 'Only a small 1080p copy was available', json.dumps(listed[HASH]))
    check('Downloads: another has no note', 'note' not in listed['cd' * 20])
    hybrid = h.rows(snapshot, {'cd' * 20: {'infohash_v1': HASH, 'infohash_v2': '12' * 32}}, h.lesser_notes(found))
    check('Downloads: a hybrid torrent listed by its other hash has its note', next(r for r in hybrid if r['hash'] == 'cd' * 20).get('note')
          == 'Only a small 1080p copy was available')
    v2 = h.lesser_notes({'movie:9': entry(small, 1080, hash='34' * 32)})
    hybrid = h.rows(snapshot, {'cd' * 20: {'infohash_v1': 'cd' * 20, 'infohash_v2': '34' * 32}}, v2)
    check('Downloads: and one the selector noted by its v2 hash', next(r for r in hybrid if r['hash'] == 'cd' * 20).get('note')
          == 'Only a small 1080p copy was available')
    check('Downloads: none without notes', all('note' not in r for r in h.rows(snapshot, {})))

    # What the selector is finding.
    now = time.time()
    h.finding_titles = lambda keys: {
        'movie:7': {'title': 'Made-Up Seven', 'picture': None, 'hasFile': False, 'tmdbId': 7, 'tvdbId': None, 'show': None, 'season': None, 'episode': None},
        'movie:8': {'title': 'Made-Up Eight', 'picture': None, 'hasFile': True, 'tmdbId': 8, 'tvdbId': None, 'show': None, 'season': None, 'episode': None},
        'tv:9': {'title': 'Made-Up Show', 'picture': None, 'hasFile': True, 'tmdbId': 9, 'tvdbId': 9, 'show': 40, 'season': 1, 'episode': 1}}
    why = 'Only copies below 720p are shared'
    jobs = [{'key': 'movie:7', 'state': 'cooldown', 'next': now + 3600, 'reason': why + '; another availability check is scheduled', 'why': why,
             'updated': now},
            {'key': 'movie:8', 'state': 'waiting', 'next': now + 86400, 'better': True, 'reason': 'x', 'updated': now},
            {'key': 'tv:9', 'state': 'cooldown', 'next': now + 86400, 'better': True, 'reason': 'x', 'updated': now}]
    rows = {r['id']: r for r in h.finding({}, jobs)}
    check('Finding: why none was taken', rows['movie:7']['why'] == why, json.dumps(rows.get('movie:7')))
    check('Finding: a better copy waiting to look again isn\'t listed', set(rows) == {'movie:7'}, str(sorted(rows)))
    jobs[1]['state'] = 'probing'
    rows = {r['id']: r for r in h.finding({}, jobs)}
    check('Finding: a better copy being worked on is, as a better copy, not a 4K one', rows['movie:8']['better'] is True
          and rows['movie:8']['upgrade'] is False, json.dumps(rows.get('movie:8')))
    check('Finding: the others wait after it, not after its "4K check"', rows['movie:7']['afterUpgrade'] is False)
    check('Finding: no why when there is none', rows['movie:8']['why'] == '')

    # Requests.
    (selector / 'status.json').write_text(json.dumps({'updated': now, 'health': 'ready', 'jobs': jobs}))
    h.seerr = lambda: type('App', (), {'api': None})()
    h.seerr_requests = lambda api: []
    h.title_names = lambda app, keys: {}
    h.job_titles = lambda jobs: ({}, {}, {})
    looking = h.requests()['looking']
    check('Requests: a better copy isn\'t a request', [j['id'] for j in looking] == ['movie:7'], json.dumps(looking))
    check('Requests: why none was taken', looking and looking[0]['why'] == why)


if __name__ == '__main__':
    main()
