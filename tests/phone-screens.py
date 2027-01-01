#!/usr/bin/env python3
"""Photographs the iPhone and iPad app in each state, on the stand-in for the server, into results/ios-screens/.

    tests/phone-screens.py              every state on every device
    tests/phone-screens.py movie ipad   states whose names contain "movie", on the iPad (devices are named below)

Run it on a Mac with the simulators, after ios/build.sh sim. Each device is a simulator of its own, named
"Media Manager <device>" and made the first time. The stand-in front door answers on 127.0.0.1:4178 while this
runs, and its test pattern streams as HLS with WebVTT subtitles from 127.0.0.1:4179, as Jellyfin streams to a phone.
The iPad has states of its own (PAD below), some held sideways, which ios/Turn's UI test does, as simctl can't.
MEDIA_MANAGER_FIXTURE=trouble runs the stand-in as tests/fixture/stand-in.py describes, where downloads to the device
fail: "downloads-list" on the iPad then shows Didn't Finish, and "request-stay" a request that wasn't taken. =adding has
the newest movie still Getting Ready ("home", "movie"), =down Radarr, Sonarr and Seerr not answering ("home", "movies",
"settings-discover"), =new a server just set up, with nothing in its library yet ("home"), =first the same with its first
request being looked for ("home"), and =odd and =apart a server whose movies the app can't all read ("movies"). Nothing
real changes.
Look at the pictures: this is the check for how the app looks.

Each device starts with no key, for the screens before it connects (UNPAIRED), then connects as a person would: Connect,
and the request allowed through the stand-in's own `allow` ("welcome" is the screen that follows). "allow-sheet" puts
an iPad's request to connect over Home. The stand-in says where it is with Bonjour while this runs, for "find".
MEDIA_MANAGER_STAND_IN_PARTS=smallerCopies (with MEDIA_MANAGER_SHOTS naming another folder) photographs a server with
none of the other optional parts: no Books tab, no VPN, no speed limits.
MEDIA_MANAGER_STAND_IN_PARTS=+koreaderSync adds KOReader sync to the rest, for the "koreader-" states.
MEDIA_MANAGER_STAND_IN_MEDIA=books (or =movies, =shows, or two of them, comma-separated) photographs a server set up for
those kinds of media only: "home" and "downloads" then show only its tabs and name only what it has.
"""
import hashlib
import json
import os
import plistlib
import signal
from pathlib import Path
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / 'ios/build/DerivedData/Build/Products/Debug-iphonesimulator/MediaManager.app'
OUT = Path(os.environ.get('MEDIA_MANAGER_SHOTS', ROOT / 'results/ios-screens'))
# The app's bundle id, as the build gave it from Signing.xcconfig.
BUNDLE = plistlib.loads((APP / 'Info.plist').read_bytes())['CFBundleIdentifier'] if APP.exists() else None
PORT = 4178
STREAM = 4179
HOME_NETWORK = 4186     # The stand-in's door on the home network, for the TV apps and a phone without Tailscale; 4187 its streams.
PUBLIC = 4188     # Its public door, as a device without Tailscale reaches it over the internet (here, plain on 127.0.0.1).
TALLEST = 1290

DEVICES = {'iphone': 'iPhone 18 Pro', 'iphone-max': 'iPhone 18 Pro Max', 'iphone-small': 'iPhone 17e',
           'ipad': 'iPad Air 11-inch (M4)'}
