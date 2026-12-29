#!/usr/bin/env python3
"""The quality the server downloads at (`quality`, `setQuality`), checked on server/helper.py with Radarr, Sonarr and
Seerr made up, changing nothing real:

    tests/quality.py

It loads the helper from this checkout with a temporary state folder (MEDIA_MANAGER_HOME) holding a made-up
settings.json, and swaps Radarr's, Sonarr's and Seerr's answers for fakes: Radarr's own default profiles as a new server
has them (Any, HD-1080p, Ultra-HD, laid out as Radarr 7 lays them out, its WEB qualities in groups), a profile set up
by hand that takes 1080p and 4K and no HDTV, and Seerr's servers. Runs anywhere Python 3 does, in a second. Each check
is printed with PASS or FAIL, and all of them are saved in results/quality-checks.json; it exits 1 if any fails.

What is checked:
- Reading: the profile Seerr requests with (its default server's, not a 4K one's), or the one most titles have where
  Seerr names none or one that has gone; each profile as the choice it is (2160, 1080, 720), or 0 when it allows a remux,
  a disc image or anything under 720p; Seerr or Radarr not answering said as a problem, the other kind still read; a
  kind the server has no Radarr or Sonarr for left out, and a change to it refused.
- Changing: only that profile, with the choice's qualities alone allowed, a group's qualities with it, a group holding
  some of them and others split into its qualities, the cutoff at the lowest allowed quality of the choice's
  resolution, its other settings (custom formats, scores, name, language) as they were, upgrades turned on only where
  no media selector does the upgrading; the profile as it was kept once, privately, before the first change; the same
  choice changing nothing; Radarr's refusal said in its words; a change Radarr didn't keep said.
- The checks on what the app sends.
- A new server (setup.py): a profile named Prism, made once from the app's own Any, that reads as 1080p.
"""
import copy
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import stat
import sys
import tempfile
import urllib.error

ROOT = Path(__file__).resolve().parent.parent
RESULTS = []
CLOSED = 'http://127.0.0.1:9'


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


def load(home, selector=False):
    settings = {'media': home, 'services': {},
                **{name: {'url': CLOSED, 'key': 'made-up'} for name in ('jellyfin', 'radarr', 'sonarr', 'prowlarr', 'seerr')}}
    if selector:
        settings['selector'] = {'status': str(Path(home, 'status.json')), 'agent': 'made.up'}
    Path(home, 'settings.json').write_text(json.dumps(settings))
    os.environ['MEDIA_MANAGER_HOME'] = home
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('helper_under_test', ROOT / 'server/helper.py')
    helper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helper)
    return helper


# Radarr 7's qualities in its own order, lowest first, as (id, name, resolution, group). Sonarr 4 has the same ids for
# these, with remuxes and Raw-HD under other numbers, which a choice leaves out all the same.
QUALITIES = [(0, 'Unknown', 0, None), (24, 'WORKPRINT', 0, None), (25, 'CAM', 0, None), (26, 'TELESYNC', 0, None),
             (27, 'TELECINE', 0, None), (29, 'REGIONAL', 480, None), (28, 'DVDSCR', 480, None), (1, 'SDTV', 480, None),
             (2, 'DVD', 0, None), (23, 'DVD-R', 480, None), (8, 'WEBDL-480p', 480, 'WEB 480p'),
             (12, 'WEBRip-480p', 480, 'WEB 480p'), (20, 'Bluray-480p', 480, None), (21, 'Bluray-576p', 576, None),
             (4, 'HDTV-720p', 720, None), (5, 'WEBDL-720p', 720, 'WEB 720p'), (14, 'WEBRip-720p', 720, 'WEB 720p'),
             (6, 'Bluray-720p', 720, None), (9, 'HDTV-1080p', 1080, None), (3, 'WEBDL-1080p', 1080, 'WEB 1080p'),
             (15, 'WEBRip-1080p', 1080, 'WEB 1080p'), (7, 'Bluray-1080p', 1080, None), (30, 'Remux-1080p', 1080, None),
             (16, 'HDTV-2160p', 2160, None), (18, 'WEBDL-2160p', 2160, 'WEB 2160p'), (17, 'WEBRip-2160p', 2160, 'WEB 2160p'),
             (19, 'Bluray-2160p', 2160, None), (31, 'Remux-2160p', 2160, None), (22, 'BR-DISK', 2160, None),
             (10, 'Raw-HD', 1080, None)]
