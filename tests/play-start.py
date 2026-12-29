#!/usr/bin/env python3
"""How a play starts on the server (play_video), and which size a download comes in, checked on server/helper.py against
a made-up Jellyfin, changing nothing real:

    tests/play-start.py

It loads the helper from this checkout with a temporary state folder (MEDIA_MANAGER_HOME) and a stand-in Jellyfin on a
spare port of this machine, which hands out a playlist of 3-second pieces and notes every piece asked for and the name
it was asked under. Runs anywhere Python 3 does, in a few seconds. Each check is printed with PASS or FAIL, and all of
them are saved in results/play-start.json; it exits 1 if any fails.

What is checked:
- From a resume point, a Mac's play has the server ask for the piece that holds it before the reply, under the
  player's name, and nothing else of the stream; from the start, or for a phone, it asks for nothing.
- A Jellyfin that fails or is slow doesn't fail or hold up the play past WARM_WAIT.
- A movie is found by the ID Jellyfin last had for it, without listing every movie; a gone or replaced ID falls back
  to the list, which keeps the new one. The administrator is asked for once per play.
- Each play leaves a line in play-times.log with its steps; a failed one too; the log is kept short.
- A download comes at the height asked for, else at the nearest below it, else as the original, which is what an original
  no larger than that is.
- What streams says "Original" only for the file's own picture sent as it is: a picture Jellyfin converts (VP9, AV1,
  10-bit H.264, burned-in subtitles) says its stream's bitrate, from Jellyfin's list of streams, and that is the
  bitrate the apps get, with what a stream with no cap carries beside it for Automatic; a converted sound says
  "Original picture".
"""
import http.server
import importlib.util
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import threading
import time
import urllib.error

ROOT = Path(__file__).resolve().parent.parent
RESULTS = []
ID, OTHER = 'a' * 32, 'b' * 32


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


class Stand(http.server.ThreadingHTTPServer):
    daemon_threads = True
    asked = []          # (path, user agent)
    piece_delay = 0.05
    broken = False


class Answer(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        Stand.asked.append((self.path.split('?')[0], self.headers.get('User-Agent')))
        if Stand.broken:
            self.send_error(500)
            return
        if self.path.startswith(f'/videos/{ID}/main.m3u8'):
            body = '#EXTM3U\n#EXT-X-MAP:URI="hls1/main/-1.mp4?x=1"\n' + ''.join(
                f'#EXTINF:3.003, nodesc\nhls1/main/{i}.mp4?x=1\n' for i in range(10)) + '#EXT-X-ENDLIST\n'
        elif '/hls1/main/' in self.path:
            time.sleep(Stand.piece_delay)
            body = 'piece'
        else:
            self.send_error(404)
            return
        data = body.encode()
        self.send_response(200)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        with_pipe = self.wfile
        with_pipe.write(data)


def load(home, port):
    url = f'http://127.0.0.1:{port}'
    settings = {'media': home, 'services': {}, 'audiobookshelf': {'url': 'http://127.0.0.1:9', 'login': {}},
                **{name: {'url': 'http://127.0.0.1:9', 'key': 'made-up'} for name in ('radarr', 'sonarr', 'prowlarr', 'seerr')},
                'jellyfin': {'url': url, 'key': 'made-up', 'streamPort': port}}
    Path(home, 'settings.json').write_text(json.dumps(settings))
    os.environ['MEDIA_MANAGER_HOME'] = home
    os.environ.pop('SSH_CONNECTION', None)
    os.environ.pop('MEDIA_MANAGER_CALLER', None)
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('helper_under_test', ROOT / 'server/helper.py')
    helper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helper)
    return helper


