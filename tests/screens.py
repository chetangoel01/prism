#!/usr/bin/env python3
"""Photographs the window in each state, on the stand-in for the server, into results/screens/.

    tests/screens.py            every state
    tests/screens.py requests   states whose name contains "requests"

Nothing real changes. Look at the pictures: this is the check for everything verify.py cannot see.
The display has to be awake. Hover states are not covered; a state with "click:" clicks buttons (see Preview.swift).
Pictures are taken at 1280x800 points unless a state gives a size, and "frame:" sizes the reader's or player's window.
A state with "connect:" runs the front door on the stand-in at that address ("connect:none" for no server found), and
"allow:ask" has the stand-in's iPad ask to connect (see stand-in.py). "parts:" lists the optional parts the stand-in
has, comma-separated ("parts:none" for none), for a server without Books or the VPN, and "vpn-sites:" the search sites
that go through the VPN ("vpn-sites:TV+Tracker").
"""
import contextlib
import hashlib
import json
import os
import plistlib
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
APP = Path(os.environ.get('MEDIA_MANAGER_APP', ROOT / 'build/Prism.app')) / 'Contents/MacOS/MediaManager'
OUT = Path(os.environ.get('MEDIA_MANAGER_SHOTS', ROOT / 'results/screens'))
BUNDLE = plistlib.loads((APP.parents[1] / 'Info.plist').read_bytes())['CFBundleIdentifier']

# Every optional part but the media selector, as a new server has them.
NO_SELECTOR = 'books,bookDownloads,vpn,readAlong,smallerCopies,hardcover'

