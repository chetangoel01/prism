#!/usr/bin/env python3
"""Photographs the Google TV app in each state, on the stand-in for the server, into results/googletv-screens/.

    tests/googletv-screens.py           every state
    tests/googletv-screens.py movie     states whose names contain "movie"
    tests/googletv-screens.py remote    only the walk-throughs with the remote's buttons
    tests/googletv-screens.py player-remote     only the player's walk-through
    tests/googletv-screens.py background    only a book going on under Google TV's Home
    tests/googletv-screens.py typing    only Search with the TV's keyboard: Enter puts it away; Up and Back reach the tabs

Run it on a Mac with the Android SDK, after googletv/build.sh. The emulator is "Prism_Google_TV", Google's own Google TV
system image at 1080p, made the first time, and runs without a window. As tests/tv-screens.py: the stand-in front door
answers on 127.0.0.1:4178 while this runs and its test pattern streams from 127.0.0.1:4179, and the TV connects to its
door for TVs on the home network, HTTPS on 127.0.0.1:4186 with streams on 4187; `adb reverse` makes those the
emulator's own 127.0.0.1. The TV starts with no key, for Connect, then asks to connect and is allowed through the
stand-in's own `allow`, as an iPhone would allow it. Nothing real changes. Look at the pictures: this is the check for
how the app looks.
"""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent.parent
APK = ROOT / 'googletv/app/build/outputs/apk/debug/app-debug.apk'
OUT = Path(os.environ.get('MEDIA_MANAGER_SHOTS', ROOT / 'results/googletv-screens'))
SDK = Path(os.environ.get('ANDROID_HOME', Path.home() / 'Library/Android/sdk'))
ADB = SDK / 'platform-tools/adb'
EMULATOR = SDK / 'emulator/emulator'
AVD = 'Prism_Google_TV'
PORT = 5580     # Its own emulator-5580, apart from googletv/try.sh's, which may be open beside it.
SERIAL = f'emulator-{PORT}'
IMAGE = 'system-images;android-36;google-tv;arm64-v8a'
JAVA = '/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home'

spec = importlib.util.spec_from_file_location('phone_screens', ROOT / 'tests/phone-screens.py')
phone = importlib.util.module_from_spec(spec)
spec.loader.exec_module(phone)
SERVER = f'https://127.0.0.1:{phone.HOME_NETWORK}'     # Its door for TVs on the home network.