SERVER = f'http://127.0.0.1:{PORT}'
# What the stand-in remembers between calls, for the whole run.
STAND_IN_STATE = Path(tempfile.gettempdir()) / 'media-manager-phone-screens.json'
# Before this device connects: Find Your Server, the same with none near it and with Local Network off, Enter Address over
# it, Connect, waiting for Allow, Connect again once it was denied, and why it can't connect (Tailscale off; a server that
# doesn't answer, as nothing listens on 4177).
UNPAIRED = {
    'find': '',     # With the line for anyone with no server yet: Prism on a Mac, or README's command.
    'find-none': 'find:none',
    'find-blocked': 'find:blocked',
    'enter-address': 'find:address',
    # The camera's page ("scan:1" stands in for a camera, which the simulator lacks), with Enter Code for a typed one.
    'scan-code': 'find:scan scan:1',
    'connect': f'connect:{SERVER}',
    'waiting': f'connect:{SERVER} join:1',
    'denied': f'connect:{SERVER} join:1',     # Denied on "another device" while it waits.
    'tailscale-off': f'connect:{SERVER} tailscale:off',
    'quiet': 'connect:http://127.0.0.1:4177',
    # At the public door: over the internet, with no posters, and the wait for Allow there.
    'connect-public': f'connect:http://127.0.0.1:{PUBLIC}',
    'waiting-public': f'connect:http://127.0.0.1:{PUBLIC} join:1',
    # At the door on the home network, as a phone without Tailscale finds it at home, with its own certificate.
    'connect-home': f'connect:https://127.0.0.1:{HOME_NETWORK}',
    'waiting-home': f'connect:https://127.0.0.1:{HOME_NETWORK} join:1',
}
# name: the preview words (see ios/MediaManager/Preview.swift).
SHOTS = {
    'welcome': 'welcome:1',     # Light from connecting for real, dark from the word.
    'allow-sheet': 'tab:movies',     # With an iPad asking, found by the phone's 15-second check: Library reads no downloads.
    'allow-sheet-public': 'tab:movies',     # The same, asked over the internet at the public door.
    'allow-sheet-home': 'tab:movies',     # And asked on the home network's door.
    'home': 'tab:home',
    'movies': 'tab:movies',
    'movies-home-videos': 'tab:movies scroll:end',     # The person's own videos, under the movies.
    'movie': 'tab:movies open:1',
    'movie-long': 'tab:movies open:3',     # A title of three lines over its backdrop.
    'tv': 'tab:shows',
    'show': 'tab:shows open:1',     # Slow Horses: a backdrop.
    'show-poster': 'tab:shows open:4',     # Band of Brothers: no backdrop.
    'show-seasons': 'tab:shows open:3',     # The Simpsons: seasons to ask for, and why others aren't here yet.
    'show-episodes': 'tab:shows open:1 page:episodes',     # Each episode on its own still.
    'movie-lesser': 'tab:movies open:11',     # Battleship Potemkin: it came as a small 1080p copy.
    'show-lesser': 'tab:shows open:2 page:episodes',     # The West Wing: part of season 1 came as 720p copies (the note is under the season, below the fold).
    # An episode's own page, opened from Show Details in its menu on the show's: Slow Horses' second, watched, with all
    # the server says of it; The West Wing's third, a 720p copy, which says why.
    'episode': 'tab:shows open:1 episode:2',
    'episode-end': 'tab:shows open:1 episode:2 scroll:end',     # Its Information: who made it, and its file.
    'episode-lesser': 'tab:shows open:2 episode:3',
    'books': 'tab:books',
    'book': 'tab:books open:1',
    # Its chapters and Information, further down; Read Along opens the text at the sentence the audiobook is at, and
    # plays it on from there.
    'book-chapters': 'tab:books open:1 page:chapters',
    # Ratings & Reviews: A Study in Scarlet's, then its Hardcover reviews over the page (a spoiler folded, a long one cut
    # at six lines, Hardcover | Goodreads in the bar), the Goodreads reviews the server keeps (a spoiler folded too), and
    # Othello's, which has none yet and no picker.
    'book-ratings': 'tab:books open:1 page:ratings',
    'book-ratings-reviews': 'tab:books open:1 reviews:1',
    'book-ratings-reviews-goodreads': 'tab:books open:1 reviews:goodreads',
    'book-ratings-reviews-none': 'tab:books open:8 reviews:1',
    'book-read-along': 'tab:books open:1 readalong:1',
    # KOReader sync, with MEDIA_MANAGER_STAND_IN_PARTS=+koreaderSync: A Study in Scarlet's page with where the Kindle read
    # to and Listen from there, its chapters marked, the book opened at the Kindle's place with Go Back, and Settings'
    # section with its books.
    'koreader-book': 'tab:books open:1',
    'koreader-book-chapters': 'tab:books open:1 page:chapters',
    'koreader-reader': 'tab:books open:1 read:1',
    'koreader-settings': 'tab:home settings:books scroll:koreader',
    'koreader-settings-places': 'tab:home settings:bookPlaces',
    # Discover inside Books: search, Your Requests, Trending, Next in Your Series, Top Lists and Browse (on the iPad the
    # month's trending book first); a book to get (a sheet on the phone, pushed on the iPad) with Hardcover's and
    # Goodreads' scores, its Goodreads reviews over it, its Get waiting with Undo ("ask:1" holds it a minute, so nothing
    # is sent), Choose a Copy's list and a copy picked and sent to the stand-in, a top list and a genre.
    'books-search': 'tab:books books:library search:doyle',
    'books-discover': 'tab:books books:discover',
    'books-discover-lower': 'tab:books books:discover scroll:next',
    'books-discover-search': 'tab:books books:discover search:doyle',
    # A book that failed, pressed: why, Try Again and Remove.
    'book-failed': 'tab:books books:discover failed:Twelfth',
    'book-to-get': 'tab:books books:discover book:446681',
    'book-to-get-reviews': 'tab:books books:discover book:446681 reviews:goodreads',
    'book-to-get-undo': 'tab:books books:discover book:446681 get:ebook ask:1',
    'book-copies': 'tab:books books:discover book:446681 copies:1',
    'book-copies-sent': 'tab:books books:discover book:446681 copies:1 pick:1',
    'book-list': 'tab:books books:discover list:hugo',
    'book-genre': 'tab:books books:discover genre:Fantasy',
    # Add Hardcover Token…'s sheet, and one Hardcover turned down. With MEDIA_MANAGER_FIXTURE=new and
    # MEDIA_MANAGER_STAND_IN_PARTS=books,vpn,smallerCopies (no Hardcover token, no Shelfmark), "books-discover" is
    # Nothing to Discover Yet, and "settings-books" has the token to add.
    'books-token': 'tab:books books:discover hardcover:add',
    'books-token-wrong': 'tab:books books:discover hardcover:wrong',
    # Settings, and each of its pages. "-offline" ones are taken with the front door
    # stopped, so the server doesn't answer.
    'settings': 'tab:home settings:root',
    'settings-offline': 'tab:home settings:root',
    'settings-server': 'tab:home settings:server',
    # After 30 Days picked for finished downloads: it asks first, with how many it clears now.
    'settings-server-clear': 'tab:home settings:server clear:30',
    # Download Quality: 4K for movies and 1080p for shows; =new both 1080p (setup's own), =trouble movies Custom (a
    # server's own "Any") and shows unread. Then each kind's page: movies 4K, Balanced, Prefer Dolby Vision; shows 1080p,
    # Smaller, Either; =new 1080p, Balanced, Either, no Remux; =trouble movies Custom, without a Remux row.
    'settings-server-quality': 'tab:home settings:server scroll:quality',
    'settings-movie-quality': 'tab:home settings:movieQuality',
    'settings-movie-quality-end': 'tab:home settings:movieQuality scroll:end',
    'settings-show-quality': 'tab:home settings:showQuality',
    'settings-services': 'tab:home settings:services',
    'settings-services-end': 'tab:home settings:services scroll:end',     # The indexers: failing, or through the VPN.
    # Check a Site, on a site Prowlarr has and on one to type (=trouble finds the first blocked by name).
    'check-site': 'tab:home settings:services check:TV+Tracker',
    'check-site-type': 'tab:home settings:services check:',
    'settings-devices': 'tab:home settings:devices',
    'settings-playback': 'tab:home settings:playback',
    # Two shows' audio and subtitles remembered (PREFERENCES), named from the library.
    'settings-remembered': 'tab:home settings:remembered',
    'settings-books': 'tab:home settings:books',
    'settings-typeface': 'tab:home settings:typeface',
    'settings-discover': 'tab:home settings:discover',
    # "notify:" stands in for iOS's answer, whose question would otherwise cover the page.
    'settings-notifications': 'tab:home settings:notifications notify:allowed',
    'settings-notifications-denied': 'tab:home settings:notifications notify:denied',
    # About Prism, last in Settings: the privacy policy, support and the credits, TMDB's with its logo and notice.
    'settings-about': 'tab:home settings:about',
    'requests': 'tab:requests',
    'requests-lines': 'tab:requests scroll:asked',     # Your Requests, each with what became of it.
    'discover-rows': 'tab:requests scroll:trending',
    'discover-coming': 'tab:requests scroll:coming',
    'discover-ask': 'tab:requests ask:1',
    'discover-sheet': 'tab:requests choose:1',
    'discover-sheet-end': 'tab:requests choose:1 sheet:end',
    'request-stay': 'tab:requests choose:1 send:stay',     # Asked for, and still open.
    'request-sheet-end': 'tab:requests search:dune open:2 sheet:end',
    'discover-lists': 'tab:requests scroll:charts',
    'discover-lists-letterboxd': 'tab:requests scroll:charts shelf:letterboxd',
    'discover-lists-tomatoes': 'tab:requests scroll:charts shelf:rottenTomatoes',
    'discover-services': 'tab:requests scroll:services',
    'discover-browse': 'tab:requests scroll:genres',
    'discover-browse-end': 'tab:requests scroll:end',
    'explore': 'tab:requests explore:top',
    'explore-popular': 'tab:requests explore:popular',
    'chart': 'tab:requests chart:imdb',
    'chart-tomatoes': 'tab:requests chart:rottenTomatoes',
    # 12 Angry Men asked for from its sheet (closed again), then with its + (Undo still showing): Requested on its row
    # both ways.
    'chart-asked-sheet': 'tab:requests chart:rottenTomatoes row:11 send:sheet',
    'chart-asked-plus': 'tab:requests chart:rottenTomatoes row:11 send:plus',
    'search': 'tab:requests search:dune',
    'search-owned': 'tab:requests search:the',     # The library's own first.
    'search-person': 'tab:requests search:hanks',
    'request-sheet': 'tab:requests search:dune open:2',
    'request-detail': 'tab:requests select:1',
    # Choose a Copy from City Lights' Why It Isn't Here Yet: its copies, what turned each down, Allow Once; two rules
    # switched on; a copy turned down asking first.
    'request-copies': 'tab:requests select:1 bypass:open',
    'request-copies-allow': 'tab:requests select:1 bypass:allow',
    'request-copies-confirm': 'tab:requests select:1 bypass:confirm',
    'player': 'tab:movies play:movie at:60 subtitles:eng',
    'player-paused': 'tab:movies play:movie at:60 subtitles:eng paused:1',
    'skip-intro': 'tab:shows play:episode at:14',
    'up-next': 'tab:shows play:episode at:562',
    # Play Next Episode off: the card waits for Play, without counting down. Skip Intros on: past the intro by itself,
    # two seconds in (the intro is 10 to 40), so its notice is still on show.
    'up-next-waits': 'tab:shows play:episode at:562',
    'skipped-intro': 'tab:shows play:episode at:8',
    # Battleship Potemkin, its file's default an English dub, in Hindi with English subtitles; an episode of Twin Peaks, its
    # file's default a Portuguese dub, in English with none. The picture names the audio playing.
    'player-original-audio': 'tab:movies play:movie:643 at:60',
    'player-dual-audio': 'tab:shows play:episode:' + hashlib.md5(b'910015:1:1').hexdigest() + ' at:60',
    'now-playing': 'tab:books play:book',
    'mini-player': 'tab:books play:mini',
    'reader': 'tab:books open:1 read:1',
    'reader-look': 'tab:books open:1 read:1 appearance:1',
    # A tap on the page: the controls over it, and the menu's Contents.
    'reader-controls': 'tab:books open:1 read:1 controls:1',
    'reader-contents': 'tab:books open:1 read:1 contents:1',
    # The audiobook under the text: a tap on a sentence moves it there, so Close stays above and the menu beside its
    # controls; then with the rest of the controls over the page.
    'listen-along': 'tab:books open:1 read:1 listen:1',
    'listen-along-controls': 'tab:books open:1 read:1 listen:1 controls:1',
    # Pages: Scrolling View as before them, and three pages on.
    'reader-scrolling': 'tab:books open:1 read:1 scrolls:1',
    'reader-page-3': 'tab:books open:1 read:1 page:3',
    # A download's page, from its row: one going, its files and limits further down, and its foot; one waiting for peers
    # that nobody has whole; one that failed to import. Pushed on the phone, a sheet on the iPad.
    'download-page': 'tab:downloads details:2',
    'download-page-files': 'tab:downloads details:2 scroll:files',
    'download-page-end': 'tab:downloads details:2 scroll:end',
    'download-page-waiting': 'tab:downloads details:5',
    'download-page-failed': 'tab:downloads details:1',
    'download-page-lesser': 'tab:downloads details:3',     # A small 1080p copy, as nothing better was shared.
    # Last, since what they download stays for the rest of the run.
    'downloads': 'tab:home download:2 section:downloaded',
    'downloads-list': 'tab:downloads download:2',
    'downloads-list-phone': 'tab:downloads download:2 section:device',
    # The history: on the phone, when each finished; on the iPad, the finished downloads as a list with columns.
    'downloads-history': 'tab:downloads section:history finished:show',
    # The original of The Gold Rush comes slowly, sent as it is, with a smaller copy of Sherlock Jr. waiting after it.
    'downloads-list-original': 'tab:downloads download:962@0,992@1440 section:device',
    'downloaded-movie': 'tab:movies open:1',
    # The General's page while it comes, slowly, after Metropolis.
    'movie-coming': 'tab:movies download:19@0,961@0 notice:movie:961 after:3',
    'player-downloaded': 'tab:home play:kept at:60 subtitles:eng',
    # The room the downloads take, by kind.
    'settings-downloads': 'tab:home download:2 settings:downloads',
    # The first download watched, then Remove Watched set to Right Away: it asks first, with how many go now.
    'settings-remove-watched': 'tab:home download:1 settings:downloads remove:now',
}
# Only on the iPad, whose tabs are the Mac's: the server button's popover, the search tab, Explore narrowed, a
# person's page and the pages held sideways. A name ending in "-landscape" is photographed with the iPad held
# sideways, after the rest: ios/Turn, a UI test, turns the simulator, as simctl can't.
PAD = {
    'popover': 'tab:home popover:1',
    'sidebar': 'tab:home sidebar:1',     # iPadOS's own, which the button at the left of the tabs opens.
    'search-everything': 'tab:search search:dune',
    'search-everything-owned': 'tab:search search:the',     # The library's own first.
    'home-landscape': 'tab:home',
    'sidebar-landscape': 'tab:books sidebar:1',
    'popover-landscape': 'tab:home popover:1',
    'search-everything-landscape': 'tab:search search:dune',
    'movies-landscape': 'tab:movies',
    'tv-landscape': 'tab:shows',
    'movie-landscape': 'tab:movies open:1',
    'show-landscape': 'tab:shows open:1',
    'discover-landscape': 'tab:discover',
    'request-landscape': 'tab:discover choose:1',     # A title's page to ask for it, pushed as on the Mac.
    'request-seasons-landscape': 'tab:search search:dune open:2',     # A show's seasons to tick.
    'explore-filters': 'tab:discover explore:popular filters:set',
    'explore-landscape': 'tab:discover explore:popular',
    'chart-landscape': 'tab:discover chart:imdb',
    'person': 'tab:search search:hanks person:1',
    'person-landscape': 'tab:search search:hanks person:1',
    'books-landscape': 'tab:books',
    'book-landscape': 'tab:books open:1',
    'book-chapters-landscape': 'tab:books open:1 page:chapters',
    'books-discover-landscape': 'tab:books books:discover',
    'book-to-get-landscape': 'tab:books books:discover book:446681',
    # The reader held sideways: two pages side by side.
    'reader-landscape': 'tab:books open:1 read:1',
    'reader-page-3-landscape': 'tab:books open:1 read:1 page:3',
    'reader-controls-landscape': 'tab:books open:1 read:1 controls:1',
    'listen-along-landscape': 'tab:books open:1 read:1 listen:1',
    'downloads-finished': 'tab:downloads finished:show section:finished',
    'downloads-finished-landscape': 'tab:downloads finished:show section:finished',
    # Last, as on the phone: what they download stays.
    'downloads-list-landscape': 'tab:downloads download:2',
}
# Always dark, so photographed once.
if 'koreaderSync' not in os.environ.get('MEDIA_MANAGER_STAND_IN_PARTS', ''):     # Without it they'd show none of it.
    SHOTS = {name: words for name, words in SHOTS.items() if not name.startswith('koreader-')}