def run(h):
    calls = []
    movies = {ID: 603}

    def item(id):
        if id not in movies:
            raise urllib.error.HTTPError('/Items/' + id, 404, 'gone', {}, None)
        return {'Id': id, 'Type': 'Movie', 'Name': 'Made up', 'RunTimeTicks': 6_000 * h.TICKS,
                'ProviderIds': {'Tmdb': str(movies[id])}, 'UserData': {'PlaybackPositionTicks': 7_5 * h.TICKS // 10},
                'MediaSources': [{'Id': id, 'MediaStreams': [], 'Bitrate': 20_000_000}]}

    def jellyfin(path, body=None, token=None, device=None, method=None, raw=False, timeout=20):
        calls.append(path.split('?')[0])
        if path == '/Users':
            return [{'Id': 'c' * 32, 'Policy': {'IsAdministrator': True}}]
        if path.startswith('/Items?'):
            return {'Items': [{'Id': i, 'ProviderIds': {'Tmdb': str(t)}} for i, t in movies.items()]}
        if path.startswith('/Items/') and path.endswith('/PlaybackInfo') or '/PlaybackInfo?' in path:
            return {'PlaySessionId': 'd' * 32, 'MediaSources': [{'Id': ID, 'Bitrate': 20_000_000,
                                                                  'TranscodingUrl': f'/videos/{ID}/master.m3u8?x=1'}]}
        if path.startswith('/Items/'):
            return item(path.split('/')[2].split('?')[0])
        if path.startswith(f'/videos/{ID}/master.m3u8'):
            return '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=20000000\nmain.m3u8?x=1\n'
        return {}
    h.jellyfin = jellyfin
    h.signed_in = lambda key, user, device: (('Test', 'test-id'), 'made-up')
    h.original_language = lambda *args: []
    h.start_text_subtitles = lambda *args: None
    h.details = lambda *args: {'what': 'movie'}
    h.matching = lambda *args: None

    # From the resume point (7.5 s): the piece from 6 s, before the reply, under the players' name.
    Stand.asked.clear()
    reply = h.play('movie', 603, 'Test', False, 0, -1, -1)
    pieces = [a for a in Stand.asked if '/hls1/' in a[0]]
    check('a play from a resume point asks Jellyfin for the piece that holds it', [p[0] for p in pieces] == [f'/videos/{ID}/hls1/main/2.mp4'],
          str(Stand.asked))
    check('under the players\' name', all(a[1] == h.PLAYER_AGENT == 'Prism' for a in Stand.asked), str({a[1] for a in Stand.asked}))
    check('not its opening part', not any('-1.mp4' in a[0] for a in Stand.asked))
    check('the reply names the stream as before', reply['url'] == f'http://127.0.0.1:{h.SETTINGS["jellyfin"]["streamPort"]}/videos/{ID}/main.m3u8?x=1'
          and reply['position'] == 7.5, reply['url'])
    check('and Jellyfin is told what plays', '/Sessions/Playing' in calls)

    # A phone's play: nothing asked, as its player picks among Jellyfin's streams itself.
    Stand.asked.clear()
    os.environ['MEDIA_MANAGER_CALLER'] = 'phone'
    h.play('movie', 603, 'Test', False, 0, -1, -1)
    os.environ.pop('MEDIA_MANAGER_CALLER')
    check('a phone\'s play asks for no piece', not Stand.asked, str(Stand.asked))

    # From the start: nothing asked.
    Stand.asked.clear()
    h.play('movie', 603, 'Test', True, 0, -1, -1)
    check('a play from the start asks for no piece', not Stand.asked, str(Stand.asked))

    # A slow Jellyfin holds a play up WARM_WAIT at most; a failing one not at all.
    h.WARM_WAIT, Stand.piece_delay = 0.5, 3
    started = time.monotonic()
    h.play('movie', 603, 'Test', False, 0, -1, -1)
    took = time.monotonic() - started
    check('a slow piece holds the play up no more than WARM_WAIT', took < 1.2, f'{took:.2f} s')
    Stand.piece_delay, Stand.broken = 0.05, True
    reply = h.play('movie', 603, 'Test', False, 0, -1, -1)
    check('a failing Jellyfin stream doesn\'t fail the play', reply['url'].endswith('main.m3u8?x=1'))
    Stand.broken, h.WARM_WAIT = False, 4

    # Finding the movie.
    h.JELLYFIN_MOVIE_IDS.unlink(missing_ok=True)
    h.ADMINS.clear()
    calls.clear()
    h.video('movie', 603, 'Test')
    check('with no kept ID, the movie is found in the list', calls.count('/Items') == 1, str(calls))
    check('which keeps its ID', json.loads(h.JELLYFIN_MOVIE_IDS.read_text()) == {'603': ID})
    check('the administrator is asked for once per play', calls.count('/Users') == 1, str(calls))
    calls.clear()
    found = h.video('movie', 603, 'Test')[3]
    check('next time by its kept ID, without the list', calls == [f'/Items/{ID}'] and found['Id'] == ID, str(calls))
    movies.clear()
    movies[OTHER] = 603
    calls.clear()
    found = h.video('movie', 603, 'Test')[3]
    check('a gone ID falls back to the list', calls.count('/Items') == 1 and found['Id'] == OTHER, str(calls))
    check('and keeps the new one', json.loads(h.JELLYFIN_MOVIE_IDS.read_text()) == {'603': OTHER})
    movies[OTHER] = 604
    movies[ID] = 603
    h.JELLYFIN_MOVIE_IDS.write_text(json.dumps({'603': OTHER}))
    calls.clear()
    found = h.video('movie', 603, 'Test')[3]
    check('an ID now another movie\'s falls back to the list', found['Id'] == ID and calls.count('/Items') == 1, str(calls))
    h.JELLYFIN_MOVIE_IDS.write_text('not json')
    found = h.video('movie', 603, 'Test')[3]
    check('an unreadable kept list is read anew', found['Id'] == ID)
    movies.clear()
    try:
        h.video('movie', 603, 'Test')
        check('a movie Jellyfin doesn\'t have is refused as before', False)
    except h.Refused as refused:
        check('a movie Jellyfin doesn\'t have is refused as before', 'hasn’t added' in str(refused), str(refused))
    movies[ID] = 603

    # play-times.log.
    lines = [json.loads(l) for l in h.PLAY_TIMES.read_text().splitlines()]
    last = lines[-1]
    check('each play leaves a line in play-times.log', len(lines) == 5, f'{len(lines)} lines')
    check('with its steps', all(k in last for k in ('at', 'caller', 'what', 'id', 'cap', 'find', 'info', 'master', 'playing',
                                                     'details', 'warm', 'warmed', 'total')), str(last))
    check('a warm that failed says so', lines[4].get('warmFailed') is True and 'warmFailed' not in lines[0], str(lines[4]))
    try:
        h.play('movie', 999, 'Test', False, 0, -1, -1)
    except h.Refused:
        pass
    failed = json.loads(h.PLAY_TIMES.read_text().splitlines()[-1])
    check('a refused play leaves one too, with what the device was told', failed.get('failed') == 'Refused' and failed['id'] == '999'
          and 'hasn’t added' in failed.get('said', ''), str(failed))
    h.PLAY_TIMES.write_text(('{"old": true}\n' * 20_000))
    h.play('movie', 603, 'Test', True, 0, -1, -1)
    kept = h.PLAY_TIMES.read_text().splitlines()
    check('the log is kept to the last few hundred plays', len(kept) == 400 and json.loads(kept[-1]).get('what') == 'movie',
          f'{len(kept)} lines')
    sizes(h)
    labels(h)


def labels(h):
    """What streams, in words and bits a second, for files Jellyfin sends as they are and files it converts."""
    def own(codec, bitrate, profile='Main 10', kind='SDR', depth=10, sound=('eac3', 6, 640_000), wide=3840, high=2160):
        return {'Id': ID, 'Bitrate': bitrate + sound[2], 'MediaStreams': [
            {'Type': 'Video', 'Index': 0, 'Codec': codec, 'Profile': profile, 'VideoRangeType': kind, 'BitDepth': depth,
             'Width': wide, 'Height': high, 'BitRate': bitrate},
            {'Type': 'Audio', 'Index': 1, 'Codec': sound[0], 'Channels': sound[1], 'BitRate': sound[2], 'IsDefault': True}]}

    def plays(source, reasons='', bandwidth=None, cap=0, burn=-1, network=None):
        item = {'Id': ID, 'Type': 'Movie', 'Name': 'Made up', 'RunTimeTicks': 6_000 * h.TICKS, 'ProviderIds': {'Tmdb': '603'},
                'UserData': {}, 'MediaSources': [source]}
        caps = []

        def jellyfin(path, body=None, token=None, device=None, method=None, raw=False, timeout=20):
            if '/PlaybackInfo' in path:
                caps.append(body['MaxStreamingBitrate'])
                return {'PlaySessionId': 'd' * 32, 'MediaSources': [{'Id': ID, 'Bitrate': source['Bitrate'],
                        'TranscodingUrl': f'/videos/{ID}/master.m3u8?x=1&VideoBitrate=1&TranscodeReasons={reasons}'}]}
            if path.startswith(f'/videos/{ID}/master.m3u8'):
                return f'#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH={bandwidth or source["Bitrate"]},AVERAGE-BANDWIDTH=1\nmain.m3u8?x=1\n'
            return {}
        h.jellyfin = jellyfin
        h.video = lambda *args: ('user', ('Test', 'test-id'), 'made-up', item, source)
        h.away_plan = lambda *args: None
        if network:
            h.network_of, h.link_speed = (lambda address: network[0]), (lambda kind: network[1])
        reply = h.play('movie', 603, 'Test', True, cap, burn, -1)
        return reply['stream'], reply['bitrate'], reply['sourceBitrate'], caps

    hevc = own('hevc', 20_000_000, kind='HDR10')
    words, rate, full, _ = plays(hevc)
    check('A file Jellyfin sends as it is says Original, at its own bitrate', (words, rate, full) == ('4K HDR · Original', 20_640_000, 20_640_000),
          str((words, rate, full)))
    vp9 = own('vp9', 11_200_000, profile='Profile 0', depth=8, sound=('aac', 2, 192_000), wide=3840, high=1608)
    expected = h.converted_rate(vp9, vp9['MediaStreams'][1])
    words, rate, full, _ = plays(vp9, 'ContainerNotSupported,VideoCodecNotSupported', bandwidth=18_860_000)
    check('A VP9 file Jellyfin converts says its stream\'s bitrate, not Original', words == '4K · 19 Mbps', words)
    check('…and the apps get the stream\'s bitrate, from Jellyfin\'s list of streams, not the file\'s', rate == 18_860_000, str(rate))
    check('…with a stream with no cap at the conversion\'s, by Jellyfin\'s own sum (11.2 Mbps VP9 comes to 18.9)',
          18_500_000 < full == expected < 19_200_000, str(full))
    words, rate, full, _ = plays(vp9, 'VideoCodecNotSupported', bandwidth=None)
    check('…the same without a reason named, as a VP9 picture is never sent as it is', words.endswith('Mbps') and full == expected, words)
    av1 = own('av1', 8_000_000, profile='Main', kind='HDR10', depth=10)
    check('An AV1 file is converted too, its HDR mapped to SDR', plays(av1, bandwidth=17_600_000)[0] == '4K · 18 Mbps',
          plays(av1, bandwidth=17_600_000)[0])
    high10 = own('h264', 30_000_000, profile='High 10', depth=10, wide=1920, high=1080)
    check('A 10-bit H.264 file is converted, which Jellyfin\'s reasons don\'t say', plays(high10, bandwidth=31_000_000)[0] == '1080p · 31 Mbps',
          plays(high10, bandwidth=31_000_000)[0])
    interlaced = own('h264', 12_000_000, profile='High', depth=8, wide=1920, high=1080)
    check('A picture Jellyfin names a reason for is converted', plays(interlaced, 'InterlacedVideoNotSupported', 13_000_000)[0] == '1080p · 13 Mbps')
    check('…and one it names none for is sent as it is', plays(interlaced)[0] == '1080p · Original', plays(interlaced)[0])
    truehd = own('hevc', 40_000_000, kind='DOVIWithHDR10', sound=('truehd', 8, 4_000_000))
    check('The original picture with its sound converted says so', plays(truehd)[0] == '4K Dolby Vision · Original picture', plays(truehd)[0])
    seven = own('hevc', 20_000_000, sound=('eac3', 8, 1_024_000))
    check('…as does 7.1 mixed down to 5.1', plays(seven)[0] == '4K · Original picture', plays(seven)[0])
    pgs = {**hevc, 'MediaStreams': hevc['MediaStreams'] + [{'Type': 'Subtitle', 'Index': 3, 'Codec': 'PGSSUB', 'IsTextSubtitleStream': False}]}
    words, rate, _, _ = plays(pgs, 'SubtitleCodecNotSupported', bandwidth=20_640_000, burn=3)
    check('Burned-in subtitles say the converted stream\'s bitrate', words == '4K · 21 Mbps' and rate == 20_640_000, words)
    words, rate, _, _ = plays(vp9, 'VideoCodecNotSupported', bandwidth=9_000_000, cap=9_000_000)
    check('A converted stream under a cap says the cap\'s bitrate, and no size', (words, rate) == ('9 Mbps', 9_000_000), str((words, rate)))
    # Automatic away, on a link of 16 Mbps: the file's 11.4 would fit, its 18.9 conversion doesn't.
    _, _, _, caps = plays(vp9, 'VideoCodecNotSupported', bandwidth=11_000_000, cap=-1, network=('away 1.2.3.0', 16_000_000))
    check('Automatic starts below the conversion\'s bitrate, not the file\'s', caps and caps[0] == 11_200_000, str(caps))
    _, _, _, caps = plays(hevc, cap=-1, network=('away 1.2.3.0', 30_000_000))
    check('…and with the original for a file sent as it is that fits', caps == [h.VIDEO_PROFILE['MaxStreamingBitrate']], str(caps))


def sizes(h):
    """A download asked for at a height, of files of each size."""
    def file(wide, high, **more):
        return {'Id': ID, 'Container': 'mkv', 'Size': 9_000_000_000, **more, 'MediaStreams': [
            {'Type': 'Video', 'Index': 0, 'Width': wide, 'Height': high, 'BitRate': 12_000_000, 'VideoRangeType': 'SDR'},
            {'Type': 'Audio', 'Index': 1, 'Codec': 'aac', 'Channels': 2, 'BitRate': 256_000, 'IsDefault': True}]}

    class Original(Exception):
        """The original was asked of Jellyfin, which is as far as this goes."""

    def original(*args, **kwargs):
        raise Original

    def comes(own, height):
        item = {'Id': ID, 'Type': 'Episode', 'RunTimeTicks': 6_000 * h.TICKS, 'MediaSources': [own]}
        h.video = lambda *args: ('user', ('Test', 'test-id'), 'made-up', item, own)
        h.remake = lambda *args: args[8:10]     # The height, and the (width, height, bitrate, bytes) it is made at.
        h.jellyfin = original
        try:
            height, made = h.download('episode', ID, 'Test', '', [], height)
        except Original:
            return 'original'
        return height if made[1] <= height else made

    uhd, hd = file(3840, 2160), file(1920, 1080)
    check('A download comes at the height asked for', [comes(uhd, h) for h in (1440, 1080, 720)] == [1440, 1080, 720],
          str([comes(uhd, h) for h in (1440, 1080, 720)]))
    check('…as the original when that is asked for', comes(uhd, 0) == 'original')
    check('…as the original when that is no larger than what was asked for', [comes(hd, h) for h in (1440, 1080)] == ['original'] * 2,
          str([comes(hd, h) for h in (1440, 1080)]))
    # 1080p of a picture 2,048 wide would save too little to be made.
    check('…at the nearest below when it isn’t made at that height', comes(file(2048, 858), 1080) == 720, str(comes(file(2048, 858), 1080)))
    check('…as the original when nothing smaller is made of it', comes(file(3840, 2160, Container='mp4'), 1080) == 'original')
    offered = h.choices({'Id': ID, 'RunTimeTicks': 6_000 * h.TICKS, 'MediaSources': [uhd]}), h.choices({'Id': ID, 'MediaSources': [hd]})
    check('The menu says how high the original’s own picture is', [o[0].get('own') for o in offered] == [2160, 1080]
          and [o[0]['label'] for o in offered] == ['Original · 4K · SDR', 'Original · 1080p · SDR'], str(offered))


def main():
    home = tempfile.mkdtemp(prefix='play-start-')
    server = Stand(('127.0.0.1', 0), Answer)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        run(load(home, server.server_address[1]))
    finally:
        server.shutdown()
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/play-start.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/play-start.json')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