# Before the TV connects: the address to type, the server found, and the number to allow it by.
UNPAIRED = {
    'address': '',
    'connect': f'connect:{SERVER}',
    'waiting': f'connect:{SERVER} join:1',
}
# Once connected: name -> (preview words, seconds to wait). See googletv/app/src/main/java/prism/tv/Store.kt's Preview.
SHOTS = {
    'home': ('tab:home', 8),
    'movies': ('tab:movies', 6),
    'shows': ('tab:shows', 6),
    'movies-filtered': ('tab:movies genre:Comedy', 6),
    'bollywood': ('tab:discover open:bollywood', 10),
    'discover': ('tab:discover', 10),
    'downloads': ('tab:downloads', 8),
    'search': ('tab:search search:the', 8),
    'settings': ('tab:settings', 5),
    'movie': ('open:movie', 7),
    'show': ('open:show', 8),
    # Discover's pages: a movie and a show to ask for, a show's seasons, someone from a cast, and a top list.
    'discover-movie': ('open:discover-movie', 9),
    'discover-show': ('open:discover-show', 9),
    'discover-seasons': ('open:discover-show ask:seasons', 10),
    'discover-person': ('open:person', 8),
    'discover-list': ('open:list', 9),
    'discover-explore': ('open:explore', 9),
    # Audiobooks: the tab, a book's page, Now Playing with its chapters and sleep timer, and Search finding books.
    'books': ('tab:books', 8),
    'book': ('open:book', 9),
    'now-playing': ('play:book', 12),
    'now-playing-chapters': ('play:book ask:chapters', 12),
    'now-playing-sleep': ('play:book ask:sleep', 12),
    'search-books': ('tab:search search:doyle', 8),
    # The player: its starting screen, playing, paused with the controls, each side panel, the episodes along the
    # bottom, and a stream that stopped coming.
    'player-starting': ('play:movie ask:starting', 10),
    'player-movie': ('play:movie at:60', 14),
    'player-paused': ('play:movie at:60 ask:paused', 16),
    'player-subtitles': ('play:movie at:60 ask:subtitles', 16),
    'player-audio': ('play:movie at:60 ask:audio', 16),
    'player-quality': ('play:movie at:60 ask:quality', 16),
    'player-chapters': ('play:movie at:60 ask:chapters', 16),
    'player-trouble': ('play:movie at:60 ask:trouble', 16),
    'player-episode': ('play:episode', 16),
    'player-episodes': ('play:episode at:60 ask:episodes', 18),
    # The stand-in's episodes have an intro from 10 to 40 seconds and credits from 560: Skip Intro, then Up Next.
    'player-intro': ('play:episode at:12', 16),
    'player-credits': ('play:episode at:562', 16),
}
# Home, Movies and TV Shows with nothing to show, and why, the stand-in in another mode while the TV stays connected: a
# server just set up, whose Go to Discover goes to that tab; one whose Radarr and Sonarr never answered; and one that
# doesn't answer at all; then Try Again on Movies: once Radarr and Sonarr answer (the movies, with focus on Movies'
# name), once they answer with none (No Movies Yet, focus on Movies' name too), while they still don't (focus stays on
# Try Again), and once the server answers again. name -> (the stand-in's mode, preview words, seconds to wait, keys pressed then, seconds after); a key
# "mode:<mode>" switches the stand-in's mode there ("mode:" back to how it started).
EMPTY = {
    'empty-home': ('new', 'tab:home', 8, ['DPAD_DOWN'], 2),
    'empty-movies': ('new', 'tab:movies', 6, [], 0),
    'empty-shows': ('new', 'tab:shows', 6, [], 0),
    'empty-go-to-discover': ('new', 'tab:home', 8, ['DPAD_DOWN', 'DPAD_CENTER'], 6),
    'empty-movies-go-to-discover': ('new', 'tab:movies', 6, ['DPAD_DOWN', 'DPAD_CENTER'], 6),
    'unread-home': ('unread', 'tab:home', 8, ['DPAD_DOWN'], 2),
    'unread-movies': ('unread', 'tab:movies', 6, [], 0),
    'unread-movies-again': ('unread', 'tab:movies', 6, ['DPAD_DOWN', 'mode:', 'DPAD_CENTER'], 8),
    'unread-movies-again-none': ('unread', 'tab:movies', 6, ['DPAD_DOWN', 'mode:new', 'DPAD_CENTER'], 8),
    'unread-movies-again-still': ('unread', 'tab:movies', 6, ['DPAD_DOWN', 'DPAD_CENTER'], 8),
    'unanswered-home': ('unreachable', 'tab:home', 16, ['DPAD_DOWN'], 2),
    'unanswered-movies-again': ('unreachable', 'tab:movies', 16, ['DPAD_DOWN', 'mode:', 'DPAD_CENTER'], 12),
}
# The remote's walk: (picture, keys pressed before it, seconds to wait after them). HOLD_CENTER presses and holds OK.
WALK = [
    ('01-launch', [], 6),
    ('02-down-to-play', ['DPAD_DOWN'], 2),
    ('03-continue-watching', ['DPAD_DOWN'], 2),
    ('04-hold-for-more', ['HOLD_CENTER'], 2),
    ('05-hold-closed', ['BACK'], 2),
    ('06-player', ['DPAD_CENTER'], 12),
    ('07-player-paused', ['DPAD_CENTER'], 2),
    ('08-player-back-10', ['DPAD_RIGHT'], 2),
    ('09-controls-hidden', ['BACK'], 2),
    ('10-back-home', ['BACK'], 4),
    ('11-recently-added', ['DPAD_DOWN'], 2),
    ('12-back-to-tabs', ['BACK'], 3),
    ('13-movies-tab', ['DPAD_RIGHT'], 4),
    ('14-movies-down', ['DPAD_DOWN', 'DPAD_RIGHT'], 2),
    ('15-movies-scrolled', ['DPAD_DOWN', 'DPAD_DOWN'], 2),
    ('16-movie-page', ['DPAD_CENTER'], 5),
    ('17-movie-information', ['DPAD_DOWN', 'DPAD_DOWN'], 2),
    ('18-movies-back', ['BACK'], 3),
    ('19-shows-tab', ['BACK', 'DPAD_RIGHT'], 4),
    ('20-show-page', ['DPAD_DOWN', 'DPAD_DOWN', 'DPAD_CENTER'], 6),     # Past the filters to the first show.
    ('21-show-episodes', ['DPAD_DOWN', 'DPAD_DOWN'], 2),
    ('22-settings-tab', ['BACK', 'BACK'] + ['DPAD_RIGHT'] * 5, 3),     # Past Audiobooks, Discover, Downloads, Search.
    ('23-quality', ['DPAD_DOWN', 'DPAD_CENTER'], 3),
    ('24-quality-back', ['BACK'], 2),
    ('25-downloads-tab', ['BACK', 'DPAD_LEFT', 'DPAD_LEFT'], 5),
    ('26-downloads-down', ['DPAD_DOWN', 'DPAD_DOWN'], 2),
    ('27-download-chosen', ['DPAD_CENTER'], 3),
    ('28-download-back', ['BACK'], 3),
    ('29-discover-tab', ['BACK', 'DPAD_LEFT'], 8),
    ('30-discover-details', ['DPAD_DOWN'], 2),
    ('31-discover-next', ['DPAD_RIGHT'], 3),
    ('32-discover-page', ['DPAD_CENTER'], 5),
    ('33-seasons', ['DPAD_CENTER'], 3),
    ('34-seasons-down', ['DPAD_DOWN'], 2),
    ('35-requested', ['DPAD_CENTER'], 4),
    ('36-discover-cast', ['DPAD_DOWN'], 2),
    ('37-more-like-this', ['DPAD_DOWN'], 2),
    ('38-another-title', ['DPAD_CENTER'], 5),
    ('39-back-to-first', ['BACK'], 3),
    ('40-discover-back', ['BACK'], 3),
    ('41-discover-rows', ['DPAD_DOWN', 'DPAD_DOWN'], 2),
    ('42-hold-request', ['HOLD_CENTER'], 2),
    ('43-hold-closed', ['BACK'], 2),
    # Audiobooks, left of Discover: a book being listened to plays in Now Playing; Left and Right on its timeline go
    # back and on; a chapter from its list; the remote's play/pause; Back leaves it under the tabs, paused there.
    ('44-books-tab', ['BACK', 'DPAD_LEFT'], 6),
    ('45-books-down', ['DPAD_DOWN'], 2),
    ('46-now-playing', ['DPAD_CENTER'], 8),
    ('47-timeline', ['DPAD_UP'], 2),
    ('48-timeline-forward', ['DPAD_RIGHT'], 2),
    ('49-chapters', ['DPAD_DOWN', 'DPAD_DOWN', 'DPAD_RIGHT', 'DPAD_CENTER'], 2),
    ('50-chapter-chosen', ['DPAD_DOWN', 'DPAD_CENTER'], 3),
    ('51-paused', ['MEDIA_PLAY_PAUSE'], 2),
    ('52-back-to-books', ['BACK'], 3),
    ('53-hold-book', ['HOLD_CENTER'], 2),
    ('54-book-page', ['DPAD_CENTER'], 5),
    ('55-book-chapters', ['DPAD_DOWN', 'DPAD_DOWN'], 2),
    ('56-book-back', ['BACK'], 3),
    # Movies' filters, the first thing Down reaches: a genre from its choices at the side, the movies narrowed to it,
    # then Clear, which leaves focus on the filters.
    ('57-movies-filters', ['BACK', 'DPAD_LEFT', 'DPAD_LEFT', 'DPAD_DOWN'], 4),
    ('58-genre-choices', ['DPAD_RIGHT', 'DPAD_CENTER'], 2),
    ('59-genre-chosen', ['DPAD_DOWN'] * 3 + ['DPAD_CENTER'], 3),
    ('60-filtered-grid', ['DPAD_DOWN'], 2),
    ('61-cleared', ['DPAD_UP'] + ['DPAD_RIGHT'] * 4 + ['DPAD_CENTER'], 3),
]


