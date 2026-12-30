#!/usr/bin/env python3
"""Away streams, which the server encodes itself under a cap (the helper's away_plan and start_away, the front door's
Encoding), checked on server/helper.py and server/frontdoor.py from this checkout, changing nothing real:

    tests/away.py

It loads both into one process with a temporary state folder (MEDIA_MANAGER_HOME), a made-up Jellyfin, the front door
on a spare port of this machine, and tests/fixture/fake-encoder.py in place of Jellyfin's ffmpeg, which writes pieces as
the real one does (each under a .tmp name until whole) and notes each time it starts. The front door's limits are made
small so that a few seconds show them. Runs anywhere Python 3 does, in about half a minute. Each check is printed with
PASS or FAIL, and all of them are saved in results/away.json; it exits 1 if any fails.

What is checked:
- Under a cap, a 4K HDR title's play gets a front door address and the encoder started at the resume point before the
  reply: 10-bit HEVC at a constant bitrate under the cap, HDR kept, the sound copied, the picture kept 4K; a phone's
  also gets a list of streams with Jellyfin's subtitles, the HDR stream marked PQ and an SDR twin after it, neither
  started until its player asks.
- Jellyfin streams as before with no cap, a cap above the file's bitrate, subtitles to burn in, a picture the encoder
  doesn't take (interlaced, VC-1, Dolby Vision without HDR10 under it) or no front door. A lower cap makes a smaller
  picture, below 5 Mbps the sound is AAC stereo, an SDR title gets 8-bit HEVC and no twin. Converted sound starts at
  0 or just after from the start of a title, not the encoder's delay before it, which Google TV's player refuses:
  with ffmpeg on this machine, a first piece made with the plan's sound options is read for it.
- The front door hands out only whole pieces, waits for one on its way, starts the encoder again where a player seeks
  past it, stops it once it is far ahead of the player and starts it again as the player comes near, deletes pieces far
  behind, stops a stream nobody asks for, and removes a stream the app said ended, with Jellyfin's encodings of the
  versions after the first that a TV's front door gave sessions of their own (<session>-2 and on). A phone's player
  picking one twin stops the other. Unknown streams and pieces past the end are refused. While one plays, torrents'
  uploads are held back to 2 Mbps, and let go after, keeping a limit changed meanwhile.
- Automatic (-1) starts by where Tailscale says the device is (tests/fixture/fake-tailscale.py): straight from this
  machine's own network is home and plays the original; from elsewhere, or relayed, is away and starts at 12 Mbps,
  or 70% of what that network last carried (`link`), or the original where it carried that with a fifth to spare.
  The reply names the cap and what streams ("4K HDR · 11 Mbps").
"""
import gzip
import importlib.util
import ipaddress
import json
import os
from pathlib import Path
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
FAKE = ROOT / 'tests/fixture/fake-encoder.py'
TAILSCALE = ROOT / 'tests/fixture/fake-tailscale.py'
RESULTS = []
ID = 'a' * 32
SECONDS = 100     # The made-up title's length: 34 pieces, the last of 1 s.
AT_ZERO = ['-bsf:a', 'noise=drop=lt(pts\\,0)']     # Converted sound's frame before 0 is dropped.


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


def load(home):
    settings = {'media': home, 'services': {}, 'audiobookshelf': {'url': 'http://127.0.0.1:9', 'login': {}},
                **{name: {'url': 'http://127.0.0.1:9', 'key': 'made-up'} for name in ('radarr', 'sonarr', 'prowlarr', 'seerr')},
                'jellyfin': {'url': 'http://127.0.0.1:9', 'key': 'made-up', 'streamPort': 8096, 'ffmpeg': str(FAKE)}}
    Path(home, 'settings.json').write_text(json.dumps(settings))
    os.environ['MEDIA_MANAGER_HOME'] = home
    for name in ('SSH_CONNECTION', 'MEDIA_MANAGER_CALLER', 'MEDIA_MANAGER_STREAM_HOST'):
        os.environ.pop(name, None)
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('helper_under_test', ROOT / 'server/helper.py')
    helper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helper)
    sys.argv = ['frontdoor.py', '--stand-in', str(FAKE), '--port', '0']
    spec = importlib.util.spec_from_file_location('frontdoor_under_test', ROOT / 'server/frontdoor.py')
    door = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(door)
    return helper, door