GROUP_IDS = {'WEB 480p': 1000, 'WEB 720p': 1001, 'WEB 1080p': 1002, 'WEB 2160p': 1003}


def quality(id, name, resolution):
    return {'id': id, 'name': name, 'source': 'unknown', 'resolution': resolution, 'modifier': 'none'}


def profile(id, name, allowed, cutoff, upgrades=False, groups=GROUP_IDS):
    """A profile laid out as Radarr's defaults are: a group allowed as one, its qualities allowed with it."""
    items = []
    for qid, qname, resolution, group in QUALITIES:
        if group and group in groups:
            if items and items[-1].get('name') == group:
                items[-1]['items'].append({'quality': quality(qid, qname, resolution), 'items': [], 'allowed': qid in allowed})
                items[-1]['allowed'] = items[-1]['allowed'] or qid in allowed
                continue
            items.append({'name': group, 'items': [{'quality': quality(qid, qname, resolution), 'items': [], 'allowed': qid in allowed}],
                          'allowed': qid in allowed, 'id': groups[group]})
        else:
            items.append({'quality': quality(qid, qname, resolution), 'items': [], 'allowed': qid in allowed})
    return {'name': name, 'upgradeAllowed': upgrades, 'cutoff': cutoff, 'items': items, 'minFormatScore': 0,
            'cutoffFormatScore': 0, 'minUpgradeFormatScore': 1, 'formatItems': [{'format': 4, 'name': 'Made-Up Format', 'score': 25}],
            'language': {'id': -2, 'name': 'Original'}, 'id': id}


EVERYTHING = {q[0] for q in QUALITIES} - {0, 22, 10}
P1080 = {9, 3, 15, 7}
P2160 = {16, 18, 17, 19}
P720 = {4, 5, 14, 6}
RADARR = [profile(1, 'Any', EVERYTHING, 1), profile(4, 'HD-1080p', P1080 | {30}, 9),
          profile(5, 'Ultra-HD', P2160 | {31}, 16),
          profile(7, 'Made Up 1080p and 4K', {3, 15, 7, 18, 17, 19}, 1003, upgrades=True)]
SONARR = [profile(1, 'Any', EVERYTHING, 1), profile(3, 'HD-720p', P720, 4)]


class Fake:
    """Radarr's, Sonarr's and Seerr's answers, and what was PUT to Radarr and Sonarr."""

    def __init__(self, h):
        self.h, self.puts = h, []
        self.profiles = {'radarr': copy.deepcopy(RADARR), 'sonarr': copy.deepcopy(SONARR)}
        self.titles = {'radarr': [{'id': 1, 'qualityProfileId': 7}, {'id': 2, 'qualityProfileId': 7}, {'id': 3, 'qualityProfileId': 1}],
                       'sonarr': [{'id': 1, 'qualityProfileId': 3}]}
        self.servers = {'radarr': [{'id': 0, 'isDefault': True, 'is4k': True, 'activeProfileId': 5},
                                   {'id': 1, 'isDefault': True, 'is4k': False, 'activeProfileId': 1}],
                        'sonarr': [{'id': 0, 'isDefault': True, 'is4k': False, 'activeProfileId': 1}]}
        self.down, self.seerr_down, self.refuse, self.ignore = set(), False, None, False
        self.putting = None     # Which app the next PUT is for: both have the same made-up address.
        h.arr = self.arr
        h.urllib.request.urlopen = self.urlopen
        fake = self

        class Api:
            def exchange(self, path, payload=None):
                if fake.seerr_down:
                    raise h.ApiError()
                assert payload is None and path.startswith('/settings/'), path
                return 200, copy.deepcopy(fake.servers[path.rsplit('/', 1)[1]])
        h.Api = Api

    def arr(self, app, path, timeout=5):
        if app in self.down:
            raise urllib.error.URLError('refused')
        if path == 'qualityprofile':
            return copy.deepcopy(self.profiles[app])
        if path in ('movie', 'series'):
            return copy.deepcopy(self.titles[app])
        raise AssertionError(f'unexpected read {app} {path}')

    def urlopen(self, request, timeout=None):
        assert request.get_method() == 'PUT' and '/api/v3/qualityprofile/' in request.full_url, request.full_url
        body = json.loads(request.data)
        app = self.putting
        self.puts.append((app, request.full_url.rsplit('/', 1)[1], body))
        if self.refuse:
            raise urllib.error.HTTPError(request.full_url, 400, 'Bad Request', {}, io.BytesIO(json.dumps(self.refuse).encode()))
        if not self.ignore:
            self.profiles[app] = [body if p['id'] == body['id'] else p for p in self.profiles[app]]
        return io.BytesIO(json.dumps(body).encode())


