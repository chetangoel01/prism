#!/usr/bin/env python3
"""Home videos: what Jellyfin plays that Radarr doesn't know, checked on server/helper.py with every service made up,
changing nothing real:

    tests/home-videos.py

A video of the person's own, put in the movies folder, is in Jellyfin but never showed in Prism: the library listed only
what Radarr has, and Radarr never adds a file it can't match. `library` now has `videos`, and `play`, `played` and
`markWatched` take one as `video`, by Jellyfin's ID. This loads the helper from this checkout with a temporary state
folder (MEDIA_MANAGER_HOME) holding a made-up settings.json, and swaps Radarr's, Sonarr's and Jellyfin's answers for
fakes. Runs anywhere Python 3 does, in a second. Each check is printed with PASS or FAIL, and all of them are saved in
results/home-videos.json; it exits 1 if any fails.

What is checked:
- A video with no TMDB match, one in a "Home videos" library, and one Radarr never added are listed, newest first,
  with where the person got to and Jellyfin's own picture when it made one.
- A movie Radarr has is not, by its TMDB number or by its file's name (Jellyfin matched it to another number).
- `library`: the videos beside the movies; Jellyfin not answering keeps the last ones and names Jellyfin once; Radarr
  not answering keeps them too, so none of its movies shows as a video.
- Playing one: by Jellyfin's ID, a Movie or a Video in Jellyfin; an episode isn't one; a TMDB number isn't an ID.
- Marking one watched goes to Jellyfin by its ID. Its picture comes through the helper.
"""
import base64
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
NOW = time.time()
IDS = {name: f'{n:032x}' for n, name in enumerate(('vlog', 'home', 'unadded', 'owned', 'renamed', 'episode'), 1)}


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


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


def iso(stamp):
    return time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(stamp))


def item(name, kind='Movie', tmdb=None, path='', hours=1, picture=True, **more):
    return {'Id': IDS[name], 'Name': f'Made-Up {name}', 'Type': kind, 'ProviderIds': {'Tmdb': tmdb} if tmdb else {},
            'Path': path or f'/media/movies/{name}.mp4', 'DateCreated': iso(NOW - hours * 3600), 'RunTimeTicks': 2400 * 10**7,
            'ImageTags': {'Primary': 'tag'} if picture else {}, 'UserData': {'PlaybackPositionTicks': 600 * 10**7}, **more}


def movie(id, tmdb, file):
    return {'id': id, 'tmdbId': tmdb, 'title': f'Made-Up Movie {id}', 'year': 2020, 'images': [], 'added': iso(NOW - 86400),
            'hasFile': True, 'movieFile': {'id': id, 'relativePath': file, 'dateAdded': iso(NOW - 86400)}}


def main():
    home = tempfile.mkdtemp(prefix='home-videos-')
    try:
        run(load(home))
    finally:
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/home-videos.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/home-videos.json')
    sys.exit(1 if failed else 0)