PICTURE = {'Type': 'Video', 'Index': 0, 'Codec': 'hevc', 'Width': 3840, 'Height': 2160, 'BitDepth': 10, 'VideoRangeType': 'HDR10',
           'ColorPrimaries': 'bt2020', 'ColorTransfer': 'smpte2084', 'ColorSpace': 'bt2020nc', 'RealFrameRate': 23.976}
SOUNDS = [{'Type': 'Audio', 'Index': 1, 'Codec': 'eac3', 'Channels': 6, 'BitRate': 768_000, 'IsDefault': True, 'Language': 'eng'},
          {'Type': 'Audio', 'Index': 2, 'Codec': 'truehd', 'Channels': 8, 'BitRate': 4_000_000, 'Language': 'eng'},
          {'Type': 'Subtitle', 'Index': 3, 'Codec': 'PGSSUB', 'IsTextSubtitleStream': False, 'Language': 'eng'}]
MASTER = ('#EXTM3U\n#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",DEFAULT=YES,AUTOSELECT=YES,LANGUAGE="eng",'
          f'URI="3/Subtitles/3/subtitles.m3u8?SegmentLength=30&ApiKey=k"\n#EXT-X-STREAM-INF:BANDWIDTH=12000000,SUBTITLES="subs"\n'
          'main.m3u8?x=1\n')