DARK = {'player', 'player-paused', 'skip-intro', 'up-next', 'up-next-waits', 'skipped-intro', 'now-playing', 'player-downloaded',
        'player-original-audio', 'player-dual-audio'}
# iOS draws a stream's subtitles some seconds after it starts: none 9 seconds after launch, there by 13 (Dec 7, 2026).
SUBTITLED = {'player', 'player-original-audio', 'player-dual-audio'}

# Saved preferences set on the stand-in for one state, and put back after it.
PREFERENCES = {
    'settings-remembered': {'tracks': {'910012': {'audio': 'hin', 'subtitles': 'eng'}, '910014': {'audio': 'fre', 'subtitles': 'off'}}},
    # Two services the person has, Sepia in Charter, a book's speed, and the latest season first.
    'settings-books': {'readerTheme': 'sepia', 'readerTypeface': 'Charter', 'bookSpeed': 1.25},
    'settings-typeface': {'readerTypeface': 'Charter'},
    'settings-discover': {'services': [8, 9], 'showSeasons': 'latest'},
    'up-next-waits': {'playNextEpisode': False},
    'skipped-intro': {'skipIntros': True},
}
UNSET = {'tracks': {'910012': None, '910014': None}, 'playNextEpisode': True, 'skipIntros': False, 'readerTheme': 'automatic',
         'readerTypeface': 'Original', 'readerPageTurn': 'slide', 'bookSpeed': 1, 'services': [], 'showSeasons': 'all'}