def adb(*args, check=True, capture=True):
    done = subprocess.run([str(ADB), '-s', SERIAL, *map(str, args)], capture_output=capture, text=capture, timeout=180)
    if check and done.returncode:
        raise SystemExit(f'adb {" ".join(map(str, args))} failed: {done.stderr if capture else ""}')
    return done.stdout if capture else ''


def emulator():
    """The emulator kept for these pictures, made the first time, booted with no window, and the stand-in reachable.
    True when this started it, so it's stopped at the end."""
    env = dict(os.environ, ANDROID_HOME=str(SDK), JAVA_HOME=os.environ.get('JAVA_HOME', JAVA))
    if AVD not in subprocess.run([str(EMULATOR), '-list-avds'], capture_output=True, text=True).stdout.split():
        avdmanager = next(p for p in (SDK / 'cmdline-tools/latest/bin/avdmanager', SDK / 'cmdline-tools/legacy/bin/avdmanager') if p.exists())
        subprocess.run([str(avdmanager), 'create', 'avd', '-n', AVD, '-k', IMAGE, '-d', 'tv_1080p'], input='no\n', text=True,
                       env=env, check=True, capture_output=True)
    started = SERIAL not in subprocess.run([str(ADB), 'devices'], capture_output=True, text=True).stdout
    if started:
        subprocess.Popen([str(EMULATOR), '-avd', AVD, '-port', str(PORT), '-no-window', '-no-audio', '-no-boot-anim', '-gpu', 'swiftshader_indirect',
                          '-no-snapshot-save'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=env, start_new_session=True)
    adb('wait-for-device')
    for _ in range(180):
        if adb('shell', 'getprop', 'sys.boot_completed', check=False).strip() == '1':
            break
        time.sleep(2)
    else:
        raise SystemExit('The emulator did not finish starting.')
    for port in (phone.PORT, phone.STREAM, phone.HOME_NETWORK, phone.HOME_NETWORK + 1):
        adb('reverse', f'tcp:{port}', f'tcp:{port}')
    return started


def package():
    metadata = json.loads((APK.parent / 'output-metadata.json').read_text())
    return metadata['applicationId']


def launch(app, words):
    adb('shell', 'am', 'force-stop', app)
    time.sleep(1)
    command = ['shell', 'am', 'start', '-n', f'{app}/prism.tv.MainActivity']
    if words:
        command += ['--es', 'state', f"'{words}'"]
    adb(*command)


def picture(path):
    with open(path, 'wb') as file:
        subprocess.run([str(ADB), '-s', SERIAL, 'exec-out', 'screencap', '-p'], stdout=file, check=True, timeout=60)
    print(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path)


def shoot(app, path, words, wait):
    launch(app, words)
    time.sleep(wait)
    picture(path)

# The player with the remote, on its own: (preview words to start from, or None to go on), then as WALK.
PLAYER_WALK = [
    ('play:movie at:60', [
        ('01-playing', [], 14),
        # OK pauses, with the controls; Up goes to the timeline, where Right moves the place with its picture and OK
        # goes there and plays.
        ('02-paused', ['DPAD_CENTER'], 2),
        ('03-timeline', ['DPAD_UP'], 2),
        ('04-moved-on', ['DPAD_RIGHT', 'DPAD_RIGHT', 'DPAD_RIGHT'], 1),
        ('05-gone-there', ['DPAD_CENTER'], 3),
        ('06-paused-again', ['DPAD_CENTER'], 2),
        # Down to Play, then along to Subtitles: English chosen from its panel, then Audio's panel, closed with Back.
        ('07-subtitles', ['DPAD_DOWN', 'DPAD_RIGHT', 'DPAD_RIGHT', 'DPAD_RIGHT', 'DPAD_CENTER'], 2),
        ('08-subtitles-chosen', ['DPAD_DOWN', 'DPAD_CENTER'], 3),
        ('09-audio', ['DPAD_RIGHT', 'DPAD_CENTER'], 2),
        ('10-audio-closed', ['BACK'], 2),
        # Back hides the controls, OK plays on, Left goes back ten seconds; Back leaves the player.
        ('11-controls-hidden', ['BACK'], 2),
        ('12-playing-on', ['DPAD_CENTER'], 3),
        ('13-back-10', ['DPAD_LEFT'], 3),
        ('14-left-player', ['BACK'], 4),
    ]),
    ('play:episode at:12', [
        # Skip Intro while the controls are hidden, pressed with OK; then the season's episodes and the next one.
        ('21-skip-intro', [], 14),
        ('22-intro-skipped', ['DPAD_CENTER'], 3),
        ('23-episodes', ['DPAD_CENTER'] + ['DPAD_RIGHT'] * 6 + ['DPAD_CENTER'], 2),
        ('24-next-episode', ['DPAD_RIGHT', 'DPAD_CENTER'], 14),
        ('25-left-player', ['BACK'], 4),
    ]),
]


def press(keys):
    for key in keys:
        if key == 'HOLD_CENTER':
            adb('shell', 'input', 'keyevent', '--longpress', 'KEYCODE_DPAD_CENTER')
        else:
            adb('shell', 'input', 'keyevent', f'KEYCODE_{key}')
        time.sleep(0.6)


def player_walk(app):
    """The remote's buttons in the player: pause, the timeline, the panels, Skip Intro and the episodes; pictures
    player-remote-NN-<step>.png."""
    for words, steps in PLAYER_WALK:
        launch(app, words)
        for name, keys, wait in steps:
            press(keys)
            time.sleep(wait)
            picture(OUT / f'player-remote-{name}.png')


def walk(app):
    """The remote's buttons through Home, the player, Movies, a show, Settings, Downloads, Discover, asking for a
    show there, Audiobooks, listening to one, then Movies' filters; pictures remote-NN-<step>.png."""
    launch(app, '')
    for name, keys, wait in WALK:
        press(keys)
        time.sleep(wait)
        picture(OUT / f'remote-{name}.png')


def background(app):
    """A book playing goes on once the person goes to Google TV's Home: its media session says it plays, and its service
    is in the foreground. Written to background.txt, with a picture of Home."""
    launch(app, 'play:book')
    time.sleep(12)
    adb('shell', 'input', 'keyevent', 'KEYCODE_HOME')
    time.sleep(15)
    sessions = adb('shell', 'dumpsys', 'media_session', check=False)
    services = adb('shell', 'dumpsys', 'activity', 'services', f'{app}/prism.tv.BookService', check=False)
    ours = sessions[sessions.find(app):][:1500] if app in sessions else ''
    playing = 'state=PlaybackState {state=PLAYING' in ours or 'state=3' in ours
    foreground = 'isForeground=true' in services
    (OUT / 'background.txt').write_text(f'playing on Home: {playing}\nservice in the foreground: {foreground}\n\n{ours}\n\n{services[:1500]}')
    print(f'Book on Home: playing {playing}, service in the foreground {foreground}')
    picture(OUT / 'background-home.png')


KEY_UP = 103     # Linux's key codes, as a remote sends them.


def remote(key):
    """Presses a key on a remote-like device, made for it and gone after: unlike adb's, its arrows reach a text field as
    a remote's do. It has all the D-pad's keys (Up, Down, Left, Right, OK) and Back, or Android doesn't take it for one."""
    commands = [{'id': 1, 'command': 'register', 'name': 'Test Remote', 'vid': 6353, 'pid': 43981, 'bus': 'usb',
                 'configuration': [{'type': 100, 'data': [1]}, {'type': 101, 'data': [103, 108, 105, 106, 353, 158]}]},
                {'id': 1, 'command': 'delay', 'duration': 2000}, {'id': 1, 'command': 'inject', 'events': [1, key, 1, 0, 0, 0]},
                {'id': 1, 'command': 'delay', 'duration': 80}, {'id': 1, 'command': 'inject', 'events': [1, key, 0, 0, 0, 0]},
                {'id': 1, 'command': 'delay', 'duration': 600}]
    subprocess.run([str(ADB), '-s', SERIAL, 'shell', 'uinput', '-'], input='\n'.join(map(json.dumps, commands)), text=True,
                   capture_output=True, check=True, timeout=60)


def keyboard_up():
    """Whether the TV's keyboard is on screen, as Android's input method service tells it (not its "input view shown",
    which stays true once the keyboard is put away)."""
    return 'mInputShown=true' in adb('shell', 'dumpsys', 'input_method', check=False)


def typing(app):
    """Search with the TV's keyboard: Down from the tabs to the field brings it up and words are typed; the remote's
    arrows go to the keyboard's own Search key, and OK on it puts the keyboard away and goes down to what's found. Up
    from there stops on the field with the keyboard down, Enter goes back to what's found, and Up, Up reaches the tabs.
    Down from the tabs brings the keyboard up again; Back puts it away, and Back again goes up to the tabs. Up from the
    field is pressed on a remote (remote()), as the field takes adb's arrows to move its cursor. Pictures
    typing-N-<step>.png, and whether the keyboard was up after each step in typing.txt: up only after 1, 2, 3 and 9."""
    # The keyboard starts on its first key, q, as below counts on: it otherwise starts on the last key it was left on.
    adb('shell', 'am', 'force-stop', adb('shell', 'settings', 'get', 'secure', 'default_input_method').split('/')[0].strip())
    launch(app, 'tab:search')
    time.sleep(6)
    to_search_key = ['KEYCODE_DPAD_DOWN'] * 3 + ['KEYCODE_DPAD_RIGHT'] * 6     # From the keyboard's first key, q.
    key = lambda name: ['input', 'keyevent', f'KEYCODE_{name}']
    steps = [('1-field', key('DPAD_DOWN'), 3), ('2-typed', ['input', 'text', 'the'], 4),
             ('3-on-search-key', ['input', 'keyevent', *to_search_key], 2), ('4-search-key', key('DPAD_CENTER'), 3),
             ('5-up-to-field', key('DPAD_UP'), 3), ('6-enter', key('ENTER'), 3), ('7-up-to-field', key('DPAD_UP'), 3),
             ('8-up-to-tabs', lambda: remote(KEY_UP), 3), ('9-down-to-field', key('DPAD_DOWN'), 3), ('10-back', key('BACK'), 2),
             ('11-back-again', key('BACK'), 3)]
    lines = []
    for name, command, wait in steps:
        command() if callable(command) else adb('shell', *command)
        time.sleep(wait)
        up = keyboard_up()
        lines.append(f'{name}: keyboard {"up" if up else "down"}')
        picture(OUT / f'typing-{name}.png')
    (OUT / 'typing.txt').write_text('\n'.join(lines) + '\n')
    print('Search with the keyboard: ' + ', '.join(lines))


def main():
    if not APK.exists():
        sys.exit('Build the app first: googletv/build.sh')
    wanted = sys.argv[1:]
    app = package()
    servers = phone.front_door(home_network=True)
    started = False
    try:
        started = emulator()
        adb('install', '-r', APK)
        adb('shell', 'pm', 'clear', app)
        if OUT.exists() and not wanted:
            shutil.rmtree(OUT)
        OUT.mkdir(parents=True, exist_ok=True)
        for name, words in UNPAIRED.items():
            if not wanted or any(w in name for w in wanted):
                shoot(app, OUT / f'{name}.png', words, 6)
        # Connect, and the request allowed as an iPhone would: Home follows.
        launch(app, f'connect:{SERVER} join:1')
        time.sleep(6)
        phone.answer_all('allow')
        time.sleep(8)
        picture(OUT / 'allowed.png')
        for name, (words, wait) in SHOTS.items():
            if not wanted or any(w in name for w in wanted):
                shoot(app, OUT / f'{name}.png', words, wait)
        for name, (mode, words, wait, keys, after) in EMPTY.items():
            if not wanted or any(w in name for w in wanted):
                phone.stand_in_mode(mode)
                launch(app, words)
                time.sleep(wait)
                for key in keys:
                    if key.startswith('mode:'):
                        phone.stand_in_mode(key.removeprefix('mode:') or None)
                    else:
                        press([key])
                time.sleep(after)
                picture(OUT / f'{name}.png')
        phone.stand_in_mode(None)
        if not wanted or 'remote' in wanted:
            walk(app)
        if not wanted or 'remote' in wanted or 'player-remote' in wanted:
            player_walk(app)
        if not wanted or 'background' in wanted:
            background(app)
        if not wanted or 'typing' in wanted:
            typing(app)
        adb('shell', 'am', 'force-stop', app)
    finally:
        phone.stand_in_mode(None)
        for server in servers:
            server.terminate()
        if started:
            adb('emu', 'kill', check=False)


if __name__ == '__main__':
    main()
