#!/usr/bin/env python3
"""The quality the server downloads at (`quality`, `setQuality`, `setQualityOption`), checked on server/helper.py with
Radarr, Sonarr and Seerr made up, changing nothing real:

    tests/quality.py

It loads the helper from this checkout with a temporary state folder (MEDIA_MANAGER_HOME) holding a made-up
settings.json, and swaps Radarr's, Sonarr's and Seerr's answers for fakes: Radarr's own default profiles as a new server
has them (Any, HD-1080p, Ultra-HD, laid out as Radarr 7 lays them out, its WEB qualities in groups), a profile set up
by hand that takes 1080p and 4K and no HDTV, and Seerr's servers. Runs anywhere Python 3 does, in a second. Each check
is printed with PASS or FAIL, and all of them are saved in results/quality-checks.json; it exits 1 if any fails.

What is checked:
- Reading: the profile Seerr requests with (its default server's, not a 4K one's), or the one most titles have where
  Seerr names none or one that has gone; each profile as the choice it is (2160, 1080, 720), or 0 when it allows a disc
  image, anything under 720p or a remux at another resolution; Radarr's and Sonarr's remuxes (named differently) as
  Remux; File Size and HDR as the choices they are, or custom; Seerr or Radarr not answering said as a problem, the
  other kind still read; a kind the server has no Radarr or Sonarr for left out, and a change to it refused.
- Changing: only that profile, with the choice's qualities alone allowed, a group's qualities with it, a group holding
  some of them and others split into its qualities, the cutoff at the lowest allowed quality of the choice's
  resolution, its other settings (custom formats, scores, name, language) as they were, upgrades turned on only where
  no media selector does the upgrading; the profile as it was kept once, privately, before the first change; the same
  choice changing nothing; Radarr's refusal said in its words; a change Radarr didn't keep said.
- File Size: the preferred size of every quality from 720p up, kept within its least and most, nothing else; Largest as
  no preferred size; the sizes as they were kept once.
- HDR: Prism's two formats made once (HDR10 without Dolby Vision), scored in the profile, other formats' scores kept;
  scores set by hand read as custom.
- Remux: the remuxes of the choice's resolutions allowed, the cutoff where it was; kept through a change to 4K, gone
  with 720p; refused at 720p and for a profile set up by hand.
- The checks on what the app sends.
- A new server (setup.py): a profile named Prism, made once from the app's own Any, that reads as 1080p, Balanced,
  Either and Remux off.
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
        self.definitions = {'radarr': definitions(), 'sonarr': definitions()}
        self.formats = {'radarr': [{'id': 4, 'name': 'Made-Up Format', 'specifications': []}], 'sonarr': []}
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
        if path == 'qualitydefinition':
            return copy.deepcopy(self.definitions[app])
        if path == 'customformat':
            return copy.deepcopy(self.formats[app])
        raise AssertionError(f'unexpected read {app} {path}')

    def urlopen(self, request, timeout=None):
        method, path = request.get_method(), request.full_url.split('/api/v3/', 1)[1]
        assert (method, path.split('/')[0]) in (('PUT', 'qualityprofile'), ('PUT', 'qualitydefinition'), ('POST', 'customformat')), \
            (method, path)
        body = json.loads(request.data)
        app = self.putting
        self.puts.append((app, path.split('/', 1)[1] if path.startswith('qualityprofile/') else path, body))
        if self.refuse:
            raise urllib.error.HTTPError(request.full_url, 400, 'Bad Request', {}, io.BytesIO(json.dumps(self.refuse).encode()))
        if self.ignore:
            pass
        elif path == 'qualitydefinition/update':
            sent = {d['id']: d for d in body}
            self.definitions[app] = [sent.get(d['id'], d) for d in self.definitions[app]]
        elif path == 'customformat':
            body = {**body, 'id': 10 + len(self.formats[app])}
            self.formats[app].append(body)
            for p in self.profiles[app]:     # As Radarr and Sonarr do: a new format is in every profile, scored 0.
                p['formatItems'] = p.get('formatItems', []) + [{'format': body['id'], 'name': body['name'], 'score': 0}]
        else:
            self.profiles[app] = [body if p['id'] == body['id'] else p for p in self.profiles[app]]
        return io.BytesIO(json.dumps(body).encode())


def definitions():
    """Quality definitions as a server with its own least sizes has them: the same preferred size for each."""
    least = {2160: 60, 1080: 4, 720: 2}
    return [{'quality': quality(qid, qname, resolution), 'title': qname, 'weight': n + 1, 'minSize': least.get(resolution, 0),
             'maxSize': 400 if resolution else None, 'preferredSize': 95, 'id': n + 1}
            for n, (qid, qname, resolution, _) in enumerate(QUALITIES)]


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
        options(load(home), home)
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
    check('Radarr’s HD-1080p: 1080p with Remux', choice(RADARR[1]) == 1080 and h.quality_remux(RADARR[1]))
    check('A 1080p remux with 720p: not a choice', choice(profile(9, 'x', P720 | {30}, 4)) == 0)
    check('A disc image with 4K: not a choice', choice(profile(9, 'x', P1080 | P2160 | {22}, 16)) == 0)
    check('Radarr’s Ultra-HD: not a choice (it takes a 4K remux)', choice(RADARR[2]) == 0)
    check('1080p and 4K without HDTV: 4K', choice(RADARR[3]) == 2160)
    check('Sonarr’s HD-720p: 720p', choice(SONARR[1]) == 720)
    check('4K alone, with no 1080p to fall back on: not a choice', choice(profile(9, 'x', P2160, 16)) == 0)
    check('Nothing allowed: not a choice', choice(profile(9, 'x', set(), 1)) == 0)

    # Reading.
    read = ask({'action': 'quality'})
    check('quality: Seerr’s default server’s profile, not its 4K server’s', read['movies'] == {
        'choice': 0, 'profile': 'Any', 'app': 'Radarr', 'remux': True, 'size': 'custom', 'hdr': 'either'}, json.dumps(read['movies']))
    check('quality: shows from Sonarr', read['shows'] == {'choice': 0, 'profile': 'Any', 'app': 'Sonarr', 'remux': True,
                                                          'size': 'custom', 'hdr': 'either'}, json.dumps(read['shows']))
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
    check('setQuality: replies with both kinds as they are now', reply['movies'] == {
        'choice': 1080, 'profile': 'Any', 'app': 'Radarr', 'remux': False, 'size': 'custom', 'hdr': 'either'}
        and reply['shows']['choice'] == 0, json.dumps(reply))
    check('From a profile set up by hand that takes remuxes: Remux off', not h.quality_remux(body) and 30 not in allowed_ids(body))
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


SONARR_REMUX = [{'quality': quality(qid, qname, resolution), 'items': [], 'allowed': True} for qid, qname, resolution in (
    (9, 'HDTV-1080p', 1080), (3, 'WEBDL-1080p', 1080), (15, 'WEBRip-1080p', 1080), (7, 'Bluray-1080p', 1080),
    (20, 'Bluray-1080p Remux', 1080), (16, 'HDTV-2160p', 2160), (18, 'WEBDL-2160p', 2160), (17, 'WEBRip-2160p', 2160),
    (19, 'Bluray-2160p', 2160), (21, 'Bluray-2160p Remux', 2160))]


def options(h, home):
    """File Size, HDR and Remux, within a choice."""
    fake = Fake(h)
    ask = lambda request: h.answer(json.dumps(request).encode())

    def option(kind, name, value):
        fake.putting = h.QUALITY_APPS[kind]
        return ask({'action': 'setQualityOption', 'kind': kind, 'option': name, 'value': value})

    def refused(request, words=None):
        try:
            ask(request)
        except h.Refused as said:
            return words is None or words in str(said)
        return False

    # Sonarr's remuxes, named and numbered otherwise.
    sonarr = {'name': 'x', 'items': copy.deepcopy(SONARR_REMUX), 'id': 9}
    check('Sonarr’s remuxes found by name', h.remuxes(sonarr['items']) == {20: 1080, 21: 2160})
    check('Sonarr: 1080p and 4K with their remuxes: 4K with Remux', h.quality_choice(sonarr) == 2160 and h.quality_remux(sonarr))
    items, cutoff = h.quality_items(sonarr['items'], 1080, remux=True)
    check('Sonarr: 1080p with Remux: its 1080p remux, not its 4K one', {e['quality']['id'] for e in items if e['allowed']}
          == P1080 | {20} and cutoff == 9)

    # File Size.
    reply = option('movies', 'size', 'balanced')
    app, path, body = fake.puts[-1]
    sent = {d['quality']['id']: d for d in body}
    check('Balanced: Radarr’s quality definitions, in one change', (app, path) == ('radarr', 'qualitydefinition/update')
          and len(fake.puts) == 1)
    check('Balanced: every quality from 720p up and nothing else', set(sent) == P720 | P1080 | P2160, sorted(sent))
    check('Balanced: 130, 45 and 20 MB a minute for 4K, 1080p and 720p',
          all(sent[q]['preferredSize'] == {**dict.fromkeys(P2160, 130), **dict.fromkeys(P1080, 45), **dict.fromkeys(P720, 20)}[q]
              for q in sent))
    check('Balanced: least and most sizes as they were', all((d['minSize'], d['maxSize']) == (o['minSize'], o['maxSize'])
                                                            for d in body for o in definitions() if o['id'] == d['id']))
    check('Balanced: read back, TV shows still as they were', reply['movies']['size'] == 'balanced'
          and reply['shows']['size'] == 'custom', json.dumps(reply))
    kept = json.loads(Path(home, 'quality-before.json').read_text())
    check('The sizes as they were, kept', kept['radarr']['definitions']['definitions'] == definitions())
    option('movies', 'size', 'smaller')
    sent = {d['quality']['id']: d['preferredSize'] for d in fake.puts[-1][2]}
    check('Smaller: 4K kept at its least size (60, over 50)', all(sent[q] == 60 for q in P2160) and all(sent[q] == 15 for q in P1080),
          json.dumps(sent))
    check('Smaller: read back as Smaller', h.quality()['movies']['size'] == 'smaller')
    reply = option('movies', 'size', 'largest')
    check('Largest: no preferred size, so Radarr takes the largest', all(d['preferredSize'] is None for d in fake.puts[-1][2])
          and reply['movies']['size'] == 'largest')
    check('The sizes as they were first, kept: a later change doesn’t replace them',
          json.loads(Path(home, 'quality-before.json').read_text())['radarr']['definitions']['definitions'] == definitions())
    count = len(fake.puts)
    option('movies', 'size', 'largest')
    check('The same size again: nothing sent', len(fake.puts) == count)

    # HDR.
    reply = option('movies', 'hdr', 'dv')
    made = [b for a, p, b in fake.puts[count:] if p == 'customformat']
    check('HDR: Prism’s two formats made in Radarr', [b['name'] for b in made] == ['Prism: Dolby Vision', 'Prism: HDR10'])
    hdr10 = {r['name']: r for r in made[1]['specifications']}
    check('HDR10: a title with HDR and without Dolby Vision', hdr10['HDR']['negate'] is False and hdr10['Not Dolby Vision']['negate']
          is True and all(r['required'] and r['implementation'] == 'ReleaseTitleSpecification' for r in hdr10.values()))
    app, id, body = fake.puts[-1]
    scores = {i['name']: i['score'] for i in body['formatItems']}
    check('Prefer Dolby Vision: 60 and 30 in the profile, another format’s score kept', (app, id) == ('radarr', '1')
          and scores == {'Made-Up Format': 25, 'Prism: Dolby Vision': 60, 'Prism: HDR10': 30}, json.dumps(scores))
    check('Prefer Dolby Vision: read back, qualities as they were', reply['movies']['hdr'] == 'dv' and body['items'] == RADARR[0]['items'])
    import re
    dv, hdr = made[0]['specifications'][0]['fields'][0]['value'], hdr10['HDR']['fields'][0]['value']
    names = {'Movie.2024.2160p.WEB-DL.DV.HDR10.H.265-GRP': (True, True), 'Movie.2024.2160p.UHD.BluRay.HDR10+.x265-GRP': (False, True),
             'Movie 2024 2160p DoVi HDR HEVC': (True, True), 'Movie.2024.1080p.DVDRip.x264-GRP': (False, False),
             'Movie.2024.2160p.WEB-DL.HDR10Plus.HEVC': (False, True), 'Movie.2024.2160p.HDRip.x265': (False, False),
             'Movie.2024.2160p.Dolby.Vision.HEVC': (True, False)}
    check('The formats’ patterns on release names', all((bool(re.search(dv, n, re.I)), bool(re.search(hdr, n, re.I))) == want
                                                        for n, want in names.items()),
          json.dumps({n: (bool(re.search(dv, n, re.I)), bool(re.search(hdr, n, re.I))) for n in names}))
    count = len(fake.puts)
    reply = option('movies', 'hdr', 'either')
    scores = {i['name']: i['score'] for i in fake.puts[-1][2]['formatItems']}
    check('Either: no format made again, 40 and 40', len(fake.puts) == count + 1 and scores['Prism: Dolby Vision'] == 40
          and scores['Prism: HDR10'] == 40 and reply['movies']['hdr'] == 'either')
    option('movies', 'hdr', 'hdr10')
    check('Prefer HDR10: read back', h.quality()['movies']['hdr'] == 'hdr10')
    fake.profiles['radarr'][0]['formatItems'][1]['score'] = 100
    check('Scores changed in Radarr: read as custom', h.quality()['movies']['hdr'] == 'custom')
    check('TV shows: no formats in Sonarr yet, read as Either', h.quality()['shows']['hdr'] == 'either')
    fake.refuse = [{'errorMessage': 'Must be unique'}]
    check('Sonarr refusing a format: said in its words', refused({'action': 'setQualityOption', 'kind': 'shows', 'option': 'hdr',
                                                                 'value': 'dv'}, 'Sonarr didn’t take the change: Must be unique'))
    fake.refuse = None

    # Remux.
    fake.putting = 'radarr'
    ask({'action': 'setQuality', 'kind': 'movies', 'choice': 1080})
    reply = option('movies', 'remux', True)
    body = fake.puts[-1][2]
    check('Remux at 1080p: its 1080p remux allowed, not the 4K one', allowed_ids(body) == P1080 | {30}, sorted(allowed_ids(body)))
    check('Remux: the cutoff where it was (a copy had is not upgraded to a remux)', body['cutoff'] == 9)
    check('Remux: read back, still 1080p', reply['movies']['remux'] is True and reply['movies']['choice'] == 1080, json.dumps(reply['movies']))
    check('Remux: HDR scores kept', {i['name']: i['score'] for i in body['formatItems']}['Prism: HDR10'] == 60)
    fake.putting = 'radarr'
    reply = ask({'action': 'setQuality', 'kind': 'movies', 'choice': 2160})
    body = fake.puts[-1][2]
    check('Remux kept through a change to 4K: both remuxes', allowed_ids(body) == P1080 | P2160 | {30, 31}
          and reply['movies'] | {} == {**reply['movies'], 'choice': 2160, 'remux': True} and body['cutoff'] == 16)
    reply = ask({'action': 'setQuality', 'kind': 'movies', 'choice': 720})
    check('720p: no remux', allowed_ids(fake.puts[-1][2]) == P720 and reply['movies']['remux'] is False)
    count = len(fake.puts)
    check('Remux at 720p: refused, nothing sent', refused({'action': 'setQualityOption', 'kind': 'movies', 'option': 'remux',
                                                          'value': True}, 'A remux comes at 1080p or 4K') and len(fake.puts) == count)
    check('Remux on a profile set up by hand: refused', refused({'action': 'setQualityOption', 'kind': 'shows', 'option': 'remux',
                                                                'value': False}, 'set up by hand'))

    # What the app sends.
    bad = [{'action': 'setQualityOption', 'kind': 'movies', 'option': 'size', 'value': 'dv'},
           {'action': 'setQualityOption', 'kind': 'movies', 'option': 'hdr', 'value': True},
           {'action': 'setQualityOption', 'kind': 'movies', 'option': 'remux', 'value': 'balanced'},
           {'action': 'setQualityOption', 'kind': 'movies', 'option': 'remux', 'value': 1},
           {'action': 'setQualityOption', 'kind': 'movies', 'option': 'speed', 'value': 'balanced'},
           {'action': 'setQualityOption', 'kind': 'books', 'option': 'size', 'value': 'balanced'},
           {'action': 'setQualityOption', 'kind': 'movies', 'option': 'size'}]
    count = len(fake.puts)
    check('Checks: bad option values refused, nothing sent', all(refused(b, 'not allowed') for b in bad) and len(fake.puts) == count)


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
          refused({'action': 'setQuality', 'kind': 'shows', 'choice': 1080}, 'has no Sonarr')
          and refused({'action': 'setQualityOption', 'kind': 'shows', 'option': 'size', 'value': 'balanced'}, 'has no Sonarr')
          and len(fake.puts) == count)


def new_server(h):
    """What setup gives a new server (setup.py download_profile()): a profile named Prism, made from the app's Any, that
    the helper reads as 1080p."""
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('setup_under_test', ROOT / 'server/setup.py')
    setup = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(setup)
    for app, profiles in (('radarr', RADARR), ('sonarr', SONARR)):
        held, sent, formats, sizes = copy.deepcopy(profiles), [], [], definitions()

        def api(url, body=None, method=None, headers=None, **_):
            nonlocal sizes
            assert headers == {'X-Api-Key': 'made-up'}, url
            path = url.split('/api/v3/', 1)[1]
            if path == 'customformat':
                if body is None:
                    return copy.deepcopy(formats)
                formats.append({**body, 'id': 20 + len(formats)})
                for p in held:
                    p['formatItems'] = p['formatItems'] + [{'format': formats[-1]['id'], 'name': body['name'], 'score': 0}]
                return formats[-1]
            if path.startswith('qualitydefinition'):
                if body is None:
                    return copy.deepcopy(sizes)
                assert method == 'PUT' and path == 'qualitydefinition/update', (method, path)
                sizes = [next((d for d in body if d['id'] == o['id']), o) for o in sizes]
                sent.append('sizes')
                return body
            assert path == 'qualityprofile', url
            if body is None:
                return copy.deepcopy(held)
            sent.append(body)
            held.append({**copy.deepcopy(body), 'id': 99})
            return held[-1]

        setup.api = api
        made = setup.download_profile(app, 'made-up')
        every = next(p for p in profiles if p['name'] == 'Any')
        check(f'New server, {app}: a profile named Prism made from Any, read as 1080p without Remux',
              sent[-1] is not None and len([b for b in sent if b != 'sizes']) == 1 and 'id' not in sent[-1] and made['id'] == 99
              and made['name'] == 'Prism' and h.quality_choice(made) == 1080 and allowed_ids(made) == P1080
              and not h.quality_remux(made), f"{sorted(allowed_ids(made))}, cutoff {made['cutoff']}")
        check(f'New server, {app}: cutoff the lowest 1080p, upgrades on, Any’s other settings kept',
              made['cutoff'] == 9 and made['upgradeAllowed'] is True and [e.get('quality', e.get('name')) for e in made['items']]
              == [e.get('quality', e.get('name')) for e in every['items']]
              and all(made[k] == every[k] for k in ('language', 'minFormatScore', 'cutoffFormatScore')))
        ids = {f['name']: f['id'] for f in formats}
        check(f'New server, {app}: HDR Either (Prism’s two formats, 40 each; other formats kept), File Size Balanced',
              h.hdr_choice(made, {'dv': ids['Prism: Dolby Vision'], 'hdr10': ids['Prism: HDR10']}) == 'either'
              and [i for i in made['formatItems'] if i['format'] < 20] == every['formatItems']
              and h.size_choice(sizes) == 'balanced', json.dumps(made['formatItems']))
        again = setup.download_profile(app, 'made-up')
        check(f'New server, {app}: setup run again uses the Prism profile it made, and changes no size',
              again['id'] == 99 and sent.count('sizes') == 1 and len(sent) == 2 and len(formats) == 2)


if __name__ == '__main__':
    main()