def run(h, fd, port):
    calls, deleted = [], []
    title = {'picture': dict(PICTURE), 'bitrate': 24_000_000}

    def item():
        return {'Id': ID, 'Type': 'Movie', 'Name': 'Made up', 'RunTimeTicks': SECONDS * h.TICKS, 'ProviderIds': {'Tmdb': '603'},
                'UserData': {'PlaybackPositionTicks': 75 * h.TICKS // 10},
                'MediaSources': [{'Id': ID, 'Bitrate': title['bitrate'], 'Container': 'mkv',
                                  'MediaStreams': [title['picture'], *SOUNDS]}]}

    def jellyfin(path, body=None, token=None, device=None, method=None, raw=False, timeout=20):
        calls.append(path.split('?')[0])
        if method == 'DELETE':
            deleted.append(path)
        if path == '/Users':
            return [{'Id': 'c' * 32, 'Policy': {'IsAdministrator': True}}]
        if path.startswith('/Items?'):
            return {'Items': [{'Id': ID, 'ProviderIds': {'Tmdb': '603'}}]}
        if '/PlaybackInfo' in path:
            return {'PlaySessionId': 'd' * 32, 'MediaSources': [{'Id': ID, 'Bitrate': title['bitrate'],
                                                                  'TranscodingUrl': f'/videos/{ID}/master.m3u8?x=1'}]}
        if path.startswith('/Items/'):
            return item()
        if path.startswith(f'/videos/{ID}/master.m3u8'):
            return MASTER
        return {}
    h.jellyfin = jellyfin
    h.signed_in = lambda key, user, device: (('Test', 'test-id'), 'token')
    h.original_language = lambda *args: []
    h.start_text_subtitles = lambda *args: None
    h.details = lambda *args: {'what': 'movie'}
    h.matching = lambda *args: None
    h.warm_stream = lambda *args: None
    log = Path(os.environ['FAKE_ENCODER_LOG'])

    def starts():
        return [line.split() for line in log.read_text().splitlines()] if log.exists() else []

    def get(url, method='GET'):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, method=method), timeout=30) as response:
                return response.status, response.read()
        except urllib.error.HTTPError as error:
            return error.code, b''

    def play(cap, caller='', burn=-1, peer=''):
        if caller:
            os.environ['MEDIA_MANAGER_CALLER'] = caller
        if peer:
            os.environ['MEDIA_MANAGER_PEER'] = peer
        try:
            return h.play('movie', 603, 'Test', False, cap, burn, -1)
        finally:
            os.environ.pop('MEDIA_MANAGER_CALLER', None)
            os.environ.pop('MEDIA_MANAGER_PEER', None)

    # A Mac's capped play of a 4K HDR title.
    reply = play(12_000_000)
    found = re.fullmatch(rf'http://127\.0\.0\.1:{port}/away/([A-Za-z0-9_-]{{32}})/main\.m3u8', reply['url'])
    check('a capped play gets a stream from the front door', found, reply['url'])
    name = found.group(1) if found else ''
    place = h.AWAY / name
    session = json.loads((place / 'session.json').read_text()) if (place / 'session.json').exists() else {}
    check('its folder is private', (place / 'session.json').exists() and (place / 'session.json').stat().st_mode & 0o077 == 0
          and place.stat().st_mode & 0o077 == 0)
    command = session.get('commands', {}).get('main', [])
    text = ' '.join(command)
    check('10-bit HEVC from the hardware encoder, at a constant bitrate', all(part in text for part in (
        'hevc_videotoolbox', '-profile:v:0 main10', 'format=p010', '-constant_bit_rate 1', '-tag:v:0 hvc1')), text[:300])
    check('HDR kept: its colours are tagged as the original\'s', '-color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc' in text)
    video = int(command[command.index('-b:v') + 1]) if '-b:v' in command else 0
    check('the picture and the copied sound stay under the cap', video + 768_000 <= 12_000_000 * 0.93 and video > 10_000_000
          and reply['bitrate'] == video + 768_000, f'{video} + 768000, reply {reply["bitrate"]}')
    check('the sound is copied, from its start', '-codec:a:0 copy' in text and 'noise=drop=lt(pts*tb\\,{start})' in command, text[-900:])
    check('the picture stays 4K', 'scale_vt=w=3840:h=2160' in text)
    check('the original is read as Jellyfin sends it', f'/Videos/{ID}/stream?static=true&mediaSourceId={ID}&ApiKey=token' in text)
    check('3 s pieces, with a keyframe at each', '-hls_time 3' in text and 'expr:gte(t,n_forced*3)' in text and '-g:v:0 72' in text)
    playlist = (place / 'main.m3u8').read_text().splitlines()
    check('its playlist lists every piece of the title', playlist.count('#EXTINF:3.000000,') == 33 and '#EXTINF:1.000000,' in playlist
          and playlist[-2] == '33.mp4' and playlist[-1] == '#EXT-X-ENDLIST', f'{len(playlist)} lines')
    check('the encoder started at the resume point before the reply', starts()[:1] == [[name, '2', '6.000', str(video), 'main10']],
          str(starts()))
    check('which had the piece there ready', (place / '2.mp4').exists())
    check('the front door says where it is', json.loads((h.AWAY / 'door.json').read_text()).get('pid') == os.getpid())
    check('no SDR twin for a Mac, nor a list of streams', 'sdr' not in session.get('commands', {}) and not (place / 'sdr').exists()
          and not reply.get('master') and not (place / 'master.m3u8').exists())
    times = json.loads(h.PLAY_TIMES.read_text().splitlines()[-1])
    check('play-times.log notes the warm', 'warmed' in times and 'warmFailed' not in times, str(times))

    # Handing out pieces.
    base = reply['url'].rsplit('/', 1)[0] + '/'
    status, body = get(base + 'main.m3u8')
    check('the playlist is handed out', status == 200 and body.startswith(b'#EXTM3U'))
    with urllib.request.urlopen(urllib.request.Request(base + 'main.m3u8', headers={'Accept-Encoding': 'gzip'}), timeout=30) as response:
        packed = response.headers.get('Content-Encoding') == 'gzip' and gzip.decompress(response.read()) == body
    check('gzipped to a player that takes it', packed)
    status, body = get(base + 'init.mp4')
    check('so is the stream\'s start', status == 200 and body == b'init main10')
    status, body = get(base + '3.mp4')
    check('a piece on its way is waited for', status == 200 and body == b'piece 3 from 2', str(body))
    (place / '25.mp4.tmp').write_bytes(b'half')
    check('a piece still being written is not counted as there', 25 not in fd.encoding(name).done())
    (place / '25.mp4.tmp').unlink()
    status, body = get(base + '20.mp4')
    check('a piece far past the encoder starts it again there', status == 200 and body == b'piece 20 from 20' and starts()[-1][1] == '20',
          str(starts()[-2:]))
    count = len(starts())
    status, body = get(base + '22.mp4')
    check('a piece just past it is waited for, not started again', status == 200 and len(starts()) == count, str(starts()[-2:]))
    status, _ = get(base + '34.mp4')
    check('a piece past the end is refused', status == 404)
    status, _ = get(f'http://127.0.0.1:{port}/away/{"x" * 32}/main.m3u8')
    check('an unknown stream is refused', status == 404)
    status, _ = get(f'http://127.0.0.1:{port}/away/../session.json')
    check('nothing else in the folder is handed out', status == 404)

    # Far ahead, near again, far behind (AHEAD 6, RESUME 3, BEHIND 4 here), with pieces slow enough that the front
    # door's once-a-second look sees each step. Asking for 22 deleted 5 (far behind), so the player seeking back there
    # starts the encoder at 5.
    os.environ['FAKE_ENCODER_DELAY'] = '0.25'
    time.sleep(1.2)
    check('pieces far behind the player are deleted', not (place / '5.mp4').exists() and not (place / '2.mp4').exists()
          and (place / '22.mp4').exists())
    get(base + '5.mp4')
    time.sleep(3.5)
    stream = fd.encoding(name)
    running, newest = stream.running(), stream.newest()
    check('the encoder stops once it is far ahead of the player', not running and 5 + fd.AHEAD < newest <= 5 + fd.AHEAD + 5
          and starts()[-1][1] == '5', f'running {running}, newest {newest}, {starts()[-1]}')
    get(base + f'{newest - 2}.mp4')
    time.sleep(1.5)
    check('and starts again from where it stopped as the player comes near', starts()[-1][1] == str(newest + 1)
          and fd.encoding(name).running(), str(starts()[-1]))
    os.environ['FAKE_ENCODER_DELAY'] = '0.08'

    # Nobody asks: it stops (IDLE 3 here). The app says it ended: the folder goes.
    time.sleep(fd.IDLE + 2)
    check('a stream nobody asks for stops', not fd.encoding(name).running())
    h.played('movie', ID, 'd' * 32, ID, 30.0, 0, False, True, 'Test')
    time.sleep(1.5)
    check('a stream the app said ended is removed', not place.exists())
    versions = [f'/Videos/ActiveEncodings?deviceId=test-id&playSessionId={"d" * 32}-{n}' for n in (2, 3, 4)]
    check('and Jellyfin is told to end the encodings of the other versions a TV\'s front door named',
          deleted == versions, str(deleted))
    status, _ = get(base + 'main.m3u8')
    check('and refused after', status == 404)

    # A phone: Jellyfin's subtitles, PQ, and an SDR twin, neither started before its player asks.
    count = len(starts())
    reply = play(12_000_000, 'phone')
    name = reply['url'].split('/away/')[1].split('/')[0]
    place = h.AWAY / name
    master = (place / 'master.m3u8').read_text() if (place / 'master.m3u8').exists() else ''
    check('a phone gets a list of streams', reply.get('master') == reply['url'].replace('main.m3u8', 'master.m3u8') and master)
    check('with Jellyfin\'s subtitles at their whole addresses',
          f'URI="http://127.0.0.1:8096/videos/{ID}/3/Subtitles/3/subtitles.m3u8?SegmentLength=30&ApiKey=k"' in master, master[:300])
    lines = master.splitlines()
    streams = [l for l in lines if l.startswith('#EXT-X-STREAM-INF')]
    check('the HDR stream marked PQ, then its SDR twin', len(streams) == 2 and 'VIDEO-RANGE=PQ' in streams[0] and 'hvc1.2.4.L150.B0,ec-3' in streams[0]
          and 'VIDEO-RANGE=SDR' in streams[1] and 'hvc1.1.6.L150.B0,ec-3' in streams[1] and lines[-1].endswith('/sdr/main.m3u8')
          and all('SUBTITLES="subs"' in s and 'RESOLUTION=3840x2160' in s for s in streams), '\n'.join(streams))
    twin = ' '.join(json.loads((place / 'session.json').read_text())['commands'].get('sdr', []))
    check('the twin maps HDR to SDR as Jellyfin does, in 8-bit', 'format=nv12:color_matrix=bt709:color_primaries=bt709:color_transfer=bt709' in twin
          and '-profile:v:0 main ' in twin and str(place / 'sdr' / '%d.mp4') in twin)
    check('neither started before the reply', len(starts()) == count, str(starts()[count:]))
    base = reply['url'].rsplit('/', 1)[0] + '/'
    get(base + 'master.m3u8')
    get(base + 'main.m3u8')
    get(base + 'sdr/main.m3u8')
    check('nor on reading their playlists', len(starts()) == count, str(starts()[count:]))
    status, body = get(base + 'sdr/init.mp4')
    check('the twin its player asks for starts at the resume point', status == 200 and body == b'init main'
          and starts()[count:] == [['sdr', '2', '6.000', starts()[-1][3], 'main']], str(starts()[count:]))
    get(base + 'init.mp4')     # Asked for by a player too: both played now, and both run.
    status, body = get(base + 'sdr/3.mp4')
    check('its pieces come from its own folder', status == 200 and body == b'piece 3 from 2')
    # A twin that started but its player picked the other: it stops.
    reply = play(12_000_000, 'phone')
    base = reply['url'].rsplit('/', 1)[0] + '/'
    get(base + '2.mp4', 'HEAD')     # As the helper warms: not a player.
    get(base + 'sdr/2.mp4')
    check('the twin the player didn\'t pick stops', not fd.encoding(reply['url'].split('/away/')[1].split('/')[0]).running())

    # Torrents' uploads held back while a stream plays (HOLDING_AFTER 4 here), and let go after.
    holds = []
    fd.hold_uploads = holds.append
    fd.HOLDS_UPLOADS = True
    reply = play(12_000_000)
    base = reply['url'].rsplit('/', 1)[0] + '/'
    get(base + '3.mp4')
    time.sleep(1.5)
    check('torrents\' uploads are held back while a stream plays away', holds == [True], str(holds))
    time.sleep(fd.PLAYING_WITHIN + fd.HOLDING_AFTER + 1.5)
    check('and let go once none has played for a while', holds == [True, False], str(holds))
    fd.HOLDS_UPLOADS = False
    limits, calls_made = {'up_rate_limit': 0}, []

    def qbit(endpoint, data=None, timeout=3):
        calls_made.append(endpoint)
        if endpoint == 'transfer/setUploadLimit':
            limits['up_rate_limit'] = data['limit'] // 1024 * 1024     # qBittorrent keeps whole KiB.
        return dict(limits) if endpoint == 'transfer/info' else None
    h.qbit, h.SETTINGS['qbittorrent'], h.VPN = qbit, {'url': 'http://127.0.0.1:9'}, {'kind': 'test'}
    h.hold_uploads(True)
    check('held back to 2 Mbps, the limit before kept', limits['up_rate_limit'] == h.HELD_LIMIT == 256_000
          and json.loads(h.HELD.read_text())['limit'] == 0)
    h.hold_uploads(True)
    check('only once', calls_made.count('transfer/setUploadLimit') == 1)
    h.hold_uploads(False)
    check('let go: the limit from before is back', limits['up_rate_limit'] == 0 and not h.HELD.exists())
    limits['up_rate_limit'] = 5_000_000
    h.hold_uploads(True)
    limits['up_rate_limit'] = 1_000_000     # Changed meanwhile, in the app.
    h.hold_uploads(False)
    check('a limit changed meanwhile stays', limits['up_rate_limit'] == 1_000_000 and not h.HELD.exists())
    limits['up_rate_limit'] = 100_000
    h.hold_uploads(True)
    check('one already lower is left as it is', limits['up_rate_limit'] == 100_000 and not h.HELD.exists())
    h.HELD_LIMIT, limits['up_rate_limit'] = 250_000, 0     # A limit qBittorrent rounds (it was, Dec 11).
    h.hold_uploads(True)
    rounded = limits['up_rate_limit']
    h.hold_uploads(False)
    check('let go even when qBittorrent rounded the held limit', rounded == 249_856 and limits['up_rate_limit'] == 0
          and not h.HELD.exists(), str(rounded))
    h.HELD_LIMIT = 256_000

    # Left to Jellyfin.
    def jellyfin_streams(why, **change):
        saved = dict(title['picture']), title['bitrate']
        title['picture'].update(change.pop('picture', {}))
        title['bitrate'] = change.pop('bitrate', title['bitrate'])
        try:
            reply = play(change.get('cap', 12_000_000), burn=change.get('burn', -1))
        finally:
            title['picture'], title['bitrate'] = saved
        check(f'Jellyfin streams {why}', '/away/' not in reply['url'] and reply['url'].endswith('main.m3u8?x=1'), reply['url'])
    jellyfin_streams('with no cap', cap=0)
    jellyfin_streams('under a cap above the file\'s own bitrate', cap=30_000_000)
    jellyfin_streams('subtitles to burn in', burn=3)
    jellyfin_streams('an interlaced picture', picture={'IsInterlaced': True})
    jellyfin_streams('a VC-1 picture', picture={'Codec': 'vc1'})
    jellyfin_streams('Dolby Vision with no HDR10 under it', picture={'VideoRangeType': 'DOVI'})
    door = (h.AWAY / 'door.json').read_text()
    (h.AWAY / 'door.json').write_text(json.dumps({**json.loads(door), 'pid': 999_999}))
    jellyfin_streams('when the front door isn\'t running')
    (h.AWAY / 'door.json').write_text(door)

    # Smaller caps and other pictures.
    def plan(cap, **picture):
        own = item()['MediaSources'][0]
        own['MediaStreams'][0] = {**PICTURE, **picture}
        return h.away_plan(own, -1, cap)
    made = plan(4_000_000)
    check('a lower cap makes a smaller picture', (made['wide'], made['high']) == (1920, 1080), str((made['wide'], made['high'])))
    check('below 5 Mbps the sound is AAC stereo', made['soundOptions'] == ['-codec:a:0', 'aac', '-ac', '2', '-b:a', '160k', *AT_ZERO]
          and made['total'] == made['video'] + 160_000)
    made = plan(12_000_000, Width=3840, Height=1600)
    check('a wide picture keeps its shape', (made['wide'], made['high']) == (3840, 1600))
    made = plan(12_000_000, Codec='h264', BitDepth=8, VideoRangeType='SDR', ColorPrimaries='bt709', ColorTransfer='bt709', ColorSpace='bt709')
    check('an SDR picture is 8-bit HEVC with no twin', not made['deep'] and made['kind'] == 'SDR' and made['codecs'].startswith('hvc1.1.6'))
    own = item()['MediaSources'][0]
    made = h.away_plan(own, 2, 12_000_000)
    check('a sound Apple\'s player can\'t play becomes E-AC-3 5.1', made['soundOptions'] == ['-codec:a:0', 'eac3', '-ac', '6', '-b:a', '640k', *AT_ZERO]
          and made['sound'] == 2)
    # Jellyfin lists a subtitle file beside the movie first, and numbers the file's own tracks from 1.
    own = item()['MediaSources'][0]
    own['MediaStreams'] = [{'Type': 'Subtitle', 'Index': 0, 'Codec': 'subrip', 'IsExternal': True, 'IsTextSubtitleStream': True},
                           *({**s, 'Index': s['Index'] + 1} for s in own['MediaStreams'])]
    made = h.away_plan(own, 3, 12_000_000)
    check('with a subtitle file beside it, the encoder maps the file\'s own picture and sound',
          (made['picture'], made['sound']) == (0, 2), str((made['picture'], made['sound'])))
    check('a capped play says what streams', reply_words(play(12_000_000)) == '4K HDR · 11 Mbps')
    check('a fixed cap is the cap it streams under', play(12_000_000)['cap'] == 12_000_000 and 'network' not in play(12_000_000))

    # Automatic (-1): the server picks the start by where the device is, from Tailscale's status.
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.connect(('192.0.2.1', 9))
            local = ipaddress.ip_address(probe.getsockname()[0])
        neighbour = str(ipaddress.ip_address(int(local) ^ 1))     # On this machine's own /24, as a home device is.
    except OSError:
        neighbour = ''
    peers = {'home': ('100.64.0.2', f'{neighbour}:41641'), 'away': ('100.64.0.3', '203.0.113.7:62020'),
             'relayed': ('100.64.0.4', ''), 'away6': ('100.64.0.5', '[2001:db8:5:6:a:b:c:d]:41641'),
             'idle at home': ('100.64.0.6', ''), 'idle away': ('100.64.0.7', '')}
    os.environ['FAKE_TAILSCALE_PINGS'] = json.dumps({'100.64.0.4': 'via DERP(nyc)', '100.64.0.6': f'via {neighbour}:41641',
                                                    '100.64.0.7': 'via [2001:db8:7::1]:41641'})
    os.environ['FAKE_TAILSCALE_STATUS'] = json.dumps({'Self': {'TailscaleIPs': ['100.64.0.1']}, 'Peer': {
        f'key{n}': {'TailscaleIPs': [address], 'CurAddr': current} for n, (address, current) in enumerate(peers.values())}})
    h.TAILSCALE = str(TAILSCALE)
    check('a device straight from this network is home', not neighbour or h.network_of('100.64.0.2') == 'home', neighbour)
    check('one straight from elsewhere is away, on that network', h.network_of('100.64.0.3') == '203.0.113.7'
          and h.network_of('100.64.0.5') == '2001:db8:5:6::/64', h.network_of('100.64.0.5'))
    check('one Tailscale relays is away', h.network_of('100.64.0.4') == 'relayed' and h.network_of('100.64.0.99') == 'relayed')
    check('one idle a while is pinged for its path: at home', not neighbour or h.network_of('100.64.0.6') == 'home')
    check('or away', h.network_of('100.64.0.7') == '2001:db8:7::/64', h.network_of('100.64.0.7'))
    check('a call on the server itself, or over the local network, is home', h.network_of('') == 'home'
          and h.network_of('127.0.0.1') == 'home' and (not neighbour or h.network_of(neighbour) == 'home'))
    if neighbour:
        reply = play(-1, peer='100.64.0.2')
        check('at home Automatic starts with the original', reply['cap'] == 0 and '/away/' not in reply['url']
              and reply['network'] == 'home' and reply_words(reply) == '4K HDR · Original', str({k: reply.get(k) for k in ('cap', 'network', 'stream')}))
    reply = play(-1, peer='100.64.0.3')
    check('away it starts at 12 Mbps, encoded here with HDR', reply['cap'] == 12_000_000 and '/away/' in reply['url']
          and reply['network'] == 'away' and reply_words(reply) == '4K HDR · 11 Mbps', str({k: reply.get(k) for k in ('cap', 'network', 'stream')}))
    reply = play(-1, peer='100.64.0.4')
    check('relayed too', reply['cap'] == 12_000_000 and reply['network'] == 'away')
    times = json.loads(h.PLAY_TIMES.read_text().splitlines()[-1])
    check('play-times.log notes where it started', times.get('network') == 'relayed' and times.get('startCap') == 12_000_000, str(times))

    def link(speed, peer):
        os.environ['MEDIA_MANAGER_PEER'] = peer
        try:
            return h.answer(json.dumps({'action': 'link', 'speed': speed}).encode())
        finally:
            os.environ.pop('MEDIA_MANAGER_PEER', None)
    link(8_000_000, '100.64.0.3')
    reply = play(-1, peer='100.64.0.3')
    check('a network that carried less starts at 70% of it', reply['cap'] == 5_600_000 and reply_words(reply) == '1080p HDR · 5 Mbps',
          str({k: reply.get(k) for k in ('cap', 'stream')}))
    link(100_000_000, '100.64.0.5')
    reply = play(-1, peer='100.64.0.5')
    check('one that carried the original with a fifth to spare starts with it', reply['cap'] == 0 and '/away/' not in reply['url'],
          str({k: reply.get(k) for k in ('cap', 'stream', 'url')}))
    kept = json.loads(h.LINKS.read_text())
    check('each network\'s speed is kept apart, by its public address', set(kept) == {'203.0.113.7', '2001:db8:5:6::/64'}, str(kept))
    if neighbour:
        link(500_000_000, '100.64.0.2')
        check('nothing is kept for home', set(json.loads(h.LINKS.read_text())) == set(kept))
    os.environ['MEDIA_MANAGER_PEER'] = '100.64.0.3'
    try:
        reply = h.answer(json.dumps({'action': 'play', 'what': 'movie', 'id': 603, 'device': 'Test', 'fromStart': False,
                                     'maxBitrate': -1, 'burn': -1, 'audio': -1}).encode())
    finally:
        os.environ.pop('MEDIA_MANAGER_PEER', None)
    check('the app\'s -1 is a cap it may ask for', reply.get('cap') == 5_600_000, str(reply.get('cap')))


