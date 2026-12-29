#!/usr/bin/env python3
"""Choose a Copy and Allow Once (`copies`, `allowOnce`, `takeCopy`), checked on server/helper.py with every service made
up, changing nothing real:

    tests/copies.py

It loads the helper from this checkout with a temporary state folder (MEDIA_MANAGER_HOME) holding a made-up
settings.json, and swaps Radarr's, Sonarr's and the media selector's answers for fakes: De Dana Dan's copies as Radarr
listed them on Dec 19, 2026 (every one turned down for "ESub", too few seeders, 720p or worse, its size, or by the
selector for its group), and a show's season. Runs anywhere Python 3 does, in a second. Each check is printed with PASS or
FAIL, and all of them are saved in results/copies-checks.json; it exits 1 if any fails.

What is checked:
- `copies`: each copy with its quality, size, seeders, group and source, what turned it down as a rule Allow Once can let
  go or 'other', and each rule with how many copies it turned down; the selector's own rules from its policy.json;
  nothing that could hold a link or a key (guid, downloadUrl) in the reply; each copy's guid and indexer kept in a private
  file for Choose a Copy.
- `allowOnce`: with a selector that can, a file in its allow/ folder for each of the title's jobs still looking, and
  refusals that change nothing for one that can't, isn't working, or isn't looking; without a selector, Radarr gets the
  best copy those rules let through, and a show needs a season pack.
- `takeCopy`: Radarr gets the copy picked, by guid and indexer, after the selector is told (handed/); a search Radarr no
  longer keeps is made again once; a refusal takes the selector's files back; one starting or downloading a copy of the
  title refuses.
- A show's season: Sonarr's season search, each episode's key, a season pack covering the season.
- The requests list says which rules a job has let go.
- The checks on what the app sends.
"""
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import stat
import sys
import tempfile
import time
import urllib.error

ROOT = Path(__file__).resolve().parent.parent
RESULTS = []
CLOSED = 'http://127.0.0.1:9'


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


def release(title, quality, name, resolution, seeders, rejections=(), group=None, size=3.0, indexer='1337x', indexer_id=11,
            languages=('Hindi',), **extra):
    return {'guid': f'https://indexer.example/{hashlib.sha1(title.encode()).hexdigest()}', 'indexerId': indexer_id,
            'indexer': indexer, 'title': title, 'quality': {'quality': {'id': quality, 'name': name, 'resolution': resolution}},
            'size': int(size * 1024**3), 'seeders': seeders, 'leechers': 2, 'releaseGroup': group, 'protocol': 'torrent',
            'rejections': list(rejections), 'rejected': bool(rejections), 'age': 400, 'customFormatScore': 0,
            'languages': [{'id': 0, 'name': n} for n in languages],
            'downloadUrl': 'http://prowlarr:9696/11/download?apikey=SECRET-KEY&link=x', 'magnetUrl': '', **extra}


