# Prism's privacy policy

Last changed: January 1, 2027

Prism is a set of apps (iPhone, iPad, Mac and TV) for a media server that you, or someone you trust, runs: your own
movies, shows and books, and the services on that server that find and download them. The apps talk to that server.
Nobody else runs a server for Prism, so there is no Prism account, and Prism's makers don't receive anything you do
in the apps.

## What Prism doesn't do

- No accounts, sign-in or sign-up with Prism's makers.
- No analytics, crash reporting, advertising or tracking of any kind, and no data sold or shared with anyone.
- Nothing is sent to Prism's makers. The App Store's privacy details for Prism say "Data Not Collected".

## What the apps send, and to where

**Your server.** Connecting a device sends the server the device's name, its model and what it is (an iPhone, say),
and the server gives the device its own key, which the device keeps in its Keychain. From then on, the apps send
your server what you ask of it: what to show, play, download or request, where you stopped watching, listening or
reading, and the settings that your devices share. It's your server, or the server of the person who set it up: what
it keeps, for how long, and which outside services it uses (such as TMDB for movie and show details, Hardcover for
book details, and the download services you set up) is up to whoever runs it.

How a device reaches the server depends on how it was connected: over Tailscale, at the server's public address
(HTTPS), or on your home network (HTTPS with the server's own certificate). On the home network, the apps look for
the server with Bonjour, which is why iOS asks to let Prism find devices on your local network.

**Pictures.** Some posters and covers come from your server. The rest load straight from the sites the server names:
image.tmdb.org, artworks.thetvdb.com, assets.hardcover.app and covers.openlibrary.org. As with any web request, those
sites see your device's internet address and which picture it asked for; nothing else about you is sent.

**Setting up a server** (the Mac app only) downloads the services it installs from their makers' own sites.

**Links you open.** A trailer opens on YouTube, and a page such as a title on IMDb or a book on Goodreads opens in
your browser, where that site's own privacy policy applies.

## What stays on your device

Your device keeps its key for the server, the server's address, the pictures and answers it already loaded (so
screens show at once, and offline), what you downloaded, your place in each book, and the settings that are only for
that device. Notifications, such as one for a finished download or a device asking to connect, are made on the
device itself; no notification service is involved.

## Removing your data

- **Disconnect** (Settings on the device) removes its key from the device and from the server.
- Deleting the app removes everything it kept on the device, downloads included.
- What the server keeps (your library, requests, positions, other devices) is removed on the server, by whoever runs it.

## Children

Prism isn't made for children and collects nothing from anyone, children included.

## Changes

Changes to this policy are made in this file, with its date above. Its history is on GitHub.

## Questions

Ask on GitHub: https://github.com/chetangoel01/prism/issues