def run(h):
    movies = [movie(1, 101, 'Made-Up Movie 1 (2020).mkv'), movie(2, 102, 'renamed.mkv')]
    videos = [item('vlog', hours=2), item('home', 'Video', hours=1, picture=False),
              item('unadded', tmdb='999', hours=3, path='/media/movies/Another/Another (2019).mkv'),
              item('owned', tmdb='101', path='/media/movies/Made-Up Movie 1 (2020)/Made-Up Movie 1 (2020).mkv'),
              item('renamed', tmdb='555', path='/data/media/movies/Movie 2/renamed.mkv'),
              {'Id': 'not-an-id', 'Name': 'Odd', 'Type': 'Movie'}]
    rows = h.home_videos(videos, movies, {'Made-Up Movie 1 (2020).mkv', 'renamed.mkv'})
    check('Videos Radarr doesn’t know, newest first', [r['id'] for r in rows] == [IDS['home'], IDS['vlog'], IDS['unadded']],
          str([r['title'] for r in rows]))
    vlog = next((r for r in rows if r['id'] == IDS['vlog']), {})
    check('…each with its title, length, where the person got to and Jellyfin’s picture',
          vlog.get('title') == 'Made-Up vlog' and vlog.get('runtime') == 2400 and vlog.get('viewing', {}).get('position') == 600
          and vlog.get('picture') == f"video:{IDS['vlog']}" and abs(vlog.get('added', 0) - (NOW - 7200)) < 2, str(vlog))
    check('…and no picture where Jellyfin made none', rows[0]['picture'] is None, str(rows[0]))

    # The library.
    h.taken_titles = lambda: {}
    h.owned_movies = lambda: movies
    h.owned_shows = lambda: []
    h.have_jellyfin_look = lambda files, waiting: None
    h.choices = lambda item: []
    h.jellyfin_movies = lambda timeout=20: {101: videos[3], 555: videos[4]}
    h.jellyfin_videos = lambda timeout=20: videos
    reply = h.library()
    check('`library` lists them as videos, beside the movies', [v['id'] for v in reply.get('videos') or []]
          == [IDS['home'], IDS['vlog'], IDS['unadded']] and len(reply['movies']) == 2 and reply['errors'] == [], str(reply.get('videos')))

    def down(timeout=20):
        raise OSError('Jellyfin isn’t answering')
    h.jellyfin_videos = down
    reply = h.library()
    check('Jellyfin’s videos not answering: the last ones, and Jellyfin named once', len(reply['videos'] or []) == 3
          and reply['errors'] == ['jellyfin'], str(reply['errors']))
    h.jellyfin_movies = down
    check('…nor its movies', h.library()['errors'] == ['jellyfin'])
    h.jellyfin_movies = lambda timeout=20: {101: videos[3], 555: videos[4]}
    h.jellyfin_videos = lambda timeout=20: videos

    def radarr_down():
        raise OSError('Radarr isn’t answering')
    h.owned_movies = radarr_down
    reply = h.library()
    check('Radarr not answering: the last videos, so none of its movies shows as one', len(reply['videos'] or []) == 3
          and 'radarr' in reply['errors'], str(reply['errors']))
    h.owned_movies = lambda: movies
    h.LAST_LIBRARY.write_text(json.dumps({'release': h.RELEASE, 'movies': [], 'shows': []}))
    check('A kept library from before videos reads as none kept', h.last_library()['videos'] is None)

    # Playing one.
    asked = []

    def jellyfin(path, body=None, token=None, device=None, method=None, raw=False, timeout=20):
        asked.append((path, method))
        found = {i['Id']: i for i in videos}
        found[IDS['episode']] = item('episode', 'Episode')
        return found[path.split('/Items/')[1].split('?')[0]] if '/Items/' in path else {}
    h.jellyfin = jellyfin
    h.jellyfin_key = lambda: 'key'
    h.jellyfin_user = lambda key, timeout=20: 'user'
    h.signed_in = lambda key, user, device: (device, 'token')
    check('A home video plays by Jellyfin’s ID', h.video('video', IDS['vlog'], 'Mac')[3]['Id'] == IDS['vlog'])
    check('…so does one Jellyfin calls a Video', h.video('video', IDS['home'], 'Mac')[3]['Type'] == 'Video')
    try:
        h.video('video', IDS['episode'], 'Mac')
        check('An episode isn’t a home video', False)
    except h.Refused:
        check('An episode isn’t a home video', True)
    for action, fields in (('play', {'what': 'video', 'id': 101, 'device': 'Mac', 'fromStart': False, 'maxBitrate': 0,
                                     'burn': -1, 'audio': -1}),):
        try:
            h.play(**fields)
            check('A TMDB number isn’t a video’s ID', False)
        except h.Refused as error:
            check('A TMDB number isn’t a video’s ID', 'not allowed' in str(error))
    check('`play`, `played` and `markWatched` take a video', all('video' in str(h.ACTIONS[a][1]['what'].__code__.co_consts) or
          h.ACTIONS[a][1]['what']('video') for a in ('play', 'played', 'markWatched')))
    check('…and `save` and `download` don’t, as a video has no copies to keep',
          not h.ACTIONS['save'][1]['what']('video') and not h.ACTIONS['download'][1]['what']('video'))
    asked.clear()
    h.note_time = lambda path, name: None
    h.drop_copies = lambda name: None
    h.mark_watched('video', IDS['vlog'], True)
    check('Marked as watched by its ID', (f"/UserPlayedItems/{IDS['vlog']}?userId=user", 'POST') in asked, str(asked))

    # Its picture.
    class Answer:
        def __init__(self, data):
            self.data = data

        def read(self, limit):
            return self.data[:limit]

        def __enter__(self):
            return self

        def __exit__(self, *_):
            return False
    h.jellyfin_request = lambda path, token=None: path
    h.urllib.request.urlopen = lambda path, timeout=0: Answer(b'jpeg' if f"/Items/{IDS['vlog']}/Images/Primary" in path else b'')
    check('Its picture comes through the helper', h.video_picture(IDS['vlog']) == {'image': base64.b64encode(b'jpeg').decode()})
    check('`videoPicture` takes only an ID', h.ACTIONS['videoPicture'][1]['id'](IDS['vlog']) and not h.ACTIONS['videoPicture'][1]['id']('x'))


if __name__ == '__main__':
    main()