ESUB = 'Hardcode subs found: ESub'
DE_DANA_DAN = [
    release('De Dana Dan (2009) Hindi (2160p WEBRip x265 HEVC 10bit AAC 2.0 ESub Chapters) [Musafirboy]', 17, 'WEBRip-2160p', 2160, 7,
            ['6.2 GB is smaller than minimum allowed 9.7 GB (for De Dana Dan)', ESUB], 'Musafirboy', 6.17),
    release('De.Dana.Dan.2009.Hindi.1080p.JIO.WEB-DL.AAC2.0.H.264-DeepCooL', 3, 'WEBDL-1080p', 1080, 3,
            ['Not enough seeders: 3. Minimum seeders: 5'], 'DeepCooL', 9.43),
    release('De Dana Dan (2009) Hindi 1080p 10bit Bluray x265 HEVC DD 5.1 ESub ~ TombDoc', 7, 'Bluray-1080p', 1080, 27, [ESUB], None, 3.63),
    release('De Dana Dan (2009) 1080p BRRip x264 -YTS', 7, 'Bluray-1080p', 1080, 8, [], 'YTS', 2.79, 'YTS', 10),
    release('De Dana Dan (2009) BDrip 1080P DTS ESub Chapters fixed [DDR]', 7, 'Bluray-1080p', 1080, 0,
            [ESUB, 'Not enough seeders: 0. Minimum seeders: 5'], 'DDR', 8.4),
    release('De Dana Dan 2009 Hindi 720p Blu Ray x264 AAC 5.1 ESub-HDSector', 6, 'Bluray-720p', 720, 14,
            [ESUB, 'Bluray-720p is not wanted in profile'], 'HDSector', 1.71),
    release('De Dana Dan 2009 720p BRRip CharmeLeon SilverRG', 6, 'Bluray-720p', 720, 20, ['Bluray-720p is not wanted in profile'], None, 1.02),
    release('De Dana Dan (2009) HINDI MHC NTSC DVD R @Mastitorrents', 2, 'DVD', 0, 0,
            ['DVD is not wanted in profile', 'Not enough seeders: 0. Minimum seeders: 5'], None, 4.1),
]
POLICY = {'version': 1, 'seeders': 5, 'qualities': [3, 7, 9, 15, 16, 17, 18, 19], 'lower': [4, 5, 6, 14], 'audio': 'english',
          'allowable': ['subtitles', 'seeders', 'quality', 'size', 'groups', 'language'],
          'skip': [{'name': 'LQ', 'allowOnce': True, 'words': '', 'groups': [r'^(YTS(\.MX|\.LT|\.AG)?)$', r'^(YIFY)$', r'^(DDR)$'], 'titles': []},
                   {'name': 'Upscaled', 'allowOnce': False, 'words': 'Looks upscaled, which the selector never takes', 'groups': [],
                    'titles': [r'\bAI Upscaled\b']}]}


class Fake:
    """Radarr's and Sonarr's answers, and what was POSTed to them."""

    def __init__(self, h):
        self.h, self.searches, self.posts, self.post_answers = h, [], [], []
        self.releases = {'radarr': DE_DANA_DAN, 'sonarr': []}
        self.series = [{'id': 40, 'tmdbId': 900, 'tvdbId': 901, 'title': 'Made-Up Show', 'originalLanguage': {'name': 'Korean'}}]
        self.episodes = [{'id': 500 + n, 'episodeNumber': n, 'seasonNumber': 1, 'hasFile': n == 1} for n in range(1, 5)]
        h.arr = self.arr
        h.urllib.request.urlopen = self.urlopen

    def arr(self, app, path, timeout=5):
        if path.startswith('movie?tmdbId='):
            return [{'id': 102, 'title': 'De Dana Dan', 'tmdbId': 25867, 'hasFile': False,
                     'originalLanguage': {'name': 'Hindi'}}] if path.endswith('=25867') else []
        if path == 'movie':
            return [{'id': 102, 'title': 'De Dana Dan', 'tmdbId': 25867, 'hasFile': False, 'originalLanguage': {'name': 'Hindi'}}]
        if path == 'series':
            return self.series
        if path.startswith('episode?seriesId='):
            return self.episodes
        if path.startswith('release?'):
            self.searches.append((app, path))
            return json.loads(json.dumps(self.releases[app]))
        raise AssertionError(f'unexpected read {app} {path}')

    def urlopen(self, request, timeout=None):
        assert request.get_method() == 'POST' and request.full_url.endswith('/api/v3/release'), request.full_url
        self.posts.append(json.loads(request.data))
        answer = self.post_answers.pop(0) if self.post_answers else 200
        if answer != 200:
            raise urllib.error.HTTPError(request.full_url, answer, 'made up', {}, io.BytesIO(b'{}'))
        return io.BytesIO(b'{}')


def status(folder, jobs, allows=True, health='ready', age=5):
    (folder / 'status.json').write_text(json.dumps({'updated': time.time() - age, 'health': health, 'reason': 'Watching requests',
                                                    'reopens': True, **({'allows': True} if allows else {}), 'jobs': jobs}))