def allowed_ids(p):
    return {i['quality']['id'] for e in p['items'] if e['allowed'] for i in (e['items'] or [e])}


def main():
    home = tempfile.mkdtemp(prefix='quality-checks-')
    try:
        run(load(home), home)
    finally:
        shutil.rmtree(home, ignore_errors=True)
    home = tempfile.mkdtemp(prefix='quality-checks-')
    try:
        with_selector(load(home, selector=True))
    finally:
        shutil.rmtree(home, ignore_errors=True)
    home = tempfile.mkdtemp(prefix='quality-checks-')
    try:
        movies_only(load(home))
    finally:
        shutil.rmtree(home, ignore_errors=True)
    home = tempfile.mkdtemp(prefix='quality-checks-')
    try:
        new_server(load(home))
    finally:
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/quality-checks.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/quality-checks.json')
    sys.exit(1 if failed else 0)


def run(h, home):
    fake = Fake(h)
    ask = lambda request: h.answer(json.dumps(request).encode())

    def change(kind, choice):
        fake.putting = h.QUALITY_APPS[kind]
        return ask({'action': 'setQuality', 'kind': kind, 'choice': choice})

    def refused(request, words=None):
        try:
            ask(request)
        except h.Refused as said:
            return words is None or words in str(said)
        return False

    # What each profile is.
    choice = lambda p: h.quality_choice(p)
    check('Radarr’s Any: not a choice (it takes remuxes, disc images and SD)', choice(RADARR[0]) == 0)
    check('Radarr’s HD-1080p: not a choice (it takes a 1080p remux)', choice(RADARR[1]) == 0)
    check('Radarr’s Ultra-HD: not a choice (it takes a 4K remux)', choice(RADARR[2]) == 0)
    check('1080p and 4K without HDTV: 4K', choice(RADARR[3]) == 2160)
    check('Sonarr’s HD-720p: 720p', choice(SONARR[1]) == 720)
    check('4K alone, with no 1080p to fall back on: not a choice', choice(profile(9, 'x', P2160, 16)) == 0)
    check('Nothing allowed: not a choice', choice(profile(9, 'x', set(), 1)) == 0)

    # Reading.
    read = ask({'action': 'quality'})
    check('quality: Seerr’s default server’s profile, not its 4K server’s', read['movies'] == {'choice': 0, 'profile': 'Any', 'app': 'Radarr'},
          json.dumps(read['movies']))
    check('quality: shows from Sonarr', read['shows'] == {'choice': 0, 'profile': 'Any', 'app': 'Sonarr'}, json.dumps(read['shows']))
    fake.servers['radarr'][1]['activeProfileId'] = 99
    read = ask({'action': 'quality'})
    check('quality: a profile Seerr names that has gone: the one most movies have', read['movies']['profile'] == 'Made Up 1080p and 4K'
          and read['movies']['choice'] == 2160, json.dumps(read['movies']))
    fake.servers['radarr'] = [{'id': 0, 'isDefault': False, 'is4k': False, 'activeProfileId': 4}]
    read = ask({'action': 'quality'})
    check('quality: no default server in Seerr: the one most movies have', read['movies']['profile'] == 'Made Up 1080p and 4K')
    fake.servers['radarr'] = [{'id': 1, 'isDefault': True, 'is4k': False, 'activeProfileId': 1}]
    fake.down.add('radarr')
    read = ask({'action': 'quality'})
    check('quality: Radarr not answering said, Sonarr still read', read['movies']['choice'] is None
          and 'Radarr isn’t answering' in read['movies']['problem'] and read['shows']['profile'] == 'Any', json.dumps(read))
    check('setQuality: Radarr not answering refused, nothing sent',
          refused({'action': 'setQuality', 'kind': 'movies', 'choice': 1080}, 'Radarr isn’t answering') and not fake.puts)
    fake.down.clear()
    fake.seerr_down = True
    read = ask({'action': 'quality'})
    check('quality: Seerr not answering said for both', all('Seerr isn’t answering' in read[k]['problem'] for k in ('movies', 'shows')),
          json.dumps(read))
    check('setQuality: Seerr not answering refused, nothing sent',
          refused({'action': 'setQuality', 'kind': 'movies', 'choice': 1080}, 'Seerr isn’t answering') and not fake.puts)
    fake.seerr_down = False

    # Changing Any to 1080p.
    reply = change('movies', 1080)
    app, id, body = fake.puts[-1]
    check('setQuality: Radarr’s profile Seerr requests with, and only it', (app, id) == ('radarr', '1') and len(fake.puts) == 1)
    check('1080p: HDTV, WEB-DL, WEBRip and Bluray at 1080p alone', allowed_ids(body) == P1080, sorted(allowed_ids(body)))
    web = next(e for e in body['items'] if e.get('name') == 'WEB 1080p')
    check('1080p: a group’s qualities allowed with it', web['allowed'] and all(i['allowed'] for i in web['items']))
    others = [e for e in body['items'] if e.get('name') in ('WEB 720p', 'WEB 2160p')]
    check('1080p: other groups’ qualities left out with them', all(not e['allowed'] and not any(i['allowed'] for i in e['items']) for e in others))
    check('1080p: the cutoff at the lowest of them, HDTV-1080p', body['cutoff'] == 9, body['cutoff'])
    check('1080p: the same qualities in the same order', [i['quality']['id'] for e in body['items'] for i in (e['items'] or [e])]
          == [i['quality']['id'] for e in RADARR[0]['items'] for i in (e['items'] or [e])])
    check('Without a media selector: upgrades turned on', body['upgradeAllowed'] is True)
    check('Its other settings as they were', all(body[k] == RADARR[0][k] for k in ('name', 'formatItems', 'minFormatScore',
                                                                                   'cutoffFormatScore', 'minUpgradeFormatScore', 'language', 'id')))
    check('setQuality: replies with both kinds as they are now', reply['movies'] == {'choice': 1080, 'profile': 'Any', 'app': 'Radarr'}
          and reply['shows']['choice'] == 0, json.dumps(reply))
    before = Path(home, 'quality-before.json')
    kept = json.loads(before.read_text())
    check('The profile as it was, kept privately', stat.S_IMODE(before.stat().st_mode) == 0o600
          and kept['radarr']['1']['profile'] == RADARR[0], list(kept['radarr']))

    # 4K, 720p, and the same choice again.
    change('movies', 2160)
    body = fake.puts[-1][2]
    check('4K: 1080p and 4K', allowed_ids(body) == P1080 | P2160, sorted(allowed_ids(body)))
    check('4K: the cutoff at HDTV-2160p, so a 1080p copy is replaced by a 4K one and no further', body['cutoff'] == 16, body['cutoff'])
    check('The profile as it was first, kept: a later change doesn’t replace it',
          json.loads(before.read_text())['radarr']['1']['profile'] == RADARR[0])
    count = len(fake.puts)
    reply = change('movies', 2160)
    check('The same choice again: nothing sent', len(fake.puts) == count and reply['movies']['choice'] == 2160)
    change('shows', 720)
    app, id, body = fake.puts[-1]
    check('720p for shows: Sonarr’s profile, 720p alone, cutoff HDTV-720p', (app, id) == ('sonarr', '1')
          and allowed_ids(body) == P720 and body['cutoff'] == 4, (app, id, sorted(allowed_ids(body)), body['cutoff']))

    # A group holding some of a choice's qualities and others.
    fake.profiles['radarr'][0] = mixed = profile(1, 'Any', EVERYTHING, 1)
    mixed['items'] = [e for e in mixed['items'] if e.get('quality', {}).get('id') not in (7, 30)]
    mixed['items'].insert(-6, {'name': 'Best 1080p', 'id': 1010, 'allowed': True, 'items': [
        {'quality': quality(7, 'Bluray-1080p', 1080), 'items': [], 'allowed': True},
        {'quality': quality(30, 'Remux-1080p', 1080), 'items': [], 'allowed': True}]})
    change('movies', 1080)
    body = fake.puts[-1][2]
    split = [e for e in body['items'] if not e['items'] and e['quality']['id'] in (7, 30)]
    check('A group with a remux in it: split into its qualities, the remux left out',
          [(e['quality']['id'], e['allowed']) for e in split] == [(7, True), (30, False)]
          and not any(e.get('name') == 'Best 1080p' for e in body['items']), json.dumps(split))
    check('… and every quality still in the profile once', sorted(i['quality']['id'] for e in body['items'] for i in (e['items'] or [e]))
          == sorted(q[0] for q in QUALITIES))

    # Refusals.
    fake.refuse = [{'propertyName': 'Cutoff', 'errorMessage': 'Cutoff must be an allowed quality or group', 'severity': 'error'}]
    check('Radarr refusing the change: said in its words', refused({'action': 'setQuality', 'kind': 'movies', 'choice': 720},
                                                                  'Radarr didn’t take the change: Cutoff must be an allowed quality or group'))
    fake.refuse, fake.ignore = None, True
    check('A change Radarr didn’t keep: said', refused({'action': 'setQuality', 'kind': 'movies', 'choice': 720}, 'Radarr didn’t keep the change'))
    fake.ignore = False
    fake.profiles['radarr'][0] = odd = profile(1, 'Any', EVERYTHING, 1)
    odd['items'] = [e for e in odd['items'] if not (e['items'] or [e])[0]['quality']['resolution'] == 720]
    count = len(fake.puts)
    check('A profile without the choice’s qualities: refused, nothing sent',
          refused({'action': 'setQuality', 'kind': 'movies', 'choice': 720}, 'has none of those qualities') and len(fake.puts) == count)

    # What the app sends.
    bad = [{'action': 'setQuality', 'kind': 'books', 'choice': 1080}, {'action': 'setQuality', 'kind': 'movies', 'choice': '1080'},
           {'action': 'setQuality', 'kind': 'movies', 'choice': 480}, {'action': 'setQuality', 'kind': 'movies', 'choice': 0},
           {'action': 'setQuality', 'kind': 'movies', 'choice': True}, {'action': 'setQuality', 'kind': 'movies'},
           {'action': 'quality', 'kind': 'movies'}]
    count = len(fake.puts)
    check('Checks: bad values refused, nothing sent', all(refused(b, 'not allowed') for b in bad) and len(fake.puts) == count)