def first_times(piece):
    """Each track's start in a piece's moof (its tfdt), as a signed number."""
    times, at = [], 0
    while at + 8 <= len(piece):
        size, kind = struct.unpack_from('>I4s', piece, at)
        if kind in (b'moof', b'traf'):
            times += first_times(piece[at + 8:at + size])
        elif kind == b'tfdt':
            times.append(struct.unpack_from('>q' if piece[at + 8] == 1 else '>i', piece, at + 12)[0])
        at += max(size, 8)
    return times


def sound_from_zero(h):
    """The first piece of a title encoded as start_away does, with the plan's converted sound: the picture starts at 0
    and the sound at 0 or less than one frame (1,536 samples) after it, never before. With ffmpeg from this machine
    (libx264 in place of the Mac's hardware encoder), else skipped."""
    ffmpeg = shutil.which('ffmpeg', path='/opt/homebrew/bin:' + os.environ.get('PATH', ''))
    encoders = subprocess.run([ffmpeg, '-hide_banner', '-encoders'], capture_output=True, text=True).stdout if ffmpeg else ''
    if not all(re.search(rf'\s{name}\s', encoders) for name in ('libx264', 'aac', 'eac3')):
        print('SKIP converted sound from 0: no ffmpeg with libx264, AAC and E-AC-3 here', flush=True)
        return
    own = {'Id': ID, 'Bitrate': 24_000_000, 'Container': 'mkv', 'MediaStreams': [dict(PICTURE), *SOUNDS]}
    for cap, sound, name in ((4_000_000, -1, 'AAC'), (12_000_000, 2, 'E-AC-3')):
        options = h.away_plan(own, sound, cap)['soundOptions']
        with tempfile.TemporaryDirectory() as folder:
            done = subprocess.run([ffmpeg, '-hide_banner', '-loglevel', 'error', '-nostdin', '-f', 'lavfi', '-i',
                                   'testsrc2=size=320x180:rate=24', '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000',
                                   '-t', '3', '-map', '0:0', '-map', '1:0', '-codec:v:0', 'libx264', '-g', '24', *options,
                                   '-copyts', '-avoid_negative_ts', 'disabled', '-f', 'hls', '-hls_time', '1',
                                   '-hls_segment_type', 'fmp4', '-hls_fmp4_init_filename', 'init.mp4',
                                   '-hls_segment_filename', f'{folder}/%d.mp4', '-hls_playlist_type', 'vod',
                                   '-hls_segment_options', 'movflags=+frag_discont+skip_sidx', f'{folder}/encoder.m3u8'],
                                  capture_output=True, text=True, timeout=120)
            piece = Path(folder, '0.mp4').read_bytes() if Path(folder, '0.mp4').exists() else b''
        times = first_times(piece)
        check(f'converted {name} sound starts with the picture in the first piece, not before it',
              done.returncode == 0 and len(times) == 2 and times[0] == 0 and 0 <= times[1] < 1536,
              (done.stderr[-300:], times))


def reply_words(reply):
    return reply.get('stream')


def main():
    home = tempfile.mkdtemp(prefix='away-')
    os.environ['FAKE_ENCODER_LOG'] = str(Path(home) / 'encoder-runs.log')
    os.environ['FAKE_ENCODER_DELAY'] = '0.08'
    os.environ['FAKE_ENCODER_LAST'] = str((SECONDS - 1) // 3)
    try:
        h, fd = load(home)
        check('pieces are 1 s long, in the helper and the front door alike', h.PIECE == fd.PIECE == 1, f'{h.PIECE} {fd.PIECE}')
        h.PIECE = fd.PIECE = 3     # Checked here with 3 s pieces: fewer of them, so the made-up title is short.
        fd.IDLE, fd.AHEAD, fd.RESUME, fd.BEHIND, fd.GAP, fd.PIECE_WAIT = 3, 6, 3, 4, 3, 10
        fd.PLAYING_WITHIN, fd.HOLDING_AFTER = 2, 4
        server = fd.Server(('127.0.0.1', 0), fd.Door)
        port = server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        fd.open_away(port, port)
        run(h, fd, port)
        sound_from_zero(h)
        fd.stop_away()
        server.shutdown()
    finally:
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/away.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/away.json')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