def main():
    home = tempfile.mkdtemp(prefix='copies-checks-')
    try:
        run(*load(home))
    finally:
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/copies-checks.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/copies-checks.json')
    sys.exit(1 if failed else 0)


def run(h, selector):
    fake = Fake(h)
    ask = lambda request: h.answer(json.dumps(request).encode())
    refused = lambda request: _refused(h, ask, request)
    (selector / 'policy.json').write_text(json.dumps(POLICY))
    status(selector, [{'key': 'movie:102', 'title': 'De Dana Dan', 'state': 'waiting', 'reason': 'No eligible reachable sources'}])
    movie = {'action': 'copies', 'type': 'movie', 'id': 25867, 'season': None}

    # The list.
    reply = ask(movie)
    copies = {c['group'] or c['title'][:20]: c for c in reply['copies']}
    raw = json.dumps(reply)
    check('copies: every copy Radarr found, in its order', [c['order'] for c in reply['copies']] == list(range(len(DE_DANA_DAN))))
    check('copies: no link, guid or key in the reply', 'apikey' not in raw and 'SECRET' not in raw and 'indexer.example' not in raw
          and 'guid' not in raw and 'downloadUrl' not in raw)
    check('copies: ids are SHA-256', all(len(c['id']) == 64 for c in reply['copies']))
    rules = lambda c: sorted(b['rule'] for b in c['blocks'])
    tomb = next(c for c in reply['copies'] if 'TombDoc' in c['title'])
    check('ESub-only copy: one subtitles rule, said plainly', rules(tomb) == ['language', 'subtitles']
          and tomb['blocks'][0]['words'] == 'Tagged ESub, which Radarr reads as burned in', json.dumps(tomb['blocks']))
    check('ESub-only copy: the group the selector reads from its name', tomb['group'] == 'TombDoc', tomb['group'])
    check('YTS copy Radarr approved: turned down by the selector for its group', rules(copies['YTS']) == ['groups', 'language']
          and copies['YTS']['blocks'][0]['words'] == 'From YTS, a group the selector skips', json.dumps(copies['YTS']['blocks']))
    check('3 seeders: a seeders rule with the numbers', copies['DeepCooL']['blocks'][0] == {'rule': 'seeders',
          'words': '3 seeders, under the 5 Radarr wants'}, json.dumps(copies['DeepCooL']['blocks']))
    check('0 seeders: no rule can let it through', {'rule': 'other', 'words': 'No one is sharing it'} in copies['DDR']['blocks'])
    check('720p: a quality rule Allow Once can let go', 'quality' in rules(copies['HDSector']))
    dvd = next(c for c in reply['copies'] if c['quality'] == 'DVD')
    check('DVD: not a rule Allow Once lets go', {'rule': 'other', 'words': 'DVD isn’t in the quality profile'} in dvd['blocks'])
    check('Size: Radarr\'s words without the title', {'rule': 'size', 'words': '6.2 GB is smaller than minimum allowed 9.7 GB'}
          in copies['Musafirboy']['blocks'], json.dumps(copies['Musafirboy']['blocks']))
    check('Hindi listing: the selector wants English audio', {'rule': 'language', 'words': 'Listed as Hindi; the selector wants English audio'}
          in tomb['blocks'])
    named = {r['id']: r for r in reply['rules']}
    check('rules: each with its copies counted', {k: r['copies'] for k, r in named.items()} ==
          {'subtitles': 4, 'seeders': 1, 'quality': 2, 'size': 1, 'groups': 2, 'language': 8}, json.dumps({k: r['copies'] for k, r in named.items()}))
    check('rules: subtitle tags explained for ESub', named['subtitles']['name'] == 'Subtitle Tags'
          and 'ESub means English subtitles you can turn off' in named['subtitles']['detail'])
    check('rules: audio named for the film\'s own language', named['language']['name'] == 'Audio in Hindi'
          and named['language']['detail'].startswith('The selector wants English audio.'), named['language']['detail'])
    check('rules: skipped groups named', 'YTS' in named['groups']['detail'] and 'DDR' in named['groups']['detail'], named['groups']['detail'])
    check('copies: can let go and choose with a selector that can', reply['canAllow'] and reply['canChoose'] and reply['selector'])
    kept = h.copies_path('movie', 25867, None)
    record = json.loads(kept.read_text())
    check('copies: guid and indexer kept for Choose a Copy, privately', stat.S_IMODE(kept.stat().st_mode) == 0o600
          and record['copies'][2]['guid'] == DE_DANA_DAN[2]['guid'] and record['copies'][2]['episodes'] == ['movie:102']
          and 'SECRET' not in kept.read_text())
    allowed = {**DE_DANA_DAN[-2], 'rejections': [], 'rejected': False, 'title': 'De Dana Dan 2009 720p WEB-DL x264-Allowed', 'guid': 'allowed'}
    def policy(**more):
        (selector / 'policy.json').write_text(json.dumps({**POLICY, **more}))
        return h.selector_policy({'allows': True})
    title = {'app': 'radarr', 'kind': 'movie', 'language': 'Hindi', 'owned': False}
    check('720p Radarr allows (a 720p setting), with a selector of before: left out by the selector',
          {'rule': 'quality', 'words': 'Bluray-720p, which the selector leaves out'} in h.copy_blocks(allowed, title, policy()))
    check('720p Radarr allows, with a selector that follows the profile: not turned down for its quality',
          not any(b['rule'] == 'quality' or 'Bluray-720p' in b['words'] for b in h.copy_blocks(allowed, title, policy(profile=True))))
    check('DVD Radarr allows, with a selector that follows the profile: still never taken',
          {'rule': 'other', 'words': 'DVD, which the selector never takes'} in h.copy_blocks({**DE_DANA_DAN[-1], 'rejections': []}, title, policy(profile=True)))
    remux = {**allowed, 'quality': {'quality': {'id': 30, 'name': 'Remux-1080p', 'resolution': 1080}}}
    check('A remux Radarr allows, with a selector that takes remuxes: not turned down for its quality',
          not any(b['rule'] == 'quality' or 'Remux' in b['words'] for b in h.copy_blocks(
              remux, title, policy(profile=True, remux={'movie': [30, 31], 'tv': [20, 21]}))))
    check('… a show’s remux numbers don’t count for a movie', {'rule': 'other', 'words': 'Remux-1080p, which the selector never takes'}
          in h.copy_blocks(remux, title, policy(profile=True, remux={'movie': [], 'tv': [30]})))
    (selector / 'policy.json').write_text(json.dumps({**POLICY, 'audio': 'original'}))
    reply = ask(movie)
    check('Selector set to the original language: Hindi copies pass the audio rule',
          not any(b['rule'] == 'language' for c in reply['copies'] for b in c['blocks']) and 'language' not in {r['id'] for r in reply['rules']})
    fake.releases['radarr'] = DE_DANA_DAN + [release('De Dana Dan 2009 Tamil Dubbed 1080p WEB-DL', 3, 'WEBDL-1080p', 1080, 30, [], 'Dub',
                                                     languages=('Tamil',))]
    dub = next(c for c in ask(movie)['copies'] if 'Tamil' in c['title'])
    check('Original language: a Tamil dub stays turned down, not let go once',
          dub['blocks'] == [{'rule': 'other', 'words': 'Listed as Tamil; the selector wants Hindi or English audio'}], json.dumps(dub['blocks']))
    fake.releases['radarr'] = DE_DANA_DAN
    (selector / 'policy.json').write_text(json.dumps(POLICY))

    # Allow Once, with a selector.
    allow = {'action': 'allowOnce', 'type': 'movie', 'id': 25867, 'season': None, 'allow': ['subtitles', 'language']}
    reply = ask(allow)
    asked = selector / 'allow' / 'movie-102.json'
    check('allowOnce: a file in the selector\'s allow/ folder with the rules', asked.exists()
          and json.loads(asked.read_text())['allow'] == ['language', 'subtitles'] and stat.S_IMODE(asked.stat().st_mode) == 0o600)
    check('allowOnce: says what happens', reply['message'] == 'Looking again with those let go, this once.', reply['message'])
    check('allowOnce: Radarr is asked for nothing', fake.posts == [])
    asked.unlink()
    ask({**allow, 'allow': []})
    check('allowOnce with nothing: a file taking the rules back', json.loads(asked.read_text())['allow'] == [])
    asked.unlink()
    status(selector, [{'key': 'movie:102', 'state': 'waiting', 'reason': ''}], allows=False)
    check('allowOnce: a selector that can\'t refuses, nothing written', refused(allow) and not asked.exists())
    status(selector, [{'key': 'movie:102', 'state': 'waiting', 'reason': ''}], health='blocked')
    check('allowOnce: a selector not working refuses, nothing written', refused(allow) and not asked.exists())
    status(selector, [{'key': 'movie:102', 'state': 'waiting', 'reason': ''}], age=400)
    check('allowOnce: a selector not answering refuses, nothing written', refused(allow) and not asked.exists())
    status(selector, [{'key': 'movie:102', 'state': 'cancelled', 'reason': ''}])
    check('allowOnce: a selector not looking for the title refuses, nothing written', refused(allow) and not asked.exists())
    status(selector, [{'key': 'movie:102', 'state': 'waiting', 'reason': ''}], allows=False)
    reply = ask(movie)
    check('copies: a selector that can\'t says the list is only to read', not reply['canChoose'] and not reply['canAllow'] and reply['note'])

    # Choose a Copy, with a selector.
    status(selector, [{'key': 'movie:102', 'state': 'waiting', 'reason': ''}])
    reply = ask(movie)
    pick = next(c for c in reply['copies'] if 'TombDoc' in c['title'])
    take = {'action': 'takeCopy', 'type': 'movie', 'id': 25867, 'season': None, 'copy': pick['id']}
    handed = selector / 'handed' / 'movie-102'
    searches = len(fake.searches)
    reply = ask(take)
    check('takeCopy: Radarr gets the copy by guid and indexer alone', fake.posts == [{'guid': DE_DANA_DAN[2]['guid'], 'indexerId': 11}],
          json.dumps(fake.posts))
    check('takeCopy: from the kept search, without searching again', len(fake.searches) == searches)
    check('takeCopy: the selector is told', handed.exists())
    handed.unlink()
    fake.posts.clear()
    fake.post_answers = [404, 200]
    ask(take)
    check('takeCopy: a search Radarr dropped is made again, once', len(fake.posts) == 2 and len(fake.searches) == searches + 1)
    handed.unlink()
    fake.posts.clear()
    fake.post_answers = [409]
    check('takeCopy: the indexer not handing it over refuses, and the selector\'s file goes', refused(take) and not handed.exists())
    fake.posts.clear()
    fake.post_answers = [404, 404]
    check('takeCopy: a second miss is not a third try', refused(take) and len(fake.posts) == 2 and not handed.exists())
    fake.posts.clear()
    record = json.loads(kept.read_text())
    record['time'] -= 26 * 60
    kept.write_text(json.dumps(record))
    searches = len(fake.searches)
    ask(take)
    check('takeCopy: a search older than Radarr keeps is made again first', len(fake.searches) == searches + 1 and len(fake.posts) == 1)
    handed.unlink()
    fake.posts.clear()
    check('takeCopy: a copy no longer listed refuses', refused({**take, 'copy': 'f' * 64}) and fake.posts == [] and not handed.exists())
    for state in ('moving', 'grabbing', 'finalizing', 'downloading', 'paused'):
        status(selector, [{'key': 'movie:102', 'state': state, 'reason': ''}])
        if not (refused(take) and fake.posts == [] and not handed.exists()):
            check(f'takeCopy: refused while the selector is {state}', False)
            break
    else:
        check('takeCopy: refused while the selector starts or has a download of it', True)
    status(selector, [{'key': 'movie:102', 'state': 'cancelled', 'reason': ''}])
    ask(take)
    check('takeCopy: a job that stopped gets no file; Radarr still gets the copy', not handed.exists() and len(fake.posts) == 1)
    fake.posts.clear()

    # Without a selector. Radarr would have taken a copy it passes itself, so here every copy is turned down.
    own, h.SELECTOR = h.SELECTOR, None
    fake.releases['radarr'] = [r for r in DE_DANA_DAN if r['rejections']]
    reply = ask(movie)
    check('No selector: only Radarr\'s rules', not any(b['rule'] in ('groups', 'language') for c in reply['copies'] for b in c['blocks'])
          and reply['canAllow'] and reply['canChoose'] and not reply['selector'])
    reply = ask({**allow, 'allow': ['subtitles']})
    check('No selector: Allow Once downloads Radarr\'s first copy those let through', fake.posts == [{'guid': DE_DANA_DAN[2]['guid'], 'indexerId': 11}]
          and 'TombDoc' in reply['message'], json.dumps(fake.posts))
    fake.posts.clear()
    reply = ask({**allow, 'allow': ['quality']})
    check('No selector: 720p let go takes the 720p copy with no other rule', fake.posts == [{'guid': DE_DANA_DAN[6]['guid'], 'indexerId': 11}])
    fake.posts.clear()
    check('No selector: none fitting refuses', refused({**allow, 'allow': ['size']}) and fake.posts == [])
    ask(take)
    check('No selector: Choose a Copy downloads it, nothing written for a selector', len(fake.posts) == 1 and not (selector / 'handed').exists()
          or not any((selector / 'handed').iterdir()))
    fake.posts.clear()
    fake.releases['radarr'] = DE_DANA_DAN
    h.SELECTOR = own

    # A show's season.
    pack = release('Made-Up Show S01 1080p WEB-DL', 3, 'WEBDL-1080p', 1080, 2, ['Not enough seeders: 2. Minimum seeders: 5'], 'Good',
                   languages=('Korean',), fullSeason=True, seasonNumber=1, episodeNumbers=[])
    single = release('Made-Up Show S01E03 1080p WEB-DL', 3, 'WEBDL-1080p', 1080, 30, [], 'Good', languages=('Korean',),
                     fullSeason=False, seasonNumber=1, episodeNumbers=[3], mappedEpisodeInfo=[{'id': 503, 'seasonNumber': 1, 'episodeNumber': 3}])
    fake.releases['sonarr'] = [pack, single]
    status(selector, [{'key': f'tv:{500 + n}', 'state': 'waiting', 'reason': ''} for n in (2, 3, 4)])
    show = {'action': 'copies', 'type': 'tv', 'id': 900, 'season': 1}
    reply = ask(show)
    check('Show: Sonarr\'s season search', fake.searches[-1] == ('sonarr', 'release?seriesId=40&seasonNumber=1'))
    check('Show: a pack and an episode said so', [c['episodes'] for c in reply['copies']] == ['Season pack', 'Episode 3'])
    check('Show: the selector takes one episode at a time', {'rule': 'other', 'words': 'More than one episode, which the selector doesn’t take'}
          in reply['copies'][0]['blocks'])
    check('Show: Korean listing, English wanted', any(r['id'] == 'language' and r['name'] == 'Audio in Korean' for r in reply['rules']))
    record = json.loads(h.copies_path('tv', 900, 1).read_text())
    check('Show: a pack covers the season\'s episodes, an episode its own', record['copies'][0]['episodes'] == ['tv:501', 'tv:502', 'tv:503', 'tv:504']
          and record['copies'][1]['episodes'] == ['tv:503'])
    ask({'action': 'allowOnce', 'type': 'tv', 'id': 900, 'season': 1, 'allow': ['language']})
    written = sorted(p.name for p in (selector / 'allow').iterdir())
    check('Show: Allow Once for each episode still looking', written == ['tv-502.json', 'tv-503.json', 'tv-504.json'], str(written))
    for p in (selector / 'allow').iterdir():
        p.unlink()
    ask({'action': 'takeCopy', 'type': 'tv', 'id': 900, 'season': 1, 'copy': reply['copies'][1]['id']})
    written = sorted(p.name for p in (selector / 'handed').iterdir())
    check('Show: Choose a Copy of an episode tells the selector of that episode alone', written == ['tv-503'], str(written))
    for p in (selector / 'handed').iterdir():
        p.unlink()
    ask({'action': 'takeCopy', 'type': 'tv', 'id': 900, 'season': 1, 'copy': reply['copies'][0]['id']})
    written = sorted(p.name for p in (selector / 'handed').iterdir())
    check('Show: Choose a Copy of a pack tells the selector of each episode looking', written == ['tv-502', 'tv-503', 'tv-504'], str(written))
    check('Show: no season refuses', refused({**show, 'season': None}))
    h.SELECTOR = None
    fake.posts.clear()
    check('No selector, show: Allow Once needs a season pack those let through', not refused({'action': 'allowOnce', 'type': 'tv', 'id': 900,
          'season': 1, 'allow': ['seeders']}) and fake.posts == [{'guid': pack['guid'], 'indexerId': 11}])
    fake.posts.clear()
    fake.releases['sonarr'] = [single]
    check('No selector, show: no season pack refuses', refused({'action': 'allowOnce', 'type': 'tv', 'id': 900, 'season': 1, 'allow': ['seeders']}))
    h.SELECTOR = own

    # Requests say which rules a job let go.
    found = h.looking_for([{'key': 'movie:102', 'title': 'De Dana Dan', 'reason': 'Looking again with rules let go once',
                            'allow': ['subtitles', 'nonsense']}])
    check('Requests: a job\'s rules let go, known ones only', found[0]['allowed'] == ['subtitles'], json.dumps(found[0]))

    # And where the selector is with it, for the app to say it as Downloads does.
    soon, later = time.time() + 600, time.time() + 6000
    states = [(j['state'], j['next']) for j in h.looking_for([
        {'key': 'movie:102', 'title': 'Dana', 'state': 'cooldown', 'next': later}, {'key': 'movie:103', 'title': 'Two', 'state': 'waiting', 'next': 5},
        {'key': 'movie:104', 'title': 'Three', 'state': 'failed'}, {'key': 'movie:105', 'title': 'Four', 'state': 'finalizing'}])]
    check('Requests: where each job is, and when it looks again if that is still to come',
          states == [('cooldown', later), ('waiting', 0), ('stopped', 0), (None, 0)], str(states))
    names = h.job_titles
    h.job_titles = lambda jobs: ({}, {900: {'id': 900, 'title': 'Show', 'images': [], 'tmdbId': 1, 'tvdbId': 2}},
                                 {f'tv:{n}': {'id': n, 'seriesId': 900, 'seasonNumber': 1, 'episodeNumber': n} for n in (1, 2, 3)})
    try:
        season = h.looking_for([{'key': 'tv:1', 'title': 'Show S01E01', 'state': 'cooldown', 'next': later},
                                {'key': 'tv:2', 'title': 'Show S01E02', 'state': 'cooldown', 'next': soon},
                                {'key': 'tv:3', 'title': 'Show S01E03', 'state': 'failed'}])
    finally:
        h.job_titles = names
    check('Requests: a season has the state of its episode furthest along, and the soonest look of those alike',
          [(j['episodes'], j['state'], j['next']) for j in season] == [([1, 2, 3], 'cooldown', soon)], json.dumps(season))

    # What the app sends.
    bad = [{**allow, 'allow': ['everything']}, {**allow, 'allow': ['subtitles', 'subtitles']}, {**allow, 'allow': 'subtitles'},
           {**take, 'copy': 'F' * 64}, {**take, 'copy': '../x'}, {**movie, 'season': -1}, {**movie, 'id': 0}, {**movie, 'type': 'book'},
           {k: v for k, v in movie.items() if k != 'season'}]
    check('Checks: bad values refused', all(refused(b) for b in bad))
    check('Checks: a movie that isn\'t in Radarr refused', refused({**movie, 'id': 5}))


def _refused(h, ask, request):
    try:
        ask(request)
    except h.Refused:
        return True
    return False


if __name__ == '__main__':
    main()
