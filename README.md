# Prism

Prism is a native macOS app, with an iPhone and iPad app, for a media server you run at home. The server plays your
movies and shows with Jellyfin, finds new ones with Radarr, Sonarr and Prowlarr, takes requests with Seerr (a web page
for asking for movies and shows), downloads with qBittorrent behind a VPN, and keeps audiobooks and ebooks in
Audiobookshelf. Prism puts all of that in one place: what to watch next, what you asked for, what is downloading, and
what is on this device to watch or read offline.

The apps never talk to those services themselves. A small helper on the server, `server/helper.py`, is the only thing
they call. Devices reach it through the front door, `server/frontdoor.py`, a small web server that lets in only your
own devices on your tailnet (the private network Tailscale makes of your devices). `setup.sh` builds a server with
everything it needs on a Mac or a Linux computer.

What is in this repository:

| Folder or file | What it is |
| --- | --- |
| `Sources/` | The Mac app, built by `build.sh` |
| `ios/` | The iPhone and iPad app (an Xcode project), built by `ios/build.sh` |
| `server/` | The helper, the front door for devices, setup and the VPN |
| `setup.sh` | Sets up a server in one command |
| `install.sh` | Puts the Mac app on a Mac from its newest release, in one command |
| `release.sh` | Makes that release: the Mac app signed, notarized and in a disk image |
| `tests/` | The stand-in server and the suites that check the apps and the server against it |
| `AppIcon.icon` | The icon, an Icon Composer document both apps share |
| `PRIVACY.md`, `SUPPORT.md` | The privacy policy and where to get help, both linked from About Prism in the apps |

The apps send nothing to Prism's makers: no accounts, analytics or tracking. They talk to your own server, and load
pictures from the sites whose details Prism shows. About Prism (the Mac's app menu, or the end of Settings on an
iPhone or iPad) credits those sites, TMDB with its logo and the notice its terms ask for.

## Before you start