def simctl(*arguments, env=None, check=True):
    return subprocess.run(['xcrun', 'simctl', *arguments], capture_output=True, text=True, env=env, check=check).stdout


def simulator(device):
    """The simulator kept for these pictures, made from the device type the first time, and booted."""
    name = f'Media Manager {device}'
    for line in simctl('list', 'devices', 'available').splitlines():
        if line.strip().startswith(name + ' ('):
            udid = line.split('(')[-2].split(')')[0]
            break
    else:
        udid = simctl('create', name, device).strip()
    simctl('shutdown', udid, check=False)     # Clears anything a past run left on screen.
    simctl('boot', udid, check=False)
    simctl('bootstatus', udid, '-b')
    simctl('status_bar', udid, 'override', '--time', '9:41', '--batteryState', 'charged', '--batteryLevel', '100',
           '--cellularBars', '4', '--wifiBars', '3')
    return udid


def front_door(home=None, log=None, home_network=False):
    """The stand-in front door, and the folder its HLS is made in served over http; returns both, to stop. `home` keeps
    the front door's state (its downloads, saves/) from one start to the next; `log` takes what it logs. With
    `home_network`, it opens its door for TVs on the home network too (HOME_NETWORK, and its streams on the port after),
    which the TV apps connect to, as they connect to a server."""
    for port in (PORT, STREAM, PUBLIC) + ((HOME_NETWORK, HOME_NETWORK + 1) if home_network else ()):
        try:
            urllib.request.urlopen(f'http://127.0.0.1:{port}/', timeout=2)
        except urllib.error.HTTPError:
            pass
        except OSError:
            continue
        sys.exit(f'Something already answers on 127.0.0.1:{port}. Stop it first.')
    STAND_IN_STATE.unlink(missing_ok=True)     # So a run with other MEDIA_MANAGER_STAND_IN_ words doesn't read the last one's.
    # And the preferences saved beside it (a book's speed, Skip Intros), which another run's walk may have changed.
    STAND_IN_STATE.with_name(STAND_IN_STATE.stem + '-preferences.json').unlink(missing_ok=True)
    STAND_IN_STATE.with_name(STAND_IN_STATE.stem + '-hardcover').unlink(missing_ok=True)     # A token a walk added.
    stand_in_mode(None)     # A mode a TV's pictures left, should that run have stopped part way.
    env = dict({'MEDIA_MANAGER_FIXTURE': 'busy'} | dict(os.environ), PATH='/opt/homebrew/bin:' + os.environ.get('PATH', ''),
               MEDIA_MANAGER_FIXTURE_HLS=str(STREAM), MEDIA_MANAGER_STAND_IN_NEARBY='1',
               MEDIA_MANAGER_FIXTURE_STATE=str(STAND_IN_STATE), **({'MEDIA_MANAGER_HOME': str(home)} if home else {}))
    hls = Path(tempfile.gettempdir()) / 'media-manager-fixture-media/hls'
    hls.mkdir(parents=True, exist_ok=True)
    quiet = dict(env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    servers = [subprocess.Popen(['/opt/homebrew/bin/python3', ROOT / 'server/frontdoor.py', '--stand-in',
                                 ROOT / 'tests/fixture/stand-in.py', '--port', str(PORT), '--public-port', str(PUBLIC),
                                 '--public-url', 'https://prism.example.test:8443']
                                + (['--lan-port', str(HOME_NETWORK)] if home_network else []),
                                **(quiet | ({'stderr': log} if log else {}))),
               subprocess.Popen(['/opt/homebrew/bin/python3', ROOT / 'tests/fixture/files.py', str(STREAM), hls], **quiet)]
    time.sleep(1)
    return servers


def stand_in_mode(mode):
    """The stand-in answers as `mode` (tests/fixture/stand-in.py) from its next call, or as it started with None."""
    path = STAND_IN_STATE.with_name(STAND_IN_STATE.stem + '-mode')
    if mode:
        path.write_text(mode)
    else:
        path.unlink(missing_ok=True)


SERVERS = []     # The front door and the HLS server, while they run.


def photograph(udid, path, look, words, wait):
    if '-offline' in path.stem:
        return offline(udid, path, look, words, wait)
    simctl('ui', udid, 'appearance', look)
    # The reader opens where it was left, and "page:" moves that on: each starts at A Study in Scarlet's beginning.
    if 'read:' in words:
        simctl('terminate', udid, BUNDLE, check=False)
        prefs = simctl('get_app_container', udid, BUNDLE, 'data').strip() + f'/Library/Preferences/{BUNDLE}'
        simctl('spawn', udid, 'defaults', 'delete', prefs, 'readerPlace.6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01', check=False)
    if 'send:' in words:     # The last shot's app goes first, so it can't ask again once the stand-in forgets.
        simctl('terminate', udid, BUNDLE, check=False)
        forget_requests()
    env = dict(os.environ, SIMCTL_CHILD_MEDIA_MANAGER_STATE=words or '')
    preferences = PREFERENCES.get(path.stem.removesuffix('-light').removesuffix('-dark'))
    if preferences:
        call('setPreferences', changes=preferences)
    simctl('launch', '--terminate-running-process', udid, BUNDLE, env=env)
    time.sleep(wait)
    simctl('io', udid, 'screenshot', '--type=png', str(path))
    if preferences:
        call('setPreferences', changes={key: UNSET[key] for key in preferences})
    shrink(path)
    print(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path)


def forget_requests():
    """Each "send:" shot asks for its movie afresh: one an earlier shot asked for would be "Already requested", with no
    Request to press."""
    try:
        kept = json.loads(STAND_IN_STATE.read_text())
    except (OSError, ValueError):
        return
    if kept.pop('requested', None) is not None:
        STAND_IN_STATE.write_text(json.dumps(kept))


def offline(udid, path, look, words, wait):
    """As photograph, with the front door stopped (not ended), so the phone's calls go unanswered as with the server
    asleep: its ping gives up after 4 seconds and the app says it's offline."""
    SERVERS[0].send_signal(signal.SIGSTOP)
    try:
        simctl('ui', udid, 'appearance', look)
        env = dict(os.environ, SIMCTL_CHILD_MEDIA_MANAGER_STATE=words or '')
        simctl('launch', '--terminate-running-process', udid, BUNDLE, env=env)
        time.sleep(wait + 6)
        simctl('io', udid, 'screenshot', '--type=png', str(path))
    finally:
        SERVERS[0].send_signal(signal.SIGCONT)
    shrink(path)
    print(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path)


def answered(udid, path, look, answer):
    """Connect, then the request allowed or denied on "another device", through the stand-in's own allow or deny."""
    simctl('ui', udid, 'appearance', look)
    simctl('launch', '--terminate-running-process', udid, BUNDLE,
           env=dict(os.environ, SIMCTL_CHILD_MEDIA_MANAGER_STATE=f'connect:{SERVER} join:1'))
    time.sleep(6)
    answer_all(answer)
    time.sleep(4)
    simctl('io', udid, 'screenshot', '--type=png', str(path))
    shrink(path)
    print(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path)


def shrink(path):
    """At most TALLEST pixels high, small enough to send."""
    height = int(subprocess.run(['sips', '-g', 'pixelHeight', path], capture_output=True, text=True).stdout.split()[-1])
    if height > TALLEST:
        subprocess.run(['sips', '--resampleHeight', str(TALLEST), path], capture_output=True, check=True)


def call(action, **fields):
    """The stand-in's helper, through its front door, which takes any key."""
    request = urllib.request.Request(f'{SERVER}/call', data=json.dumps({'action': action, **fields}).encode(), method='POST',
                                     headers={'Authorization': 'Bearer stand-in'})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.loads(response.read())['data']


def answer_all(answer):
    """Allows or denies every request waiting, as another device would."""
    for request in call('joining')['joining']:
        call(answer, id=request['id'])


def photograph_all(udid, folder, shots):
    """Each state on one simulator: before it connects first, then connected to the stand-in."""
    simctl('uninstall', udid, BUNDLE, check=False)     # Nothing downloaded or chosen on a past run.
    # On each device the first download comes at once and the second slowly, so the pictures show one of each.
    (Path(tempfile.gettempdir()) / 'media-manager-phone-screens-saves.txt').unlink(missing_ok=True)
    (Path(tempfile.gettempdir()) / 'media-manager-phone-screens-joining.json').unlink(missing_ok=True)
    (Path(tempfile.gettempdir()) / 'media-manager-phone-screens-preferences.json').unlink(missing_ok=True)
    simctl('install', udid, str(APP))
    folder.mkdir(parents=True, exist_ok=True)
    simctl('terminate', udid, BUNDLE, check=False)
    simctl('keychain', udid, 'reset')
    for name, words in shots.items():
        if name in UNPAIRED:
            for look in ('light', 'dark'):
                if name == 'denied':
                    answered(udid, folder / f'{name}-{look}.png', look, 'deny')
                    continue
                # Connect's wall waits for twelve posters from TMDB.
                photograph(udid, folder / f'{name}-{look}.png', look, words, 7 if 'tailscale' in words or 'connect' not in words else 12)
    answer_all('deny')
    if 'welcome' in shots:
        # The key comes to the phone and Welcome follows.
        answered(udid, folder / 'welcome-light.png', 'light', 'allow')
    photograph(udid, folder / 'paired.png', 'light', f'pair:{SERVER}', 5)
    if 'welcome' in shots:
        photograph(udid, folder / 'welcome-dark.png', 'dark', shots['welcome'], 5)
    for name, door in (('allow-sheet', SERVER), ('allow-sheet-public', f'http://127.0.0.1:{PUBLIC}'),
                       ('allow-sheet-home', f'https://127.0.0.1:{HOME_NETWORK}')):
        if name not in shots:
            continue
        joined = urllib.request.Request(f'{door}/join', method='POST', headers={'X-Forwarded-For': '100.64.0.9'},
                                        data=json.dumps({'name': 'Alex’s iPad', 'model': 'iPad', 'kind': 'ipad'}).encode())
        # The home network's door shows the server's own certificate, which the phone pins and this doesn't check.
        urllib.request.urlopen(joined, timeout=30, context=ssl._create_unverified_context()).close()
        for look in ('light', 'dark'):
            photograph(udid, folder / f'{name}-{look}.png', look, shots[name], 20)
        answer_all('deny')
    shots = {name: state for name, state in shots.items()
             if name not in UNPAIRED and name not in ('welcome', 'allow-sheet', 'allow-sheet-public', 'allow-sheet-home')}
    upright = {name: state for name, state in shots.items() if not name.endswith('-landscape')}
    sideways = {name: state for name, state in shots.items() if name.endswith('-landscape')}
    photograph_states(udid, folder, upright)
    if sideways:
        if turn(udid, 'Landscape'):
            photograph_states(udid, folder, sideways)
        turn(udid, 'Portrait')


def turn(udid, orientation):
    """Holds the simulator as named, through ios/Turn's UI test. Says whether it turned."""
    done = subprocess.run(['xcodebuild', '-project', ROOT / 'ios/MediaManager.xcodeproj', '-scheme', 'Turn',
                           '-derivedDataPath', ROOT / 'ios/build/Turn', '-destination', f'id={udid}', 'test',
                           f'-only-testing:Turn/Turn/test{orientation}', '-quiet'], capture_output=True, text=True)
    if done.returncode != 0:
        print(f'Couldn’t turn the simulator to {orientation}:', (done.stdout + done.stderr).strip()[-600:])
    return done.returncode == 0


def photograph_states(udid, folder, shots):
    for name, state in shots.items():
        if name in DARK:
            photograph(udid, folder / f'{name}.png', 'dark', state, 15 if name in SUBTITLED else 9)
            continue
        for look in ('light', 'dark'):
            # "send:sheet" opens a sheet or page, waits for Request's answer and closes it again.
            # The reader takes 5 to 10 s to show its first page in a simulator (as much on main), and "page:" turns after.
            wait = 20 if 'read:' in state else 11 if 'send:' in state else 9 if any(w in state for w in ('play:', 'pick:')) else 7
            photograph(udid, folder / f'{name}-{look}.png', look, state, wait)


def main():
    wanted = sys.argv[1:]
    devices = [key for key in DEVICES if key in wanted] or list(DEVICES)
    words = [word for word in wanted if word not in DEVICES]
    chosen = lambda states: {name: state for name, state in states.items() if not words or any(word in name for word in words)}
    if not APP.exists():
        sys.exit('Build first: ios/build.sh sim')
    # ssh dropping hangs up on this script: exit through the finally blocks, so no simulator is left booted.
    for one in (signal.SIGHUP, signal.SIGTERM):
        signal.signal(one, lambda *_: sys.exit(1))
    servers = front_door(home_network=True)
    SERVERS[:] = servers
    try:
        for key in devices:
            udid = simulator(DEVICES[key])
            try:
                photograph_all(udid, OUT / key, chosen(UNPAIRED | SHOTS | PAD) if key == 'ipad' else chosen(UNPAIRED | SHOTS))
            finally:
                simctl('shutdown', udid, check=False)     # Four booted at once leave this Mac too little memory.
    finally:
        for server in servers:
            server.terminate()


if __name__ == '__main__':
    main()