def with_selector(h):
    fake = Fake(h)
    fake.putting = 'radarr'
    h.answer(json.dumps({'action': 'setQuality', 'kind': 'movies', 'choice': 1080}).encode())
    body = fake.puts[-1][2]
    check('With a media selector: upgrades left as they were (it does the upgrading)', body['upgradeAllowed'] is False
          and allowed_ids(body) == P1080)


def movies_only(h):
    """A server set up for movies alone, which has no Sonarr in its settings."""
    del h.SETTINGS['sonarr']
    fake = Fake(h)

    def refused(request, words):
        try:
            h.answer(json.dumps(request).encode())
        except h.Refused as said:
            return words in str(said)
        return False

    read = h.quality()
    check('A server without Sonarr: no TV shows, movies still read', read['shows'] is None and read['movies']['choice'] == 0,
          json.dumps(read))
    count = len(fake.puts)
    check('A server without Sonarr: a change to TV shows refused, nothing sent',
          refused({'action': 'setQuality', 'kind': 'shows', 'choice': 1080}, 'has no Sonarr') and len(fake.puts) == count)


def new_server(h):
    """What setup gives a new server (setup.py download_profile()): a profile named Prism, made from the app's Any, that
    the helper reads as 1080p."""
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('setup_under_test', ROOT / 'server/setup.py')
    setup = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(setup)
    for app, profiles in (('radarr', RADARR), ('sonarr', SONARR)):
        held, sent = copy.deepcopy(profiles), []

        def api(url, body=None, method=None, headers=None, **_):
            assert url.endswith('/qualityprofile') and headers == {'X-Api-Key': 'made-up'}, url
            if body is None:
                return copy.deepcopy(held)
            sent.append(body)
            held.append({**copy.deepcopy(body), 'id': 99})
            return held[-1]

        setup.api = api
        made = setup.download_profile(app, 'made-up')
        every = next(p for p in profiles if p['name'] == 'Any')
        check(f'New server, {app}: a profile named Prism made from Any, read as 1080p',
              len(sent) == 1 and 'id' not in sent[0] and made['id'] == 99 and made['name'] == 'Prism'
              and h.quality_choice(made) == 1080 and allowed_ids(made) == P1080,
              f"{sorted(allowed_ids(made))}, cutoff {made['cutoff']}")
        check(f'New server, {app}: cutoff the lowest 1080p, upgrades on, Any’s other settings kept',
              made['cutoff'] == 9 and made['upgradeAllowed'] is True and [e.get('quality', e.get('name')) for e in made['items']]
              == [e.get('quality', e.get('name')) for e in every['items']]
              and all(made[k] == every[k] for k in ('formatItems', 'language', 'minFormatScore', 'cutoffFormatScore')))
        again = setup.download_profile(app, 'made-up')
        check(f'New server, {app}: setup run again uses the Prism profile it made', again['id'] == 99 and len(sent) == 1)


if __name__ == '__main__':
    main()