The Mac app comes ready to run from [the releases](https://github.com/chetangoel01/prism/releases): open `Prism.dmg`
and drag Prism to Applications, or, on a Mac with nothing else on it yet, run this in Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/chetangoel01/prism/main/install.sh | sh
```

It downloads the newest release, checks it against the release's SHA-256 and that Apple notarized it, puts Prism in
Applications and opens it; run again, it updates Prism. It needs no password, Xcode or Homebrew. There, **Make This Mac
the Server** sets up a server on that Mac, installing Apple's command line tools, Homebrew and the rest (see [A server
of your own](#a-server-of-your-own)), and **Connect** uses a server you have. The iPhone and iPad app you build
yourself, and the Mac app too if you'd rather (see [Building the apps](#building-the-apps)). Then
[connect](#connecting) each device: an iPhone or iPad with the pairing code setup shows at the end, or with Connect,
and a Mac with Connect. You need:

- **A Mac with Apple silicon and macOS 27** for the Mac app, and iOS 27 for the iPhone and iPad app. **To build
  them**, Xcode with the macOS 27 and iOS 27 SDKs, and for an iPhone or iPad, an Apple development team.
- **A server**: a Mac with Apple silicon on macOS 15 or later, or a 64-bit Linux computer. It can be the Mac you build
  on.
- **A Tailscale account**, free for personal use. The server and every device sign in to it, and reach each other on
  your tailnet wherever they are.
- **Optionally, a paid Proton VPN plan, for downloads.** Downloads go through a WireGuard VPN with port forwarding,
  which Proton has only on paid plans. On a Mac, another VPN that forwards a port by NAT-PMP, as Proton does, may work;
  on Linux it has to be Proton, as setup runs the VPN in Gluetun (a VPN in a container) set up for Proton's port
  forwarding. Without a VPN the server streams and takes requests, but doesn't download.
- **An indexer**: a site that lists what can be downloaded, added in Prowlarr once the server is up. Radarr and Sonarr
  search it for what you request; with none, nothing downloads.

## What Prism is and how it works

### The Mac app

The window has no sidebar. Its screens are tabs in the middle of the toolbar: Home, Discover, Movies, TV Shows, Books
and Downloads (⌘1–⌘6). A page opened from a screen (a title, a book, a person, Explore, a top list) slides in over it,
and Back returns, as in Safari: ⌘[, the mouse's back button or a swipe to the right with two fingers on the trackpad
(as System Settings' "Swipe between pages" says; over a row of posters the row scrolls to its end first). Forward (⌘],
the mouse's forward button, a swipe to the left) opens again the pages gone back from, until another page or screen is
opened. With the reader in front, ⌘[ and ⌘] turn its chapters instead. The round search button on the right of the toolbar (⌘F) searches the screen on show. Beside
it, the server's capsule says how fast the server is downloading, Idle, Offline when it isn't answering, or Docker
Stopped when the server answers but its containers can't, with an amber dot while something needs attention. A click opens its popover: download and upload speeds with a graph of the
last ten minutes, the speed limit, the VPN's country, the media drive's free space, anything that needs attention, and
Server Details. The window follows the Mac's light or dark appearance.

- **Home** opens with the newest movies and shows across the top of the window, one at a time, with Play and Details.
  Below it: what needs attention, Continue Watching, Continue Listening, what is downloading now and what was recently
  added. Continue Watching has what was played last first; a card's menu marks it as watched or takes it off the row. A
  movie that has just downloaded says Getting Ready in place of Play until Jellyfin has added it, usually within a minute.
- **Discover** is what to watch next and what has been asked for. Trending titles fill the top, then Your Requests (each
  request with where it stands, and why a copy hasn't been found yet), Trending, Because You Watched, Coming Soon,
  popular movies and shows, streaming services, and Browse by genre. Top Lists has IMDb's Top 250, Letterboxd's Top 500
  and Rotten Tomatoes' 300 best movies. Explore lists every movie or show TMDB knows, filtered by genre, decade, score,
  streaming service and language. A poster's + requests a movie after 4 seconds, with Undo in the meantime; a show's +
  opens its page to pick seasons. A title already in the library opens its own page there. A request that didn't go
  through says why, with Try Again. A person opens their films and shows.
- **Movies and TV Shows** are walls of posters for what Radarr and Sonarr have files for, with a filter (All, Unwatched,
  In Progress, 4K, On This Mac, or a genre) and an order (Recently Added, Title, Year, Size) beside the title, both kept
  for next time. Return in a search nothing here answers looks for the same words in Discover.
- **A title's page** has the backdrop and logo, one line of facts, IMDb, Rotten Tomatoes and Letterboxd scores, the
  overview, Play or Resume, and a "…" menu with Play from Beginning, Mark as Watched, the trailer, Download to This Mac
  and Delete…. A show's page lists the season's episodes on their stills, opening at the next one to watch, which
  follows from the one played last, with Request More Seasons beside the season when the library doesn't have them all.
  A click or tap on an episode plays it; Show Details in its menu (right-click, or touch and hold) opens its own page:
  the still at the top, the show's name over the episode's, which one it is, when it first aired, its length, US rating
  and quality, IMDb's score for it, all of what happens in it, Play or Resume and the "…" menu, then Information (who
  directed and wrote it, its guest stars, and its file's quality, audio, subtitles, size and date). Then More Like This
  and Information (quality, audio, subtitles, size, when it was added). What has been watched, a movie or an episode,
  has a tick on its picture.
- **Books** has Library and Discover. Library is the Audiobookshelf library as a wall of covers, with Continue Listening
  above it and book downloads under way below it. A book's page has its cover, facts, Hardcover's and Goodreads'
  ratings, the description, Listen, Read, and Read Along for a book whose audiobook is matched to its ebook, then the
  audiobook's chapters and Information. Ratings & Reviews opens the most liked reviews from Hardcover and Goodreads.
  Books' Discover shows what Hardcover's readers are adding this month, Your Requests, Next in Your Series, top lists
  (most read this year, and the Hugo, Booker and Pulitzer winners) and genres; Get Ebook and Get Audiobook send the best
  English copy after 4 seconds, and Choose a Copy picks one by hand. A book whose download failed says why when it is
  clicked, with Try Again and Remove. Without a Hardcover token, Discover says what would fill it, with Add Hardcover
  Token… (see [Optional parts](#optional-parts)).
- **Downloads** lists what is downloading on the server in queue order, what needs attention first. Each row has its
  picture, what it is, a bar and the time left; Pause and Remove show under the pointer, and the rest is in its
  right-click menu (Pause or Resume, Move to Top or Bottom of Queue, Show Details, Remove from Downloads…, Delete…).
  A download that didn't import says why, with Find Another Copy…, which drops that copy and looks for another. On This
  Mac lists the movies, episodes and books kept on this Mac, and the finished downloads the server still lists are
  folded away at the foot.
- **The player** is a window of its own, opened once the server starts the stream, with a spinner on the Play pressed
  until then (a Play the server refuses says why where it was pressed, on iPhone and iPad too). A movie or episode plays with Apple's controls, a picture of the title above
  the timeline, and Chapters, Audio, Subtitles and Quality menus. Audio starts in the title's original language unless
  Settings asks for another, and subtitles come on by themselves when the audio isn't in your language, and again when
  you choose another audio, unless you picked subtitles. With Jellyfin's Intro Skipper plugin, Skip Intro and Skip Recap
  jump past what it marked, and Up Next counts down to the next episode as the credits start. An audiobook shows its
  cover over controls laid out as in Apple's Books, with chapters, speed and a sleep timer. The media keys, AirPods and
  Now Playing control what plays. Where you stopped goes back to Jellyfin or Audiobookshelf, so their own apps pick up
  there too.
- **The reader** is a window of its own for a book's ebook, in pages as in Apple's Books, or as one long scroll per
  chapter. The Appearance panel has the text size, the page's colours, and the typeface. A book that also has its
  audiobook reads along: Listen Along plays it under the text, the sentence being read is marked, and a click on a
  sentence moves the audiobook there.
- **Server Details** is a window from the capsule's popover: the VPN's state and country, the speed limits, whether each
  service is running, and which indexers are failing. A service can be restarted from there after a confirmation. On
  the server's own Mac, when setup made it, it also has Setup: Kinds of Media, whose Change… asks setup's first
  question again with what the server is for ticked and runs setup with the new answer; Repair…; and the VPN file.
- **Settings** (⌘,) has General, Playback, Downloads, Books, Discover and Devices. What a page marks All devices is
  kept on the server, so every Mac, iPhone and iPad uses the same: audio and subtitle languages, the shows whose picks
  are remembered, the reader's look, the audiobook speed, your streaming services and which ratings show. The rest is
  this Mac's own: notifications, appearance, streaming quality, and how downloads to this Mac are kept. Downloads also
  has the quality the server downloads movies and TV shows at, 4K, 1080p or 720p, with File Size, HDR and Remux, the
  same on every device (see
  [Download quality](#download-quality)). Devices lists every device with a key, a device asking to connect, and Add
  with a Code… (see [Connecting](#connecting)).

### The menu bar item

The menu bar item shows the download speed while something is downloading, an exclamation mark while something needs
attention or the downloads can't be read, and a dotted circle while the server isn't answering. Its menu starts with any device asking to connect
(Allow and Don't Allow), then what needs attention and what is downloading, with Pause or Resume under each, the speed
limit, Open Prism, Settings… and Quit. While it is on, closing the window leaves the app running there; with it off,
closing the window quits the app. While Prism is setting up a server on its Mac (see
[A server of your own](#a-server-of-your-own)), the item is on show even when turned off: it shows a server symbol and
how far setup has got, and its menu starts with Setting up and the server's name, Show Setup and Stop Setup; after a
run that stopped or failed, with "Setup stopped" or "Setup didn't finish", Carry On or Try Again, and Show Setup. Open at
Login (in Settings → General) is offered only to a copy in an `Applications` folder.

### The iPhone and iPad app

The app in `ios/` is laid out as Apple's TV and Books apps. On an iPhone its tabs are Home, Library (Movies and TV
Shows), Books, Downloads and Discover, which is also the search tab (what the library has as you type, then what
Discover finds once you press Search), with Settings behind Home's gear. An iPad at full
width has the Mac's tabs in iPadOS's floating tab bar, the server's button at the end of each toolbar (the same popover
as the Mac's capsule), and the Mac's pages: Home, Discover, the walls of posters, title and book pages, and Downloads.
With a keyboard, ⌘[ and ⌘] go back and forward through the tab's pages, as on the Mac.
Narrower than that, in Slide Over or a narrow Split View, it has the iPhone's layout.

Movies and episodes play in Apple's own player, with Picture in Picture, AirPlay and its subtitle menu. They download to
the device in a background session, one at a time, waiting for Wi-Fi unless Download over Cellular is on. Audiobooks
play behind a Now Playing screen and go on with the phone locked; ebooks open in the same reader as the Mac's, with
Listen Along. Downloads are left out of backups.

### The TV apps

Each TV has an app of its own, made the way that TV's own apps are: `tv/` for Apple TV (SwiftUI, with Apple's player),
`googletv/` for Google TV and Android TV (Compose for TV, with Media3) and `webos/` for LG TVs (a web app with a small
service of its own, which plays with hls.js). They all watch: Home with Continue Watching, Movies, TV Shows, Search and
Settings, title pages with Resume, Start Over and Mark as Watched, and a player with subtitles, audio languages, Skip
Intro and Next Episode. Everything is reached with the remote's arrows, OK and Back, and pressing and holding OK on a
poster shows more.

The Google TV app also asks for things, as the phone does: Discover (trending, your requests, what's coming, popular
titles, top lists, streaming services and genres), a title's page with its ratings, cast and trailer, Request with a
choice of seasons, and Search finding titles to ask for and people. Its Downloads tab shows what the server is
downloading and finding copies of, and pauses, resumes or takes one off the list; a TV can never delete files.

On Google TV and LG, Movies and TV Shows open with a row of filters: Sort By, Genre, Decade, Language (when the
library has more than one) and, for movies, Watched, with Clear and a count while any narrows the list. Discover's lists
by genre or streaming service filter as the phone's Explore does. A switch under Discover's big pictures turns it to
Bollywood: popular Hindi movies and shows, the server's own made in Hindi, rows of them to ask for, and the streaming
services' and genres' Hindi titles.

A TV reaches the server over the home network, not Tailscale: the front door's door for TVs (`frontdoor.py --lan-port`)
answers only addresses on the same network, over HTTPS with the server's own certificate, which the TV trusts the first
time it sees it and holds it to after. The TV finds the server by itself with Bonjour, or takes its address typed in,
and asks to connect; it's let in once someone allows it on an iPhone, iPad or Mac, as for any other device. The door is
off unless setup was told TVs use the server (its last question, or Home Network in Prism's setup window): then it's on
port 4173, and the TVs' streams on 4174. An iPhone or iPad without Tailscale can use the same door at home ([At home
without Tailscale](#at-home-without-tailscale-the-home-networks-door)).

`tv/try.sh`, `googletv/try.sh` and `webos/try.sh` open the app in that TV's simulator, connected to a sample server,
and `tests/tv-simulators.sh` makes "Prism on Apple TV", "Prism on Google TV" and "Prism on LG TV" in ~/Applications,
which do the same from the code on GitHub.

### The helper

The apps send the helper one JSON request and get one JSON reply. The helper talks to qBittorrent, Seerr, Radarr,
Sonarr, Prowlarr, Bazarr, Audiobookshelf, Jellyfin, the VPN and, on Linux, Docker. It keeps every API key and password
on the server: a reply never carries one, and a stream's address carries only this device's own Jellyfin sign-in.

- It accepts only its own list of actions and checks every field. Nothing a person types becomes part of a command.
- Remove from Downloads asks first and keeps the files. Delete asks first and lists what would go (the library copy, the
  downloads and the request, with sizes); the helper works that list out and deletes only if it finds the same list when
  you confirm. If a service doesn't answer part way, the app says how far it got, and Delete again finishes it.
- Restart restarts one listed service, and nothing else. No action changes a service's own settings, so indexers
  and Jellyfin's own settings stay in their own web pages. There are two exceptions. A finish choice in Settings →
  Downloads first turns off Remove Completed in Radarr's and Sonarr's qBittorrent, which they turn on themselves and
  which would take a finished download out of qBittorrent, files and all, whatever the choice says. Download Quality
  changes the qualities allowed in one quality profile of Radarr's or Sonarr's, its cutoff and the scores of Prism's own
  two HDR formats in it, and the preferred sizes in their quality definitions (see [Download quality](#download-quality)).
- Resume and Resume All leave finished downloads alone, so nothing starts sharing again by accident. Clearing finished
  downloads from the list (Settings → Downloads) is off until you choose it, and keeps their files.
- Changing the VPN's country or reconnecting stops downloads for a few minutes. If a new country doesn't connect, the
  helper goes back to the old one.

Its settings are in `settings.json` in its state folder, mode 600, which setup writes: the media folder, how each
service runs (`docker:<container>` on Linux, `launchd:<label>` on a Mac), each service's address and key, and on Linux
the Docker CLI and compose files. The state folder is `MEDIA_MANAGER_HOME` when that is set, and otherwise the folder
`helper.py` is in; setup puts it at `~/media-server/state` on both kinds of server. Without a complete `settings.json`,
every request gets "This server's settings file is missing or incomplete. Run setup again."

To answer quickly, the helper keeps what comes from the internet or takes a while in `ready/` in its state folder:
Discover's rows, the genres, each title's ratings, the movies' logos and the book library. A screen asks for everything
it opens with in one `screen` request, and the front door has the helper read ahead every ten minutes. Pages open filled
in too: after a screen's reply the app asks `abouts` for the ratings the helper read ahead for the library and
Discover's rows, a Discover title's sheet opens with its Request button's state and its seasons in place, and a book
from Books' Discover opens with its title, subtitle and author in place, as each card carries its subtitle. The library,
the downloads and the episodes are always read live; while Radarr, Sonarr or Jellyfin doesn't answer, the library is as
it was last read, and the apps say which one. When Radarr or Sonarr has a new file, the helper has Jellyfin look for it,
so it can play within a minute or so. A movie or a show that somebody copied there by hand is unknown to Radarr or
Sonarr, and so to the apps, though Jellyfin plays it: the helper adds it to them once nothing in its folder has changed
for an hour. Its files stay as they are, and it isn't monitored, so nothing is downloaded in its place. As Delete takes
a title's whole folder, there may be nothing else in it: a movie has to be the only one there, and every video in a
show's folder an episode that Jellyfin knows. One removed on Radarr's or Sonarr's own page with its files left there
comes back like this, once: removed again, or with their Add List Exclusion ticked, it stays out. Ratings come from
Seerr (IMDb and Rotten Tomatoes for movies), IMDb's daily ratings file (for shows), and Letterboxd's page for each film;
the top lists are read in the background at most once a day. Pictures come from `image.tmdb.org`, `artworks.thetvdb.com`
and `covers.openlibrary.org`, so those sites can see the device's address; book covers come through the helper. The
picture across the top of a page comes at 1,280 pixels wide, then on the Mac and iPad at its full size, but not over a
mobile connection or in Low Data Mode. Each device keeps the pictures it has shown, up to 400 MB.

### Optional parts

A server has Jellyfin, Radarr, Sonarr, Prowlarr and Seerr. The rest are optional, and the apps show only what the server
has: the helper lists them as `parts`, and refuses an action for a part it hasn't, naming it.

| Part | What it adds | Where it comes from |
| --- | --- | --- |
| Audiobookshelf | The Books tab | Setup |
| A VPN | Downloads, speed limits, the queue and the VPN's country | Setup, with a WireGuard config |
| Jellyfin's ffmpeg | Smaller copies to download (1440p, 1080p, 720p), and away streams that keep HDR | Setup on a Mac (Jellyfin's own, with VideoToolbox) |
| Shelfmark | Book downloads, Get Ebook and Get Audiobook | Setup, on a server for books; or `shelfmark` in `settings.json`: its `url` and `login`, and `sources`, the release source for each of `ebook` and `audiobook` (Prowlarr for both on a server setup made; `audiobookbay` for audiobooks where none are given) |
| A Hardcover token | Book ratings, reviews and Books' Discover | Add Hardcover Token… in Books' Discover or Settings › Books, or `hardcover.token` in `settings.json` (a Hardcover API token without `Bearer`) |
| A KOReader sync login | Reading places shared with KOReader | `koreader` in `settings.json`: `url`, `user` and `key`, the MD5 of the password |
| The read-along aligner | Read Along and Listen Along | `aligner` in `settings.json`: the path of Storyteller's `align` |
| A media selector | Why a request has no copy yet, movies waiting for a 4K copy, and why a title came as a lesser copy (a small encode or 720p, when nothing better was shared) | `selector` in `settings.json`: its status file and LaunchAgent |

With a Hardcover token, each library book is matched to its Hardcover book once, by ISBN or by title and author, and
Hardcover is asked one call at a time, 1.1 seconds apart. Goodreads' score and reviews are read from a book's Goodreads
page in the background, a minute apart and never while a page waits, starting from the ten-minute read-ahead, and only
for a book whose Goodreads id Hardcover knows; Goodreads' terms of use don't allow reading its pages this way, so leave
out the Hardcover token if that matters to you. A block from Goodreads stops every read from it for a day.

A token is free from [Hardcover's API page](https://hardcover.app/account/api) once signed in. Added from the apps, the
server asks Hardcover whose it is first, so one copied wrong is turned down with nothing changed; it is kept in
`hardcover-token.json` beside `settings.json`, which only the server's account can read, over any in `settings.json`,
and never sent back to a device.

With a KOReader sync login, a book's place is shared with KOReader through its sync server (koreader/kosync). The helper
translates KOReader's places to a chapter and an offset in the apps' text, and back. With Keep Audiobooks in Step on
(Settings → Books), a place read in a matched book moves the audiobook to that sentence, and an audiobook paused moves
the reading place, each only forward.

Read-along matches an audiobook to its ebook sentence by sentence with Storyteller's aligner, which npm installs as
`align` (`npm install -g --allow-scripts @storyteller/align@0.2.18`, with Node and ffmpeg). The first time a book with
both formats opens, the helper starts it in the background; the reader says it is matching and lights up Listen Along
when it is done. Only English books in one audio file are matched. To match one by hand, run `helper.py --align <ebook
item> <audiobook item>` in the state folder.

For Jellyfin, setup makes the API key named Media Manager and turns on Quick Connect, which the apps need to sign each
device in. Three Jellyfin extras are worth adding by hand: trickplay images (the pictures above the timeline), the
Subtitle Extract plugin (so text subtitles show at once instead of after Jellyfin reads the whole file), and the Intro
Skipper plugin (Skip Intro, and Up Next as the credits start).

### Download quality

Settings → Downloads on a Mac (at its top, Movies or TV Shows picked above), and the server's page of Settings on an
iPhone or iPad (a page for each), has Download Quality, the same on every device. Movies and TV Shows each have:

- **Quality**: 4K, 1080p or 720p. 4K takes a 1080p copy while no 4K one is shared, and swaps it for 4K once one is. A
  lower choice never replaces a copy you have.
- **File Size**: Smaller, Balanced or Largest, the size Radarr or Sonarr goes for when there's a choice. Balanced is
  about 16 GB for a two-hour movie at 4K and 5 GB at 1080p; Smaller about 6 and 2; Largest the biggest copy shared.
- **HDR**: Prefer Dolby Vision, Prefer HDR10 or Either. An HDR copy comes before one without either way.
- **Remux**: the disc's own picture and sound, untouched, 30 to 100 GB a movie, at 1080p or 4K. Off unless turned on.

The helper (`quality`, `setQuality` and `setQualityOption`) changes the quality profile of Radarr's or Sonarr's that
Seerr requests with, its default server's, so new requests take it, and so do the titles on that profile still being
looked for. A title given another profile in Radarr or Sonarr keeps that one.

- Quality changes only the qualities the profile allows (HDTV, WEBRip, WEB-DL and Bluray at the chosen resolutions, and
  their remuxes with Remux on) and its cutoff, and, where no media selector does the upgrading, that it upgrades. Nothing
  under 720p is allowed, nor a disc image. A profile that allows those, as Radarr's own Any does, shows as Custom until
  a choice is made.
- File Size sets the preferred size of each quality from 720p up in Radarr's or Sonarr's quality definitions (130, 45
  and 20 MB a minute at 4K, 1080p and 720p for Balanced; 50, 15 and 8 for Smaller; none, so the largest, for Largest),
  kept within each one's least and most. Quality definitions are the app's own, so this is for every profile in it.
- HDR makes two custom formats of Prism's own the first time, `Prism: Dolby Vision` and `Prism: HDR10` (HDR without
  Dolby Vision), by release name, and scores them in the profile: 60 and 30, 30 and 60, or 40 each. Other formats and
  their scores stay as they were. Scores set another way show as Custom.
- Remux allows the profile's remuxes at the chosen resolutions. The cutoff stays where it was, so a copy you have isn't
  upgraded to one.

What Prism first changes is kept as it was in `quality-before.json`, beside `settings.json`, to put back by hand: each
profile, and the quality definitions.

A new server starts at 1080p, Balanced, Either and without Remux: setup makes a profile named Prism in Radarr and in
Sonarr, from their own Any with only 1080p allowed, and links Seerr to it. A server set up before keeps the profile and
sizes it has.

### The front door

A phone can't use ssh, so the server has a front door for devices: `server/frontdoor.py`. It listens on 127.0.0.1 only,
on port 4171 and port 4172, and `tailscale serve` puts it on your tailnet and nowhere else:

- a TCP forward from port 4172 at the server's tailnet IPv4 address to 127.0.0.1:4172, each connection starting with a
  PROXY protocol line naming the device's address. This is the address the apps use, as it needs no name lookup. It is
  plain HTTP inside WireGuard's encryption.
- HTTPS on port 443 at the server's ts.net name, forwarded to 127.0.0.1:4171, only where the tailnet has HTTPS
  certificates turned on. That certificate puts the server's ts.net name in the public certificate logs.

Every request must come from the server owner's Tailscale login, which `tailscale whois` gives for the device's address;
another login is told which account it is signed in to. While Tailscale gives no answer, its last one for that address
counts, for an hour at most. Every call also carries that device's own key, of which the
server keeps only a hash. The front door hands each request unchanged to the helper, so the helper's list of actions
stays the only list of what may be done. A Mac's key runs the helper as a Mac; any other key runs it as a phone, which
can't make pairing codes or rename the server. Any connected device, a phone too, lists the devices, removes one, and
allows or doesn't allow one asking to connect, a Mac included: what keeps others out is the owner's Tailscale login,
which every request needs first. Replies over 1 KB are gzipped for a device that accepts it.

The hashes are in `phones.json` in the state folder, and the devices asking to connect in `joining.json`. One that is
there and can't be read is left as it is, and a request that would change it is refused: taken for empty, it would be
saved without any device's key.

The front door keeps the helper loaded (`helper.py --serve`), which forks a copy of itself for each call, so a call
takes a few hundredths of a second instead of the fifth of a second it takes to start the helper. It ends once
`helper.py` or `settings.json` changes, or Python is upgraded under it, and the front door starts it again. Until it is
ready, and for downloads and pairing, the front door starts the helper for each request. The front door itself ends
within a minute of a Python upgrade, and launchd starts it again on the new Python: Homebrew deletes the old version,
and a process left on it can't load a module it hasn't yet, so every call that reached a service failed.

Routes:

```
POST   /call        the helper's JSON request; its JSON reply
GET    /save        a download: the helper's reply in a header, then the file
POST   /pair        a pairing code and a name: the device's own key, once
GET    /hello       the server's name, owner and version, and posters for Connect (no key)
POST   /join        a device asks to connect (no key)
GET    /join/<id>   waits up to 25 seconds for the answer; an allowed device gets its key, once (no key)
DELETE /join/<id>   the device stopped asking (no key)
GET    /away/...    a stream the server encodes itself: its playlists and pieces (its address is its key)
GET    /play/...    at the home network's and the public door: Jellyfin's and Audiobookshelf's streams (its key)
```

On a Mac server the front door also says where it is on the local network with Bonjour (`_mediamanager._tcp`, with its
tailnet address and port), so a phone on the same Wi-Fi finds it. The phone still connects over Tailscale.

### Without Tailscale: the public door (optional)

An iPhone or iPad can also reach the server without Tailscale, over the internet, at a public HTTPS address. It's off
unless asked for: setup (or, on a Mac, `install-frontdoor.sh`) with `MEDIA_MANAGER_PUBLIC_PORT=8443` (or `10000`) in its
environment runs the front door with `--public-port 4176` and puts that port on the internet with Tailscale Funnel, at
the server's ts.net name: `https://<name>.<tailnet>.ts.net:8443`. On Linux, for example, the one line of [A server of
your own](#a-server-of-your-own) ending in `| MEDIA_MANAGER_PUBLIC_PORT=8443 sh`; the Docker install's `.env` keeps the
port (`PUBLIC_PORT`) for compose. Funnel needs the tailnet's HTTPS certificates and the `funnel` attribute for the
server in the tailnet's access controls; without them setup says so, leaves the door closed, and the rest works as
before. Run again, it keeps the door as it was; `MEDIA_MANAGER_PUBLIC_PORT=` turns it off and closes Funnel's port.
Another HTTPS proxy of your own works too: `frontdoor.py --public-port <port> --public-url https://<its name>` behind
it.

The public door listens on 127.0.0.1 alone, behind its proxy, and there is no Tailscale login to check, so it lets in
less than the tailnet's:

- every call, download (`/save`) and stream needs the key of an iPhone or an iPad. A Mac's key is refused, as it runs
  the helper as the owner, and so is a TV's, which has the home network's door.
- `/hello` gives the server's name and what it has, without its owner, its tailnet address or posters from its library,
  from a reply at most a minute old.
- only an iPhone or an iPad asks to connect. Each network (an IPv4 address, or an IPv6 /64) may ask five times in ten
  minutes and try a pairing code ten times, and all of them together 30 and 60 times. At most two asks from the
  internet wait at once, apart from the tailnet's five, and a wrong code tried there doesn't count toward the five that
  end it, so a stranger can't fill the list or end the owner's code. The device that asked gets a ticket with its
  number, and only a request with that ticket (`Prism-Ticket`) waits on the answer or calls it off; the front door
  keeps a hash of it in `public-joins.json`, so a restart doesn't lose it. The devices that allow it are told it asked
  over the internet, and it isn't told how many devices the owner has or which one said no.
- no reply says who owns the server or where it is on the tailnet, and the addresses a player is given are the public
  door's own: Jellyfin's and Audiobookshelf's under a key of their own without Jellyfin's sign-in (`/play/<key>/`), as
  the home network's door gives TVs, and the server's own encodings at `/away/<key>/`.

A pairing code then gives the public address too (`public=` in its link): a device without Tailscale pairs there, one
with Tailscale at the tailnet address.

**A code for App Review.** A server shown to someone trying Prism from afar, such as the demo server given to Apple's
App Review, can have a code that pairs several devices over days, beside the owner's own one-time code: `helper.py
--review-code 14` (1 to 30 days) makes one that pairs up to ten iPhones and iPads, and prints it with the public door's
address. On the device: Enter Address, the public address, then Use a Code Instead (and Enter Code, on a device whose
camera would scan one); its link, printed with it, pairs too, from a QR code or opened on the device. Each device it
pairs gets its own key and is listed with the others; wrong tries neither end it nor the owner's code, and the front
door limits them as above. It works at the public door alone, which lets in only iPhones and iPads, so it needs that
door on, and `helper.py --review-code off` ends it at once. Devices it paired keep their keys until they are removed in
Settings → Devices.

### At home without Tailscale: the home network's door

With the door for TVs on (port 4173, see [The TV apps](#the-tv-apps)), an iPhone or iPad without Tailscale connects
there too, at home: Find Your Server lists the server at its address on the Wi-Fi (Bonjour's `_prism-tv._tcp`, the same
as the TVs find), or Enter Address takes it typed, such as `192.168.1.20`. The phone trusts the server's own certificate
the first time, as a TV does, keeps it with its pairing and refuses any other after, its downloads (`/save`) included. It
asks to connect and is allowed on another device as anywhere else, which says it asked on the home network, where
anyone on the Wi-Fi can ask. A server whose door is from before phones (front door release 12 or older) lets in only
TVs there: the phone says to update it. Its key does there what it does on the tailnet,
while a TV's does only what the TV apps do and a Mac's is refused, as it runs the helper as the owner. No reply there
says who owns the server or its tailnet address, and its streams are read on port 4174, under keys of their own, as the
TVs' are. Away from home the server can't be reached at that address, so the phone shows what's downloaded on it until
it's back; with Tailscale or the public door it connects anywhere.

### How the apps reach the server

The apps reach the server over Tailscale, so both the server and each device need it, signed in to the same account. A
Mac reaches the helper the first way that works, in this order:

1. **On the server itself**, it runs the helper directly: `~/media-server/state/helper.py`, or another path saved with
   `defaults write <bundle id> helper /path/to/helper.py`.
2. **With a key**, it calls the front door over HTTP, as a phone does. The key comes from Connect, or, for a Mac with
   ssh (below), from the helper itself: at launch, a Mac with ssh and no key asks the helper over ssh for one
   (`pairMac`), as a call through the front door takes a few hundredths of a second where one over ssh takes about
   0.7 s. That Mac is then listed in Settings → Devices like any other. A server too old to pair it leaves it on ssh.
3. **Over ssh**, when its `helper` default names a host: `defaults write <bundle id> helper <host>:<path>`, for example
   `my-server:media-server/state/helper.py`, where `my-server` is an ssh host that signs in with a key and never asks
   for a password. The app runs `ssh -T -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=15 <host> <path>`
   and sends the request on standard input. A Mac with ssh also falls back to it when the front door doesn't answer or
   its key was removed; a removed one pairs itself again at its next launch. A call the front door took whose reply
   was lost goes a second time over ssh. The helper refuses a change made twice, so the app can then say a change was
   refused that went through, and a restart that had finished runs once more.

The bundle id is `<BUNDLE_ID_PREFIX>.MediaManager` (see [Building the apps](#building-the-apps)). An iPhone or iPad
always uses the front door. Each Mac and phone gets its own Jellyfin sign-in, named after the device in Jellyfin's
Devices list, made once through Quick Connect; removing the device there signs it out, and its next Play signs it in
again. Streams come straight from Jellyfin and Audiobookshelf at the server's tailnet address, except one the server
encodes itself (below), which comes from the front door; the helper only starts and stops each stream and
passes on where it stopped.

With Quality on Automatic, the server picks where a stream starts by where the device is, from the path Tailscale says
its packets take. On the server's own network (home) it starts as the original. Away, or through one of Tailscale's
relays, it starts at 12 Mbps at most, or at 70% of what that network last carried if that is less, or as the original
if that network carried it with a fifth to spare. While a stream plays away, the app tells the server the link's speed
(`link`) every two minutes at most, and the server keeps it for that network for 30 days. From there it follows the link
for as long as the movie plays: down when the link can't carry the stream and what has been fetched runs low, and back up
when it can. That is at most every 10 seconds, and each step down makes the next step up wait twice as long, up to five
minutes, so a link that comes and goes doesn't keep restarting the picture (`tests/automatic-quality.swift` checks this
rule on made-up links, on a Mac). The Quality menu's Automatic says what streams, such as "Automatic · 4K HDR · 12 Mbps".

Under a cap below the file's own bitrate, a Mac server encodes the stream itself where it can: HEVC from the Mac's
hardware encoder, 10-bit with HDR10 or HLG kept for an HDR title, in 1-second pieces that the front door hands out as
the player comes to them. A phone playing an HDR title also gets an SDR twin for a screen without HDR; its player picks
one, and only that one is encoded. The rest, and every capped stream on a Linux server, Jellyfin re-encodes to H.264,
with HDR mapped to SDR. While a stream the server encodes plays, the front door holds qBittorrent's uploads to 2 Mbps,
so torrents don't take the home connection's upload, and puts the limit back two minutes after, unless it was changed
meanwhile.

A play from a resume point starts quickly: for a Mac's stream from Jellyfin, the server asks Jellyfin for the piece
that holds the resume point before it replies, so the encoder starts once, there (about 0.2 s, where it took 0.7 to
1.2 s), and for a stream it encodes itself, the front door starts the encoder there. The players start once they have
2 seconds of picture. Each play's steps, in milliseconds, go to `play-times.log` in the helper's state folder, with what
the device was told when a play was refused. It keeps the last few hundred plays.

### Faster away from home (optional)

Away from home, a device reaches the server directly when its network and the server's allow it. When neither will take
a connection from outside, as on some hotel, office and cell networks, with a home router that has UPnP and NAT-PMP off,
Tailscale sends the traffic through one of its own shared relays, which are slow: measured back to back from one home
connection, 1.1 MB/s that way against 2.1 MB/s through a relay of your own. Prism works either way and needs neither of
these:

- **Turn on UPnP or NAT-PMP on the server's router.** Devices then reach the server directly from most networks, and
  the server's upload is the limit.
- **Or run a Tailscale [peer relay](https://tailscale.com/docs/features/peer-relay)** on a computer with a public
  address, such as a small cloud server. Traffic that can't go directly then goes through it instead, still encrypted
  end to end. The server's upload is still the limit. First add the relay's tag and a grant to the tailnet policy
  (Access controls in Tailscale's admin console). Naming the server is enough, since one end with the grant can use
  the relay for both:

  ```json
  "tagOwners": { "tag:relay": ["autogroup:admin"] },
  "grants": [
    {
      "src": ["<the server's tailnet address>"],
      "dst": ["tag:relay"],
      "app": { "tailscale.com/cap/relay": [] }
    }
  ]
  ```

  If the policy still has Tailscale's default rule that lets every device reach every other (`"src": ["*"]`), change
  that `src` to `["autogroup:member"]`, so the relay, a tagged device facing the internet, can't open connections to
  your devices. Then, on the relay, let UDP port 40000 in through its firewall and run:

  ```sh
  sudo tailscale up --advertise-tags=tag:relay
  sudo tailscale set --relay-server-port=40000
  ```

  `tailscale status` on the server shows `peer-relay` for a device that uses it.

### Offline

When the server can't be reached (no network, Tailscale off, the server asleep), the apps open straight into what is on
the device and play it. A download played before the app knows the server is away waits a few seconds for it first: 3
on a Mac (6 with both a key and ssh), 5 on a phone. They tell by themselves: a `ping` decides, sent when the network
changes, when a call goes unanswered, and every 15 seconds while offline (on a Mac, while a window is on show or a
download waits for the server). A connection that drops for a moment changes nothing: the server is taken for away once
nothing has answered for four seconds, with or without a network, and a read the drop cut off is asked for again. While
offline only the ping goes out, and every other call returns at once.

The last good reply to each call the screens open with is kept on the device (the library, the books, each show's
episodes and each episode's own page, each title's ratings), so screens show at once, online too, while they read again behind. Offline, the apps
cover their tabs with one Offline screen of what is on the device, in Home's posters and backdrops: that the
server can't be reached, when it last answered and Try Again (on a Mac in the toolbar, where the tabs were, over what
was last watched), then shelves of what waits to download, what is part way through, the movies, the shows (each opens
its episodes) and the books. A picture plays; Remove, in its menu, asks first. The tabs come back by themselves once the
server answers, on the page that was open, as far down it and with the same search; a page still loading when the
server went fills in then. The apps keep what the last ping found, so one closed away from the server opens straight on
the Offline screen, and opened back home, it shows the tabs within about a second.
Places watched or listened to offline go to Jellyfin and Audiobookshelf when the server answers again, unless the title
was played somewhere else since. That holds for a download removed meanwhile: its place is kept until the server has had it.
The replies kept go when the device disconnects or is removed, as the server it connects to next may be another. Its
downloads stay, and a place the next server has no title for is dropped.

A movie or episode downloads as one MP4 file: the original where the device plays it (HDR and Dolby Vision kept), or a
smaller copy the helper makes with Jellyfin's ffmpeg. Its text subtitles are packed into the file once they arrive, so
Apple's menu lists them by language. A book downloads with every format it has: the audiobook as one AAC file with its
chapters, and the ebook with its read-along timings, so Listen Along works offline for a book already matched.

On a Mac, downloads and remembered replies are in `~/Library/Application Support/<bundle id>/` (`Downloaded/` and
`Remembered/`), pictures in the caches folder, and this Mac's key in the Keychain (service `<bundle id>.pairing`).

The downloads folder holds a folder for each download and the list of them, `index.json`. When the app opens it removes
only what it names as unfinished and nothing waits for: a Mac's `partial-` folders, a phone's `resume-` files and
`arrived-` folders without their note. A folder the list doesn't name stays, and so does a download that arrived whose
note can't be read, though nothing shows it until a build reads the note. A list that is there and can't be read (one
a later build kept, or a phone not unlocked since it started) is left as it is, with everything in the folder: the app
keeps nothing over it and downloads nothing until it reads, which a phone tries again each time it opens. It says so
once each time it runs, and again when a download is asked for.

On an iPhone or iPad, downloads are in the app's `Library/Application Support/Downloaded/`, left out of the device's
iCloud and computer backups: the folder, each download, each of its files and each kept ebook are marked
`isExcludedFromBackup`, again each time the app opens, as a file written anew can come without the mark.

On an iPhone or iPad connected to a Mac by cable, Finder shows the downloads under their names (the device in the
sidebar, then Files, then Prism): "Heat (1995).mp4", "The Bear - S02E06 - Fishes.mp4", "Dune - Frank Herbert.m4b".
Each is a hard link to the download's own file in the app's Documents folder, so it takes no more room and copies off
as it is, with its subtitles packed in. One deleted there comes off the device when the app next opens; one renamed
keeps its new name; a file dropped in is left alone (the app doesn't play it). When the folder can't be listed, nothing
in it is taken for deleted. `tests/finder-files.swift` checks this folder's rules on a Mac.

## A server of your own

`setup.sh` sets up a server on a Mac with Apple silicon and macOS 15 or later, or on a 64-bit Intel, AMD or ARM computer
running Linux, in one line:

```sh
curl -fsSL https://raw.githubusercontent.com/chetangoel01/prism/main/setup.sh | sh
```

or, from a copy of this repository, `sh setup.sh`. The one line runs whatever `main` holds when you run it, so running
it again later also brings setup's newer version; `sh setup.sh` from a copy runs that copy and nothing newer. On a Mac with macOS 27, Prism can run it for you (install it
first, see [Before you start](#before-you-start)): Make This Mac the Server, under Connect, opens Prism's setup window.
**Set It Up for Me** asks the same questions there and runs setup with no Terminal (see [How Prism's setup window
runs setup](#how-prisms-setup-window-runs-setup)); **Show Me the Commands** gives a line that runs the `setup.sh`
inside Prism.app, so both ways set up the same server, and the window ticks off each step as setup goes. Either way the
window can be closed: setup keeps going, and the menu bar item shows it. On a Mac that has no server or key yet, a run
that stopped or failed opens the window again once at Prism's next launch, with Carry On or Try Again; until setup is
ready, Connect and the menu bar say how it stands, and a click on Prism in the Dock shows the window. On the server
afterwards, Window › Prism Setup opens its last page.

Setup takes 10 to 15 minutes, the longer with a VPN. It is safe to run again: a run that stopped carries on where it
left off, and a run on a working server keeps its password, keys and settings and changes only what changed. It also
keeps a newer helper and front door than the ones it brings, and says so: `server/helper.py` and `server/frontdoor.py`
each start with `RELEASE = N`, raised by one with every change to that file, and setup keeps the installed pair when
either one's is higher (a file without the line counts as 0).

- **What it needs first.** About 10 GB free, with your media on top. On a Mac, Homebrew, unless Prism's setup window
  runs setup, which installs Apple's command line tools and Homebrew too; setup installs Homebrew's Python, Tailscale
  and the rest itself, and asks for the Mac's password once, only when something needs root (Tailscale's service,
  keeping the Mac awake and the VPN, and from Prism the command line tools and Homebrew). On Linux:
  Python 3.10 or later, Docker Engine that you can use without sudo (in the `docker` group, after logging in again), and
  Tailscale signed in with you as its operator (`sudo tailscale up --operator=$USER`). Tailscale's own installer says
  `sudo tailscale up` without `--operator`, but setup needs it to share the server on your tailnet without sudo; if
  Tailscale is already signed in, `sudo tailscale set --operator=$USER` adds it. `setup.sh` names each one that is
  missing and where its install is. Compose comes with the server's image, so Docker Engine alone is enough, and setup
  never needs sudo on Linux. Without Docker's buildx, setup says so and uses Docker's older builder; install buildx
  (`docker-buildx-plugin` from Docker, `docker-buildx` on Ubuntu) to keep setup working once Docker removes that
  builder.
- **What it asks.** What the server is for: movies, TV shows and books, each a yes unless you say no, and at least one
  (run again, Return keeps the answers from before). Then where they go (`~/Media` unless you say), what your devices
  should call the server, and where the VPN's WireGuard config file is. Downloads need a WireGuard VPN with port forwarding, such as
  Proton VPN; on Linux it has to be Proton VPN, the provider Gluetun asks for the port. The config can be skipped: the
  server then streams and takes requests but doesn't download, and running setup again with a config turns downloads on.
  A path to no file, or to a file that isn't a WireGuard config, is asked for again, and a file dragged in from Finder
  works. Run again, Return keeps the tunnel (on Linux, Gluetun's key) from before. On a Mac, last, whether TVs, iPhones
  or iPads on its home network use the server without Tailscale: yes opens the front door's door for them (see [The TV
  apps](#the-tv-apps)), and run again, Return keeps the answer from before. On Linux a media folder with an
  apostrophe in its path is asked for again, as Docker can't be given one. A media folder in Documents, Desktop
  or Downloads, which macOS asks each service about, gets a word on that before setup makes anything there, and "Use it
  anyway? [Y/n]".
- **What it sets up.** What the kinds of media chosen need, each joined to the others: for movies, Radarr; for TV shows,
  Sonarr; for either, Jellyfin to watch them, Seerr for requests and Bazarr for subtitles; for books, Audiobookshelf
  and Shelfmark, which finds books through Open Library and gets them through Prowlarr's sites and qBittorrent, into
  the book folder (no direct-download sites).
  Every server has Prowlarr, and with a config, qBittorrent behind the VPN; then the helper and the front door, shared on your tailnet with
  `tailscale serve`. Everything is in `~/media-server`: `data/` holds the services' own settings, `state/` the helper's
  (with `settings.json`), and on a Mac `apps/` the programs themselves. Setup's log is
  `~/Library/Logs/media-server/setup.log` on a Mac and `~/media-server/logs/setup.log` on Linux. A command that fails
  stops setup with the last five lines it printed and the log's place. Setup and the apps say Prism; the server's own
  parts keep the name Media Manager: the LaunchAgents `local.media-manager.*`, the folder `~/media-server`, the
  container `media-manager`, and the API key and app name Jellyfin lists. Set up again with more kinds (in Terminal,
  or Kinds of Media in Server Details on the server's Mac), setup adds what the new ones need; with fewer, it stops
  the services only the others needed and keeps their media, settings and programs; the apps then show only the kinds
  the server is for (no TV Shows tab on a server for movies alone, and no Discover on one for books alone).
  - On a Mac, each service is a LaunchAgent (`local.media-manager.<service>`) that starts at login, and Tailscale,
    unless it is already signed in, runs as Homebrew's root service, so it starts at boot. The VPN is a WireGuard tunnel
    run by a root LaunchDaemon (`server/vpn.py`, installed by `server/install-vpn.sh`), which keeps qBittorrent on the
    tunnel and on the port it forwards, and binds it to nothing while the tunnel is down. Programs that use the media
    are signed with an identity setup makes on that Mac, so a permission macOS gives them outlasts updates. As each
    service starts, macOS shows a notice and lists it under Login Items in System Settings, as setup says: by the
    service's name, as Seerr and Audiobookshelf run on copies of Node named for them and Bazarr and Shelfmark on copies
    of Python, while the weekly update and the
    VPN's daemon show as python3. A Mac comes set to sleep, and a server asleep can't be reached, so setup's root step
    keeps it awake while it's plugged in (`pmset -c sleep 0`; the display still sleeps) and, where the Mac can, has it
    start up by itself after a power cut (`pmset -a autorestart 1`). Turn on automatic login, as setup's last lines
    say, so the server comes back by itself after a power cut; with FileVault on, macOS can't log in by itself, which
    the setup window's last page says.
  - On Linux, each service is a container from `server/compose.yml`, on the host's network at the same addresses as on
    a Mac, which Docker starts again at boot. Pulling the images is tried three times, 15 seconds apart, as a registry
    can refuse a pull for a moment. The helper and the front door run in an image built from `server/Dockerfile`.
    qBittorrent runs inside Gluetun's network, and `server/port-sync.py` keeps it on the port the VPN forwards and
    reconnects the VPN when it has none.
- **Ports.** Each service listens on 127.0.0.1 only, except Jellyfin and Audiobookshelf, which devices stream from at
  the server's tailnet address. Those two listen on every address, so they also answer on your home network, each
  behind its login. Setup stops if another program already has one of these ports.

  | Service | Port |
  | --- | --- |
  | Jellyfin | 8096 |
  | Radarr | 7878 |
  | Sonarr | 8989 |
  | Prowlarr | 9696 |
  | Seerr | 5055 |
  | Audiobookshelf | 13378 |
  | Shelfmark | 8084 |
  | Bazarr | 6767 |
  | qBittorrent | 8080 |
  | The front door | 4171, and 4172 for the tailnet forward |

- **The password.** One password signs in as admin to every service's web page. Setup shows it at the end of the
  first run that finishes, and after that says only where it is. It keeps it in your login Keychain as "Prism" on a Mac
  ("Media Manager" on one set up under the app's old name, where setup still finds it), or in `~/media-server/password`
  (mode 600) on Linux. Prism's setup window never writes it to the log: its last page shows it from the Keychain. On the
  server itself, Radarr, Sonarr and Prowlarr open without it, and on a Mac so does qBittorrent, which the helper and the
  VPN's daemon call that way: any program or account on that computer can use them, so a server belongs on a computer
  that's yours alone.
- **What is left to do.** Unless Prowlarr has one already, add an indexer in Prowlarr at http://127.0.0.1:9696, so
  Radarr and Sonarr can find what you request. That address is the server's own; on a Linux server without a screen, reach it from another computer with
  `ssh -L 9696:127.0.0.1:9696 <server>`, then open http://127.0.0.1:9696 there. Then pair your iPhone with the code
  setup shows at the end (see [Connecting](#connecting)). In Terminal the end starts with that code and its QR code,
  then "Your server is set up", then, with downloads on, the VPN's state (up and the port it forwards to qBittorrent, up
  with no port, or why it isn't up), then the password and "Still yours to do", so a terminal of 24 lines still shows
  them. Prism's setup window ends on a page with these, a pairing code that renews itself, and automatic login when it's
  off. When downloads are off, its row has Choose VPN File…, which runs setup again with that file to add the VPN.
- **Updates.** On a Mac, a weekly LaunchAgent (`setup.py --update`) moves Radarr, Sonarr and Prowlarr to their newest
  releases within the major version setup installed, and Bazarr within its minor version. On Linux the images are pinned
  and move only when setup is updated and run again.

The optional parts in [Optional parts](#optional-parts) that setup doesn't install are added to `settings.json` by hand.
A `settings.json` that is no longer JSON after that (a stray comma) stops setup, which leaves the file as it is and
says so; setup writes its own files whole or not at all.

### How Prism's setup window runs setup

Set Up writes the answers to `~/media-server/state/setup-answers.json` (mode 600): `media`, the folder's full path,
`name`, `vpn`, the path of the app's copy of the WireGuard file, `~/media-server/state/setup-vpn.conf` (mode 600,
deleted once the tunnel has its own), or null, and `tvs`, true or false, whether TVs, iPhones and iPads on the home
network use the server without Tailscale, and `kinds`, what the server is for: one or more of `movies`, `shows` and
`books`. Without `tvs`, as from a Prism from before it, the front door keeps the door it had; without `kinds`, setup
keeps the ones given before, or on a server set up before it asked, all three. The app makes a folder for each kind and
`downloads` in the folder, so setup never touches it and macOS asks only about the programs that use it. It copies its
own `setup.sh` and `server/` to `~/media-server/source`, so an update to the app can't change them mid-run, and starts
`sh ~/media-server/source/setup.sh --answers <answers file>` as the LaunchAgent `local.media-manager.setup`, loaded with
`launchctl bootstrap` from `~/media-server/state/setup-agent.plist`, so it never runs at login; its output goes to
setup's log.

`setup.sh --answers` checks the Mac, the free space, setup's ports and any Jellyfin it didn't install, then does
everything that needs root in one step, `server/as-root.sh`. For that it asks Prism, whose process the job names in
`MEDIA_MANAGER_APP`: Prism builds the same command from its own copy of the hashes and runs it through macOS's password
dialog, which names Prism and what needs root this time, then writes the status and what root said to
`~/media-server/state/setup-root-reply`. Without Prism (as `tests/vm.py` runs it), setup.sh asks through `osascript`
itself. Root copies `as-root.sh`, `install-vpn.sh` and `vpn.py` into a folder only it can change and runs them only
once each matches the SHA-256 that `build.sh` put in the app's signed `Info.plist` (`SetupRootSHA256`),
passed in the job's `MEDIA_MANAGER_ROOT_SHA256`. Homebrew comes from its `.pkg`, installed only when
`pkgutil --check-signature` names Homebrew's Developer ID. Tailscale's service runs as root with you as its operator,
so the sign-in and `tailscale serve` that follow need no root. The hashes cover setup's own three files, not Homebrew:
the Tailscale part runs your Homebrew's `brew services start tailscale` and `tailscale` as root, and the service they
start runs from `/opt/homebrew`, which your account can change. The VPN's daemon runs root's own copies of
wireguard-go and wg, taken from Homebrew when it's installed. Then setup.sh becomes `setup.py --answers`, which takes
the answers from the file and asks nothing. Stop sends SIGINT to setup.py; Carry On starts the job again with the same
answers.

Both ways, from Prism and in Terminal, setup writes its progress to `~/media-server/state/setup-progress.jsonl`, which
the window follows: setup.sh starts the file at each run, and `as-root.sh` and setup.py append to it. Each line is one
JSON event:

- `t`, `step`, `state` (running, done, skipped, asking, failed or stopped) and `detail`, a sentence; `error` on a
  failure.
- From setup.py, `progress` (0 to 1) and `left` (seconds), from each step's time on a base Mac.
- By step: `run` carries the run's `mode` (`app` or `terminal`) and `pid`, setup.py's own once it starts, which Stop
  signals; `password` asking, in a run Prism started, carries the `parts` that need root and the `app`'s process;
  `tailscale` asking carries the sign-in's `link`; `allow.<program>` (helper, jellyfin, radarr, sonarr,
  qbittorrent, audiobookshelf, shelfmark, bazarr) carries `listed`, the program as macOS names it, and `pane`, its Files & Folders
  setting, or one `allow` skipped stands for them all when the folder is on this Mac's own disk outside Documents,
  Desktop and Downloads; `ready` carries the server's `name` and `todo`: `indexer` (with `url`, while Prowlarr has
  none), `vpn`, `autologin` and `password`.
- The other steps are `checks`, `questions`, `password`, `clt`, `homebrew`, `python`, `vpn`, `jellyfin`, `radarr`,
  `sonarr`, `prowlarr`, `bazarr`, `seerr`, `audiobookshelf`, `shelfmark`, `qbittorrent` and `frontdoor`; a service the
  kinds chosen don't need is skipped with `unneeded`. A run ends with `run` done,
  failed or stopped; one with no end whose process is gone stopped with its Terminal or the Mac. `setup.py --update`
  writes none.

### The front door's own ssh key

On a Mac server, a LaunchAgent's processes can stall reading an external media drive, so book covers, ebooks and
read-along through the front door can hang. The front door avoids that by reaching the helper over `ssh 127.0.0.1`, as a
Mac does, with a key of its own that `authorized_keys` ties to the helper alone. This needs Remote Login on. On the
server:

```sh
ssh-keygen -t ed25519 -N '' -C 'Media Manager front door' -f ~/media-server/state/frontdoor-key
sh server/install-frontdoor.sh
```

`install-frontdoor.sh` prints a command that adds the key's line to `~/.ssh/authorized_keys`, restricted to the helper
and to 127.0.0.1. Run it, then run `install-frontdoor.sh` again. Until then, or if ssh doesn't answer when the front
door starts, calls run the helper directly. Pairing and downloads always do. Calls over this ssh key don't use the
helper the front door keeps loaded, so each one starts the helper.

### Uninstalling

**Uninstall Prism…**, at the bottom of Prism's settings (General), takes Prism off the Mac, and the server setup made
there, if there is one. So does this line in Terminal, which asks first:

```sh
curl -fsSL https://raw.githubusercontent.com/chetangoel01/prism/main/uninstall.sh | sh
```

or, from a copy of this repository, `sh uninstall.sh`; `--list` says what would go and changes nothing. Both say what
they will remove and what stays before anything goes, and ask for the Mac's password once, first, only when something
needs root, so a password not given leaves everything as it was. What goes: Prism, with its settings, pictures and
offline downloads; the services and their LaunchAgents; `~/media-server` and the server's logs; the VPN's daemon and
its folder; the server's password and signing keychain in the Keychain; the front door's key in
`~/.ssh/authorized_keys`; and what setup installed outside `~/media-server`: Homebrew's packages (Jellyfin with what
its app keeps, which Homebrew moves to the Trash), Tailscale's service (this Mac signs out of the tailnet), Homebrew
itself once nothing else is in it, Apple's command line tools once Homebrew is gone, and the Mac's sleep on power as it
was. What was on the Mac before setup stays: a Homebrew of your own, and its packages, a Tailscale of your own, which
keeps everything but the server's two entries in `tailscale serve`, and anything setup didn't install. A package setup
installed that one of yours needs stays too, and the uninstall says which.

The media stays unless you ask: in the app, Also delete my media, which is off; in Terminal, a second question,
`[y/N]`, or `--media` (`--keep-media` to keep it without asking, `--yes` to ask nothing). It deletes only the
`movies`, `shows`, `books` and `downloads` folders setup made in the media folder, by those names as setup wrote them
(a Mac's disk ignores case, so with your home folder as the media folder, `~/Movies` and `~/Downloads` stay), and that
folder if nothing else is left in it, unless it's your home folder. Where a size would take du more than a minute, as
on a slow network disk, the list goes without it. macOS keeps its own record that Apple's command line tools were installed (their receipts in
`/Library/Apple`) and their empty `/Library/Developer` folder, so Software Update may still offer them after they're
gone.

Setup knows what it installed because it writes it down: `~/media-server/state/setup-added.txt`, made at its first run,
gets a line for each thing it installs outside `~/media-server` (`clt`, `homebrew`, `formula NAME` for each formula
Homebrew installed, those that came with one too, `cask NAME`, and `power SLEEP AUTORESTART`, the values it changed).
On a server set up before that file, the uninstall finds the rest by when each was installed: since `~/media-server`
was made and before the file was, Homebrew and the command line tools by their package receipts and a formula by its
`INSTALL_RECEIPT.json`, when it's one setup installs or came with one; and Jellyfin by `setup.json`, as setup never
takes over a Jellyfin it didn't install. As the file is yours to change and root acts on it, `homebrew` and `clt` count
only where their receipts say they were installed after setup began. Where Homebrew can't list its formulae, setup
records only those it asked for; and what Homebrew installed before it failed is recorded too. The caches its builds left in your home folder before they kept them in
`~/media-server/apps` go the same way, and so do the keys Jellyfin's .NET keeps in `~/.aspnet/DataProtection-Keys`.
When something can't go, the uninstall says what and why; Prism also writes what the program it ran said, as `detail`
lines in its progress file. Then `setup-added.txt` and `setup.json` stay in `~/media-server`, and the rest of it goes,
so running the uninstall again, once what kept it is fixed, finishes. Should the part that needs root stop on anything
else, the uninstall removes nothing more, and running it again goes on from there. `server/uninstall-root.sh` holds these rules and does the part that needs root;
Prism runs it as it runs setup's (see [How Prism's setup window runs setup](#how-prisms-setup-window-runs-setup)),
checked against `UninstallRootSHA256` in its `Info.plist`, then starts `uninstall.sh` from a copy of its own and quits
when only Prism's own files are left, which `uninstall.sh` removes once it has. The uninstall is for a Mac: a server on
Linux is its Docker containers and `~/media-server`, which it doesn't remove yet.

## Connecting

### Building the apps

The apps need an Apple silicon Mac with macOS 27 or later and Xcode with the macOS 27 and iOS 27 SDKs. The iPhone and
iPad app needs iOS 27.

```sh
./build.sh
open build/Prism.app
```

`build.sh` compiles `Sources/` with `swiftc`, compiles the icon, and signs the app for local use only, so build it on
the Mac that runs it or copy it with `scp` or `tar` rather than downloading it. To keep it, copy `build/Prism.app` to
`~/Applications`.

```sh
ios/build.sh sim        # for the simulator (the default)
ios/build.sh device     # for an iPhone or iPad, signed by Xcode's own account
ios/build.sh unsigned   # unsigned, to sign with ios/sign.sh
ios/build.sh store      # for the App Store, UPLOAD=1 to send it to App Store Connect too
ios/sign.sh ios/build/DerivedData/Build/Products/Release-iphoneos/MediaManager.app <UDID>
```

Each prints the built app's path. `ios/sign.sh` signs an unsigned build with Xcode's wildcard development profile for
your team and the matching Apple Development certificate in this Mac's keychain, then installs it on the device whose
UDID you give (`xcrun devicectl list devices` names them).

Signing reads `Signing.xcconfig`: `BUNDLE_ID_PREFIX`, the start of both apps' bundle ids (`com.example` unless you
change it), and `DEVELOPMENT_TEAM`, the team that signs the iPhone and iPad app. Put your own values in an optional
`local/Signing.xcconfig`, which is read after it, the last value winning. The Xcode project, `build.sh` and
`ios/sign.sh` all read them this way. A device build needs `DEVELOPMENT_TEAM`.

`ios/build.sh store` archives a Release build and exports an `.ipa` signed for the App Store by Xcode's own account,
which makes the distribution certificate and profile it needs (the app's record in App Store Connect comes first). It
leaves out the words the screen tests start the app with (`MEDIA_MANAGER_STATE`, see `ios/MediaManager/Preview.swift`),
so the store's app has nothing a person can't reach. Its build number is `BUILD`, or the day and the minute of the day
in UTC (`20270101.1125`), as each upload needs a higher one; `UPLOAD=1` sends it to App Store Connect with Xcode's
account. The app says it uses no encryption but the system's (`ITSAppUsesNonExemptEncryption`), so no export question
comes with each upload.

### Making a release

`release.sh` makes the Mac app's download: `build/Prism.dmg`, with Prism.app inside signed with your Developer ID, with
the hardened runtime, and both notarized by Apple and stapled, so a Mac that never saw Xcode opens it with no warning,
offline too; and `build/Prism.dmg.sha256`, which `install.sh` checks.

```sh
./release.sh              # build/Prism.dmg, notarized
./release.sh --publish    # and a GitHub release of this commit, which install.sh then downloads
./release.sh --test       # a copy for tests/vm.py fresh, not notarized
```

It needs a paid Apple Developer Program membership's **Developer ID Application** certificate, of the team in
`DEVELOPMENT_TEAM`, in this Mac's keychain (Xcode › Settings › Accounts › Manage Certificates, or Certificates on
developer.apple.com with a signing request made on this Mac; only the account holder can make one), and notarytool's
saved login, made once:

```sh
xcrun notarytool store-credentials prism-notary --apple-id <your Apple ID> --team-id <your team>
```

which asks for an app-specific password, made at account.apple.com. A release's version is its commit's date, as
2026.12.25, and its build number the count of commits up to it; `PRISM_VERSION` names another, as a second release on
one day needs. `--publish` wants `gh` signed in and the commit on `main`.

### An iPhone or iPad

Install Tailscale on the device and sign in with the server's account, unless the server has a public address (see
[the public door](#without-tailscale-the-public-door-optional)). With no key yet, the app opens on Find Your Server:

- **Nearby** lists the servers whose front doors say where they are on this network (a Mac server, with Bonjour), one
  row for each address, with the address under the name when two servers share one. A row opens Connect, and the back
  button returns to Find. With none yet it says it is looking, after eight seconds what to check, and with Local Network
  off for Prism, that it is, with Open Settings.
- **Scan Code** reads a pairing code's QR code, and the Camera app opens its link too.
- **Enter Address** takes the server's tailnet address and port 4172, which needs no name lookup, or its ts.net name,
  which needs Tailscale's DNS on the device and HTTPS certificates on the tailnet, or the server's public address
  ([the public door](#without-tailscale-the-public-door-optional)), such as its ts.net name on port 8443, which needs
  no Tailscale, or at home the server's address on the Wi-Fi, such as `192.168.1.20` (port 4173 unless given), which
  works only at home ([the home network's door](#at-home-without-tailscale-the-home-networks-door)). Given something
  else, such as a `.local` name or a name that only starts with a tailnet address, it says what to type instead. A pairing link is read the same way; one with a public address uses
  it when the device isn't on Tailscale.

Under them, one line says how to get a server: Prism on a Mac, or [setup's one line](#a-server-of-your-own).

A server picked opens Connect: its name and owner, its newest posters, and Connect, which asks to join and shows a
4-digit number until another device answers. Allow it on any device already connected (or on the server Mac, in Settings
→ Devices) once that device shows the same number. Allowed, the device gets its own key, kept in its Keychain, and
Welcome shows once: what the app does, and whether downloads may use cellular data. While it waits, Cancel in the top
bar takes the request back, and a line says when the server stops answering. Denied, it is back on Connect with a card
naming the device that turned it down; after five minutes, or if the server stopped answering, the card says that.
Before asking, Connect checks the device is on a tailnet; if not, it says Tailscale is off, with Open Tailscale. At a
public address it checks nothing of Tailscale's, says the server is over the internet, and shows no posters; at a
home network address, nothing of Tailscale's either, and it says the server is on the home network. A
server on an older Prism, from before joining, says it needs setup run on it again, with Use a Code Instead, which
opens code entry with the server's address filled in.

A pairing code connects a device without anyone allowing it. Setup shows one, with its QR code, at the end. A Mac makes
one in Settings → Devices → Add with a Code…, and on the server `helper.py --pair` prints one:

```sh
~/media-server/state/helper.py --pair                                          # a Mac server
docker exec media-manager python3 ~/media-server/state/helper.py --pair        # a Linux server
```

A code works once, for ten minutes, and gives one phone or iPad its own key. The server keeps only its hash.

Settings → This iPhone (This iPad) has Disconnect…, which takes the key off the server where it answers and forgets
it either way; when the server isn't answering, it says the server still lists the device until it is removed in
Settings → Devices on another device. A device removed on another one lands back on Connect, saying which device
removed it, or the server's name when none did.

### A Mac

On the server Mac itself, Prism runs the helper directly and needs nothing else. On another Mac, the window shows
Connect instead of Home when the Mac has no key and no ssh host saved, so nothing could answer it: a new Mac, one
removed on another device, or one whose key is gone from its Keychain. A Mac with an ssh host saved and no key shows
Connect only when it has never reached a server and its first ping went unanswered. Connect has three checks:

1. **Tailscale is on**, read from the Tailscale app's own command line tool, or Homebrew's, with Open Tailscale or Get
   Tailscale when it isn't. With Homebrew's Tailscale and no app, it says to run `tailscale up` in Terminal.
2. **The server answers**: each online device on the tailnet is asked for `http://<its address>:4172/hello`, two
   seconds each, all at once. Choose picks another when several answer, and Enter Address… takes one typed (the tailnet
   address and port, or the ts.net name) when none does. A server on an older Prism shows that it needs an update, by
   running setup on it again. A server on another Tailscale account says so and offers Enter Address… for another.
3. **A key for this Mac**, made when it connects and kept in this Mac's Keychain.

Connect This Mac asks to join as a Mac and shows the 4-digit number until another device allows it, as on a phone, with
a line when the server stops answering. Denied, it says which device didn't allow it ("Mac mini didn't allow this
Mac."). Connecting is when the Mac asks to show notifications, for devices asking to connect. A Mac removed on another
device forgets its key and opens on Connect, saying which device removed it, or the server's name when none did. A Mac
can instead reach the helper over ssh (see [How the apps reach the server](#how-the-apps-reach-the-server)). A Mac using
ssh never sees Connect: it pairs itself at launch, is listed in Devices, and goes on over ssh if it is removed.

### Allowing a device

A device asking to connect shows on every connected device: on a Mac as a notification with Allow and Don't Allow, which
opens Settings → Devices when clicked, at the top of the menu bar item's menu, whose Allow submenu stays open while the
menu is (two minutes at most), and in Settings → Devices with its number; on an iPhone or iPad as a sheet over every
tab. Allow on a notification needs the device unlocked first; Don't Allow doesn't. Settings → Devices lists the server
and every device with a key, with when each was added and last seen, and Remove… takes a device's key away, so its next
call is refused (a Mac with ssh goes on over ssh). A request lasts five minutes, a device asks once at a time, and at
most five wait for an answer at once. One that asked at the public door says it's over the internet, on the sheet, the
row and the notification, as anyone who finds that address can ask: allow it only if it's yours. One that asked at the
home network's door says so the same way, as anyone on the Wi-Fi can ask there.

## Checking with the stand-in suites

The suites in `tests/` check the apps and the server without touching a real one. Most run against the stand-in,
`tests/fixture/stand-in.py`, which takes the server's place: it answers every call from made-up captured replies in
`tests/fixture/` (a library of films, shows and books in the public domain or made up), fakes downloads that are
running, paused, queued and failing, and plays a test pattern or a tone it makes with ffmpeg. Pausing, requests,
deleting and settings change only its own state file in the temporary folder, so nothing real changes. It is named Media
Server by default, and its own devices are made up (“Alex’s iPhone”, “Alex’s iPad”).

The suites that check the helper itself run `server/helper.py` from this checkout in a temporary state folder with a
made-up `settings.json`, against small fake services on spare ports, so they never ask a real service. Each saves what
it found under `results/` and, where it checks, prints PASS or FAIL for each check and exits 1 if any fails.
[tests/failure-modes.md](tests/failure-modes.md) lists the ways things can go wrong, by number; the suites' docstrings
name the numbers they check.

### Looking at the Mac app

```sh
./build.sh
tests/preview.sh
```

This opens the built app on the stand-in. `tests/setup-screens.py` photographs Prism's setup window in each state, light
and dark, into `results/setup-screens/`, from made-up progress events in a folder of its own: in that mode the app never
starts, stops or copies anything. With `MEDIA_MANAGER_SETUP_HEIGHT=640` it takes them in a window that short, as a 1024
by 768 screen leaves it, where each page's buttons must still show. `tests/preview.sh idle` (every download finished,
every request fulfilled, no shows in the library), `warning`, `offline`, `trouble` (settings warnings, a failed VPN
change, services and indexers that need attention, failed book downloads, Hardcover not answering, and playing refused),
`changing` (a VPN change running), `down` (Docker not running: downloads, requests and books fail as the helper's do,
and the library is as last read, while the server answers), `adding` (Jellyfin still adding the newest movie), `empty`
(no books), `new` (a server just set up: nothing in its library, nothing downloading or requested) and `first` (the same,
with its first request being looked for) show those states.

### The helper and the front door

`tests/server.sh` runs every suite here that needs no Mac, in about six minutes. GitHub runs it too, on each push to
main and each pull request that touches the server or the tests (`.github/workflows/server.yml`).

- `tests/frontdoor.py` runs the real helper and front door on a made-up server with none of the optional parts, on spare
  ports, with the login headers `tailscale serve` sends. It asks to join as an iPhone and a Mac, allows, denies and lets
  requests expire, uses each key and removes it, pairs with a code, and runs a Mac's call through a private `sshd` with
  the `authorized_keys` line `install-frontdoor.sh` prints. Then it does the same through the stand-in, and checks the
  home network's door for TVs and phones and the public door: what `/hello` leaves out there, which kinds and keys it
  refuses, what a TV's key and a phone's do there, a phone's download over the home network's HTTPS, the limits and
  tickets for asking to connect, and a phone's stream read at each.
- `tests/native.py` checks the helper on a server without Docker, on this Mac: a throwaway LaunchAgent of the test's own
  stands in for Radarr, a small stand-in for qBittorrent's Web API, and a status file for the WireGuard tunnel. It
  checks the services, a restart, the downloads list, the VPN's states, a refused country change and a reconnect, and
  that setup's update of Radarr goes on past a 500 from the update service. It takes about two minutes.
- `tests/ready.py` checks one reply per screen and the copies the helper keeps ahead (`screen`, `ready/`, `--warm`,
  `--again`), with every call swapped for a fake. It runs anywhere Python 3 does, in a few seconds.
- `tests/lesser.py` checks what the apps are told of a media selector's lesser copies and of a request it found no copy
  for: the selector's `settled.json`, a movie's and a season's note in the library, a download's note, and `why` in
  Downloads and Requests, with a better copy shown only while it is being looked for. It runs in a second.
- `tests/watching.py` checks the library against a made-up Radarr, Sonarr and Jellyfin: a new movie getting ready until
  Jellyfin has its file, when Jellyfin is asked to look, the library as last read while one of them doesn't answer,
  marking a movie or an episode as watched, taking one off Continue Watching until it is played again, and adding the
  titles that were copied into their folders by hand. It takes a few seconds.
- `tests/koreader.py` checks KOReader sync against a fake KOReader sync server and Audiobookshelf, with two made-up
  EPUBs: each book's KOReader id, places landing on the same words in a book and its read-along copy, saving and reading
  places, a newer place winning, the server hanging or refusing the login, and Keep Audiobooks in Step only moving
  forward. It takes about a minute.
- `tests/hardcover.py` checks book ratings and reviews against a fake Hardcover and a fake Goodreads: matching by ISBN
  and by title, a stub record losing to the real one, Hardcover hanging, a refused token, a 429, pacing across helpers
  at once, Goodreads blocks and failed reads, reviews from a book's page, and the sweep over Discover's books. It checks
  the token shows in no reply or file, and a token added from the apps: turned down when Hardcover refuses it, kept in
  its own file when it doesn't. It takes about six minutes.
- `tests/book-discover.py` checks Books' Discover against a fake Hardcover, Shelfmark and Wikidata: the copy Get sends
  (other volumes, packs, languages, formats and listed zeros must lose), a book already on its way, one card per series,
  Next in Your Series, the top lists' winners (joint winners, pen names, another author's book of the same title),
  genres, each card's subtitle (null when it has none), why a download failed, trying it again and taking it off the
  list, and that no token or password shows. It takes about four minutes, as Wikidata is asked a minute apart.
- `tests/new-server.py` checks what a new server's owner meets in Settings, against a made-up Radarr, Sonarr and
  qBittorrent: a finish choice turning off Radarr's and Sonarr's Remove Completed first (or refused when it stays on),
  setup adding qBittorrent with it off and turning it off in one already there, setup's end asking for an indexer only
  while Prowlarr has none, and an LG TV nobody named listed as "LG 55″ TV". It takes a second.
- `tests/quality.py` checks Download Quality against a made-up Radarr, Sonarr and Seerr: which profile is read and as
  which choice, what a change sends (only that profile, its other settings kept, a mixed group split), File Size, HDR
  and Remux (Radarr's and Sonarr's remuxes, the formats' patterns on release names), refusals, a server without Sonarr,
  and the Prism profile setup makes for a new server. It takes a second.
- `tests/explore.py` checks Explore's lists against a made-up Seerr: how many votes Top Rated asks for, and for fewer
  where a genre or a language has few titles with as many.
- `tests/play-start.py` checks how a play starts against a made-up Jellyfin: the piece at the resume point asked for
  before the reply, a slow or failing Jellyfin not holding the play up, and `play-times.log`. It takes a few seconds.
- `tests/away.py` checks the streams the server encodes away, with a fake encoder: what it encodes under each cap, the
  SDR twin, the front door's pieces as a player plays, seeks and stops, and the torrent hold-back. It takes about half
  a minute.
- `tests/kept-helper.py` checks the helper the front door keeps loaded (`--serve`) and a Mac pairing itself over ssh
  (`pairMac`). It takes a few seconds.
- `tests/text-subtitles.py` checks picture-based subtitles read into text, with no server (it needs Xcode's Swift
  compiler and Jellyfin's ffmpeg): it draws made-up lines as a DVD's VobSub and a Blu-ray's PGS, and checks the helper's
  decoder and Vision reader give each line's text and timing to the millisecond. Against a made-up Jellyfin it checks
  when the text is handed over and how the Subtitles menu names and orders a title's tracks.

### The Mac app on the stand-in

These need `./build.sh` first and the display awake.

- `tests/screens.py` photographs every screen in its named states (light, dark, the narrowest window, search results,
  sheets, offline, pages, the capsule's popover, Server Details, Settings, the player, and Connect on a Mac that has
  never reached a server) into `results/screens/`. Give it part of a name to take only those, such as `tests/screens.py
  requests`. Look at the pictures: this is the check for how the app looks. States with `real` in their names ask the
  server this Mac reaches instead of the stand-in, and only look.
- `tests/offline.py mac` uses the app on the stand-in until it has downloaded movies, an episode and a book, then takes
  the server out of reach as Tailscale does with the server asleep. It photographs the Offline screen, a show's
  episodes on it and the reader 2, 10 and 45 seconds after the app opens, the app opened again away, opened back home
  and opened for the first time, the tabs coming back once the server answers, and a movie's page through a short drop
  and a long one, into `results/offline/`, and its `checks.txt` says what the app still asked the server for, that it
  opens on the Offline screen or the tabs as the last ping left it, that the page stays through the short drop and is
  there again after the long one, how long a downloaded movie took to start, whether a download cut off part way
  finishes once the server is back, and that a list of downloads that can't be read costs no download.
  `tests/offline.py iphone ipad` does the same for the iPhone and iPad app, each on its own simulator (after
  `ios/build.sh sim`).
- `tests/onboarding.py` runs connecting end to end: a Mac with no ssh connects with Connect, makes its calls and a
  download through the front door, allows a phone (the script, asking as the iPhone app does), and is removed by it. The
  stand-in is named Studio for this, so the pictures show every place the Mac names its server.
- `tests/onboarding-flows.py` photographs connecting from both ends, one request at a time, so the numbers match: the
  iPhone simulator finds the stand-in and asks while the Mac shows the request and allows it, then the Mac asks and the
  iPhone allows it. It needs `ios/build.sh sim` too.
- `tests/motion.py` opens a title's page from each grid and goes back, scrolls each screen and switches between screens,
  and times the main thread: any turn longer than a frame drops that frame. It saves the numbers to
  `results/motion.json` and strips of pictures to `results/motion/`. Compare two builds back to back on a quiet Mac
  (`MEDIA_MANAGER_APP` names the other build).
- `tests/captions.py` checks the player with captions set to Always On, as a copy of the app with a bundle id of its
  own: a stream's subtitles with a seek, a quality step, subtitles burned in, none, On picked in Apple's own Subtitles
  menu, and a download, each with nothing doubled on the picture. It saves a picture of each case and `checks.txt` in
  `results/captions/`.

### The iPhone and iPad app on the stand-in

These run where the simulators are, after `ios/build.sh sim`.

- `tests/phone-screens.py` photographs every screen, light and dark, on several iPhone and iPad simulators, into
  `results/ios-screens/`. Each device starts with no key, for Find Your Server, Enter Address and Connect, then connects
  as a person would, through the stand-in's own Allow. The iPad's sideways pictures are turned by `ios/Turn`, a UI test,
  as `simctl` can't turn a simulator. Give it part of a name, a device or both, such as `tests/phone-screens.py movie
  ipad`.
- `tests/phone-downloads.py` checks downloads on the iPhone end to end: it downloads two movies, closes the app while
  one comes, stops the front door while another comes, plays one with the server gone, checks where it got to
  reaches Jellyfin once the server is back, and that a list of downloads that can't be read costs no download.

### The TV apps on the stand-in

Each photographs its app in every state into `results/`, connected through the stand-in's door for TVs, and walks
through it with the remote's buttons: `tests/tv-screens.py` (Apple TV, after `tv/build.sh sim`), `tests/googletv-screens.py`
(Google TV, after `googletv/build.sh`) and `tests/lgtv-screens.py` (LG, with LG's webOS TV simulator). Give one part of
a name, such as `tests/lgtv-screens.py player`, or `remote` for only the walk.

### A server in a virtual machine

`tests/vm.py` builds and checks a server in a throwaway virtual machine made with tart, which must already be installed
(`brew trust openai/tools && brew install openai/tools/tart`, its home since it moved from Cirrus Labs). Nothing is
installed on this Mac but tart, and each VM is deleted at the end. Every mode downloads, and some download through a
real VPN, so run them only when you mean to.

```sh
tests/vm.py setup [CONFIG]     # setup.sh on a clean macOS 15, run again, and after a restart
tests/vm.py docker [CONFIG]    # setup.sh on a clean Ubuntu 24.04, the Docker install
tests/vm.py drive              # whether programs launchd starts can read and write the media
tests/vm.py vpn CONFIG         # the native VPN tunnel
tests/vm.py tailscale          # setup with the real Tailscale, up to its sign-in link
tests/vm.py app                # setup as Prism's setup window runs it, media in Documents
MACOS=27 tests/vm.py prism [CONFIG]  # Set Up pressed in the built Prism itself, which needs macOS 27
MACOS=27 tests/vm.py fresh [CONFIG]  # a new Mac: release.sh's download, install.sh, then setup from Prism
```

`setup` and `docker` serve this checkout inside the VM and run setup as a person would, with a stand-in for Tailscale
(`tests/fixture/tailscale`). They check that every service's web page takes the password and refuses a wrong one, that
the helper and the front door answer and a phone pairs, that Audiobookshelf finds a book, that running setup again
changes nothing, and that everything answers after a restart. Before the restart, `setup` also runs setup as Prism's
setup window does, `setup.sh --answers` as the app's LaunchAgent, with root's copies checked against hashes made from
this checkout: a changed `as-root.sh` runs nothing as root, the root step runs, Stop stops it, and Carry On ends in
ready. The progress file's events are checked in each mode's order. The clone's authorizationdb gives the admin right
without the password dialog, so the root step runs with nobody at the VM; `vm.py` refuses that change anywhere but a
clone it made. `app` runs the setup window's run on a clean macOS with the media in Documents, so each program has its
own allow events. `prism` runs the real app, `build/Prism.app`, in a clean macOS 27 VM: the answers file fills its
questions, its click word presses Set Up, and the run ends at ready with the app asking this Mac's helper for a pairing
code. `fresh` starts from macOS 27 as a new Mac comes, Cirrus Labs' vanilla image, without Apple's command line tools
or Homebrew, and set to sleep: it serves `build/Prism.dmg` (from `./release.sh`, or `./release.sh --test` for a copy
that isn't notarized) as a release, checks that Gatekeeper takes the download as a browser saves it when it's
notarized, that `install.sh` refuses a download that doesn't match its SHA-256 (and a copy that isn't notarized), then
installs and opens Prism with it. Set Up, with TVs on, installs the command line tools and Homebrew, keeps the Mac
awake, and ends at ready; then a TV on the VM's network finds it with Bonjour, asks to connect, is allowed and calls
with its key, and after a restart the server and the TVs' door come back. Tailscale is the stand-in at the Tailscale
app's own command line, as a Mac with the App Store's Tailscale signed in has it. That image has no guest agent for
`tart exec`, so `fresh` puts this Mac's in over ssh, outside Homebrew's place (`brew install
openai/tools/tart-guest-agent` here first). It talks to the VM over its network too, which macOS counts as the local
network, so run it from Terminal and choose Allow when macOS asks whether Terminal may find devices on it; keep the
Mac awake and its lid open for the hour it takes. It serves the release from this Mac too: with the firewall on, run it
on a Python the firewall lets answer, such as `/usr/bin/python3 tests/vm.py fresh`. The image has Gatekeeper's checks
off, and `fresh` leaves them so (turned on with `spctl`, they refuse notarized apps a Mac accepts); `install.sh` asks
for a notarized copy either way, and the TV's Bonjour browse goes over ssh, which macOS's Local Network privacy lets
through as it doesn't `tart exec`. `MACOS=26 tests/vm.py setup` runs on macOS 26. CONFIG is a Proton VPN
WireGuard config with port forwarding on; it goes into the VM only, on standard input. With it, `vpn`, `setup` and
`docker` also check that downloads go through the tunnel and nothing leaves outside it. The results, in
`results/vm-*.json`, name no address, port or key. `tart delete media-manager-vm-base` removes the base VM that `drive`
and `vpn` keep.
