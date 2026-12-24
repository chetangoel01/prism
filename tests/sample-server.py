#!/usr/bin/env python3
"""The sample server, for trying the TV apps in their simulators as a person would (tv/try.sh, googletv/try.sh,
webos/try.sh).

    tests/sample-server.py            runs until Control-C
    tests/sample-server.py --start    starts it in the background unless it already answers, and returns at once. It
                                      stops by itself once no TV simulator has run for five minutes.
    tests/sample-server.py --stop     stops the one --start started

It is the stand-in front door (tests/fixture/stand-in.py, the library as captured from a real server, with posters)
on 127.0.0.1:4180, and its test pattern streamed as HLS with subtitles from 127.0.0.1:4181, said on the local network
with Bonjour as "Sample Server". Its door for TVs on the home network, as a server's (frontdoor.py --lan-port), is
HTTPS on 127.0.0.1:4182 with its streams on 4183, said with Bonjour as a TV looks for it. A TV that asks to connect
is let in after five seconds, where a real server waits for an iPhone, iPad or Mac to allow it. What it keeps (each
TV's key, its certificate, where playback stopped, what was marked as watched) is in ~/Library/Application
Support/Prism Sample Server, so a TV stays connected from one time to the next. Nothing real changes. Its ports are not tests/phone-screens.py's, so the tests can run while a simulator is open.
"""
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
PORT, STREAM, HOME_NETWORK = 4180, 4181, 4182     # And HOME_NETWORK + 1, its streams.
HOME = Path.home() / 'Library/Application Support/Prism Sample Server'
PID = HOME / 'server.pid'
PYTHON = '/opt/homebrew/bin/python3' if Path('/opt/homebrew/bin/python3').exists() else sys.executable
# The simulators tv/try.sh, googletv/try.sh and webos/try.sh open: while one runs, a --start server stays.
APPLE_TV = 'Apple TV 4K (Prism)'
GOOGLE_TV = 'Google_TV_Prism'
LG_TV = r'webOS_TV_[0-9]+_Simulator[^/]*\.app/Contents/MacOS/'     # LG's simulator, whichever version.
IDLE = 300


def answers():
    try:
        urllib.request.urlopen(f'http://127.0.0.1:{PORT}/hello', timeout=3)
    except urllib.error.HTTPError:
        return True
    except OSError:
        return False
    return True


def serve():
    """The front door and the HLS server, started; both returned, to stop."""
    HOME.mkdir(parents=True, exist_ok=True)
    (HOME / 'door').mkdir(exist_ok=True)
    hls = Path(tempfile.gettempdir()) / 'media-manager-fixture-media/hls'     # Where the stand-in makes its HLS.
    hls.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, PATH='/opt/homebrew/bin:' + os.environ.get('PATH', ''), MEDIA_MANAGER_FIXTURE='busy',
               MEDIA_MANAGER_FIXTURE_HLS=str(STREAM), MEDIA_MANAGER_FIXTURE_STATE=str(HOME / 'state.json'),
               MEDIA_MANAGER_HOME=str(HOME / 'door'), MEDIA_MANAGER_STAND_IN_NEARBY='1',
               MEDIA_MANAGER_STAND_IN_NAME='Sample Server', MEDIA_MANAGER_STAND_IN_ALLOW='after:5')
    log = open(HOME / 'server.log', 'a')
    return [subprocess.Popen([PYTHON, ROOT / 'server/frontdoor.py', '--stand-in', ROOT / 'tests/fixture/stand-in.py',
                              '--port', str(PORT), '--lan-port', str(HOME_NETWORK)], env=env, stdout=log, stderr=log),
            subprocess.Popen([PYTHON, '-m', 'http.server', str(STREAM), '--bind', '127.0.0.1', '--directory', hls],
                             env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)]


def simulator_running():
    booted = subprocess.run(['xcrun', 'simctl', 'list', 'devices', 'booted'], capture_output=True, text=True).stdout
    emulator = subprocess.run(['pgrep', '-f', f'avd {GOOGLE_TV}'], capture_output=True).returncode == 0
    lg = subprocess.run(['pgrep', '-f', LG_TV], capture_output=True).returncode == 0
    return APPLE_TV in booted or emulator or lg


def main():
    if '--stop' in sys.argv:
        try:
            os.kill(int(PID.read_text()), signal.SIGTERM)
        except (OSError, ValueError):
            print('The sample server isn’t running.')
        return
    if answers():
        print(f'The sample server answers on 127.0.0.1:{PORT}.')
        return
    if '--start' in sys.argv:
        HOME.mkdir(parents=True, exist_ok=True)
        subprocess.Popen([sys.executable, __file__, '--watch'], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)
        for _ in range(30):
            if answers():
                print(f'The sample server answers on 127.0.0.1:{PORT}.')
                return
            time.sleep(0.5)
        sys.exit(f'The sample server didn’t start. See {HOME / "server.log"}.')
    servers = serve()
    watching = '--watch' in sys.argv
    if watching:
        PID.write_text(str(os.getpid()))

    def stop(*_):
        for server in servers:
            server.terminate()
        for server in servers:
            server.wait(timeout=10)
        if watching:
            PID.unlink(missing_ok=True)
        sys.exit(0)

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    if not watching:
        print(f'The sample server answers on 127.0.0.1:{PORT}. Control-C stops it.')
    last_seen = time.time()
    while all(server.poll() is None for server in servers):
        time.sleep(30)
        if watching:
            if simulator_running():
                last_seen = time.time()
            elif time.time() - last_seen > IDLE:
                stop()
    stop()


if __name__ == '__main__':
    main()