# name: (fixture, screen, state, appearance). "Both" takes the name in dark and name-light in light. The fixture
# "real" asks the server itself instead of the stand-in: only for states that change nothing.
SHOTS = {
    # Direction C: the tabs, the server capsule and its popover, Server Details, Settings and Home.
    'home': ('busy', 'Home', '', 'Both'),
    'home-narrow': ('busy', 'Home', 'size:940x600', 'Both'),
    'home-end': ('busy', 'Home', 'scroll:end', 'Both'),
    # Home's search: the library's movies, shows and books as the person types, then Discover's once they press Return.
    'home-search': ('busy', 'Home', 'search:dune', 'Both'),
    'home-search-narrow': ('busy', 'Home', 'size:940x600 search:dune', 'Both'),
    'home-search-nothing': ('busy', 'Home', 'search:zzzz', 'Light'),
    'home-search-real': ('real', 'Home', 'search:dune', 'Both'),
    'home-search-smallest': ('busy', 'Home', 'size:900x600 search:dune', 'Light'),
    'home-typed': ('busy', 'Home', 'typed:dune', 'Both'),
    'home-typed-nothing': ('busy', 'Home', 'typed:zzzz', 'Light'),
    'page-search-narrow': ('busy', 'Movies', 'size:940x600 page:movie search:dune', 'Both'),
    'page-search-smallest': ('busy', 'Movies', 'size:900x600 page:movie search:dune', 'Light'),
    'home-idle': ('idle', 'Home', '', 'Both'),
    # Metropolis, downloaded a moment ago: Jellyfin is still adding it, so it is Getting Ready where Play was.
    'home-adding': ('adding', 'Home', '', 'Both'),
    'movie-page-adding': ('adding', 'Movies', 'page:movie:65', 'Both'),
    'home-trouble': ('trouble', 'Home', '', 'Both'),
    'home-warning': ('warning', 'Home', '', 'Both'),
    'home-offline': ('offline', 'Home', '', 'Both'),
    'home-empty': ('empty', 'Home', '', 'Both'),
    # A server just set up: no movie or show yet, so Home says so in the middle of the window, with Go to Discover; then
    # with its first request being looked for, which Downloading Now shows under the same words.
    'home-new': ('new', 'Home', '', 'Both'),
    'home-first': ('first', 'Home', '', 'Both'),
    # The rest of a new server: Books with no way to get a book yet, Downloads with nothing on it, the popover's VPN
    # (Connected, from a tunnel that says nothing of where it comes out), and Settings' finish choice, which turns off
    # Radarr's and Sonarr's Remove Completed.
    'books-new': ('new', 'Books', 'parts:books,vpn,smallerCopies', 'Both'),
    'downloads-new': ('new', 'Downloads', '', 'Both'),
    'popover-new': ('new', 'Home', 'popover:1', 'Both'),
    'settings-new': ('new', 'Home', 'window:settings settings:downloads', 'Both'),
    # Books' Discover with no Hardcover token: what fills it and Add Hardcover Token…, its sheet, one Hardcover turned
    # down, and Settings › Books, where it can be added or replaced.
    'books-discover-new': ('new', 'Books', 'books:discover parts:books,vpn,smallerCopies', 'Both'),
    'books-token-new': ('new', 'Books', 'books:discover hardcover:add parts:books,vpn,smallerCopies', 'Both'),
    'books-token-wrong': ('new', 'Books', 'books:discover hardcover:wrong parts:books,vpn,smallerCopies', 'Light'),
    'settings-books-new': ('new', 'Home', 'window:settings settings:books parts:books,vpn,smallerCopies', 'Both'),
    # A server set up for some kinds of media only ("media:", as setup's answers name them): for books alone, the tabs
    # are Home, Books and Downloads, and Home and Downloads point to Books; for movies alone, no TV Shows tab, and Home
    # says No Movies Yet. Settings has no Discover page without movies or shows.
    'home-books-only': ('new', 'Home', 'media:books', 'Both'),
    'home-books-only-busy': ('busy', 'Home', 'media:books', 'Both'),
    'downloads-books-only': ('new', 'Downloads', 'media:books', 'Light'),
    'settings-books-only': ('new', 'Home', 'window:settings settings:books media:books', 'Light'),
    'home-movies-only': ('new', 'Home', 'media:movies', 'Both'),
    'discover-movies-only': ('busy', 'Discover', 'media:movies', 'Light'),
    'home-real': ('real', 'Home', '', 'Both'),
    'home-real-narrow': ('real', 'Home', 'size:940x600', 'Both'),
    'home-real-end': ('real', 'Home', 'scroll:end', 'Both'),
    # Movies and TV Shows: the page's title with a filter and an order beside it, and a wall of posters.
    'movies': ('busy', 'Movies', '', 'Both'),
    'movies-narrow': ('busy', 'Movies', 'size:940x600', 'Both'),
    'movies-in-progress': ('busy', 'Movies', 'filter:inProgress', 'Both'),
    'movies-genre': ('busy', 'Movies', 'filter:Romance sort:title', 'Light'),
    'movies-search-nothing': ('busy', 'Movies', 'search:zzzz', 'Light'),
    'movies-offline': ('offline', 'Movies', '', 'Both'),
    # Radarr and Sonarr not answering: what they last listed, still there to play, and a line that says so.
    'movies-down': ('down', 'Movies', '', 'Both'),
    # A server of another age: the newest movie comes in a way the app can't read and is left out, then every one does, then
    # the only show, which leaves the movies as they are.
    'movies-odd': ('odd', 'Movies', '', 'Light'),
    'movies-apart': ('apart', 'Movies', '', 'Both'),
    'movies-alone': ('alone', 'Movies', '', 'Light'),
    'movies-real': ('real', 'Movies', '', 'Both'),
    # The person's own videos, which Radarr doesn't know, under the movies.
    'movies-home-videos': ('busy', 'Movies', 'size:1280x1400', 'Both'),
    'movies-home-videos-search': ('busy', 'Movies', 'search:beach', 'Light'),
    'shows': ('busy', 'TV Shows', '', 'Both'),
    'shows-empty': ('idle', 'TV Shows', '', 'Light'),
    'shows-down': ('down', 'TV Shows', '', 'Dark'),
    'shows-real': ('real', 'TV Shows', '', 'Both'),
    # A title's own page, pushed over the screen it was opened from: The General, part way through.
    'movie-page': ('busy', 'Movies', 'page:movie:68', 'Both'),
    'movie-page-narrow': ('busy', 'Movies', 'size:940x600 page:movie:68', 'Both'),
    'movie-page-end': ('busy', 'Movies', 'page:movie:68 scroll:end', 'Both'),
    'movie-page-on-this-mac': ('busy', 'Movies', 'download:movie:19 page:movie:65', 'Both'),
    # The General on its way to this Mac, slowly, after Metropolis: its ring beside "…".
    'movie-page-coming': ('busy', 'Movies', 'download:movie:19,movie:961 page:movie:68', 'Both'),
    'movie-page-delete': ('busy', 'Movies', 'page:movie:68 delete:ask', 'Dark'),
    'movie-page-deleted': ('busy', 'Movies', 'page:movie:68 delete:yes', 'Light'),
    'movie-page-real': ('real', 'Movies', 'page:movie', 'Both'),
    # Slow Horses, its first two episodes watched and the third started; The Simpsons, many seasons.
    'show-page': ('busy', 'TV Shows', 'page:show:11', 'Both'),
    'show-page-narrow': ('busy', 'TV Shows', 'size:940x600 page:show:11', 'Both'),
    'show-page-end': ('busy', 'TV Shows', 'page:show:11 scroll:end', 'Both'),
    'show-page-seasons': ('busy', 'TV Shows', 'page:show:12', 'Dark'),
    'show-page-real': ('real', 'TV Shows', 'page:show', 'Both'),
    # An episode's own page, opened from Show Details in its menu on the show's: Slow Horses' second, with all the
    # server says of it, and its foot; The West Wing's third, a 720p copy, which says why; one of its second season, of
    # which the server knows little.
    'episode-page': ('busy', 'TV Shows', 'page:show:11 episode:2', 'Both'),
    'episode-page-end': ('busy', 'TV Shows', 'page:show:11 episode:2 scroll:end', 'Both'),
    'episode-page-lesser': ('busy', 'TV Shows', 'page:show:14 episode:3', 'Dark'),
    'episode-page-plain': ('busy', 'TV Shows', 'page:show:14 season:2 episode:1', 'Light'),
    'episode-page-real': ('real', 'TV Shows', 'page:show episode:1', 'Both'),
    # A movie and part of a season that came as lesser copies, as nothing better was shared (the media selector's
    # settled.json), and a download that is one.
    'movie-page-lesser': ('busy', 'Movies', 'page:movie:62', 'Both'),
    'show-page-lesser': ('busy', 'TV Shows', 'page:show:14', 'Both'),
    'download-details-lesser': ('busy', 'Downloads', 'select:3', 'Both'),
    # Discover (picture 6): trending titles on the picture at the top, Your Requests on one line each, Trending with the
    # top lists and Explore beside its name. A title to ask for opens its own page, in a movie page's layout.
    'discover': ('busy', 'Discover', '', 'Both'),
    'discover-narrow': ('busy', 'Discover', 'size:940x600', 'Both'),
    'discover-real': ('real', 'Discover', '', 'Both'),
    'discover-real-narrow': ('real', 'Discover', 'size:940x600', 'Both'),
    'request-page': ('busy', 'Discover', 'choose:1', 'Both'),
    'request-page-narrow': ('busy', 'Discover', 'size:940x600 choose:1', 'Both'),
    'request-page-show': ('busy', 'Discover', 'search:dune open:2', 'Both'),
    'request-page-end': ('busy', 'Discover', 'search:dune open:2 scroll:end', 'Both'),
    # Asked for, and not taken: Try Again, with why.
    'request-page-failed': ('trouble', 'Discover', 'choose:1 send:stay', 'Both'),
    # City Lights, asked for and not yet found: the selector's reason under the picture, Delete… in the "…" menu.
    'request-page-asked': ('busy', 'Discover', 'select:1', 'Both'),
    'request-page-delete': ('busy', 'Discover', 'select:1 delete:ask', 'Dark'),
    'request-page-deleted': ('busy', 'Discover', 'select:1 delete:yes', 'Light'),
    # Choose a Copy for City Lights: every copy found and what turned it down, with Allow Once above; two rules ticked;
    # a copy that was turned down asks first.
    'request-copies': ('busy', 'Discover', 'size:1180x900 select:1 bypass:open', 'Both'),
    'request-copies-allow': ('busy', 'Discover', 'size:1180x900 select:1 bypass:allow', 'Light'),
    'request-copies-smallest': ('busy', 'Discover', 'size:900x572 select:1 bypass:open', 'Light'),
    'request-copies-confirm': ('busy', 'Discover', 'size:1180x900 select:1 bypass:confirm', 'Dark'),
    'request-page-real': ('real', 'Discover', 'choose:1', 'Both'),
    # From a movie page's More Like This, with Discover never opened.
    'request-page-from-library': ('busy', 'Movies', 'page:movie:68 more:1', 'Both'),
    'tabs-search': ('busy', 'Movies', 'click:type:lucy', 'Both'),
    # The tabs stay on a page pushed on the window's stack, with a back button beside the traffic lights.
    'pushed-explore': ('busy', 'Discover', 'explore:top', 'Both'),
    'pushed-explore-narrow': ('busy', 'Discover', 'size:940x600 explore:top', 'Both'),
    'pushed-explore-real': ('real', 'Discover', 'explore:top', 'Both'),
    'explore-filters': ('busy', 'Discover', 'explore:top filters:set', 'Both'),
    'explore-filters-smallest': ('busy', 'Discover', 'size:900x600 explore:top filters:set', 'Both'),
    'pushed-chart': ('busy', 'Discover', 'chart:imdb', 'Both'),
    'popover': ('busy', 'Home', 'popover:1', 'Both'),
    'popover-idle': ('idle', 'Home', 'popover:1', 'Both'),
    'popover-trouble': ('trouble', 'Home', 'popover:1', 'Both'),
    'popover-real': ('real', 'Home', 'popover:1', 'Both'),
    'server-details': ('busy', 'Home', 'window:server', 'Both'),
    'server-details-trouble': ('trouble', 'Home', 'window:server', 'Both'),
    'server-details-edited': ('busy', 'Home', 'window:server edit:1', 'Both'),
    'server-details-real': ('real', 'Home', 'window:server', 'Both'),
    'server-details-confirm': ('trouble', 'Home', 'window:server confirm:seerr', 'Both'),
    'server-details-restarting': ('busy', 'Home', 'window:server restarting:radarr', 'Both'),
    'server-details-down': ('down', 'Home', 'window:server', 'Both'),
    'server-details-offline': ('offline', 'Home', 'window:server', 'Both'),
    # A new server's gaps (no selector): Radarr missing a search site, port forwarding off; then Check a Site.
    'server-details-missing': ('trouble', 'Home', f'window:server parts:{NO_SELECTOR}', 'Both'),
    'server-details-check': ('trouble', 'Home', 'window:server check:TV+Tracker', 'Both'),
    'server-details-check-ok': ('busy', 'Home', 'window:server check:Movie+Tracker', 'Light'),
    'server-details-check-type': ('busy', 'Home', 'window:server check:', 'Light'),
    # TV Tracker through the VPN: Check a Site says so, with Stop Using the VPN, and its row in Server Details.
    'server-details-check-vpn': ('trouble', 'Home', 'window:server check:TV+Tracker vpn-sites:TV+Tracker', 'Both'),
    'server-details-indexers-vpn': ('trouble', 'Home', 'window:server scroll:end vpn-sites:TV+Tracker', 'Both'),
    'server-details-vpn-changing': ('changing', 'Home', 'window:server', 'Both'),
    # Settings' tabs: General, Playback (two shows' picks remembered, PREFERENCES), Downloads, Books (Sepia, Charter,
    # 1.25×), Discover (two services picked) and Devices.
    # About Prism (the app menu's): the privacy policy, support and the credits, TMDB's with its logo and notice.
    'about': ('busy', 'Home', 'window:about', 'Both'),
    'settings': ('busy', 'Home', 'window:settings', 'Both'),
    'settings-playback': ('busy', 'Home', 'window:settings settings:playback', 'Both'),
    'settings-downloads': ('busy', 'Home', 'window:settings settings:downloads', 'Both'),
    'settings-books': ('busy', 'Home', 'window:settings settings:books', 'Both'),
    'settings-discover': ('busy', 'Home', 'window:settings settings:discover', 'Both'),
    # Its services, from Seerr, which isn't answering: why, with Try Again.
    'settings-discover-down': ('down', 'Home', 'window:settings settings:discover', 'Both'),
    # After 30 Days picked: it asks first, with how many finished downloads it clears now.
    'settings-clear': ('busy', 'Home', 'window:settings settings:downloads clear:30', 'Both'),
    # Download Quality, at the top of Downloads, with Movies or TV Shows: movies 4K, Balanced, Prefer Dolby Vision; shows
    # 1080p, Smaller, Either. On a new server both 1080p, Balanced, Either, without Remux (setup's own), and in trouble
    # movies Custom (Radarr's own "Any", with remuxes) and shows unread, as Sonarr isn't answering.
    'settings-quality': ('busy', 'Home', 'window:settings settings:downloads', 'Both'),
    'settings-quality-shows': ('busy', 'Home', 'window:settings settings:downloads kind:shows', 'Both'),
    'settings-quality-new': ('new', 'Home', 'window:settings settings:downloads', 'Both'),
    'settings-quality-trouble': ('trouble', 'Home', 'window:settings settings:downloads', 'Both'),
    'settings-quality-trouble-shows': ('trouble', 'Home', 'window:settings settings:downloads kind:shows', 'Both'),
    # A movie downloaded and watched, then Remove watched set to Right away: it asks first, with how many go now.
    'settings-remove-watched': ('busy', 'Home', 'window:settings settings:downloads download:movie:19 remove:now', 'Both'),
    'settings-trouble': ('trouble', 'Home', 'window:settings settings:downloads edit:1', 'Both'),
    'settings-real': ('real', 'Home', 'window:settings settings:downloads', 'Both'),
    'settings-offline': ('offline', 'Home', 'window:settings settings:downloads', 'Both'),
    'settings-add-iphone': ('busy', 'Home', 'window:settings settings:devices pair:1', 'Both'),
    # Uninstall Prism…, from General: a made-up list of what goes and what stays, with the media's own switch, off; then
    # its first steps going. Against the stand-in it never runs.
    'settings-uninstall': ('busy', 'Home', 'window:settings uninstall:sheet', 'Both'),
    'settings-uninstalling': ('busy', 'Home', 'window:settings uninstall:running', 'Both'),
    # Onboarding. A Mac that has never reached a server finds the stand-in's front door and shows Connect, then its
    # number while it waits; Settings → Devices with an iPad asking to connect.
    'connect': ('busy', 'Home', 'connect:http://127.0.0.1:4178', 'Both'),
    'connect-waiting': ('busy', 'Home', 'connect:http://127.0.0.1:4178 join:1', 'Both'),
    'connect-smallest': ('busy', 'Home', 'size:900x600 connect:http://127.0.0.1:4178', 'Light'),
    'connect-none': ('busy', 'Home', 'connect:none', 'Both'),
    'settings-devices': ('busy', 'Home', 'window:settings settings:devices allow:ask', 'Both'),
    # A server with none of the optional parts but smaller copies: no Books tab, no VPN, no speed limits or queue.
    'home-without-parts': ('busy', 'Home', 'parts:smallerCopies', 'Both'),
    'downloads-without-parts': ('busy', 'Downloads', 'parts:smallerCopies', 'Light'),
    'popover-without-parts': ('busy', 'Home', 'popover:1 parts:smallerCopies', 'Both'),
    'server-details-without-parts': ('busy', 'Home', 'window:server parts:smallerCopies', 'Both'),
    # On the server's own Mac, set up for books alone: Kinds of Media, and its Change… with movies and TV shows ticked
    # too; then one for all three with books unticked.
    'server-details-kinds': ('new', 'Home', 'window:server servermac:books media:books', 'Both'),
    'server-details-kinds-more': ('new', 'Home', 'window:server servermac:books media:books kinds:movies,shows,books',
                                  'Both'),
    'server-details-kinds-fewer': ('busy', 'Home', 'window:server servermac:movies,shows,books kinds:movies,shows',
                                   'Light'),
    'settings-without-parts': ('busy', 'Home', 'window:settings settings:downloads parts:smallerCopies', 'Both'),
    # ⌘5 and ⌘6 from Home, once the server has said what it has (⌘9, which is nothing, three times to wait): without
    # Books, ⌘5 is Downloads and ⌘6 nothing; with Books, ⌘5 is Books and ⌘6 Downloads.
    'keys-without-parts': ('busy', 'Home', 'click:key:9;key:9;key:9;key:5 parts:smallerCopies', 'Light'),
    'keys-without-parts-6': ('busy', 'Home', 'click:key:9;key:9;key:9;key:6 parts:smallerCopies', 'Light'),
    'keys-with-books': ('busy', 'Home', 'click:key:9;key:9;key:9;key:5', 'Light'),
    'keys-with-books-6': ('busy', 'Home', 'click:key:9;key:9;key:9;key:6', 'Light'),
    # Downloads to this Mac, in On This Mac: the first downloads at once, the second slowly, the third waits for it.
    'downloads-on-this-mac': ('busy', 'Downloads', 'download:movie:19,movie:961,movie:992 scroll:end', 'Both'),
    # The second a smaller copy the server re-encodes as it comes, the first the original: speed, time left, encoding.
    'downloads-on-this-mac-smaller': ('busy', 'Downloads', 'download:movie:19:0,movie:961:1440,movie:992 scroll:end',
                                      'Both'),
    # Scrolled to rows that run past the window: a window is no taller than its screen, so a tall one shows only the top.
    'discover-arrows': ('busy', 'Discover', 'size:1500x860 scroll:coming arrows:on', 'Light'),
    # Downloads: the title over one line on how it is going, rows for what is on the server, On This Mac's cards and
    # the finished downloads folded away. The first row is the one that didn't import.
    'downloads': ('busy', 'Downloads', '', 'Both'),
    'downloads-narrow': ('busy', 'Downloads', 'size:940x600', 'Both'),
    'downloads-small': ('busy', 'Downloads', 'size:940x480', 'Both'),
    'downloads-hover': ('busy', 'Downloads', 'hover:2', 'Both'),
    'downloads-idle': ('idle', 'Downloads', '', 'Both'),
    'downloads-finished': ('idle', 'Downloads', 'finished:show', 'Both'),
    # The finished ones as a list with columns at the end of a busy page, and the second under the pointer with Remove
    # (idle, so the top of the list is in view).
    'downloads-finished-busy': ('busy', 'Downloads', 'finished:show scroll:end', 'Both'),
    'downloads-finished-hover': ('idle', 'Downloads', 'finished:show finishedHover:2', 'Light'),
    'downloads-finished-narrow': ('idle', 'Downloads', 'size:900x600 finished:show', 'Light'),
    'downloads-details': ('busy', 'Downloads', 'select:1', 'Both'),
    'downloads-details-going': ('busy', 'Downloads', 'select:2', 'Both'),
    # Waiting for peers that nobody it reaches has whole, with its place in the queue, from its row's click.
    'downloads-details-waiting': ('busy', 'Downloads', 'select:5', 'Light'),
    'downloads-real': ('real', 'Downloads', '', 'Both'),
    'downloads-real-narrow': ('real', 'Downloads', 'size:940x600', 'Both'),
    'delete-download': ('busy', 'Downloads', 'delete:ask', 'Light'),
    'delete-download-done': ('busy', 'Downloads', 'delete:yes', 'Dark'),
    'downloads-search-nothing': ('busy', 'Downloads', 'search:zzzz', 'Light'),
    'downloads-warning': ('warning', 'Downloads', '', 'Light'),
    'downloads-offline': ('offline', 'Downloads', '', 'Light'),
    'requests-search': ('busy', 'Discover', 'search:dune', 'Dark'),
    # Typed into the search field, with Return, after another screen has been on show.
    'requests-typed': ('busy', 'Movies', 'click:go:Discover;type:dune', 'Dark'),
    'books-typed': ('busy', 'Movies', 'click:go:Books;type:dune', 'Light'),
    'requests-search-nothing': ('busy', 'Discover', 'search:zzzz', 'Light'),
    'requests-small': ('busy', 'Discover', 'size:940x480', 'Light'),
    'requests-tall': ('busy', 'Discover', 'size:1180x1400', 'Dark'),
    'requests-offline': ('offline', 'Discover', '', 'Light'),
    'requests-nothing-active': ('idle', 'Discover', '', 'Light'),
    'requests-people': ('busy', 'Discover', 'search:hanks', 'Light'),
    # Without a selector, each request says what became of it, as Radarr and Sonarr have it.
    'requests-without-selector': ('busy', 'Discover', f'parts:{NO_SELECTOR}', 'Light'),
    'requests-without-selector-trouble': ('trouble', 'Discover', f'parts:{NO_SELECTOR}', 'Both'),
    'requests-person': ('busy', 'Discover', 'search:hanks click:118,171', 'Light'),
    'requests-person-back': ('busy', 'Discover', 'search:hanks click:118,171;114,26', 'Dark'),
    'requests-browse': ('busy', 'Discover', 'size:1180x1250', 'Dark'),
    'requests-person-title': ('busy', 'Discover', 'search:hanks click:118,171;126,412', 'Dark'),
    'requests-search-genre': ('busy', 'Discover', 'search:drama', 'Light'),
    'requests-search-genre-dark': ('busy', 'Discover', 'search:drama', 'Dark'),
    'requests-search-genre-smallest': ('busy', 'Discover', 'size:900x600 search:drama', 'Light'),
    'requests-search-genre-real': ('real', 'Discover', 'search:drama', 'Light'),
    'requests-search-genre-open': ('busy', 'Discover', 'search:drama click:130,142', 'Dark'),
    'discover-rows': ('busy', 'Discover', 'size:1180x1400', 'Dark'),
    'discover-ask': ('busy', 'Discover', 'ask:1', 'Light'),
    'discover-explore': ('busy', 'Discover', 'size:1180x1000 explore:top', 'Dark'),
    'discover-explore-light': ('busy', 'Discover', 'size:1180x1000 explore:popular', 'Light'),
    'discover-chart': ('busy', 'Discover', 'size:1180x1000 chart:imdb', 'Light'),
    'discover-chart-dark': ('busy', 'Discover', 'size:1180x1000 chart:rottenTomatoes', 'Dark'),
    # 12 Angry Men asked for from its page (and back again), then with its + (Undo still showing): Requested on its row.
    'discover-chart-asked-page': ('busy', 'Discover', 'size:1180x1000 chart:rottenTomatoes row:11 send:sheet', 'Dark'),
    'discover-chart-asked-plus': ('busy', 'Discover', 'size:1180x1000 chart:rottenTomatoes row:11 send:plus', 'Light'),
    'discover-coming': ('busy', 'Discover', 'size:1500x860 scroll:coming', 'Light'),
    'discover-coming-dark': ('busy', 'Discover', 'size:1500x860 scroll:coming', 'Dark'),
    'discover-browse': ('busy', 'Discover', 'size:1280x860 scroll:browse', 'Light'),
    'discover-browse-dark': ('busy', 'Discover', 'size:1280x860 scroll:browse', 'Dark'),
    # As wide as a screen 1512 points wide: Browse still keeps to four columns.
    'discover-browse-wide': ('busy', 'Discover', 'size:1512x820 scroll:browse', 'Light'),
    # The narrowest window: three columns.
    'discover-browse-smallest': ('busy', 'Discover', 'size:900x600 scroll:browse', 'Both'),
    # The Streaming Services row with Browse under it.
    'discover-services': ('busy', 'Discover', 'size:1280x860 scroll:services', 'Both'),
    'discover-services-smallest': ('busy', 'Discover', 'size:900x600 scroll:services', 'Both'),
    'discover-browse-real': ('real', 'Discover', 'size:1280x860 scroll:browse', 'Both'),
    'books': ('busy', 'Books', '', 'Light'),
    'books-dark': ('busy', 'Books', '', 'Dark'),
    'books-empty': ('empty', 'Books', '', 'Light'),
    'books-failed': ('trouble', 'Books', '', 'Dark'),
    # A book that failed, pressed: why, Try Again and Remove.
    'books-failed-ask': ('busy', 'Books', 'failed:Twelfth', 'Both'),
    'books-narrow': ('busy', 'Books', 'size:940x600', 'Both'),
    'books-real': ('real', 'Books', '', 'Both'),
    'books-real-narrow': ('real', 'Books', 'size:940x600', 'Both'),
    # A book's page, opened as a click on its cover does: A Study in Scarlet has both formats and a place to resume, The
    # Sign of Four is an ebook alone, Walden has a subtitle, and the long title wraps in a narrow window.
    'book-page': ('busy', 'Books', 'select:1', 'Both'),
    'book-page-ebook': ('busy', 'Books', 'select:2', 'Light'),
    'book-page-subtitle': ('busy', 'Books', 'select:5', 'Dark'),
    'book-page-narrow': ('busy', 'Books', 'size:940x600 select:6', 'Both'),
    'book-page-real': ('real', 'Books', 'select:1', 'Both'),
    # Its chapters and Information, further down; Walden, still being matched, has no Read Along.
    'book-page-end': ('busy', 'Books', 'select:1 scroll:end', 'Both'),
    'book-page-matching': ('busy', 'Books', 'select:5', 'Light'),
    # Ratings & Reviews: Walden's beside it, the long-titled book's without a Hardcover match (links alone), A Study in
    # Scarlet's below it in a narrow window, and a server without a Hardcover token. Then its Hardcover reviews (a spoiler
    # folded, a long one cut at six lines, Hardcover | Goodreads above them), the Goodreads reviews the server keeps (a
    # spoiler folded too), Othello's, which has none yet and no picker, and Hardcover not answering.
    'book-ratings': ('busy', 'Books', 'select:5', 'Both'),
    'book-ratings-no-match': ('busy', 'Books', 'select:6', 'Both'),
    'book-ratings-narrow': ('busy', 'Books', 'size:940x600 select:1', 'Both'),
    'book-ratings-links-only': ('busy', 'Books', 'select:1 parts:books,bookDownloads,vpn,selector,readAlong,smallerCopies',
                                'Light'),
    'book-ratings-reviews': ('busy', 'Books', 'select:1 reviews:1', 'Both'),
    'book-ratings-reviews-goodreads': ('busy', 'Books', 'select:1 reviews:goodreads', 'Both'),
    'book-ratings-reviews-none': ('busy', 'Books', 'select:8 reviews:1', 'Light'),
    'book-ratings-reviews-failed': ('trouble', 'Books', 'select:1 reviews:1', 'Dark'),
    # Read Along on A Study in Scarlet's page: the reader opens at the sentence the audiobook is at, and it plays on from
    # there; then with the audiobook already playing in the player window, which closes as the reader takes it.
    'book-read-along': ('busy', 'Books', 'select:1 readalong:1', 'Light'),
    'book-read-along-from-player': ('busy', 'Books', 'select:1 readalong:player', 'Dark'),
    # Get the Audiobook… on The Sign of Four's page: Books looks for it and opens its sheet. Then Get the Ebook… on The
    # Hound of the Baskervilles' page opened from Home, with Books never opened.
    'book-get': ('busy', 'Books', 'select:2 get:on', 'Light'),
    'book-get-from-home': ('busy', 'Home', 'page:book:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c03 get:on', 'Dark'),
    'books-search': ('busy', 'Books', 'search:doyle', 'Light'),
    'books-search-dark': ('busy', 'Books', 'search:doyle', 'Dark'),
    'books-search-nothing': ('busy', 'Books', 'search:zzzz', 'Dark'),
    'books-sheet-audiobook': ('busy', 'Books', 'search:war open:1', 'Dark'),
    'books-sheet-ebook': ('busy', 'Books', 'search:war open:2', 'Light'),
    'books-sheet-owned': ('busy', 'Books', 'search:doyle open:1', 'Light'),
    'books-small': ('busy', 'Books', 'size:940x480', 'Light'),
    'books-offline': ('offline', 'Books', '', 'Dark'),
    'books-library-down': ('down', 'Books', '', 'Light'),
    'books-library-down-search': ('down', 'Books', 'search:doyle', 'Dark'),
    # Books' Discover: the month's trending book on top, Your Requests, Trending on Hardcover, Next in Your Series, Top
    # Lists and Browse; offline, Library. Hardcover not answering leaves the lists and genres; without a Hardcover token,
    # only Your Requests.
    'books-discover': ('busy', 'Books', 'books:discover', 'Both'),
    'books-discover-lower': ('busy', 'Books', 'books:discover scroll:next', 'Both'),
    'books-discover-narrow': ('busy', 'Books', 'size:940x600 books:discover', 'Light'),
    'books-discover-search': ('busy', 'Books', 'books:discover search:doyle', 'Dark'),
    'books-discover-trouble': ('trouble', 'Books', 'books:discover', 'Dark'),
    'books-discover-no-hardcover': ('busy', 'Books', 'books:discover parts:books,bookDownloads,vpn,selector,readAlong,'
                                    'smallerCopies', 'Light'),
    'books-discover-offline': ('offline', 'Books', 'books:discover', 'Light'),
    'books-real-discover': ('real', 'Books', 'books:discover', 'Both'),
    # A book to get, with Hardcover's and Goodreads' scores: Get Ebook with its Undo, Choose a Copy (Shelfmark's copies,
    # as Books' search lists them), its Goodreads reviews over the page, a top list and a genre.
    'book-to-get': ('busy', 'Books', 'books:discover book:446681', 'Both'),
    'book-to-get-narrow': ('busy', 'Books', 'size:940x600 books:discover book:446681', 'Light'),
    'book-to-get-undo': ('busy', 'Books', 'books:discover book:446681 get:ebook ask:1', 'Light'),
    'book-to-get-sent': ('busy', 'Books', 'books:discover book:446681 get:audiobook', 'Dark'),
    'book-to-get-copies': ('busy', 'Books', 'books:discover book:446681 copies:1', 'Both'),
    'book-to-get-no-copy': ('busy', 'Books', 'books:discover book:266084 get:audiobook', 'Light'),
    'book-to-get-reviews': ('busy', 'Books', 'books:discover book:446681 reviews:goodreads', 'Both'),
    'book-list': ('busy', 'Books', 'books:discover list:hugo', 'Both'),
    'book-genre': ('busy', 'Books', 'books:discover genre:Fantasy', 'Light'),
    'delete-book': ('busy', 'Books', 'select:1 delete:ask', 'Light'),
    'delete-book-done': ('busy', 'Books', 'select:1 delete:yes', 'Dark'),
    # The player window, playing the stand-in's test pattern or tone; "play:" pictures that window, not the main one.
    'player-movie': ('busy', 'Movies', 'play:movie:961', 'Dark'),
    'player-movie-subtitles': ('busy', 'Movies', 'play:movie:961 subtitles:1', 'Light'),
    'player-episode': ('busy', 'TV Shows', 'play:episode:' + hashlib.md5(b'910011:1:3').hexdigest(), 'Dark'),
    # An episode's intro, and its credits with another episode after it.
    'player-skip-intro': ('busy', 'TV Shows', 'play:episode:' + hashlib.md5(b'910011:1:3').hexdigest() + ' seek:12', 'Dark'),
    'player-up-next': ('busy', 'TV Shows', 'play:episode:' + hashlib.md5(b'910011:1:3').hexdigest() + ' seek:562', 'Light'),
    # Settings' Skip intros and recaps on: past the intro by itself, saying so; Play next episode off: Up Next waits.
    'player-skipped-intro': ('busy', 'TV Shows', 'play:episode:' + hashlib.md5(b'910011:1:3').hexdigest() + ' seek:8', 'Dark'),
    'player-up-next-waits': ('busy', 'TV Shows', 'play:episode:' + hashlib.md5(b'910011:1:3').hexdigest() + ' seek:562', 'Light'),
    'player-book': ('busy', 'Books', 'play:book:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01', 'Light'),
    'player-book-dark': ('busy', 'Books', 'play:book:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01', 'Dark'),
    # Settings' Books: 1.25×, 30 seconds back and 45 on.
    'player-book-settings': ('busy', 'Books', 'play:book:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01', 'Light'),
    'player-failed': ('trouble', 'Movies', 'play:movie:961', 'Light'),
    # Battleship Potemkin, its file's default an English dub, in Hindi with English subtitles; an episode of Twin Peaks, its
    # file's default a Portuguese dub, in English with none. The picture names the audio playing.
    'player-original-audio': ('busy', 'Movies', 'play:movie:643 seek:60', 'Dark'),
    'player-dual-audio': ('busy', 'TV Shows', 'play:episode:' + hashlib.md5(b'910015:1:1').hexdigest() + ' seek:60', 'Dark'),
    # The reader on the stand-in's made-up book: A Study in Scarlet's is matched to its audiobook, Walden's is being matched.
    'reader': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01', 'Light'),
    'reader-dark': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01', 'Dark'),
    'reader-listening': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01 listen:1', 'Light'),
    'reader-listening-dark': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01 listen:1', 'Dark'),
    # Apple's Books' Sepia theme with Charter, and its Night theme on a Mac in light mode.
    'reader-sepia': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01 listen:1 theme:sepia typeface:Charter', 'Light'),
    'reader-night': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01 theme:night typeface:Iowan', 'Light'),
    # Sepia in Charter, larger, as Settings' Books keeps them for every device.
    'reader-settings': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01', 'Light'),
    # Back from Night to Automatic on a Mac in light mode: the whole window light again.
    'reader-back-to-automatic': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01 theme:night,automatic', 'Light'),
    'reader-matching': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c05', 'Light'),
    'reader-failed': ('trouble', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01', 'Light'),
    # Pages: Scrolling View as before them, three pages on, and a reader window wide enough for two side by side.
    'reader-scrolling': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01 scrolls:1', 'Light'),
    'reader-page-3': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01 page:3', 'Light'),
    'reader-wide': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01 frame:1300x860', 'Both'),
    # KOReader sync, on a stand-in with it: A Study in Scarlet's page with where the Kindle read to and Listen from
    # there, its chapters marked; The War of the Worlds', read on this Mac; A Study in Scarlet opened at the Kindle's
    # place with Go Back; Settings' section, and the sync server not answering.
    'koreader-book-page': ('busy', 'Books', 'select:1 parts:+koreaderSync', 'Both'),
    'koreader-book-page-chapters': ('busy', 'Books', 'select:1 scroll:end parts:+koreaderSync', 'Light'),
    'koreader-book-page-mine': ('busy', 'Books', 'select:4 parts:+koreaderSync', 'Light'),
    'koreader-reader': ('busy', 'Books', 'read:6f1c0e8a-0b7e-4c51-9a8e-1d2f3a4b5c01 parts:+koreaderSync', 'Both'),
    'koreader-settings': ('busy', 'Home', 'window:settings settings:books parts:+koreaderSync', 'Both'),
    'koreader-settings-trouble': ('trouble', 'Home', 'window:settings settings:books parts:+koreaderSync', 'Light'),
    'koreader-settings-offline': ('offline', 'Home', 'window:settings settings:books parts:+koreaderSync', 'Light'),
}

# The saved preferences the stand-in starts with, for these pictures (as the helper's `setPreferences` takes them).
PREFERENCES = {
    'settings-playback': {'tracks': {'910012': {'audio': 'hin', 'subtitles': 'eng'}, '910014': {'audio': 'fre', 'subtitles': 'off'}}},
    'settings-books': {'readerTheme': 'sepia', 'readerTypeface': 'Charter', 'bookSpeed': 1.25},
    'settings-discover': {'services': [8, 9]},
    'player-skipped-intro': {'skipIntros': True},
    'player-up-next-waits': {'playNextEpisode': False},
    'player-book-settings': {'bookSpeed': 1.25, 'skipBack': 30, 'skipForward': 45},
    'reader-settings': {'readerTheme': 'sepia', 'readerTypeface': 'Charter', 'readerZoom': 1.25},
}


def shots():
    """Every picture's name with what it shows, "Both" taken apart."""
    for name, (fixture, screen, state, appearance) in SHOTS.items():
        if appearance == 'Both':
            yield name, (fixture, screen, state, 'Dark')
            yield name + '-light', (fixture, screen, state, 'Light')
        else:
            yield name, (fixture, screen, state, appearance)


def shoot(name, shot):
    fixture, screen, state, appearance = shot
    state_file = Path(tempfile.mkdtemp()) / 'state.json'     # A fresh stand-in for each picture.
    if 'size:' not in state:
        state += ' size:1280x800'
    state += ' look:' + appearance.lower()
    environment = {**os.environ, 'MEDIA_MANAGER_SCREEN': screen, 'MEDIA_MANAGER_STATE': state}
    if fixture != 'real':
        environment |= {'MEDIA_MANAGER_SSH': str(ROOT / 'tests/fixture/stand-in.py'), 'MEDIA_MANAGER_FIXTURE': fixture,
                        'MEDIA_MANAGER_FIXTURE_STATE': str(state_file)}
    # The reader opens where it was left on this Mac, and "page:" moves that on: each picture starts at the beginning.
    book = next((word[5:] for word in state.split() if word.startswith('read:')), None)
    if book:
        subprocess.run(['/usr/bin/defaults', 'delete', BUNDLE, 'readerPlace.' + book], capture_output=True)
    allow = next((word[6:] for word in state.split() if word.startswith('allow:')), None)
    if allow:
        environment['MEDIA_MANAGER_STAND_IN_ALLOW'] = allow
    if name.removesuffix('-light') in PREFERENCES:
        environment['MEDIA_MANAGER_STAND_IN_PREFERENCES'] = json.dumps(PREFERENCES[name.removesuffix('-light')])
    parts = next((word[6:] for word in state.split() if word.startswith('parts:')), None)
    if parts is not None:
        environment['MEDIA_MANAGER_STAND_IN_PARTS'] = '' if parts == 'none' else parts
    media = next((word[6:] for word in state.split() if word.startswith('media:')), None)
    if media is not None:
        environment['MEDIA_MANAGER_STAND_IN_MEDIA'] = media
    sites = next((word[10:] for word in state.split() if word.startswith('vpn-sites:')), None)
    if sites:
        environment['MEDIA_MANAGER_FIXTURE_VPN_SITES'] = sites.replace('+', ' ')
    door = front_door(state, environment)
    app = subprocess.Popen([APP, '-ApplePersistenceIgnoreState', 'YES'],
                           env=environment, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    try:
        window = app.stdout.readline().strip()
        # The player, the reader, the popover or another window: its number comes on the next line.
        if any(word in state for word in ('play:', 'read:', 'readalong:', 'popover:', 'window:')):
            window = app.stdout.readline().strip()
        # MEDIA_MANAGER_FRONT=1 brings the app in front first, so the system's controls draw as in an active window.
        # Needs Accessibility for whatever runs this; without it the picture is of an inactive window, as before.
        if os.environ.get('MEDIA_MANAGER_FRONT'):
            subprocess.run(['/usr/bin/osascript', '-e', 'tell application "System Events" to set frontmost of '
                            f'(first process whose unix id is {app.pid}) to true'], capture_output=True)
        # "frame:1300x860" makes the window opened last (the reader's or the player's) that size, as the person would
        # drag it. Needs Accessibility too.
        frame = next((word[6:].split('x') for word in state.split() if word.startswith('frame:')), None)
        if frame:
            subprocess.run(['/usr/bin/osascript', '-e', 'tell application "System Events" to set size of front window of '
                            f'(first process whose unix id is {app.pid}) to {{{frame[0]}, {frame[1]}}}'], capture_output=True)
        # Pictures come from the network, and a page a click opens loads its own; "send:" opens a page and comes back, and
        # "episode:" opens one once its show's page has its episodes.
        time.sleep(float(os.environ.get('MEDIA_MANAGER_WAIT', 7)) + 4 * ('click:' in state) + 3 * ('send:' in state)
                   + 3 * ('episode:' in state))
        done = subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', window, OUT / f'{name}.png'])
        print(('saved  ' if done.returncode == 0 else 'FAILED ') + name, flush=True)
        return done.returncode == 0
    finally:
        for process in (app, door):
            if process:
                process.kill()
                process.wait()
        shutil.rmtree(state_file.parent, ignore_errors=True)     # With anything it downloaded.


def front_door(state, environment):
    """The front door on the stand-in, at the port "connect:" names, once it answers."""
    address = next((word[8:] for word in state.split() if word.startswith('connect:')), None)
    if not address or address == 'none':
        return None
    port = address.rsplit(':', 1)[1]
    door = subprocess.Popen([sys.executable, ROOT / 'server/frontdoor.py', '--stand-in', ROOT / 'tests/fixture/stand-in.py',
                             '--port', port], env=environment, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(50):
        with contextlib.suppress(OSError), socket.create_connection(('127.0.0.1', int(port)), timeout=0.2):
            return door
        time.sleep(0.1)
    return door


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    subprocess.run(['/usr/bin/caffeinate', '-u', '-t', '2'])
    chosen = [(n, shot) for n, shot in shots() if not sys.argv[1:] or any(word in n for word in sys.argv[1:])]
    sys.exit(0 if all([shoot(name, shot) for name, shot in chosen]) else 1)


if __name__ == '__main__':
    main()
