# Ways this can fail

Written before the code. **E2E** marks the ones checked end to end. Where a section names no script of its own, that is
the live check: a script kept outside this repository and run by hand, mostly against a live server.

Connection
1. The server does not answer, or a call hangs: the window freezes, or old data looks current. **E2E** (calls; the
   window is checked by eye)
2. A long action (a book search, a VPN change) is cut off by a short timeout, or a dropped ssh connection leaves it half
   done.
3. Text a person types (a title, a book name) becomes part of a command. **E2E**
4. An unknown action, an extra field or a bad value reaches a service. **E2E**
5. An API key, password, magnet link, tracker address or requester's details reach the app. **E2E**

Downloads
6. A download is missing, or its name, progress or import state disagrees with the Downloads menu. **E2E**
7. Pausing or resuming changes another download, or Resume uses Force Start. **E2E**
8. Removing a download deletes its files, or removes a download that was not chosen. **E2E**
9. Removing happens without a confirmation that says what it does.
10. A file choice or a speed limit on one download changes another. **E2E**
11. The list changes between choosing Remove and confirming it, so the wrong download goes.

Requests
12. A title is requested twice, or an unconfirmed request is sent again.
13. A season that is already requested or in the library can be chosen.

Books
14. A download starts without someone choosing a release, or the wrong edition's details are sent.
15. The audiobook and EPUB searches mix formats.

Settings
16. A finish rule removes a download or deletes files. qBittorrent applies the rule to every finished download, even a
    stopped one. **E2E**
17. Finished downloads restart when a finish setting changes.
18. Radarr or Sonarr is set to remove finished downloads, and a finish setting changes before that is turned off. **E2E**
18a. Clearing finished downloads deletes files, takes a download still sharing, waiting for its import or with a
     problem, takes one before its days are up, or runs before it is chosen; takes one without noting where its files
     are; or a refused clear makes the list fail. (Checked by hand on a live server; not part of this repository's
     suites.)
18b. Deleting a movie or show leaves a cleared download's copy behind, or takes a cleared copy that is shared with
     another title, a link, outside the downloads folder, the folder downloads are saved in, a selector test download,
     or around a listed download. (Checked by hand on a live server, with the live check's delete audit; neither is part
     of this repository's suites.)
19. A change to one setting resets another, such as the upload cap or the queue size. **E2E**
20. A cap is rounded, and the app shows a different value from the one in use. **E2E**

VPN
21. Traffic leaves outside the VPN: the firewall, the post-rules or the `tun0` binding change. **E2E** (binding)
22. Changing the country rewrites or prints another line of `gluetun.env`. **E2E** (on a copy)
23. A country without a server that supports port forwarding over OpenVPN TCP is accepted. **E2E**
24. A change recreates only some of gluetun, qbittorrent and port-sync, or drops the low-RAM limits.
25. A failed change leaves the old country lost, or the app says it worked when it did not.

Pictures (written before their code)

26. A picture belongs to another title. **E2E** (movies; book covers are checked by eye)
27. A picture ID carries a key, or sends the app to a site that is not on its list. **E2E**
28. A picture fails to load, or a missing one leaves a gap instead of a stand-in. **E2E** (loading; stand-ins are
    checked by eye)
29. Reading a cover from a download opens a file outside the media folder. **E2E**
30. Slow pictures hold up the list, or a row keeps the picture of the row it replaced.

After the design review (written before its code)

31. A movie that is already in the library is listed as missing, or a missing one as waiting for a better copy. **E2E**
32. Radarr does not answer, and a title is put in either list as if that were known. **E2E**
33. A selector ID now belongs to another title, so the wrong title is called an upgrade. **E2E**
34. Episodes are grouped with another show or season, or one is lost. **E2E**
35. The details panel shows or changes a download that the filter, the search or a refresh has hidden.
36. Old speeds look current while the server is not answering.
37. An old problem sits below newer finished downloads.
38. Refreshing a screen, or the server coming back, replaces a setting someone is editing or clears a search.
39. Choosing every season picks one that cannot be requested.

After the redesign (written before its code)

40. Resume All, or Resume on a selection or a right-click, starts a finished download, which the finish rule then stops
    or shares again.
41. Pause All or Resume All changes a download that finished or was removed since the list was read.
42. The speed limit menu resets the upload cap, or shows a limit that is not the one in use.
43. A click on a poster's button acts on the download that a refresh moved into its place.
44. Delete removes downloads while the search field has the keyboard, or removes ones scrolled out of a filter.
45. A selected download leaves the list (removed, filtered, finished), and the details panel still acts on it.
46. Shift-click or Select All picks downloads the filter or the search has hidden.
47. A limit typed in the details panel is applied to the download selected next.
48. A screen shows nothing at all while it loads, fails or has no items.
49. Text or controls cannot be read over a picture, in light or in dark mode.
50. A long title or a missing picture pushes a poster grid or a card out of line.
51. A picture never loads because the view that first asked for it went away mid-load.
52. A limit typed in a field cannot be applied, or an older number is sent, because Apply only appears once the field
    commits (Return or Tab). Not yet tried by hand.

40 to 52 are not in the live check; of 53 onwards, only the ones marked **E2E** are. `tests/screens.py` photographs what
can be seen without a click (48 to 50), but not the menu bar item's menu. The rest, and anything that needs the pointer
or the keyboard, is checked by reading the code and by hand.

The whole stack in one app (written before its code)

Menu bar item
53. Closing the window quits the app, so the menu bar item goes with it; or the item is hidden and the app stays running
    with nothing to click. **E2E** (the first half)
54. The menu bar item shows old speeds as current while the server is not answering, or stops updating once the window
    is closed. **E2E** (the speed; updating is checked by reading the code)
55. With the window closed, the app asks the server as often as with it open (an ssh connection every 5 seconds, all
    day).
56. An item in the menu bar item's menu acts on the download that a refresh moved into its place.
57. "Open Prism", or opening the app again from Finder or Spotlight, does nothing when the window was closed, or opens a
    second window or a second copy. **E2E** (the click itself is not tried)
58. Opened at login, the app puts its window on screen, or no menu bar item appears. **E2E** (with a stand-in for the
    login start; a real login is not tried)
59. "Open at Login" registers the copy in `build/` instead of the installed app.
60. Two menu bar items: this one, and Downloads Menu or SwiftBar still running. (Left to the person: this change removes
    neither.)
72. A change sent from the menu bar item's menu fails while the window is closed, and the message is never seen, or pops
    up in the window long afterwards.
73. A long list pushes Open, Settings… and Quit off the screen. (The menu is the system's own since Dec 2, and scrolls
    by itself.)

Services
61. A key, password, login name, indexer address or container environment reaches the app in a service or indexer row.
    **E2E**
62. Restart reaches a container outside the list (the VPN, qBittorrent, port-sync, Immich), or a name someone typed
    becomes part of a command. **E2E**
63. Restart is sent twice, or to a service that is already restarting. **E2E** (with `restart`)
64. A stopped, unhealthy or missing container, or Docker itself not running, looks healthy; or one failed read makes
    every service look down; or Docker not running reads as the server not answering (ServerState, in Glance.swift). **E2E** (against Docker; Docker down is checked by reading the code)
65. An indexer that is switched off on purpose looks like a failure, or a failing one looks fine.
66. The media selector has stopped or is held, and the screen says nothing.
67. Any new action lets the app reach a gate the stack depends on: Seerr's `preventSearch`, Prowlarr's automatic search
    and RSS, Radarr and Sonarr's `removeCompletedDownloads`, the ratio 0 Stop rule, Force Start.
68. The helper's existing actions change shape, and the copies of the app already installed stop working. (Tried once by
    hand on 2026-12-02: the installed Dec 1 app's `--read` against the new helper.)
70. A restart the app asked for looks finished while the part is still starting, or a list read before the restart shows
    it up again.
71. The stack is switched off on purpose, and the screen shows every container as broken.

61 to 64 are in the live check, which restarts Byparr once for 63. `tests/screens.py services` photographs 65 and 66
(trouble), a part restarting and the confirmation; 70 and 71 are checked by reading the code. 67 and 68 are checked by
reading the diff: the helper only gained lines, and `restart` runs `docker restart` and nothing else.

Icon
69. macOS draws the icon small on a gray tile, or shows the old one from its cache.

Downloads, after the Dec 2 feedback (written before its code)
74. A click on a download card or a finished poster selects nothing, or selects another download.
75. A click on a card's pause, resume or remove button selects the card instead of acting, or as well as acting.
76. A click on empty space leaves the selection, or the empty-space target takes a card's click and clears it.
77. The details panel stays open with nothing selected, opens empty, or closes while a removal confirmation is up so the
    confirmation is left acting on what it no longer shows.
78. Escape or Delete is taken from the search field or a speed limit field while it is being typed in: a character is
    lost, or Delete asks to remove the selection.
79. Pause All, Resume All or the speed limit in the Downloading header acts on a download the search hides, on a problem
    or on a finished one; or Sort reorders downloads that are not finished.
80. A header control is on show with nothing to act on, or the header's controls push its title out of line or wrap in
    the smallest window.
81. With the filter gone, a download is in no section, or an empty state only the filter could reach is left behind.
82. Remove from Downloads reads as if it deletes files (its wording, a trash can icon, its confirmation), or its
    confirmation does not say the files stay.
83. Opening or closing the panel makes the window grow or jump, or the header controls move or wrap.

`tests/screens.py downloads` photographs 74 to 77, 80, 82 and 83: a click on a card, a card low in the list (the panel
narrows the grid, and the card is scrolled back into sight), a poster, a pause button, empty space after a selection,
and a card's Remove (the confirmation, with the panel behind it), and the smallest window with the panel open and
closed. 78 was tried once on 2026-12-02 with a throwaway build that pressed keys: Escape closed the panel, Delete asked
to remove, and Backspace typed in the search field reached the field with a download selected. The speed limit fields
take the same path (any text being edited lets the key through), checked by reading the code, as are 79 and 81. The
speed limit in the Downloading header is the overall one, so it covers hidden downloads too, as its name says. The
hover-only Remove on a poster cannot be clicked by the screenshots.

Library (written before its code)
96. A movie without a file, or a show without a single episode file, is listed as owned. **E2E**
97. A file path, a key or a link reaches the app in the library reply. **E2E**
98. Radarr or Sonarr is not answering, and both screens go blank, or the one that failed looks like an empty library.
99. A season's counts are wrong: specials or episodes that have not aired yet count as missing, so a complete season
    looks incomplete, or an empty specials season is listed. **E2E**
100. The counts disagree with Radarr and Sonarr themselves: a title is lost, doubled or given another title's size.
     **E2E**
101. The details panel keeps showing a title that has left the library since the last read, or one the search now hides.
102. Sorting or searching moves the posters, and a click selects a different title from the one clicked.
103. The new sidebar entries break the menu's Open Prism or Settings…, or a ⌘-number opens a different screen from
     the one it names.
104. A movie without technical details, a picture or a rating leaves a gap, an empty row or a "0 bytes" in the grid or
     the panel.
105. The library is read as often as the downloads list, or keeps being read while no window is on show.

96, 97, 99 and 100 are in the live check, and its server checks also try 96 to 99 on made-up records. `tests/screens.py
library` photographs 98 (Radarr not answering), 102 (a click after sorting and after a search) and 104 (a movie without
technical details, one without a picture). 101, 103 and 105 are checked by reading the code.

Deleting (written before the code)
118. Delete reaches the wrong title: an ID that now means another movie, or a title the list no longer shows. (Titles
     are addressed by their TMDB or TVDB number, never by Radarr's or Sonarr's own.)
119. A download shared with another title, or one in another category, goes with it. `selector-probe` downloads are
     never touched.
120. What gets deleted differs from what the dialog listed, because something changed in between.
121. The selector is moving this title's files (probing, moving, grabbing, finalizing) and the delete lands in the
     middle.
122. Radarr or Sonarr forgets the title before its downloads were found, and they are left behind with their files.
123. One step fails (Seerr, qBittorrent, Radarr) and the title is left half there with no way to finish from the app.
124. Seerr still says "available", so the title cannot be requested again.
125. The deleted title downloads again by itself.
126. Another title's library files or downloads change. (Checked by listing every library file and every download before
     and after.)
127. "Remove from Downloads" and "Delete" are mistaken for each other, or the dialog does not say that files go and
     which.
128. An ebook's copy on the Kindle book server stays, and the dialog says everything is gone.
129. A plan or a reply carries a key, a path or a link.
130. Two deletes at once, or a second click while the first runs.
131. A book's other format goes with the one that was chosen, or a download whose files a library book was copied from
     is left behind.
132. The helper removes a book's files itself, because Audiobookshelf has the library read-only, and takes more than the
     book: the library folder, an author's folder with other books in it, a folder another item lives in, or something
     outside the library through `..` or a link.
133. A service answers OK and leaves the files: Audiobookshelf's record goes and the book comes back at the next scan
     (the first version did this), or Radarr or Sonarr forgets a title and its folder stays on the drive.
134. A book's files go, Audiobookshelf's record stays, and the app promises a retry that cannot happen.
135. A deleted ebook comes back through the Kindle book server's sync.

The live check covers 118 to 121, 126, 129 and 130. It works out the plan for every real movie, download and book
without deleting any, and fails if a download is in two plans, two titles share a folder, a download keeps its files
inside a library folder, or a plan changes when asked twice (118, 119). It then deletes only what it made: a throwaway
download (a stale plan is refused, 120; two deletes at once, 130), a movie added to Radarr unmonitored with no file, and
one of two silent audiobooks by one made-up author (the folder goes, a new scan does not bring the book back, 133; the
one beside it stays, 132), and compares every library file, download, request, movie and book before and after (126).
The folder rule is also tried with made-up paths: the library, an author's folder, `..`, another library, and a folder
shared with another book are all refused (132). 121 and the selector's test downloads are tried with made-up selector
and qBittorrent answers. Plan replies go through the leak check (129).

`tests/screens.py delete` photographs the dialog for a movie, a download, a book and a request, and the screen after a
yes, on the stand-in (127, 128).

Not proven on real data, because nothing could be made up to try it on without starting a real download: Seerr's part
(124), a movie with a library file linked to its download (the helper waits for its folder to go and says so if it
stays, 133), and a show (none with files was at hand). 134 is settled by its message: if the files went and
Audiobookshelf did not answer, the app says the book is listed there as missing and promises no retry. 135 was read
once, on 2026-12-02: the sync copies back only books whose hash is not in its record, and every library EPUB but the
stack's own setup sample was in it. 122, 123 and 125 are checked by reading: downloads go before Radarr or Sonarr
forgets the title; a step that fails says to delete again; Radarr and Sonarr have no import lists, Seerr has no
watchlist sync, and the selector cancels a job whose title is gone. 131 is settled by saying so: Delete takes every
format of a book, each named in the dialog, and leaves the book's download in Downloads.

Books, after the Dec 2 feedback (written before its code)
106. One book is shown twice, because its ebook and audiobook sit under differently written authors (`Doyle, Arthur
     Conan` and `Arthur Conan Doyle`, `Cixin Liu & Liu, Cixin`) or titles (a subtitle after a colon, a hyphen). **E2E**
     (made-up items with those spellings)
107. Two different books are merged into one: two books by one author, two volumes of a series, or two titles that only
     share the part before a colon. **E2E** (made-up items)
108. A format is marked as owned that is not there, or one the person has is not marked; a size, length or narrator
     belongs to the other format or another book. **E2E** (against Audiobookshelf's own items)
109. An Audiobookshelf item is left out of the library, or counted in two books. **E2E**
110. The Audiobookshelf token, its login, a file path, an inode or a link reaches the app in the library reply. **E2E**
111. A library cover ID is used to read another file or reach another address, or a cover belongs to another book.
     **E2E** (the ID's checks; which cover is checked by eye)
112. The sheet downloads the format that is not on show, or a release list for the other format arrives late and is
     shown under this one.
113. A finished download sits in Downloading forever, or vanishes before the library has it.
114. Audiobookshelf not answering blanks the search or the downloads, or makes the library look empty; or Shelfmark not
     answering hides the library.
115. A search result is marked as owned when the person has another book, or not marked when they have it; one format's
     mark stands for both.
116. "Get the Audiobook" or "Get the Ebook" opens the sheet for a different book, or the sheet opens on the format the
     person already has.
117. The library is read every few seconds all day, or keeps being read while the window is hidden.

106 to 111 are in the live check: made-up items with the real spellings for 106 and 107, Audiobookshelf's own items for
108 and 109 (formats, not sizes), the library reply's leak check for 110, and cover IDs that are refused or load nothing
for 111. `tests/screens.py books` photographs 108 and 115 (formats on covers and results), 112 and 116 (the sheet on
each format, and Get the Ebook opening it by a click), 113 (the Downloading shelf: going, failed, cancelled, and a
finished one left off) and 114 (Audiobookshelf down, with and without a search). Switching format inside the sheet, the
ten-minute hold for a finished download, and 117 are checked by reading the code: a click can't reach a sheet.

Requests, after the Dec 2 feedback (written before its code)
84. A request whose title is fully in the library is still listed under Active Requests; or a fulfilled movie the
    selector is upgrading shows there instead of only under "In Your Library, Looking for 4K".
85. An older unfulfilled request is missing because only the newest requests were read. **E2E**
86. The same title is listed twice (a selector job and its Seerr request, two requests for one show, or a show's seasons
    and episodes as separate tiles); or two different titles with the same name are merged.
87. While Radarr or Sonarr is not answering, selector jobs whose state is unknown are shown as active, filling the shelf
    with titles that are in the library.
88. The note under a tile, or the details panel, shows a state that is not the title's: an old request status over the
    selector's reason, or a reason that belongs to another season.
89. A person or genre ID the app sends reaches a Seerr endpoint other than the one meant (a path, a query string, a
    number out of range, a type that is not movie or tv). **E2E**
90. A person, discover or genre reply carries a link, a homepage, an IMDb ID or anything else outside its listed fields;
    or a portrait or poster ID points at a site off the list. **E2E**
91. A tile on a person or genre page is marked "In your library" or "Requested" when it is not, or the reverse, because
    Seerr's record belongs to another title or type. **E2E**
92. A person or genre page starts a request without the request sheet, or offers a way to start a download other than
    the sheet.
93. A person page or genre page has no way back, or a search typed there replaces it with results and loses the page.
94. A person with hundreds of credits, or a genre, returns an unbounded list or the same title more than once. **E2E**
95. The details panel stays open, or acts, on a request that a refresh removed or that is no longer selected; or it
    offers an action that cancels or deletes something.

85, 89 to 91 and 94 are in the live check (85 with made-up pages and the real list; 91 compares each mark with the
title's own page and tries made-up records). `tests/screens.py requests` photographs 84, 86 and 88 on a fixture with a
duplicate, a fulfilled request, a declined one, a show with two seasons and a fulfilled movie waiting for 4K, clicks
through 93 (a person page and back, a genre page and its Shows switch, the Genres row in search), clicks a title on a
person page and on a genre page to photograph the request sheet (92), and opens the panel and clears it with a click on
empty space (95). 87 and the rest of 95 are checked by reading the code: a job whose state is unknown shows only beside
a request, and the panel's one action is Delete…, which asks first (see Deleting). Escape and a click inside a shelf
row's empty space are not checked; the second does not clear the selection.

Motion and the menu bar menu, after the Dec 2 complaint (written before the code)
136. The details panel opening or closing drops frames: the main thread works longer than a frame while the panel
     slides, because the screen's whole body, its list and every poster are worked out again for each new width. **E2E**
     (`tests/motion.py`: main-thread time per turn during the slide)
137. Posters jump between rows in one frame when the grid loses or gains a column, during the panel's slide, the
     sidebar's, or a window resize. (Still so: it is how a grid that fills its width behaves.)
138. The panel slides out empty, because its content went the moment the selection did; or its picture fades in halfway
     through the slide in. (It slid out empty. `detailsPanel` now keeps what it last showed until the panel has gone,
     and takes no clicks meanwhile.)
139. A poster flies in from a corner, or the grid shows a hole, when the column count changes.
140. Something moves under Reduce Motion, or in answer to a key press.
141. The fix for 136 to 139 changes what a screen shows at rest: a different number of columns, a clipped poster, a
     selection that no longer scrolls into sight.
142. The menu under the menu bar item is not the system's own: its background, row height, highlight, keyboard use or
     shortcuts differ from every other menu.
143. A menu item acts on another download than the one it names, after a refresh while the menu is open.
144. A change the server refused from the menu is never shown, as there is no window to show it in.
145. The menu lists old downloads as current while the server is not answering, or offers Resume on a finished download.
146. The menu's speed limit choice resets the upload cap (see 42), or shows a limit that is not the one in use.
147. The menu bar item changes width every few seconds as the speed changes, pushing its neighbours about.
148. A poster grid leaves a strip of empty space on its right, or posters in one grid differ in size. (Added Dec 2: the
     grids had posters of one fixed width, so whatever did not make a column was left over on the right.)
149. Posters that grow with the row make the slide drop frames again (136), or blur a small picture. (They do, some: on
     the Mac measured, 0 to 13 turns over a frame in two closes of the panel and 2 to 12 in each slide of the sidebar,
     depending on how busy it was, and almost none over two frames. Accepted for now. See 150.)
150. Laying the content out once, at the click, so the panel slides over it, leaves something under the panel or pushes
     the content aside in a small window. (It did. It had no late frame on a close, but with the panel open in a window
     940 or 1000 wide the content sat 28 to 54 points too far right: a scroll view is never narrower than its content
     plus its margin, so the system centred it over the sidebar. Dropped; the slide is the system's own.)
151. The sidebar no longer slides, or the content steps aside a moment after it has moved. (It did while the split
     view's column visibility was bound to `@State`: toggled by script it changed in one frame. Without the binding it
     slides again.)

What was found: the slide was choppy because of a minimum-size frame around the whole split view, which made the system
lay the panel out wider than the window while it slid, so the sidebar and content moved left and snapped back. Downloads
and Books also kept their width in `@State`, which worked their whole body out again on every frame. Every earlier check
was a still picture, so none of this could show.

Checked: 136 and 149 (frames) by `tests/motion.py`, two builds back to back. 137, 139, 141, 148 and 151 and the first
half of 138 by looking at the strips it saves and at every state of `tests/screens.py`, including the six `narrow-`
states. 142 (the items, the dividers), 145 and 146 (one limit marked) by the live check, which reads the real menu's
items from the running app; 143 only as far as each item naming one download. Every timing was taken on a busy Mac (a
display stream, then Screen Sharing). Opening the panel on Movies or Downloads has one long turn in the first 110 ms
after the click, 45 to 100 ms there; a copy of the same build with posters of one width has it too, TV Shows with its
five posters does not, and on the same Mac, quiet, before the grids changed the worst turn of a Movies open was 7 ms.
Not traced. Not checked: a picture fading in late (138), 140, 144, 147, a window resize by hand, the sidebar's real
button, and how the menu looks. No script can open the menu or photograph it, and the measuring Mac's screen was at the
login window, so the menu and the smoothness on a real display are checked by eye on another Mac.

Playback (written before its code)
152. Play plays another title: a TMDB or TVDB number Jellyfin files under another title, an episode of another show, or
     the other format's item of a book.
153. The Mac cannot reach the stream: it is given an address only the server can use (127.0.0.1), a name it cannot
     resolve (a short name such as `media-server`), or a port that is not open over Tailscale.
154. The server's Jellyfin key, Audiobookshelf's login or another Mac's sign-in reaches the app. Only this Mac's own
     Jellyfin sign-in may, and only inside a stream address. **E2E**
155. A stream address works from outside Tailscale, or a Mac's sign-in keeps working after it is removed from Jellyfin's
     Devices.
156. Jellyfin re-encodes a picture it could copy (4K HEVC, HDR10, Dolby Vision 8.1), so the server works hard and the
     picture loses quality; or it copies a format Apple's player cannot play (DTS, TrueHD), and the window plays silent
     or black. **E2E** (the stream's codecs for a Dolby Vision movie and a DTS one)
157. Where the person stopped is lost: the window closes, the app quits, the Mac sleeps, or the server does not answer
     at that moment; or a position is saved on another title or another user.
158. A few seconds of watching marks a title watched, or finishing one leaves a resume point, or the resume point
     disagrees with the TV's Jellyfin app.
159. ffmpeg keeps running on the server after the window closes.
160. A second Play while something plays leaves two streams going, or saves the first title's position on the second.
161. A picture-based subtitle (PGS, DVD) is offered and shows nothing, or one is picked by default and makes Jellyfin
     re-encode the whole picture to burn it in. (Since Dec 4 picture-based ones are offered and burned in when chosen:
     see 188. Since Dec 7 English ones are also burned in by themselves when the audio isn't English and there are no
     English text subtitles: see 345.)
162. Progress reports run into Audiobookshelf's sign-in limit (40 in 10 minutes, for everything on the server) during a
     long listen, so the book library stops loading.
163. An audiobook in several files plays only the first, or its chapters point at the wrong place.
164. An audiobook's position is saved on another book, or its listening session is left open in Audiobookshelf.
165. The player window opens at launch or comes back after a relaunch; or the app leaves the Dock while the player is
     still on screen, because the main window closed.
166. The Play button or the player makes switching screens or the details panel's slide slower. **E2E**
     (`tests/motion.py`, two builds back to back)
167. A movie Jellyfin has not added yet, or Jellyfin not answering, offers Play and then fails without saying why.
168. Jellyfin not answering, or its key missing, makes the Movies screen fail or load slowly.
169. On a Mac without an HDR screen, an HDR movie refuses to play, or plays the H.264 copy Jellyfin adds beside it (a
     full re-encode) when the link could carry the original. **E2E** (the server side: copied uncapped, re-encoded under
     a cap)
170. A link slower than the stream (say, a 20 Mbps link against a 40 Mbps 4K remux) stalls every few seconds; or a speed
     measured away from home keeps a MacBook on a re-encode once it is back on the fast network; or a bad reading (zero,
     negative, one slow segment) picks a stream far below what the link carries.
171. Switching to a lighter stream mid-film loses the place, starts over, loops between the two, or saves a watched mark
     or a cleared resume point on the way (the switch tells Jellyfin the first stream stopped). **E2E** (a stop is saved
     and read back; the switch itself is checked by eye on a Mac on a slow link)
172. Resuming makes Jellyfin start encoding twice, once at the start and again at the resume point, so the picture takes
     twice as long to appear.
173. Subtitles the app draws itself drift from the speech, stay up after their line, stop at a cue with formatting in
     it, or hide behind the player's controls or vanish in full screen or Picture in Picture.
174. A subtitle file that takes minutes for Jellyfin to pull out of a large file the first time gives up, shows nothing
     without saying so, or holds up the picture.
175. An error from Apple's player names the address it failed on, so a stream token reaches the screen. **E2E** (the
     stream's address carries this Mac's sign-in, never the server's key)
176. Quitting while something plays waits on the server without end, or quits before the last position is sent.
177. Play on a book whose ebook and audiobook are separate items in Audiobookshelf plays nothing, because the book's
     first item is the ebook.
178. After a switch to a lighter stream, the reports stop: the app misses the moment the new stream became ready, so
     Jellyfin keeps the place from the switch and quitting saves that.
179. Subtitles fetched over plain http are refused by macOS (App Transport Security), so none show on any Mac but the
     server. **E2E** (they come through the helper)

Reading, read-along, quality and burned-in subtitles (written with their code, Dec 4)
180. A book's page loads something from the network (a font, a picture, a tracker) or runs its own script; or a link in
     it opens another site inside the reader. (The web view runs no page scripts, blocks every http, ws and ftp address,
     and opens web links in the browser.)
181. A file name in an ebook leads out of the book's folder (`../`, an absolute path) when the app writes its copy, or
     the reader opens a file outside it. **E2E** (the names the helper sends; the app refuses such a name and loads only
     files inside the folder)
182. The whole book is sent every time it opens, over a slow link. **E2E** (a second ask with this Mac's copy sends no
     files)
183. The marked sentence is another one: timings from another edition of the ebook or another audiobook, a sentence id
     missing from the text, or times that go backwards. **E2E** (every timed id is in its file, in order; the timings
     carry the two files' names and sizes, and a change matches again)
184. The aligner runs twice for one book at once, runs on every open, holds the reader while it works, or leaves a
     half-written result that later reads as ready. (One lock per book, a background process, and the timings written
     last.)
185. Read-along follows the audiobook away from where the person went to read, or the marked sentence lags a page behind
     after the audiobook moves to the next chapter.
186. Closing the reader stops a movie the player window started, or closing the player stops the reader's audiobook.
     (Each window stops only what it started.)
187. Quality set to a cap is ignored by the automatic switch, or Automatic never switches again after a cap is chosen,
     or a choice made during playback waits for the next title.
188. Burning in picture-based subtitles asks Jellyfin for a stream bigger than the file, loses the place, or leaves the
     burned stream on after text subtitles or Off are chosen; a failure leaves the menu showing subtitles that are not
     there. **E2E** (the burned stream's address and that Jellyfin re-encodes it)
189. A book in the panel with both a Read button and Get the Audiobook truncates a button's name.

Up Next and Now Playing (written with their code, Dec 4)
190. The next episode starts before the server has the last one as watched, so the show's Resume button points back at
     it. **E2E** (on the stand-in: the finished report comes before the next episode's play)
191. Up Next plays the next episode after the card was closed, after the window was closed or another title opened while
     the last report was sent, or shows over a movie, an audiobook or a show's last episode.
192. The card catches clicks meant for the player beside it, or can't be clicked under the player's own controls, or is
     missing in full screen. (It sits inside the player's own view, sized to itself.)
193. The media keys or Control Center show the system's own guess (no title, a stale picture, the wrong place after a
     seek), or still show a title after the window closes.

Skip Intro and Up Next at the credits (written with their code, Dec 4)
194. Skip Intro shows outside the intro (another episode's marks, marks in the wrong unit), stays after the jump, or
     jumps somewhere other than the intro's end.
195. Up Next at the credits plays the next episode without the server marking this one watched, because the credits
     start before Jellyfin's 90% mark. (The finished report carries the full length.) **E2E** (on the stand-in: the
     report says 600 of 600 seconds before the next play)
196. A movie's credits marks start a countdown or end the movie early.
197. Jellyfin without Intro Skipper, or a title it hasn't marked, can't be played at all.

Speed, sleep timer, caption style and subtitle timing (written with their code, Dec 4)
198. A book's speed carries into a movie, or isn't kept for the next book; Control Center shows 1× while it plays
     faster.
199. The sleep timer counts while paused, stops a movie, leaves the volume low after it pauses or after it is turned
     off, or pauses at the end of a chapter the person skipped to rather than the one playing; the book comes back
     mid-sentence at the next chapter's start.
200. The subtitle line ignores the caption style chosen in System Settings, or doesn't change until the next title; a
     style with no background is unreadable over a bright picture (Apple's default puts a half-clear black box behind
     the words).
201. Subtitle timing carries into the next title, or moves burned-in subtitles it can't move.

Audio menu and remembered audio and subtitles (written with their code, Dec 4)
202. The Audio menu's pick is ignored (Jellyfin streams its own default), loses the place, or is lost on the next
     quality or subtitle switch. **E2E** (the picked audio's index in the stream's address, on a real movie with five)
203. A remembered language picks the wrong track in the next episode (indices differ from file to file), turns on
     subtitles the person turned off, or carries into another show or into movies. (Since Dec 7 Off is remembered as
     "off": see 346.)
204. The remembered audio and the remembered picture-based subtitles both restart the stream at once, and one wins.

Downloads to watch without the server (written before their code, Dec 4)
205. A download that stopped part way (the Mac slept or lost its link, the server restarted, the app quit) shows as
     downloaded and plays only its start. Jellyfin's copy ends cleanly even when its encoding died. (Kept only when the
     helper finished and the file's length is within seconds of the title's.) **E2E** (on the stand-in: the kept file is
     the served one, byte for byte)
206. The Mac going away, or Stop Download, leaves Jellyfin encoding on the server to the end. (The helper stops the
     encoding when its output closes, it is hung up on, or the app ends it on the server itself.) **E2E** (the live
     check, on a movie Jellyfin re-encodes; on the server's own helper checked by hand: gone within 1 s)
207. A download fills the Mac's disk. (Refused before it starts, with the room it needs.)
208. A partial file is left behind for good after a failure, a cancel or a quit.
209. A downloaded copy has no picture on this Mac: Jellyfin copies HEVC as hev1, which Apple's player plays as sound
     only. (Downloads are H.264; checked by hand on a copied and a re-encoded film.)
210. A downloaded title waits several seconds for the server before it plays while the server can't be reached, or
     streams from the server although it is downloaded. (The Mac asks the server where the person got to only if it
     answered the last ping, and for at most 3 seconds, twice that with a key and ssh; then it plays from the place
     this Mac has.)
211. The place watched in a download never reaches Jellyfin, or overwrites a later viewing on the TV, or marks a title
     watched that wasn't. (Sent with the time it was watched; kept only if nothing played it since; Jellyfin decides
     watched.) **E2E** (on the stand-in: watched while the server is away, sent when it is back)
212. A place for a title since deleted from Jellyfin is retried for ever.
213. Downloads under the stand-in land in the Mac's real downloads, or a test's downloads stay there.
214. Two downloads at once halve each other's speed and both miss the evening. (One at a time, the rest waiting.)
215. The library's posters and the player's artwork are blank while the server can't be reached. (Each download keeps
     its poster.)
216. Up Next offline points at an episode that isn't downloaded.
217. A download's progress stalls part way and then jumps to done: a copied picture (H.264 already) comes out far
     smaller than the cap Jellyfin asks for. (The size expected is the smaller of the cap and the file itself.)
218. A stream is taken for a download, so where it stopped never reaches Jellyfin and Up Next waits for nothing. (A
     download is the playback with no session on the server; the stand-in streams files, so the address can't tell.)
     **E2E** (the live check's Up Next check, run on the stand-in)
219. The picture above the timeline hides Apple's controls or breaks their layout. (Found: the empty canvas's own size
     squeezed the controls to nothing; it now takes no size of its own.) **E2E** (the live check's timeline checks bring
     the controls up)
220. Pictures arrive out of order while the pointer moves fast, so the picture jumps back. (One asked for at a time, the
     latest next.)
221. The previous title's picture shows over the next one after Up Next.
222. A later macOS draws its controls differently and the picture sits in the wrong place or the pointer stops working.
     (The timeline is found by name each time; if it isn't there, no picture shows and the pointer's events pass on
     untouched.)
223. The picture is of a different time from the one a click there plays. (Mapped across the knob's travel, which stops
     half the knob, 10.5 points, in from each end, measured on macOS 27.)
224. Subtitles take minutes to appear the first time, so they look missing. (Subtitle Extract prepares them during the
     library scan.)
225. Continue Listening shows a book the person finished or took off Continue Listening in Audiobookshelf, or leaves out
     one they are part way through. (Finished books have no place; one taken off has no last-listened time.)
226. The library shows where the person was before they last listened: it is kept for two minutes against
     Audiobookshelf's sign-in limit. (Closing a book's session forgets the kept copy.) **E2E** for the place itself: the
     live check checks each audiobook's place against Audiobookshelf; the kept copy being forgotten is not covered.
227. Play From Beginning on a book starts where the person left it. (The helper used to ignore it for books.)
228. The timeline jumps back while being dragged, or after it is let go, before the player gets there. (Where it was let
     go shows until the player arrives.)
229. A new chapter of the book shows in the old theme or typeface for a moment. (The reader's script carries the look,
     so each page loads in it.)
230. The reader window stays dark after Night is turned off. (SwiftUI leaves a window dark once told to follow the Mac
     again, so the reader works out light or dark itself.) Checked by eye: screens.py `reader-back-to-automatic`.
231. A typeface a Mac doesn't have shows in a fallback that looks broken. (Each falls back to serif or sans-serif.)

Transitions and state (checked frame by frame at 30 frames a second on the stand-in, Dec 4)
232. A book opens on a second of black, a movie's empty player, before its cover. (The cover shows from the moment it is
     asked for.)
233. A movie or the next episode starts on plain black that says nothing for as long as the server takes. (A spinner
     shows inside the player: SwiftUI's own overlay doesn't draw over Apple's player view.)
234. A screen shows where the person was before they played: the library, the episode list and Continue Listening keep
     the old place after the player closes. (Each reads again once the server has been told where they stopped.)
235. Listen Along shows 0:00 of a one-second chapter while it starts, then the knob jumps. (The timeline waits for the
     book.)
236. One show's episodes show for a moment under the next show's seasons. (Each show's panel is its own.)

Subtitles drawn as Apple's player draws them (measured against Apple's player in each caption style, Dec 5)
237. The default style (Transparent Background) shows bare words with no box, because the style's box colour is ignored
     and only the band behind each line is drawn.
238. Subtitles sit on the black bars of a wide film, or higher or larger than Apple's, because they are placed and sized
     from the window rather than the picture. (Sized from the picture's height in whole points, as Apple's are: 22
     points at 720.)
239. The style's typeface is ignored (Classic is monospaced, the default is the system font's medium weight), or a long
     line wraps sooner than Apple's.
240. The outline style's outline is missing or thinner than Apple's, or a style's corner radius doesn't shrink with the
     picture.
241. Subtitles jump up when the controls show, or hide behind them. (Apple's stay put, under the floating controls.)
     Checked once against Apple's player with the controls up, Dec 5.
242. The words look a weight heavier than Apple's, because macOS smooths SwiftUI's text and Apple's player draws
     captions without smoothing. (AppKit draws them with smoothing off.)

Front door for the iPhone (written before its code, Dec 5)
243. Someone other than the owner reaches the helper: a device of another tailnet user, a shared node, or a request with
     no Tailscale login at all. (Every request needs the owner's login as Tailscale's serve sets it, read from
     `tailscale status` at install; a missing header is refused.) **E2E** (missing and wrong login against 127.0.0.1 on
     the server; a forged login from another Mac is overwritten by serve)
244. A device of the owner's that was never paired, or one they removed, still calls the helper. (Each phone has its own
     key; only a hash of it is kept, compared in constant time.) **E2E**
245. A pairing code is used twice, guessed, or used long after it was shown. (One code at a time, ten minutes, voided
     after five wrong tries, redeemed under a lock.) **E2E** (second use, wrong code, two redeems at once)
246. The front door runs actions the helper doesn't, or rewrites a request into one the helper would refuse. (It pipes
     the request through unchanged; the helper's ACTIONS stays the only list.) **E2E**
247. A paired phone makes more pairing codes, or lists or removes phones with the actions from before Connect. (A
     phone's key is refused `pairingCode`, `phones`, `unpair` and `rename`. Since Connect any connected device, a phone
     too, lists and removes devices and answers one asking to connect, a Mac included, with `devices`, `removeDevice`,
     `allow` and `deny`: the owner's Tailscale login is what every request needs first.) **E2E** (`tests/frontdoor.py`:
     the four refusals, and a phone's key listing, allowing and denying on the real helper; a phone removing a Mac is
     in `tests/onboarding.py`, on the stand-in)
248. A stream address handed to the phone points at 127.0.0.1, because the helper sees no ssh connection under the front
     door. (The front door tells the helper the server's Tailscale address.) **E2E** (one play of a movie not started,
     reset after)
249. A phone's key, a pairing code or a Jellyfin token lands in a log, a command line or an error message. (Logs carry
     the path and status only; errors say what to do.)
250. The front door stops after a crash or a restart of the server, so the phone just says it can't reach the server. (A
     LaunchAgent with KeepAlive; the server logs in by itself after a power cut.)
251. Installing the front door's serve entry removes another app's entry, such as one on tcp 4791. (`tailscale serve
     --bg` only adds; the check reads the config after.) **E2E**
252. Helper actions that read the media drive hang under the front door, though they answer over ssh: a background job's
     reads of the media drive (`/Volumes/Media`) stalled before. **E2E** (book cover and delete plan through the front
     door)
253. A download from the phone keeps Jellyfin encoding after the phone goes away. (A closed connection ends the helper
     with SIGTERM, which stops the encoding.) **E2E**
254. A long call (subtitles take up to ten minutes the first time) is cut off by the front door. (It waits as long as
     the helper; the phone sets its own limit.)
255. A request larger than the helper takes ties up the front door. (Bodies over 200,000 bytes are refused before the
     helper runs.) **E2E**

Captions on the iPhone (written before their code, Dec 5)
256. The phone's player shows no subtitles, or only one, because Jellyfin lists subtitle renditions only when one is
     chosen. (For a phone, the helper chooses the first text subtitles with the HLS method; Jellyfin then names every
     text subtitle in its list of streams, which the phone plays. Checked against Jellyfin, Dec 5: all of a film's text
     subtitles listed, each with its own playlist that needs no header.)
257. A Mac's stream changes because of the phone's: a subtitle burned in, or the stream re-encoded. (Only a phone's call
     chooses subtitles; a Mac's still asks for none.)
258. Subtitles turn on by themselves, because Jellyfin marks the one it was given as the default. (The phone applies the
     show's remembered choice once the stream is ready, else the automatic choice of 344.)
259. Subtitles drift from the picture after resuming in the middle, or after a quality or audio switch. (Jellyfin's
     subtitle segments carry its own timestamp map; checked by eye in the middle of a film.)
260. The language picked in the system's subtitle menu is forgotten by the next episode. (The phone remembers it per
     show, as the Mac does, from the item's selection changing.)
261. Picture-based subtitles can't be chosen on the phone: the system menu lists only text ones. (They are in the
     player's own menu, burned in by a new stream.)
262. Subtitles are missing on a TV over AirPlay. (The phone plays Jellyfin's own http list of streams, which the TV
     fetches itself; no playlist is made on the phone.)

Downloads on the iPhone (written after the code and before its test, Dec 5; `tests/phone-downloads.py` covers the ones
marked **E2E**)
263. A download stops when the app goes to the background or is closed, or the file iOS hands over when it finishes is
     thrown away before it is moved. (A background session; the file is moved inside the delegate call, before it
     returns.) **E2E** (the app closed part way)
264. Opening the app again while a download comes starts it again from the beginning, or downloads it twice. (The
     running task is picked up by the description it carries.) **E2E**
265. A download cut short (the front door stopped, Jellyfin's encoding died) is kept as if whole, and stops part way
     when played. (iOS hands over a transfer cut between two of the front door's chunks as finished, so each box of the
     MP4 must end within the file, checked when it comes; and its length is checked against the title's, within 15
     seconds, for an encoding that died but ended its file cleanly.) **E2E** (the front door stopped part way)
266. A refusal (Jellyfin hasn't added the movie) is kept as a video file. (Only a 200 with the reply in its header is
     kept; the refusal's words show in an alert.)
267. A download fills the phone. (It needs its size and 2 GB more free, checked once the size is known.)
268. A download doesn't play without the server, or waits for the server to time out first; or one that came while the
     app was closed can't be played until the server answers, or is kept for good without its subtitles. (It plays from
     its file; the server is asked where the person got to only if it answered the last call, for at most 5 seconds. A
     file that has come is checked and kept without the server; its subtitles and poster are asked for each time the app
     opens until the server sends them, and a track is given up on only when the server refuses it.) **E2E**
269. A download's subtitles can't be shown, since the file has none. (They are drawn over the picture from the files
     beside it, and picked in the player's menu.) **E2E** (by picture)
270. Where the person got to offline is lost, or overwrites a later place watched elsewhere. (Kept on the phone with
     when, sent with that time once the server answers; the helper keeps it only if nothing played the title since.)
     **E2E** (lost; the overwrite is the helper's, as on the Mac)
271. Removing a download leaves its files, or removes another.
272. Downloads go to iCloud backups, gigabytes at a time. (Their folder is left out of backups.)
273. A download's poster is blank without the server. (It is kept as a picture beside the file.) **E2E** (by picture)
274. A folder from a download the app was closed in the middle of finishing stays forever. (What the app names as
     unfinished and nothing waits for is removed at launch; see 643.) **E2E**
275. The phone's key reaches a log or the page. (It goes in the request's Authorization header, never its address; the
     front door logs only the path and status.)

The iPhone player's own buttons (found by tapping through on a simulator, Dec 5)
276. The menu, Skip Intro or Up Next's Play can be seen but not tapped: the tap goes to Apple's player under them, which
     hides its controls. (The overlay lets through every touch but those on its buttons, whose frames are compared in
     the window's coordinates; they were measured from the safe area's edge, 62 points off in landscape.) Checked by
     tapping each on a simulator.
277. The menu shows without Apple's controls, or stays after they hide, or sits out of line with them; or it closes by
     itself while open. (A tap on the picture shows or hides it, a tap on one of Apple's buttons keeps it, it stays
     while paused and hides 4 seconds after; a pause from the lock screen doesn't show it, as it doesn't show Apple's.
     Hidden, it is faded rather than taken away, which would close its menu. On iPhone it sits under Apple's top-right
     button, at the same edge.) Checked by tapping through on a simulator.

Pairing a phone (found when a phone was first paired, Dec 5)
278. Pairing says it can't reach the server though the server is fine. Enter Code asked for the server, but neither Add
     iPhone nor `--pair` showed it outside the link, so it was typed as the server's IP or short name. Tailscale refuses
     that connection, because its certificate names only the ts.net name, and the front door never sees it. (Both now
     show the server under the code, and Enter Code takes only that or the ts.net name.) Checked by connecting to the
     server's IP from another Mac: tailscaled logs the same "no SNI ServerName" line the phone left.
279. Pairing says it can't reach the server with Tailscale on, because the phone isn't using Tailscale's DNS and can't
     look up the ts.net name. Not one packet reaches the server. (Pairing names the lookup as what failed and says to
     turn on Tailscale's DNS settings. A fallback through 100.100.100.100 wouldn't help: the app can't connect to an IP
     while presenting the ts.net name, and every later call and stream needs the name too.)
280. A phone without Tailscale's DNS (some people keep it off, as it breaks airplane Wi-Fi sign-in pages) can't pair or
     call at all. Serve answers only by name, and a front door listener of its own on the tailnet address is blocked by
     the server's firewall. (The link carries http://<tailnet IPv4>:4172, which serve forwards as raw TCP with a PROXY
     line. The front door takes the login from `tailscale whois` of that address and ignores login headers, and a
     connection without a PROXY line gets no answer.) **E2E** (pairing and calls by address; past the forward, an
     address outside the tailnet and a missing PROXY line)
281. iOS refuses the app's plain http to the server's tailnet address (App Transport Security, error -1022), so pairing
     by address fails on a phone. The previews never hit it: their stand-in is on 127.0.0.1. Jellyfin's pictures by
     address were refused the same way, since only the player was allowed plain http. (ATS is off for the app.
     Everything it loads is the server's, inside WireGuard, and ATS can't name an IP address.) Checked on a simulator
     pairing to the tailnet address: -1022 before the change.

Download quality (found when phone downloads looked soft, Dec 5)
282. A download is 1080p SDR H.264 at 8 Mbps though the phone or Mac plays the 4K HDR original. (Each download sends
     what the device plays, `plays`; the helper asks Jellyfin for the original picture when it plays it.) **E2E**
     (tests/phone-downloads.py checks the request); whole originals made by the helper on the server, Dec 5
283. A copied or re-encoded HEVC picture won't open in Apple's player: Jellyfin names it hev1. (The helper renames it
     hvc1.) **E2E** (tests/frontdoor.py; the real downloads)
284. Dolby Vision profile 5 shows with the wrong colours, and profile 8 as plain HDR10, because Jellyfin's copy drops
     the Dolby Vision box. (The helper adds dvcC or dvvC from Jellyfin's details of the picture, and names profile 5
     dvh1.) Checked on the server: the boxes of whole copies of a profile 8 movie and a profile 5 one, which
     AVFoundation reads as HDR, Dec 5.
285. Adding that box moves every fragment after the moov, whose offsets are absolute (tfhd flags 0x39), so the file
     stops playing after its start. (The box takes room from the moov's udta, so the moov keeps its size.) Checked on
     the server: the boxes of those whole copies run to their ends, Dec 5.
286. Jellyfin re-encodes a picture whose kind of HDR or profile the device doesn't play, though its reasons don't say
     so: it checks those only once the copy starts. The helper would then patch a re-encoded picture as if copied, or
     pick the copy's 400 Mbps cap. (`plays_as_is` checks them as Jellyfin will.) Checked by hand: the profile 5 movie
     for a device without Dolby Vision, Dec 5.
287. Turning on HEVC encoding for downloads makes the apps' own capped streams HEVC. (H.264 first in the streams'
     profile.) Checked by hand in Jellyfin's ffmpeg logs, Dec 5.
288. A 7.1 E-AC-3 track is cut to 5.1. (Up to 8 channels are copied.) Checked by hand (a 7.1 E-AC-3 movie's request),
     Dec 5.
289. A re-encoded download loses HDR: Jellyfin maps HDR to SDR whenever it re-encodes, and has no setting to keep it.
     Known limit; it only happens to an original the device can't play, and none in the library it was checked on, Dec
     5. Smaller copies keep it (290).

Smaller copies (asked for: 1440p and 1080p beside the original, Dec 5)
290. A smaller copy loses HDR or comes out in 8 bits, as Jellyfin's re-encodes do. (The helper makes it with Jellyfin's
     ffmpeg: scaled on the GPU to 10 bits, HEVC Main 10, the original's colour tags; the HDR10 mastering and light
     levels carry over.) Checked on the server: a whole 1440p copy of the profile 8 movie is HDR10, its colours match
     the original's frames, and it lasts as long, Dec 5.
291. A smaller copy that stopped part way (ffmpeg failed, Jellyfin stopped sending) is kept as whole. (The helper exits
     with an error when ffmpeg does or it read less than the file. The apps keep a file only when its boxes run to its
     end and its length matches, as for an original: tests/phone-downloads.py cuts one off.)
292. Two smaller copies at once, from two devices, slow each other and the server. (One at a time; another is refused,
     saying to try again when it's done.) Checked on the server, Dec 5.
293. Stopping a smaller copy leaves its ffmpeg running. (The helper ends it when the download is stopped or its reader
     goes away.) **E2E** (tests/frontdoor.py, Dec 5)
294. A choice is offered that isn't much smaller than the original, as for a 4K file at a low bitrate. (A copy is
     offered only below the original's size and at most 80% of its size.) Checked by hand on the library's choices, Dec
     5.
295. The choice that suits the device is wrong, or a copy larger than the device needs is picked. (The standard size
     nearest the screen's long side, or the Mac's main display's native width: a scaled mode can draw 3840 pixels across
     a 2560 panel, which would have taken the original. The original when it has no copy at that size.) **E2E**
     (tests/phone-downloads.py checks an iPhone 18 Pro asks for 1440p)
296. A queue kept by a build from before the choices can't be read, and the phone forgets its downloads. (A queued
     download without a height is the original.)
297. A smaller copy is cut short at the start: ffmpeg can't write a fragmented MP4's header before E-AC-3's first
     packets. (`delay_moov`, as Jellyfin passes.) Checked on the server, Dec 5.

Mobile data (found when test downloads came over mobile data, Dec 5)
298. A download spends gigabytes of mobile data that the person never chose to spend. (Each download asks iOS for no
     cellular, hotspot or Low Data Mode network unless Download over Cellular is on, off by default, so it waits for
     Wi-Fi.) A simulator is never on an expensive network, so it can't be tested there; not yet checked on a real
     iPhone.
299. Turning Download over Cellular off leaves what is downloading on cellular, or on cellular later: a request keeps
     the setting it was made with, and a background session carries it over a change of network. (The download starts
     again under the new setting once the phone is off Wi-Fi.)
300. The download that waits for Wi-Fi shows as a download at 0%, so it looks stuck. (Home says Waiting for Wi-Fi.)

The Downloads screen (found when downloads couldn't be seen on the phone, Dec 6)
301. A build that keeps more in the phone's downloads index can't read the one an older build wrote, and the phone
     forgets and deletes every download. (The missed downloads are optional in it.)
302. A download to the phone that failed or was stopped leaves no trace once its alert is gone. (The last 30 are kept,
     with why, in Downloads' History.)
303. The phone asks the server for every download's picture every 5 seconds, and the helper reads all of Radarr's and
     Sonarr's history each time. (Only when there are new downloads, or every 5 minutes for any without one, as the Mac
     does.)
304. A row in Downloads opens the wrong title, or a title that isn't in the library. (By the picture, which is the
     library's poster for that movie or show; a row whose picture matches none doesn't open.)
305. A sixth tab puts Books and Requests under More on an iPhone, even one hidden from the tab bar, and on an iPad in
     portrait it sits out of sight behind the tab bar's arrow. (Movies and TV Shows share Library, so Downloads is the
     fifth tab, on both.)
306. Library opens on the other segment from the one a link or a test asks for, as the one last picked is remembered.
     ("tab:movies" and "tab:shows" set it before Library opens.)
307. On iPad, Library's and Books' search sit as a magnifier right beside the Requests tab's, so two identical search
     buttons do different things. (A search field at the top there instead.)

The player hearing its stream (found by the iPhone app, Dec 5)
308. The player never hears its stream become ready, pause, play or fail: the Pause button stays Pause, a pause isn't
     sent to Jellyfin or Control Center, a stream that fails says nothing, and a book speed picked in the player isn't
     kept. (A Combine publisher's `values` passed on only the first value; key-value observing feeds a stream that keeps
     each one.) **E2E** (a pause on the stand-in)

Automatic quality following the link through a movie (found on a Mac on a slow link, Dec 5)
309. One slow reading in a movie's first seconds holds the whole movie at the 1 Mbps floor. It happened to three movies
     in a row on a Mac whose link carries far more: Automatic switched only once a play and never went back up. **E2E**
     (on the stand-in, with a link slowed and then freed)
310. That reading is kept between launches, so every later movie starts at the floor too. (Nothing is kept: each movie
     starts at the original.)
311. The stream switches back and forth, and the picture restarts each time. A short dip in the link restarts it too,
     though the stream has half a minute or more fetched to ride it out: on a Mac on a slow link, a 7 Mbps dip 97
     seconds in did. Or one burst on the link steps a stream up to the original, and the original's first megabytes,
     slow while Jellyfin starts it, step it straight back down: the same Mac did that 95 seconds in, restarting the
     picture twice in four seconds. (A step up needs two readings in a row to show a stream at least half again better,
     or the original with room to spare, and comes 10 seconds after a change at the soonest: see 678. A step down comes
     only when the link falls below the stream's own bitrate with less than 30 seconds fetched ahead, so a new stream,
     which asks for 70% of the reading, can't be stepped straight back down. Checked on that Mac: in four minutes of a 19
     Mbps movie, it stepped down once, 4 seconds in.)
312. A step up waits for an average taken since the stream began. After half an hour at a slow speed, that average takes
     about as long again to show the faster link. (Apple's reading isn't an even average: on the stand-in, the link was
     slowed to 4 Mbps for half a minute and then freed to 40, and the reading went from 3 to 26 Mbps within a minute. A
     window worked out from that reading came out negative, so it isn't used. A spell slower than half a minute wasn't
     tried.)
313. An original the link can't carry stalls before the step down. (The link is read every few seconds while a stream
     starts, and the step down comes once a few megabytes have arrived, before the buffer runs out.)
314. A re-encode reads at the speed the server encodes rather than the link's speed, so it never steps up. (Not so: a 3
     Mbps re-encode of a 4K Dolby Vision movie read 10.8 Mbps on a link that carried about 11. Jellyfin encoded it at
     6.7× real time. Measured Dec 5.)

Discover and ratings (Dec 7, written before its code)
315. A + tapped by mistake asks for a movie that can't be taken back: Seerr's delete leaves it in Radarr, which goes on
     searching. (+ waits 4 seconds with Undo before anything is sent; a second + sends the first at once.)
316. + on a show asks for every season, or none. (A show's + opens its sheet to pick seasons; only a movie is asked for
     in one tap.)
317. + shows on a title already requested or in the library, and asks again. (Not on status 2, 3, 5 or 6, nor on one
     asked for since the app opened, whose poster shows the clock until Seerr's list catches up.)
318. A rating, review or trailer link from the server opens some other site. (Only https on www.imdb.com,
     www.rottentomatoes.com, letterboxd.com and www.youtube.com opens.)
319. Letterboxd is asked about a title every time a page opens, and blocks the helper after a few. (Cached for a week
     once scored, a day when read without a score, 6 hours after a failure; one read at a time, 8 seconds at most.)
320. A show links to the wrong film on Letterboxd: its TMDB number lands on a film with the same number. (Letterboxd is
     asked only about movies.)
321. IMDb's score is missing for shows, as Seerr gives one only for movies. (From IMDb's daily ratings file, read into
     SQLite at most once a day, in the background, and kept if a read fails or comes back short.)
322. Discover stays empty when one of Seerr's lists fails, or when Jellyfin isn't answering. (A row Seerr didn't give is
     left out; Because You Watched is left out without Jellyfin; only all five lists failing is a refusal.)
323. Discover asks Seerr for seven lists every time the screen comes on show. (Read again after a refresh, or once a
     quarter of an hour old.)
324. Coming Soon lists titles that are already out. (Dated today or later, soonest first.)

Explore and top lists (Dec 7)
325. Top Rated is led by brand-new releases their first fans rated 10, and by titles with three votes. (At least 1,500
     votes for a movie and 500 for a show, a fifth of that in a language other than English, and out for 120 days unless
     a decade is picked; a lowest rating also needs 150 votes.)
326. Newest lists titles that are only announced. (Dated today or earlier, with a few votes.)
327. Switching to Shows keeps a movie genre's number, and Seerr gets a TV genre that is something else. (Genres go by
     name with each type's number; one the other type lacks is dropped.)
328. A page asked for under the old filters lands after the new ones and mixes the two. (Each choice starts a new round;
     a reply from an older round is dropped.)
329. TMDB's pages shift while scrolling, and a title shows twice. (Titles already shown are left out of the next page.)
330. A top list is read from Letterboxd or Rotten Tomatoes every time it opens, and the helper is blocked. (Read in the
     background at most once a day, each list once a week, Letterboxd's pages three seconds apart and one helper at a
     time; titles are matched once and kept.)
331. A list page that changed shape empties the list. (Fewer than 100 titles read keeps the last copy.)
332. A title matched to the wrong film by name. (Same name and year first, then the same year, then a year either side
     with the same name; a Letterboxd film found no other way is looked up by the TMDB number on its own page.)
333. A top list shows stale in-library or requested marks. (Each read asks Seerr what it knows of each movie; a title
     asked for here shows the clock at once.)
334. The streaming list offers stores and free channels: "Apple TV Store", "JustWatch TV". (A fixed list of twelve
     services, each found in TMDB's list by its spellings.)
335. A top list's numbers move up after a title that couldn't be matched, so Leave No Trace shows 292 where Rotten
     Tomatoes has it 299. (Each title keeps the list's own place.)
336. Browse by Genre shows Action beside Action & Adventure, and Science Fiction beside Sci-Fi & Fantasy, as TMDB names
     shows' genres differently. (A show genre that joins movie genres goes under each of their names.)

Original audio and English subtitles (Dec 7, written before its code)
337. A title starts in a dub: one film's file has the English dub as its default and Hindi second. (The audio is a track
     in the original language, as Radarr or Sonarr has it, the file's default among them first; with none in it, the
     file's default, as before.) **E2E**
338. A dual-audio episode starts in the language its file marks default, Portuguese in one show. (The same rule: the
     show's original language is English.) **E2E**
339. The original language is named one way and the file another: Radarr says "German" and the file "ger", which
     Jellyfin calls "deu"; Radarr says "Portuguese (Brazil)". (Matched through Jellyfin's own list of languages, which
     gives each language's codes, both spellings; a region in Radarr's name is dropped.)
340. A title Radarr and Sonarr don't know, or a lookup that fails, stops it playing or downloading. (Then Jellyfin's
     pick, as before. A failed lookup isn't kept, so the next play asks again.)
341. Every play asks Radarr or Sonarr, and Jellyfin's list of languages, so it starts slower. (A title's original
     language is kept once found, by the movie or the show.)
342. The audio the person picked for a show is overridden by the original. (Their pick still wins: the app switches to
     it once the stream has started, as before.)
343. An untagged track is taken for the original over the file's tagged default. (Only a track tagged with the original
     language is picked.)
344. Subtitles come on for English audio, or stay off for a film that isn't in English. (With nothing picked for the
     show: English subtitles when the audio isn't English; with English audio, only English forced subtitles, which
     translate the lines not spoken in English. Audio with no language counts as the original.) **E2E**
345. A film not in English whose English subtitles are only picture-based shows none, or a picture-based one is burned
     in over English audio. (Burned in only when the audio isn't English and no English text subtitles exist.)
346. The automatic choice is remembered as the person's, so English stays on in a show after they switch to its English
     audio; or Off doesn't stay off. (Only a pick in a menu is remembered, on the Mac and on the phone, and Off as
     "off". The "" an older app kept counts as nothing picked.)
347. Forced or SDH English subtitles are picked over the plain English ones, or a remembered "eng" turns on the forced
     track, which Jellyfin lists first. (Plain text first, then picture-based, then forced.)
348. Movies keep the old behaviour. (The automatic choice applies to movies too; only what the person picks is kept per
     show, as before.)
349. A phone's stream marks Portuguese subtitles as Jellyfin's default, and the system turns them on before the app
     chooses. (The helper chooses English for the phone's stream: plain English, then forced English, then the first.)
350. A download saves in the dub, or its subtitles start off though its audio isn't English, as a download had no audio
     language to go by. (With no language remembered for the show, a download takes the original. Its audio language and
     the title's original language come with it, for a smaller copy as for the original; one downloaded before Dec 7 has
     its language read from its file.) **E2E** (on the stand-in; the live check confirms that a real smaller copy's
     reply names both)
351. A packed download lists English subtitles in the middle of Apple's menu. (English first, then the rest as Jellyfin
     lists them.)
352. An older Mac app breaks against the new helper. (The replies only gain keys: original, forced, and a download's
     language.)

Offline (Dec 7, written before its code; `tests/offline.py` covers the ones marked **E2E**)
353. With the server out of reach (Tailscale's tunnel up, the server asleep) every screen waits 25-40 seconds on calls
     nobody answers, then shows an error. (Reach pings, 4 seconds on the phone, ssh's 5 on the Mac; once a ping goes
     unanswered, calls return at once, and the phone's calls already waiting give up.) **E2E** (calls counted after the
     first 6 seconds)
354. One slow call (a library read that takes too long) marks the server away, and the screens hide everything that
     isn't downloaded. (An unanswered call only asks for a ping; only the ping going unanswered marks it away, and not
     if anything answered since it was asked.)
355. The ping waits behind Home's calls (the front door runs eight at a time) and the server looks away on an ordinary
     launch. (The front door answers the ping itself, at once.)
356. A front door or helper older than `ping` makes every app look offline. (A refusal is an answer.)
357. Offline, the apps go on calling the server every 5 seconds (downloads, services), each call waiting out its
     timeout. (Only the ping goes out, every 15 seconds while the app is in front; the rest return at once.) **E2E**
358. The server comes back and the apps don't notice until relaunched, or what was watched offline never reaches
     Jellyfin. (Pinged on a network change, on coming to the front, and every 15 seconds; back, the phone reads
     everything again and sends its places, the Mac with its next downloads read.)
359. Offline at launch shows nothing: the library came from the server only. (The last good library, books, episodes,
     ratings and book covers are kept on the device and shown at once, online too.) **E2E** (pictures at 2, 10 and 45
     seconds)
360. A kept reply is shown as current after the server answers differently. (A kept reply shows until the first answer,
     and when a call goes unanswered; each answer replaces it.)
361. A kept downloads list or service state misleads (a finished download shown as running). (Neither is kept.)
362. Kept replies leak between tests or reach the real app's folder. (On the Mac under the stand-in they sit beside the
     stand-in's state, in a folder each test makes and removes; the phone's are in the app's container, which the tests
     uninstall.)
363. Offline, the screens show posters that can't play, and a tap ends in an error. (Offline, Home, Movies, TV Shows and
     Books show only what is downloaded, a show when any of its episodes is; with nothing downloaded, Nothing Downloaded
     says how to download.) **E2E** (pictures)
364. Offline, a title's page offers Delete, Download or a server action that can only fail. (It is under the Offline
     screen, which offers only what the device can do by itself.) **E2E** (pictures)
365. Offline, a show's page lists episodes that aren't on the device, or its Play button streams the next one. (The
     Offline screen's own page for a show has only the downloaded ones.) **E2E** (pictures)
366. Offline, alerts pop up for reads nobody asked for ("Couldn't Do That", "Download Stopped"). (Reads fail
     quietly; a download cut off waits instead of failing.) **E2E** (pictures)
367. A download to the device cut off by the server going away is lost to History with "didn't download", and has to be
     asked for again. (Out of reach, it says "Waiting for" and the server's name, even while iOS or ssh still holds its
     connection. When it stops, the app pings the server: if it is away, the download goes back to waiting, and starts
     again by itself when the server answers.) **E2E**
368. A download cut off part way is kept as whole. (A file is kept only when its length matches, as before.) **E2E**
369. A download that the server itself stopped (the encoding died) waits for ever, or tries again and again. (It waits
     only when the ping after it goes unanswered; otherwise it fails as before.)
370. Offline is loud: red, an alert, a banner over the content. (One quiet line, icloud.slash in secondary, with Try
     Again; the Mac's capsule and the iPad's server button still say Offline, in gray, and nothing needs attention.)
371. Discover offline spins, or shows an error. (It is under the Offline screen, and what it was still reading comes
     once the server is back.) **E2E** (pictures)
372. Back online, the screens go on showing only downloads. (The Offline screen goes, and everything is read again.)

Offline books (Dec 7, written with their code; the live check of that day is in README.md's Offline section)
373. A downloaded audiobook doesn't play, or loses its chapters: the whole book in one MP4 piece, which Apple's player
     won't open (-12842), or MP3 inside MP4. (AAC only, cut into ten-second pieces; tried once on two real books, one
     copied and one re-encoded, which kept their length and chapters and played and seeked in AVFoundation.)
374. Downloading a book leaves a listening session open in Audiobookshelf, or moves where the person got to. (The helper
     closes the session with nothing in it, which Audiobookshelf doesn't save: read in Audiobookshelf 2.37.2's code, and
     tried live with the open sessions listed before and after.)
375. A book downloads only one of its formats, or Remove Download leaves the other behind. (One Download keeps both;
     Remove Download, or removing the audiobook, takes both.)
376. Offline, a downloaded ebook doesn't open, or Listen Along needs the server. (The ebook and its contents are kept
     with the downloads, and its read-along times are asked for as it downloads and remembered.) **E2E** (Mac, picture)
377. Where the person got to in an audiobook offline is lost, or overwrites a later place from another device. (Sent
     with `bookPlace` and when; the helper keeps it only if Audiobookshelf has nothing later. A helper older than
     `bookPlace` refuses it, and the place waits.) **E2E** (Mac, on the stand-in)
378. `bookPlace` reads the book's length as 0, and refuses every place or marks the book finished. (Only
     Audiobookshelf's expanded item has the length.)
379. Offline, a progress bar, a time left or Resume shows Audiobookshelf's or Jellyfin's last place as last read when
     the person got further on the device, or the device's older place when they got further somewhere else. (Each
     library read updates the place kept with a download unless the device's is unsent; offline, everything reads the
     kept place.) **E2E** (a listen out of reach, then sent back)
380. A book downloaded by its ebook alone can't be found offline. (It is listed under On This Mac, On This iPhone or On
     This iPad, and in Books, and opens the reader.)
381. A book removed from Audiobookshelf keeps its place waiting on the device for ever. (The helper answers it without a
     refusal.)

A server from settings.json (Dec 8, written with the settings code and checked on the server the same day)
382. A value copied into settings.json differs from what the helper read before, and an action reaches the wrong
     service, folder or key. (A check kept outside this repository, run on a live server, asks 56 read-only questions as
     a Mac and as a phone, of the installed helper and of the new one on a copy of the state folder without its caches:
     only `parts` differs.) **E2E**
383. A rotated key quietly stops a service. (Not automatic: on the live server, `refresh-media-manager-keys.py`, which
     is not part of this repository, copies them again.)
384. settings.json is missing or incomplete, and the helper half works or shows a raw error. (One sentence for every
     request: run setup again.)
385. Others can read settings.json, which holds every key and login. (Mode 600, written whole or not at all.)
386. A server without an optional part offers a feature that can only fail, or warns about it. (`parts` in `serverInfo`
     and `/hello`; the helper refuses that part's actions, naming it, and a restart of a service the settings leave out,
     before Docker is asked, though Docker may still run it; without the VPN the downloads list has no qBittorrent rows
     and no VPN warning; Server Details lists only `containers`.) **E2E** for the helper: `tests/frontdoor.py` on a
     made-up server with none of them, whose docker notes any call, and a copy of a live server's settings without them
     for the read-only actions. Found by restarting a live server's Shelfmark from such a copy, Dec 8.
387. The front door's `--configure` writes a different frontdoor.json, and the server's name, owner or address changes.
     (Byte for byte the same as the live server's.)
388. The apps offer a part the server lacks (the Books tab, the VPN, speed limits, the queue, Get the Ebook, a smaller
     copy), and a tap ends in a refusal. (Hidden from `parts`; the helper offers no smaller copy without ffmpeg.)
     **E2E** (pictures on the stand-in with `MEDIA_MANAGER_STAND_IN_PARTS`)
389. A missing part shows for a moment at launch, then goes. (The last `parts` is kept on the device with the other
     replies.)
390. Without Books, a ⌘-number opens the wrong screen. (The ⌘-numbers follow the tabs on show.)
391. Books is on show when the server turns out to have none, and the window shows an empty page with no tab chosen. (It
     goes back to Home.)
392. A server older than `parts` loses every optional feature in the apps. (No `parts` means all of them.)

A server natively, without Docker (Dec 8, written before the code: services under launchd, qBittorrent over HTTP, the
tunnel's status file)
393. Rewriting a live server's settings.json in the new shape loses or changes a value, and an action reaches the wrong
     service, folder or key. (The rewrite is mechanical and checks that every old value is at its new place, naming keys
     only; the same outside check on a copy with the rewritten file: 0 of 56 questions differ.) **E2E**
394. After the rewrite, a write action on that server sends Docker a different command: a restart, reconnect, a country
     change, a pause, a limit. (The old helper on the old file and the new one on the rewritten file, each with a docker
     that only records its arguments, send the same commands, for restart, pause, resume, move, a download's limits,
     file choice, the speed limits, the queue size, remove, reconnect and a country change.) **E2E** (once, for the
     rewrite)
395. The new helper and the rewritten settings.json are installed apart, and in between the live server answers that its
     settings are missing, or the old helper fails on the new file. (Both backed up, replaced back to back, then asked
     read-only questions as a Mac and as a phone; putting both backups back undoes it.)
396. Server Details lists the services in another order after the rewrite. (The order of `services` is the order shown,
     and nothing that writes the file sorts its keys.)
397. A native service's row reads launchd's state for another session, or its restart reaches another job: the helper is
     started by sshd, by the front door's LaunchAgent and from a shell. (It always names the person's own domain,
     `gui/<uid>/<label>`.) **E2E** (`tests/native.py`: a throwaway LaunchAgent of the test's own, read from a shell and
     from a LaunchAgent running the helper. A private sshd runs in the caller's own session, so it would prove nothing
     more; the explicit domain is what covers the system sshd.)
398. A restart of a native service stops it without starting it again, or reaches a service the settings leave out.
     (`launchctl kickstart -k` on the listed label only, and only the services that could be restarted before.) **E2E**
     (`tests/native.py`: the throwaway LaunchAgent comes back with a new pid)
399. A native server says Docker isn't running. (`docker` in the services reply means Docker answered, or the server has
     none.) **E2E** (`tests/native.py`)
400. Reached over HTTP instead of `docker exec`, a qBittorrent that doesn't answer shows a raw error or another message
     than before. (A failed request is caught where a failed `docker exec` was, with the same sentence.) **E2E**
     (`tests/native.py`: a stand-in qBittorrent, stopped)
401. The tunnel's daemon has died and its last status says the VPN is up. (A status file older than two minutes reads as
     down.) **E2E** (`tests/native.py`)
402. Reconnect says Reconnected from the status the tunnel had before the daemon acted. (The helper waits for the daemon
     to take the request, then for the tunnel; with no daemon it says the tunnel didn't answer.) **E2E**
     (`tests/native.py`)
403. Natively, a country change does nothing quietly, or the apps offer countries that can't be picked. (Refused in a
     sentence; with no countries the apps hide the picker.) **E2E** for the helper (`tests/native.py`), the apps by
     pictures
404. A network gives the Mac the tunnel's own address, and the apps don't say why downloads stopped. (The daemon writes
     the sentence into its status, and the downloads list shows it where it shows "The VPN needs attention.") **E2E**
     for the helper (`tests/native.py`)
405. A server with no VPN says Idle, and its Downloads says requested titles download here. (The capsule says Online,
     and Downloads says it can't download until it has a VPN.) **E2E** (pictures)
406. Audiobook downloads borrow Jellyfin's ffmpeg, so a server without smaller copies can't join a book's tracks.
     (`ffmpeg` is a key of its own.)

The tunnel, natively (Dec 8, written before the code: `server/vpn.py` and `server/install-vpn.sh`). The VM test proves
the ones marked **E2E (VM)**.
407. While the tunnel is up, a socket bound to its utun doesn't use the default route scoped to the utun: it goes out
     the LAN, or nowhere. (Checked first in the VM: a socket bound to the utun gets the VPN's public address.) **E2E
     (VM)**
408. The tunnel goes down and qBittorrent keeps sending outside it. (It is bound to the tunnel's utun by name, so each
     socket is bound to the interface and fails once the utun is gone, and the daemon binds it to 192.0.2.1 before it
     touches the utun.) **E2E (VM)** (tcpdump on every interface while the tunnel is up, killed and back, under a
     running download)
409. The tunnel comes back and qBittorrent is pointed at it before the address, the scoped route and the handshake are
     all there. (Only all three, with no other interface holding the address, put the tunnel's utun back.) **E2E (VM)**
410. qBittorrent starts at login, after the daemon, and stays on 192.0.2.1 with the tunnel up. (The daemon sets the bind
     every loop, not only when the tunnel changes.) **E2E (VM)** (qBittorrent restarted on each side of a tunnel change)
411. A network gives the Mac the tunnel's address, and qBittorrent's traffic goes out the LAN. (Found by the VM test
     while qBittorrent was bound by the address: its open connections left on the LAN for as long as the clash lasted,
     since binding to 192.0.2.1 stops only new ones. Bound by the utun's name, none leave. Every loop still checks every
     other interface; while one holds the address the tunnel stays down, qBittorrent is bound to 192.0.2.1 and the
     status says why.) **E2E (VM)** (a second interface given the address, under a running download)
412. A utun left by a daemon that was killed holds the tunnel's address, and reads as another interface holding it from
     then on. (The daemon stops its own wireguard-go, named in its pid file, before it starts one.)
413. A new tunnel sends nothing, so it never handshakes, and the watchdog starts it again in a loop. (A keepalive every
     25 seconds, the first NAT-PMP request at once, and 30 seconds' grace after a start.) **E2E (VM)**
414. A call that hangs (wg, ifconfig, route, qBittorrent's Web API, the gateway's NAT-PMP reply) holds the loop past two
     minutes, and the helper reads the VPN as down. (Every call has a timeout of seconds.)
415. Reconnect takes longer than the 60 seconds the helper waits for the daemon. (The daemon looks for the request every
     5 seconds and writes the status as soon as the tunnel is started again.) **E2E (VM)**
416. A dead key or a server that's gone starts the tunnel every few seconds. (At least 30 seconds between starts.)
417. The gateway stops answering NAT-PMP, and the status keeps a port that no longer forwards. (A mapping lasts 60
     seconds; once one passes without a renewal the port is 0. qBittorrent keeps listening on the last one, which is
     only unreachable.) **E2E (VM)** (a port is given and qBittorrent is connectable on it)
418. The Mac's own default route changes, and the rest of the Mac or Tailscale goes through the VPN. (One default route,
     scoped to the utun; the Mac's own isn't touched.) **E2E (VM)** (the default route before, during and after)
419. The private key reaches a command line, a log or a test's output. (It reaches `wg` on stdin from a config only root
     reads; the test's results say only what passed.)
420. The person, or a program running as them, changes what root runs, or uses the reconnect request to make root read
     or remove another file. (Everything the daemon runs is in a folder only root can change, on Apple's Python in
     isolated mode; the request is only checked for and unlinked, never read or followed.)
421. A daemon without a usable config fails quietly. (The status says the VPN's config is missing and to run setup
     again.)
422. Stopping the daemon (an uninstall, a shutdown) leaves qBittorrent bound to the tunnel's utun with nothing watching
     it. (On stop it binds qBittorrent to 192.0.2.1 and removes the tunnel. A qBittorrent that quit first keeps the
     utun's name, which the daemon resets while it isn't running, 425.) **E2E (VM)** (the restart)
423. qBittorrent's own fetches (a torrent added by an http(s) URL, RSS, the peer-country database, trackers from a URL
     list) ignore its bind and leave on the Mac's own connection. (Found by the VM test's first run, a URL add over
     IPv6. The daemon points qBittorrent's proxy for general purposes and RSS at a port nothing listens on, with
     BitTorrent not through it, and turns peer countries off, so those fetches fail. Magnet links still work, through
     libtorrent.) **E2E (VM)** (a URL add fails with nothing on the LAN)
424. The proxy is turned off in qBittorrent's Web UI, and its own fetches leave on the LAN again. (The daemon puts the
     proxy settings back at every check, as it does the bind.) **E2E (VM)**
425. qBittorrent starts with the utun name it saved, and another program (another VPN, Tailscale) now has that number,
     so it sends into that program's interface until the daemon's next check. (Found by the VM test: 76 packets into a
     stand-in for 20 seconds. Whenever qbittorrent-nox isn't running, the VPN's daemon sets the saved bind to
     192.0.2.1, once each time it stops, and keeps every other setting; at a boot, qBittorrent waits for it (631).
     A wrapper did this until December 9, but macOS would then ask about the media for `/bin/sh`.) **E2E (VM)** (a
     stand-in utun with its own default route, saved as qBittorrent saves it, with the daemon started again; and in the
     setup test the Mac's own interface saved across a restart, with tcpdump from boot)
426. A bind by the tunnel's address, the way a Web UI user might set it, stays, and a clash would carry it on the LAN.
     (The daemon wants the utun's name with no address, and puts both back at every check.) **E2E (VM)**

Pictures kept on the device, and book covers on a slow network (Dec 8, written with the code:
`Sources/PictureShelf.swift`, each app's `Pictures.swift`).
427. After a restart every poster, backdrop and cover is read again from its site or the server, and over a phone's
     network a screen sits gray until they come. (Each picture is kept on the device once it has shown, and shows from
     there at once, online or not.) **E2E** (pictures: an offline launch after an online one)
428. A cover changed in Audiobookshelf never shows on a device that kept the old one. (A cover from the server kept over
     a day is read again the first time it shows, quietly, and replaced if it changed. A site's picture isn't: a new
     poster has a new name.)
429. Kept pictures fill the device. (At most 400 MB, then the ones shown longest ago go, down to 300 MB, at launch and
     after every 40 MB kept; they live in Caches, which the system may clear.)
430. A picture is kept twice, in the shelf and in a URLCache or Remembered. (The picture sessions have no URLCache,
     Remembered no longer keeps covers, and its old Covers folder is removed at launch.)
431. A broken file on the shelf shows nothing for good. (One that doesn't decode is read again from its source and
     replaced.)
432. A picture's ID reaches a file outside the shelf. (Each file is named by the SHA-256 of its ID.)
433. On a slow network the phone's ping waits behind Home's calls, runs out its 4 seconds, and the app takes the server
     for away: the calls in flight are dropped and every book cover stays gray, though the lists come back 15 seconds
     later. (The ping has a connection of its own; calls go eight at a time, as the front door runs them.)
434. A picture whose source didn't answer stays a stand-in until its screen is built again. (It is asked for again once
     the server answers again, at most every 30 seconds; one that was answered without a picture, a book with no cover,
     isn't.)

Books Discover (Dec 8, written before the code: the helper's `bookBrowse`, `bookChart`, `bookGenre`,
`bookDetails`, `bookFind`, `bookGet` and `--book-charts`; each app's Discover). `tests/book-discover.py` proves
the ones marked **E2E**, against a fake Hardcover, a fake Shelfmark and Wikidata's rows from a file.
435. Get sends a copy of another book: another volume of the series, a series pack or an omnibus, or a book whose title
     only contains this one's. (Shelfmark's listing for Dungeon Crawler Carl on Dec 8: 5 of 7 ebook copies, and every
     English audiobook copy, were other volumes or packs.) **E2E** (that listing, as Shelfmark gave it)
436. Get sends an ebook the reader and KOReader can't open: AZW3, MOBI, PDF. **E2E**
437. Get sends a copy in another language. **E2E**
438. Every audiobook Get is refused, because AudiobookBay lists no seeders. (A missing count is unknown, not zero.)
     **E2E**
439. Get sends two downloads: the app's call times out while the helper still sends, and a retry or another device sends
     again. **E2E**
440. Undo doesn't stop the download. (The app waits 4 seconds before it calls `bookGet`; Undo ends the wait, so nothing
     reaches the server.)
441. Hardcover not answering, or refusing the token, makes Discover fail, or keeps its rows empty for 30 minutes after
     it answers again. **E2E**
442. A Get, or a download that finished, waits 30 minutes to show in Your Requests or as In Library. **E2E**
443. Shelfmark or Audiobookshelf not answering makes Discover fail. **E2E**
444. A book the person has shows as one to get, or one they don't have as In Library. **E2E**
445. Next in Your Series offers a book the person has, a .5 novella while whole-numbered books remain, a book before
     their first one in the series, or a box set filed at the next number; or stays empty because only books whose pages
     were opened were ever matched to Hardcover. **E2E**
446. Trending fills with one series. **E2E**
447. An award list shows a person, two books for one year, or another author's book with the same title. **E2E**
448. The weekly read runs into Wikidata's limit of one query a minute and loses a list, or asks Hardcover hundreds of
     times. **E2E**
449. A Hardcover picture ID names another site, or a path outside Hardcover's picture folders. **E2E**
450. The Hardcover token or Shelfmark's login reaches a reply or the output. **E2E**
451. Choose a Copy can't open because Get was refused, as a refusal carries no book.
452. Offline, Discover hides the books the person has downloaded.
453. An award winner's exact title finds only a stray copy, read by one or two people, while Hardcover's own book spells
     the title otherwise: the list shows a bare card with no readers. (Found on the first real weekly read: To Kill a
     Mockingbird, The Diamond Age. Such a title is searched too, the most read fitting hit taken, and the stray copy
     kept unless that hit is read more.) **E2E**
454. Next in Your Series offers a book that isn't out yet (Red Rising's Red God and Dungeon Crawler Carl's The Beautiful
     Place have no year on Hardcover), whose Get can only fail; or a year Hardcover has wrong (3 for The Famished Road)
     shows on a card. (Only books out by this year are offered; a year before 100 or more than ten years ahead is left
     out.) **E2E**
455. Matching the library in the background gives up on a book while Discover's own calls hold Hardcover's turn, and its
     series is missing from Next in Your Series for six hours. (Found on a test run beside other work: the background
     workers wait a minute for their turn, not ten seconds.) **E2E**

Goodreads scores (Dec 9, written before the code: the helper's `goodreads.json`, `--goodreads` and the library sweep's
Goodreads pass; each app's Goodreads row and rating line). `tests/hardcover.py` proves the ones marked **E2E**, against
a fake Goodreads beside its fake Hardcover.
456. Goodreads blocks the server (a 403 or 429, a challenge served as an ordinary page, a redirect to its sign-in) and
     the helper goes on reading it, at every page opened or for every book in the sweep. (Blocked is noted with the time
     and nothing is read for a day.) **E2E**
457. A challenge or error page is taken for a book without a score, or for a score of 0, and the row shows a wrong score
     or none. (Only a page with a `Book` in its structured data is a book page; anything else is blocked or failed.)
     **E2E**
458. A slow or hanging Goodreads makes a book's page wait. (`bookAbout` and `bookDetails` answer with what is kept; the
     read runs in the background.) **E2E**
459. Two helpers read Goodreads at once, or less than 3 seconds apart: pages opened together, or the sweep beside a
     page. **E2E**
460. A book is read at every open instead of after a week (a score), a day (none) or 6 hours (a failed read). **E2E**
461. A failed read or a block throws away the score already kept. **E2E**
462. Goodreads' search is read for a book Hardcover has no Goodreads id for, or a Goodreads id from a file names another
     path. (Only `/book/show/<id>`, with 1 to 9 digits, checked again by the worker.) **E2E**
463. A test's helper reads the real goodreads.com. (A fake Hardcover with no fake Goodreads beside it leaves Goodreads
     unread.) **E2E**
464. The library sweep reads Goodreads between Hardcover matches, and Next in Your Series fills 3 seconds a book slower.
     (Every Hardcover match first, then Goodreads.)
465. A score outside 0 to 5, or one with no count, shows. **E2E**
466. A remembered offline `bookAbout`, or an older helper's, has no Goodreads score and the page fails to show. (The
     score and counts are optional; without them the row is as before.)
467. One 503 from Goodreads stops its reads for a day, though it may only be a passing error. (Found on the first live
     read after installing part 2: a 503 is a failed read, tried again after 6 hours.) **E2E**

KOReader sync (Dec 9, written before the code: the helper's `bookSyncPlace`, `setBookSyncPlace` and `bookSyncState`,
its `koreader-*.json` files and `--koreader-*` workers, and Keep Audiobooks in Step; each app's reader, book page and
Settings → Books). `tests/koreader.py` proves the ones marked **E2E** against a fake KOReader sync server; a live
check kept outside this repository reads the real server's places and writes nothing.
468. A test, a picture run or a check writes to the real KOReader server, and the person's Kindle opens at a made-up
     place. (The tests' helper only knows a fake server; a helper without `koreader` asks none; the apps save no place
     in a picture run; the live check only reads.) **E2E**
469. The KOReader key or login reaches a reply, a state file, the output, a picture or a log. **E2E**
470. A book's id differs from the one KOReader works out (the read-along copy hashed instead of the original, the whole
     file instead of its 1 KB samples, a short file read past its end), and no book ever finds its place. **E2E**, and
     by the live check for the person's synced books.
471. The id is worked out again at every call, reading a 5 MB file each time, or a replaced file keeps its old id. (Kept
     by path, size and modified time.) **E2E**
472. A place from the server doesn't fit the book (another edition, a step that isn't there, an index past the end,
     text()[n] past the text, an offset past its text, DocFragment past the spine), and the reader fails or opens at the
     start. (The deepest step that fits is used; with none, the percentage.) **E2E**
473. The read-along copy splits the original's inline elements into one per sentence, so a place built in it names
     elements the Kindle doesn't have. (Places are translated on the server against the original file, by their place in
     the chapter's text, which is the same in both copies.) **E2E**, and by the live check.
474. A place the apps write doesn't resolve on the Kindle: an index KOReader counts otherwise, text() counted with
     whitespace KOReader drops, an offset counted in UTF-16 units or across whitespace KOReader collapses. (The apps'
     places name the start of a paragraph: its element, and its first text only when the paragraph starts with text.)
     **E2E**
475. An open never moved, or an offline open, is saved over a newer Kindle place. (Only a place the person moved to is
     saved.) **E2E** for the helper's side.
476. A place kept offline and sent a day later overwrites the place the person read to on the Kindle since. (Each place
     goes with the time it was read; a newer one on the server is kept.) **E2E**
477. A slow or hanging KOReader server makes the reader or a book's page wait. (The reader opens at its own place and
     moves when the answer comes; the helper waits 6 seconds at most.) **E2E**
478. A refused login (401) is retried at every open, or says nothing. (Settings says the login was refused; places
     answer none.) **E2E**
479. Settings asks the server for every library book at each open, a request of up to 6 seconds for each. (Kept per
     book, read again in the background at most every 10 minutes, paced.) **E2E**
480. The reader's banner shows for its own place, for a place on the same page, or for a place older than its own.
481. Go Back goes to the start of the book instead of where the person was.
482. KindlePaperWhite4 shows as it is, and this Mac as "Media Manager". (Kindle; SoundLeaf; the name each app gave; this
     Mac for its own.) **E2E**
483. A place saved by this device comes back from the server as a paragraph's start and moves the person back a page at
     every open. (The device's own place on the server is left to its exact one.)
484. Keep Audiobooks in Step moves the audiobook while it plays under the text, on a book without Read Along, or while
     it is off. **E2E**
485. Listening moves the Kindle's place at every report, once a minute, or never. (A pause or the end moves it, in the
     background, when newer than the server's place and ahead of it.) **E2E**
486. An older listening place goes over a newer reading place, or an older reading place over a newer listening place.
     (Each moves the other only when it is newer, as well as ahead.) **E2E**
487. A made-up place is saved: an item that isn't one, a chapter past the spine, an offset past its text, a time outside
     the allowed years. **E2E**
488. A server without `koreader`: the part missing, the actions refused naming it, no KOReader file written, no section
     in Settings. **E2E**
489. Listen from Chapter 3 plays from the wrong time, or shows while the audiobook is ahead of the reading. **E2E** for
     the time.
490. Pausing the audiobook behind where the person read moves the Kindle back, and reading behind where they listened
     moves the audiobook back (or reopens one they finished), so going back to hear or read a part again loses their
     place on the other side. (Keep in Step moves each only forward: the server's place when the paragraph's start it
     would write is ahead of it, by its xpointer, or else its percentage, then the offset in the chapter, so never from
     inside a paragraph back to its start; the audiobook by its own time.) **E2E**

A download's own page, and Find Another Copy (Dec 9, written with the code: `ios/MediaManager/DownloadPage.swift`,
`DownloadDetails` in `Sources/DownloadsView.swift`, the helper's `download_info` and `search_again`).

491. Search Again does nothing: Radarr's and Sonarr's queue records reached the helper without their `id`, so it never
     found one to send. (`manager()` keeps `id` and `indexer`; a live server check, not part of this repository's
     suites, fails on any queue record without an id.)
492. Find Another Copy drops the download and nothing looks for another: on the server, Radarr and Sonarr search no
     indexers by themselves, and the media selector takes a removed download for a choice never to get the title again.
     (Where the server has a selector, the helper writes a file named for the download into the selector's `reopen`
     folder before Radarr or Sonarr drop it, and skips their own search; the selector takes that title back. A selector
     whose status doesn't say `reopens` can't, so the helper changes nothing and says why, and the page doesn't offer
     it. If Radarr or Sonarr refuse, the file is taken back. Checked on a live server.)
493. A download's page shows a private tracker's link, which holds the account's key, or a peer's address.
     (`download_info` counts trackers and peers and never returns a URL or an address; the same live server check looks
     for links, announce keys and IP addresses in up to 12 real pages.)

Subtitles that break for random things (Dec 9, written before the code but for 494 and 495: the helper's
`menu_subtitles`, each app's `Player.swift` and `Helper.subtitles`). `tests/text-subtitles.py` proves the ones
marked **E2E**, and `tests/captions.py` the ones marked **Mac E2E**.
494. A picture-based track is offered beside text in its language that already has its lines, as one film's DVD pictures
     were beside English SDH text, and picking it re-encodes the stream to burn the same lines in. (Plain and SDH text
     cover each other's pictures, and forced text covers forced; a region's text, "French (Canada)", covers only that
     region's pictures.) **E2E**
495. A forced picture track is left out because the title has plain text in its language, and the lines it translates
     are lost. (Only forced text covers it.) **E2E**
496. With captions set to Always On (Accessibility → Captions, for every app or for Prism alone), the system turns on
     subtitles of its own over the app's: what it makes from the sound ("Transcribed"), or a text track a stream lists.
     Two or three sets show at once. (On the Mac, a stream's Apple menu is kept as a download's is: set to what the app
     draws, and a change the person didn't make there goes back. On the phone, the player applies no choice of the
     system's by itself, and the app picks for every stream, a burned-in one too.) **Mac E2E**
497. The system's choice comes back after a seek, a quality step, another audio or burned-in subtitles: each new stream
     is a new item with a menu of its own. (The menu is set again on each stream once it is ready. The test seeks, steps
     the quality and burns subtitles in; it doesn't change the audio.) **Mac E2E**
498. The person's own pick in Apple's menu stops working, or the menu's tick shows what isn't on the picture. (Their
     picks there stay; Transcribed draws the title's own text in that language where it has some, and the system's only
     where it has none.) **Mac E2E**
499. A choice the system made by itself is remembered for the show as the person's. (On the Mac only a pick through a
     menu, within a second, counts; on the phone the system makes none.)
500. "These subtitles didn't load" though the server has them: one ssh connection dropped, or an unanswered call left
     the app taking the server for gone while the stream played from it, so the call failed without being sent. (Asked
     again once, two seconds later, after checking the server is there.) **Mac E2E**
501. A failure leaves nothing to tell why. (Each is logged, subsystem the app's bundle identifier, category subtitles,
     with its error, whether the server was taken to answer, and how long it took.) **Mac E2E**
502. A download is kept without a subtitle track after one failed call. (Each track is asked for again once, as the
     player does; the phone still asks again the next time it opens when the server didn't answer.)

Found installing part 3 (Dec 9, on the server: the outside answers check showed `bookLibrary` refused on a fresh read).

503. A function the helper defines a second time replaces the first: part 3's `chapter_title(book, fragment)` replaced
     the book library's `chapter_title(title)`, so every fresh read of the library failed as "Audiobookshelf isn't
     answering", hidden while the day-old copy was answered. (Part 3's is `contents_title`; `tests/koreader.py` fails if
     any function or class in helper.py is defined twice.) **E2E** for the names.

Media access and updates, natively (Dec 9, built for the worst case after the checks with SIP on were skipped). The VM
test proves the ones marked **E2E (VM)**; macOS's own questions it can't show, as the image enforces none.
504. macOS asks about the media for a program the person doesn't recognise, or for `/bin/sh`, which it refuses without
     asking. (Every program that touches the media is its LaunchAgent's own program; qbittorrent-nox has no wrapper.)
     **E2E (VM)** (the VPN test's LaunchAgent)
505. A grant for Radarr, Sonarr, Prowlarr or qbittorrent-nox is lost at its next update or build, as each grant for a
     program signed ad hoc is tied to its code. (Setup signs each with its own identity, as
     `local.media-manager.<name>`, so the grant is tied to that and to setup's certificate; their own updaters are off.)
     **E2E (VM)** (each signed after setup and after an update)
506. Signing waits for a click nobody gives: in the weekly update, or over ssh. (The identity is in a keychain of
     setup's own, unlocked with a password the login Keychain keeps, never in the login Keychain itself.) Checked in a
     clone, from a LaunchAgent with the keychain locked.
507. A password for the signing keychain reaches a command line or the log. (It goes to `security -i` on stdin; the log
     gets only how many commands ran.)
508. Sonarr, which ships with no signature, or a library inside one of them, doesn't load once signed. (Every Mach-O
     file in the folder is signed.) **E2E (VM)** (every service running after setup)
509. With their updaters off, Radarr, Sonarr and Prowlarr fall behind. (Each run of setup and a weekly LaunchAgent
     install their newest release within the major, from their own list. When the app's list answers 5xx, as when
     Servarr's update service fails, setup goes on and the weekly run tries again; `tests/native.py` checks it with a
     stand-in.) **E2E (VM)** (Radarr told it's older)
510. An update installs a download that isn't the release. (It's checked against the SHA-256 in the app's own list
     before it replaces anything.) **E2E (VM)**
511. An update that fails part way leaves no Radarr. (It downloads and signs beside the old one, which keeps running
     until the swap.)
512. macOS's questions come while setup runs by itself, with nobody watching, and wait. (Each service is given the media
     only at the end, after setup says "Choose Allow each time".) **E2E (VM)** (root folders, Jellyfin's folders and the
     book library made at the end)
513. A program refused the media, or held by an unanswered question, leaves setup reporting success. (Setup names each
     such program and the pane to turn on, and stops.) **E2E (VM)** for the helper's own check (the folder at mode 555,
     and a fifo)
514. The person picks a media folder on another disk or in Documents without knowing macOS will ask. (The question says
     so, and suggests the Mac's own disk; it doesn't refuse their choice.)
515. The helper's `media` answer changes something. (Every probe is a read-only listing.) **E2E (VM)** (ok, refused with
     the folder at mode 000, no answer with Radarr stopped)
516. The VPN's daemon, running as root, writes qBittorrent's settings through a path the person can change. (It writes
     them as the owner of setup's state folder, with none of root's groups, through a temporary file and a rename.)
517. The daemon resets the saved bind while qBittorrent runs, and qBittorrent overwrites it at its next exit, or resets
     it over and over. (Only while no qbittorrent-nox runs, once each time it stops.) **E2E (VM)**
518. A grant for the helper or Audiobookshelf is lost at each `brew upgrade` of Python or node@22, which are signed ad
     hoc. (They run on setup's own copies, signed as `local.media-manager.helper` and `.audiobookshelf`.) **E2E (VM)**
     (each LaunchAgent names its copy, signed so)
519. A signed copy of Homebrew's `bin/python3` starts Homebrew's own `Python.app`, so macOS asks about that ad hoc
     program after all. (The copy is the real interpreter inside `Python.app`, not the launcher; `venv --copies` makes a
     copy of the launcher.) **E2E (VM)** (the running process is the copy itself)
520. A copy stops starting once Homebrew's cleanup removes the versioned Cellar folder its framework or libnode came
     from. (Each copy loads them from Homebrew's `opt` folder, which follows upgrades.)
521. Homebrew upgrades Python or node and the copy keeps running the old build against the new framework. (Setup records
     the hash of the binary each copy came from; setup and the weekly update make the copy again when it changes, and
     restart its service on it.) **E2E (VM)** (told both changed, the weekly run restarts the front door and
     Audiobookshelf on new copies)
522. Setup's own checks of the media run as children of Terminal, so macOS asks about Terminal and the helper later
     finds itself refused. (The media check and the helper's `--media` answer at the end run as one-off LaunchAgents on
     the helper's copy, as the front door runs it.) **E2E (VM)** (both run, and their LaunchAgents are gone after)
523. Running `install-frontdoor.sh` again from `install-helper.sh`, which passes no Python, moves the front door back to
     Homebrew's Python. (It keeps the Python of a front door installed before, from its LaunchAgent.)

Bazarr, natively (Dec 9).
524. Bazarr runs through `bazarr.py`, which starts Homebrew's own `Python.app` for main.py, so macOS asks about Python
     and loses the grant at Python's next upgrade. (Its LaunchAgent runs main.py on the venv's signed copy, `bazarr`.)
     **E2E (VM)** (the running process is the copy)
525. Without its launcher, Bazarr stays down after Restart or Shutdown on its web page, or a setting that restarts it.
     (KeepAlive starts it again after any exit.) **E2E (VM)** (Restart through its API; Shutdown in the scratch VM)
526. Bazarr updates itself, replacing files setup pinned, and its packages with them. (`--no-update` and `auto_update:
     false`; setup and the weekly run move it within 1.6, checked against GitHub's SHA-256.) **E2E (VM)** (told it's
     older, the weekly run installs the newest 1.6)
527. A Bazarr release asks for other packages, and the weekly run installs whatever PyPI has then. (Its five packages
     are wheels pinned by SHA-256, and a release whose `requirements.txt` differs from the one setup knows is not
     installed.)
528. Bazarr listens on every address, its default. (127.0.0.1.) **E2E (VM)**
529. Bazarr counts a picture subtitle track as having English, so a film whose only English is PGS never gets a text
     one. (PGS and VobSub tracks are ignored.) **E2E (VM)** (its settings)
530. Bazarr doesn't hear of a new import until its next hourly sync. (It follows Radarr and Sonarr over SignalR.) **E2E
     (VM)** (a movie given to Radarr reaches Bazarr without a sync)
531. Settings files holding the services' keys are readable by the Mac's other users: Bazarr, Radarr, Sonarr, Prowlarr
     and Seerr write theirs at 644. (`~/media-server/data` is mode 700.) **E2E (VM)**
532. Setup stops between writing Bazarr's settings and saving its key, and every later run uses another key Bazarr
     refuses. (The key goes into settings.json first.)
533. An update swaps a program while launchd is still letting the old one go: the new one's bootstrap fails and the
     service stays down, or the old one, still quitting, answers the readiness check. (Before the swap, setup waits
     until launchd has let the service go and its program has quit.) **E2E (VM)** (the weekly update of Radarr and
     Bazarr; found when both stayed down on macOS 15)

The Docker install on Linux (Dec 9, step 6 part 1: `server/compose.yml`, `server/Dockerfile`, `docker_main()`).
`tests/vm.py docker` proves the ones marked **E2E (VM)**.
534. A container runs as root and leaves files in the person's folders they can't change or remove, or Docker makes a
     missing folder it's given as root. (Each runs as the person, by `PUID`/`PGID` or `user:`, and setup makes each
     folder first.) **E2E (VM)** (every file is the person's)
535. A service listens on every address, or Docker publishes its port past the firewall (published ports go around ufw).
     (The host's network, each service bound as on a Mac, nothing published.) **E2E (VM)** (only Jellyfin,
     Audiobookshelf and ssh listen beyond the loopback)
536. Running setup again makes the services' containers again, so each restarts for nothing. (`docker compose up`
     changes only what changed, and the server's image is built only when its tag is new.) **E2E (VM)** (found: BuildKit
     gave the image a new id on every build, even all cached)
537. A variable in setup's own environment (`TZ`, `DATA`) wins over the same one in `.env` and changes the stack.
     (`docker compose` runs in a container of the server's image, given only `HOME`.)
538. A container of another stack with one of setup's names, or another program on a port setup needs, is taken over.
     (Setup stops and names it.)
539. A run stops after `.env` or Bazarr's settings hold a key and before settings.json does, and the next run makes new
     keys Bazarr doesn't have. (Every key is saved first.) (found in the trial VM: Bazarr's live feed was refused)
540. After a restart nothing comes back until someone logs in. (Docker starts at boot and restarts each container.)
     **E2E (VM)**
541. On Linux the helper looks for Jellyfin's Mac app, or asks Jellyfin to list a path it doesn't see. (Where Jellyfin
     is a container, its row comes from Docker and the media check asks for `/data`; the live stack is unchanged.) **E2E
     (VM)** (found: Jellyfin was refused the host's path)
542. The password is lost, as Linux has no Keychain. (`~/media-server/password`, mode 600.) **E2E (VM)**
543. Docker or Tailscale is missing, or the person can't use Docker, and setup fails somewhere obscure. (`setup.sh`
     checks each and names where its install is.)
544. The password reaches setup's log or a container's. **E2E (VM)**

The Docker install's downloads (Dec 9, step 6 part 2, written before the code: Gluetun, qBittorrent in its network,
`port-sync`). `tests/vm.py docker CONFIG` proves the ones marked **E2E (VM)**.
545. The WireGuard private key reaches a log, `.env`, `gluetun.env`, a command line or `docker inspect`. (Only the key,
     in a file of its own at mode 600, given to Gluetun as a compose secret.) **E2E (VM)**
546. qBittorrent's Web UI answers without a login from outside Gluetun's network: the host on its published port, a
     container in the host's network, or a request under another name. (Its bypass covers only its own loopback; it
     answers only to 127.0.0.1 and localhost; published on 127.0.0.1 only.) **E2E (VM)** (each refusal is qBittorrent's
     own, beside the same call with a login answering, and the preference unchanged)
547. qBittorrent's traffic leaves outside the tunnel, or before it's up. (It shares Gluetun's network, whose firewall
     lets out only the tunnel, and is bound to `tun0`.) **E2E (VM)** (tcpdump on Gluetun's bridge through a Reconnect:
     only WireGuard to Proton's servers, and ICMP errors to the same server for packets still arriving at the old
     tunnel's port)
548. Gluetun restarts (Reconnect's `docker restart gluetun`, or a crash) and leaves qBittorrent in its old network,
     which has only a loopback: nothing downloads while the helper, reading saved preferences, says all is well.
     (`port-sync` compares their network namespaces and restarts qBittorrent, which joins Gluetun's network as it is
     now.) **E2E (VM)** (found in the trial VM: a container restarted alone gets a new namespace and its dependents keep
     the old one) Not handled: a Gluetun made again alone, outside compose (`docker rm` and `docker run` by hand),
     leaves qBittorrent naming a container that's gone, and a restart doesn't repair that; the helper's and setup's
     compose make the three together.
549. qBittorrent listens on a port other than the one the VPN forwards, so no peer reaches it. (`port-sync` sets it
     whenever they differ, never into a stale network.) **E2E (VM)**
550. Running setup again puts the VPN back on the config's country after one was chosen in the apps, and makes its
     containers again. (`gluetun.env` is written only when missing or when a new config is given.) **E2E (VM)**
551. A config that isn't Proton VPN's, or has no port forwarding, leaves setup waiting or failing with Docker's own
     words. (It names the config's server in Gluetun's list of Proton servers first, and a VPN that doesn't connect
     stops setup with its own sentence, the other services already running.)
552. Radarr and Sonarr can't reach qBittorrent, or reach it without the password. (127.0.0.1:8080 with the password.)
     **E2E (VM)**
553. The helper's VPN view, Reconnect and country change don't work on this install. **E2E (VM)** (each through the
     helper, the namespaces compared after; found in the trial VM: the helper's `docker inspect` template fails for a
     container without a healthcheck, so qBittorrent has one)
554. Gluetun writes files as root in the person's folders. (No folder of theirs is given to it.) **E2E (VM)**
555. The VPN never gets a forwarded port (a Proton server can refuse one when the next gives it), and nothing downloads
     until someone presses Reconnect; or a config that never gets one restarts Gluetun every two minutes forever.
     (`port-sync` restarts Gluetun after 2 minutes, then waits 4, 8 and at most 30, and writes each step where the
     helper shows the VPN's changes, under the helper's lock.) **E2E (VM)**
556. A new install stops after its keys are made, and the run that follows gives a service a key another one doesn't
     have. (Every key is saved to settings.json before `.env` or Bazarr's settings hold it.) **E2E (VM)** (killed at the
     first step it shows after the keys)
557. The server's container loses tailscaled's socket when tailscaled restarts, as it makes its socket's folder again.
     (The host's `/run` is mounted, and `/run/tailscale` links into it.) **E2E (VM)** (with Tailscale's own packages,
     signed out; found in the trial VM)
558. Running setup again makes the VPN's containers again after the apps changed its country, as the helper's compose,
     another version than the computer's, reckons their settings differently. (setup runs compose from the server's
     image too, so one version makes every change, and the computer needs none.) **E2E (VM)** (found by the first full
     run: Ubuntu's compose 2.40 and the image's 5.8 gave every service a different hash; the test's Ubuntu has no
     compose)
559. Setup updated with a new image tag fails on a computer without buildx, or takes minutes, as Docker's older builder
     sends the whole stack folder: the services' data, and any file there the person can't read. (The Dockerfile goes to
     `docker build` on stdin, with no folder.) **E2E (VM)** (the rerun finds no image by its tag and a file only root
     can read in the stack folder)
560. Docker removes its older builder, and setup can't build the server's image on a computer without buildx. (Setup
     builds with buildx where `docker buildx version` works; without it, `setup.sh` says buildx isn't installed and how
     to get it. The VM's `docker.io` has none, so the test takes the older builder; then it swaps in Docker's own
     packages, whose buildx plugin builds the image again from stdin, with no notice.) **E2E (VM)**

Goodreads for Discover's books, and its reviews (Dec 9, written before the code: the Goodreads sweep's Discover pass,
`goodreads.json`'s `ids`, `goodreads-reviews.json` and `goodreadsReviews` in the helper; each app's Reviews sheet with
Hardcover | Goodreads). `tests/hardcover.py` proves the ones marked **E2E** against its fake Hardcover and fake
Goodreads.
561. The sweep reads Goodreads for books without end, or Discover's before the library's. (The library's books first,
     then the featured books, Trending and Next in Your Series as Discover last showed them, then the top lists, at most
     300 books in all.) **E2E**
562. Each Discover book's Goodreads id costs a Hardcover call, or is asked again at every Discover open. (The ids not
     known are asked together, 100 a call, one query a call, and kept a week; when Hardcover doesn't answer they're
     asked again after 6 hours.) **E2E**
563. Goodreads answers every read with a 503 or not at all, and the sweep sends hundreds of refused requests 3 seconds
     apart, and starts again at the next Discover open. (Three failed reads in a row hold every read for 6 hours.)
     **E2E**
564. The Discover pass holds the library sweep's lock for its 15 minutes, and a new library book's Hardcover match and
     Next in Your Series wait behind it; or a library that can't be read leaves Discover's books unread. (The Goodreads
     sweep takes a lock of its own after the library's is let go.) **E2E**
565. A screen waits on Goodreads: Discover, a book's page or the Reviews sheet. (`bookBrowse` only starts the sweep;
     `goodreadsReviews` answers from what is kept and reads nothing.) **E2E**
566. Reviews cost a request of their own per book. (They come from the page read for the score.) **E2E**
567. A review read from the page is wrong: another's name on it, 0 stars shown as a rating, the date from a time taken
     as seconds, markup shown as text or paragraphs run together, a spoiler marked inline shown open. (The name is the
     review's own `creator`'s; 0 stars is none; Goodreads' times are milliseconds; tags are taken out and `<br>` breaks
     lines; a review with a spoiler inside is folded whole.) **E2E**
568. Made-up or broken page data is kept: a review without text or a reviewer, 7 stars, likes as text, a review list
     that isn't one, a name of a thousand characters. (Each field is checked; a review without text or a name is left
     out; a name is cut at 60 characters and the text at 2,000.) **E2E**
569. A page whose review list can't be found (Goodreads changed its page) throws away the reviews kept. (Only a page
     with its review list replaces them; an empty list keeps none.) **E2E**
570. The reviews file grows without end, or a book's row offers reviews the file no longer has. (Ten a book, for the 300
     books read last; a book dropped from it loses its `kept` count in `goodreads.json` at once.) **E2E**
571. A real Goodreads page, review or username is committed, in a test or a picture. (The fake's pages and the
     stand-in's reviews are made up.)
572. The sheet shows a source with no reviews, or a picker with one choice. (A source shows when it has reviews; the
     picker only when both have.)
573. Goodreads' row opens an empty sheet for a book whose reviews aren't kept. (It opens the sheet only when
     `ratings.goodreads.kept` says some are; otherwise Goodreads' page, as before.)
574. An older helper, or a remembered offline reply, has no `id` or `kept` and the page fails to show. (Both are
     optional; without them the row is as before.)
575. The sweep reads Goodreads faster than a minute apart, or a page opened meanwhile waits on the sweep's minute. (The
     sweep waits its minute holding no lock and looks again after, so an opened page is read 3 seconds after the last
     read and the sweep's next a minute after that.) **E2E**
576. A block an older helper kept for a 503 holds every read a whole day. (A kept block from a 503 lapses after 6 hours,
     as a failed read does now; any other block still holds a day.) **E2E**
577. A review cut at six lines spends one of them on the empty line between paragraphs. (Cut, its paragraphs follow on
     the next line; More shows them apart.)

Found after installing PR 32 (Dec 9, on the server: 17 Goodreads pages read 3 to 9 s apart within minutes of the
install).

578. The Books screen's read-ahead (`screen`, which reads every library book's page ahead) counts each page as opened,
     so every library book's Goodreads page is read 3 s apart instead of at the sweep's minute, and a challenge then
     holds reads for a day. (Pages `screen` reads ahead start no Goodreads read, nor does the Hardcover match they start
     (`--hardcover <id> ahead`); the sweep reads them. A page opened still reads at once.) **E2E**
579. Goodreads is read only once Books' Discover is opened (the sweep was started by `bookBrowse` alone), so a book page
     opened first finds nothing kept. (The 10-minute read-ahead, helper.py --warm, asks `bookBrowse` too, which starts
     the Hardcover matches and the sweep when any is due: Goodreads is read ahead, a minute apart, before anything is
     opened.) **E2E**

Found checking KOReader sync live (Dec 10): the app was renamed Prism, but its places still went to the sync server
as "Media Manager".

580. KOReader on the Kindle offers a place "from device Media Manager", the app's name before it was Prism. (Places are
     saved as device "Prism"; the device id is made as before, so a device's earlier places stay its own, and a place
     saved as "Media Manager" is still named by the device that saved it, else "Prism".) **E2E**

Setup from Prism's setup window (Dec 10, written with the code: `setup.sh --answers`, `server/as-root.sh`, setup's
progress file and `helper.py --media SECONDS PROGRAM`). `tests/vm.py setup` and `tests/vm.py app` prove the ones marked
**E2E (VM)**; the clone's authorizationdb stands in for the person at the password dialog, and its image enforces none
of macOS's Files & Folders questions.

581. The password reaches setup.log, which the app's Show Details shows, or the progress file. (From the setup window
     setup never says it: the end names the Keychain, and the app shows it from there. No pairing code is made either.)
     **E2E (VM)** (setup.log checked)
582. Root runs a file that the person, or any program running as them, changed after the app copied it. (Root copies
     as-root.sh, install-vpn.sh and vpn.py into a folder only root can change and runs them only once each matches the
     hash the app was built with; a list that doesn't name all three, or a mismatch, runs nothing and stops setup. Not
     handled: Homebrew. The Tailscale part runs the person's `brew services start tailscale` and `tailscale` as root,
     and the service runs from `/opt/homebrew`, which the person can change.)
     **E2E (VM)** (as-root.sh changed: nothing ran as root)
583. Root's folder is made in the person's own temporary folder, which `do shell script` passes on as TMPDIR, so they
     could swap the folder between the check and the run. (mktemp makes it in /tmp, where nobody else can rename it.)
584. as-root.sh, running as root, appends its events through a link put where the progress file was. (It appends them as
     the person, with `sudo -u`, so the file stays theirs.)
585. Homebrew's .pkg isn't the one Homebrew signed. (`pkgutil --check-signature` must say a Developer ID issued by
     Apple, with Homebrew's team ID, pinned, on the first certificate; otherwise nothing is installed.) Checked against
     a real download in a clone; the VM test's image already has Homebrew, so the install itself isn't run there.
586. The password dialog comes every time, or for nothing. (setup.sh shows it only when a part is needed, and names what
     for: the command line tools, Homebrew, Tailscale's service or a waiting VPN file.) **E2E (VM)** (for Tailscale,
     then none on Carry On)
587. Cancel in the dialog leaves setup waiting, or says nothing the app can show. (Don't Allow in Prism's dialog, or
     osascript's cancel with no app, stops setup with "Setup needs your Mac’s password to go on." as the password row's
     error.) **E2E (VM)** (macOS 27, Don't Allow)
588. Stop leaves a child running, such as Tailscale's sign-in, or reads as a failure. (SIGINT to setup.py gives a
     stopped event for the step and the run; the sign-in's `tailscale up` is ended, and each other command dies with
     setup's wait for it.) **E2E (VM)**
589. The weekly update writes into the progress file, so the app shows a finished setup as failed. (`setup.py --update`
     writes no events.)
590. Carry On after the tunnel took the VPN file stops on the file setup deleted, or turns downloads off. (A waiting
     file that's gone while the tunnel has its own copy counts as the one given before.)
591. Progress goes backwards, as checks run in setup.sh and again in setup.py. (A step once done stays done, and a
     skipped one leaves the total, unless an earlier run finished it: see 613.) **E2E (VM)**
592. A row waits forever because nothing wrote its end. (Whoever decides a row writes it done or skipped: setup.sh the
     parts the root step leaves out, setup.py the rest.) **E2E (VM)** (every row, in each mode's order)
593. A port another program holds, or a Jellyfin setup didn't install, shows up only after the password dialog.
     (setup.sh checks the fixed ports and Jellyfin.app before it, skipping each port of a service setup.json says setup
     installed.)
594. Setup itself touches the media folder from the setup window, so macOS asks about python3 too. (The app makes the
     four folders; setup works out the Files & Folders pane from the path and the mount table alone.)
595. Setup says macOS is asking about one program while macOS asks about another. (`helper.py --media 120 PROGRAM`
     probes one program at a time, with that program's allow event before.) **E2E (VM)** (each program's events, and one
     program's answer naming only it)
596. The root step leaves root's files in the person's Homebrew cache and breaks their next brew. (`brew services` runs
     with root's own HOME and the person's cache, as Homebrew asks for root services; the person's next brew rewrites
     what root left there. Checked in a clone.)
597. The sign-in runs as root and leaves Tailscale needing root for `serve`. (Root makes the person tailscaled's
     operator before any sign-in, and `tailscale up` runs as them.) **E2E (VM)** (in both modes, with `tests/vm.py
     tailscale` for Terminal: operator set, link shown, nothing signed in)
598. The answers file or the app's copy of the VPN file can be read by other people on the Mac. (Both are written at
     mode 600 in the state folder; setup deletes the VPN copy once the tunnel has its own.)
599. Starting again fails because the job just booted out is still going away. (The app bootstraps up to five times, a
     second apart, and says so if macOS still doesn't start it.)
600. Setup ends without an end event (killed, or setup.sh stopping outside its own stop()), and the window shows it
     going forever, as the job stays loaded after its run. (Only a job launchd says is running counts; otherwise the
     run's pid must still be setup.)
601. The Terminal window is closed mid-run. (No end event and the run's process gone: the window says setup stopped
     before it finished, and to run the command again.)
602. The Mac restarts mid-run. (The job isn't loaded again at login: at launch the window opens with "Setup stopped when
     this Mac restarted" and Carry On.)
603. Stop signals another process that has setup.py's old pid, or the root step's. (Stop is off until setup.py's own run
     event, and sends SIGINT only once that pid's command line is setup.py's.)
604. An update to the app mid-run changes setup's files under it. (Each start copies the app's own setup to
     ~/media-server/source, and the hashes root checks come from the same bundle.)
605. Once setup is done, the window still treats this Mac as one that has to connect to a server. (At ready the app
     works out the helper's route again and reads everything from this Mac.)

Connect's answers, from the QA2 tap-through (Dec 11): the front door and the helper.
606. A removed device is told the server removed it, or "your server", when another device did. (The helper keeps each
     removed key's hash with the device that removed it for 30 days: the calling device the front door names, by
     MEDIA_MANAGER_DEVICE, the kept helper's `device` or `device=<id>` over its ssh key, else the server itself. The
     401 carries it as `by`; a key never seen gets none.) **E2E** (`tests/frontdoor.py`: a Mac removes a phone, the
     server removes a Mac, a stranger's key; the stand-in the same)
607. A denied device is told the server didn't allow it. (The deny keeps who answered, and `/join/<id>` says it as
     `by`.) **E2E** (`tests/frontdoor.py`: denied on a phone, on the server, over the front door's ssh key, on the
     stand-in)
608. Naming the device over the front door's ssh key turns a Mac's call into a phone's, or lets another command through.
     (Only `caller=mac`, `device=<8 hex digits>` or both are read; anything else asks for nothing.) **E2E**
     (`tests/frontdoor.py`)
609. Requests already answered keep counting toward the five that may ask, so a sixth device is refused with nobody
     asking. (Only requests still waiting count.) **E2E** (`tests/frontdoor.py`: five denied, then another asks)

The phone's and iPad's Connect, from the QA2 tap-through (Dec 11).
610. An Allow sheet that comes up on an iPad held sideways cuts off who is asking, or one at the largest text sizes
     clips its buttons. (The form sheet is fitted to its content, which scrolls; on an iPhone the sheet is as tall as
     its content, up to the screen. The buttons stack when they don't fit side by side.) **E2E** (`tests/phone-screens.py`
     allow-sheet, held upright; sideways and at accessibility sizes checked by hand)
611. A device asking to connect while Settings is open closes Settings. (The Allow sheet comes from the top-most screen
     that shows it, Settings over the tabs; what came meanwhile shows once Settings closes.) Checked by hand.
612. A server from before joining is a dead end: "Unknown address." with only Try Again. (A 404 on /hello or /join, or a
     hello with no version, says it runs an older Prism, with Use a Code Instead, which starts with its address.)
     Checked by hand against the old front door.
613. Waiting for Allow says nothing while the server is gone, then blames the request. (After two failed polls in a row
     it says the server isn't answering; still failing when the request runs out, it says the server stopped answering.)
     Checked by hand.
614. Disconnect with the server away says the server stops listing the device. (The question says it keeps listing it;
     after Disconnect, Connect says the server wasn't told.) Checked by hand.
615. Enter Address refuses a home network address or a typo with no reason. (Connect stays on; pressed, the footer says
     what it takes.) Checked by hand.

The setup window's password step, from the QA2 tap-through (Dec 11).
616. macOS's password dialog names osascript, a program the person never opened. (From the setup window Prism asks
     itself: the job carries MEDIA_MANAGER_APP, setup.sh's password event names the parts and Prism's pid, Prism runs
     the root step and writes its status and output to state/setup-root-reply. With no app, setup.sh asks through
     osascript.) **E2E (VM)** (macOS 27: the dialog names Prism; `qa2/fixes/setupwin/root-step-osascript.py` for the
     osascript branch)
617. Prism quits while setup waits for its answer, so setup waits forever. (setup.sh checks Prism's pid each second and
     stops with "Prism quit while setup waited for your Mac’s password. Choose Try Again.")
618. Another program writes a password event, so Prism runs something else as root. (Prism acts only on an event that
     names its own pid, takes only the parts it knows, and builds the command from its own copy and the hashes it was
     built with, so the most a forged event can do is ask for the same root step.)

The menu bar item, from the QA2 tap-through (Dec 11).
619. The menu bar item's Allow submenu closes by itself while the person reads it, and a slower click lands on whatever
     is underneath. (While a menu is open, for two minutes at most, the store reads nothing and Home's picture doesn't
     turn: either redrew the menu and closed the submenu.) **Manual** (a VM with Home on show: the submenu stays open
     90 s and Allow goes through; `qa2/fixes/mac/NOTES.md`)

Setup's run, from the QA2 tap-through (Dec 11).
620. An older setup (the public one line, or an older Prism) run over a server a newer one installed puts its older
     helper and front door back, and the apps silently lose what the newer ones offered. (helper.py and frontdoor.py
     each have a `RELEASE` line, raised with every change to the file. Setup keeps both installed files when either's
     is higher than its own copy's, says so in one sentence and goes on; equal ones are copied again, and a file without
     the line counts as 0, so a change that forgets to raise it only loses this check.) Checked by hand in a VM, both
     ways.
621. A mistyped VPN path, or a config dragged from Finder whose name has a space, ends the run and calls the file "not a
     WireGuard config". (In Terminal, setup names the full path, says whether there's no file there or it has no
     `[Interface]` section, and asks again; a dragged path's backslashes and quotes are read as the path. The answers
     file from Prism still stops setup.) Checked by hand in a VM.
622. The notice about a media folder macOS asks about comes after it's chosen, with no way to take its advice. (It
     comes before setup makes any folder there, with "Use it anyway? [Y/n]"; no asks again. A folder given on an
     earlier run isn't asked about again.) Checked by hand in a VM.
623. A run that carries on after one stopped once the VPN's tunnel was installed forgets the config, and turns
     downloads off while the tunnel stays up. (A tunnel from an earlier run, or Gluetun's key on Linux, counts as the
     config given before: the question offers to keep it, and Return keeps downloads on.) Checked by hand in a VM.
624. The password "shown once" is never seen: the run that made it stopped (at Tailscale's sign-in, a registry
     refusal), or it scrolled off a 24-line terminal. (setup.json keeps `password shown` false until the end of a run
     that finishes shows it; the end prints the pairing code first and the password and what's left to do last.)
     **E2E (VM)** (password shown and checked), and by hand at 80x24.
625. A registry refusing a pull for a moment ends the run with only "docker failed … once it's fixed". (`compose up`
     is tried three times, 15 seconds apart, saying so; a command that still fails shows the last five lines of what
     it said, then where the rest is.) Checked by hand in a VM, with a stand-in docker that fails its first
     `compose up`, and one that always does.
626. A failure on Linux is put on the questions in the progress file. (The Docker install writes each step's events, as
     a Mac's does.) Checked by hand in a VM.
627. Carry On sends the progress bar back to 0%, though the tools, Homebrew and the VPN are done. (Steps an earlier
     stopped or failed run finished count as done, kept in setup.json, until a run ends done. Steps that run skipped
     leave the total again only once this run skips them, a few seconds in.) Checked by hand in a VM.
628. Homebrew's Python install shows nothing for half a minute. (setup.sh writes a `python` step around it, and says it
     in Terminal. Prism's Homebrew row counts that step once it has an event, since it comes after the root step: until
     then the row is done, not spinning, and a run stopped there doesn't pause it.) The window is checked in
     `tests/setup-screens.py` (`b2-root-step`, `b2-root-step-stopped`, `b2-python`); the install itself is not: the VMs
     at hand already had Python.
629. macOS lists services under Login Items with names a newcomer can't place, such as "node" or "python3", and nobody
     says why the notices come. (Seerr runs on a signed copy named seerr, as Audiobookshelf's and the helper's run on
     theirs; the terminal says macOS lists each service as it starts. Two still show as python3: the weekly update,
     which stays on Homebrew's python3 because it remakes the copies a Homebrew upgrade can break, and the VPN's
     daemon, on macOS's own.) Checked by hand in a VM (`sfltool dumpbtm`).
630. Setup never says whether downloads work. (With downloads on, the end says the VPN is up and the port it forwards
     to qBittorrent, or that it forwards none, or why it's down.) Checked by hand in a VM.
631. At a boot with automatic login, qBittorrent starts before the VPN's daemon has made its first check (its Python
     takes about 10 seconds to start), so it runs on the bind it saved until the daemon's next check: the Mac's own
     connection, or a utun macOS now gives another program. (Found by the setup test's restart on December 12: its
     packets left on en0. qBittorrent's LaunchAgent starts it only once `/var/run/wireguard` is there, which
     wireguard-go makes when the daemon starts the tunnel, after its first check has set the saved bind to nowhere;
     the daemon starts no tunnel until that has worked, and tries again every 30 seconds; macOS empties `/var/run`
     at each boot. Another WireGuard program that makes that folder first would start it
     early, back to the daemon's next check.) **E2E (VM)** (the LaunchAgent loaded before the daemon, with the daemon
     stopped and the folder gone, waits, and sends nothing outside the tunnel; and the setup test's restart)

Downloads that go on from where they were cut off (Dec 12, 2026; `tests/resume.py` checks the front door on its own,
`tests/offline.py mac` and `tests/phone-downloads.py` the apps through the stand-in)
632. A download cut off part way (the network dropped, the app was closed or quit, the front door restarted) starts
     again from nothing. (The front door keeps what it makes in saves/ and answers `Range: bytes=N-` with the ETag it
     gave in If-Range with a 206 from there; the Mac keeps the part and its tag, the phone iOS's resume data.) **E2E**
     (the front door stopped part way, on the Mac and the iPhone; the Mac app quit; the iPhone app closed)
633. A download cut off is kept as if whole. (Apple's downloads take a connection closed between two whole chunks as
     the end of the file: each chunk's closing CRLF goes out with the next, so a cut lands inside a chunk, which they
     take as cut off.) **E2E** (`tests/resume.py`, a front door killed mid-way)
634. A download made again after its making died is joined onto bytes from another making. (The spooler started again
     compares what it makes with what is kept, byte for byte; at a difference the tag changes, and a device asking with
     the old one gets the whole file again, a 200.) **E2E** (`tests/resume.py`)
635. Downloads kept on the server fill its disk. (One goes when its device says it's done with it (DELETE) or starts
     another, or after 48 hours nobody asked for it; whole ones nobody is reading go while less than 50 GB is free.
     The room is checked each gigabyte a download writes, so it can go about a gigabyte under for each device
     downloading, and a download under a gigabyte is never checked.)
     **E2E** for DELETE and another title (`tests/resume.py`); the 48 hours and the room are not tested.

Track numbers with a file beside the movie (found when a 1440p download sent nothing for a minute, Dec 12)
636. ffmpeg is given Jellyfin's track numbers, which count a subtitle file beside the movie first. A smaller copy then
     reads two sound tracks and no picture, and sends nothing until it has read the whole file, so the app gives up
     after a minute and says the server is not answering; an away stream gets no picture. (The helper maps each track by
     its place among the file's own, `file_track`, as a download's subtitle numbers already did.) tests/away.py checks
     the away stream's numbers. A smaller copy was checked on the server against a 4K HDR10 movie with a subtitle file
     beside it: its first bytes came in a second, HEVC 2560x1384 with the main sound, Dec 12.

Downloads in Finder over a cable (iPhone and iPad, Dec 18)
637. A download shown in Finder takes its room twice: a copy, or a file left behind once the download is removed in the
     app or its file is replaced by packing its subtitles. (Each is a hard link to the download's own file; Remove,
     packing and each opening of the app bring the folder in line, and an old link goes.) **E2E** for the link
     (`tests/phone-downloads.py`); replaced and removed in `tests/finder-files.swift`.
638. A download deleted in Finder is put back the next time the app opens, so its room never comes back; or one the
     person only renamed is taken off the phone. (What was put there is kept, with each file's number on disk: gone
     from the folder, its download is removed as Remove does, except one playing; renamed, it keeps its new name.)
     **E2E** for deleting (`tests/phone-downloads.py`); renaming in `tests/finder-files.swift`.
639. The app's own files (its index, half-finished downloads, ebooks) show in Finder, or a file the person drops in is
     changed or removed. (Only the Documents folder shows, which holds the links alone; a file there the app didn't
     put there is left as it is.) **E2E** (`tests/phone-downloads.py`, `tests/finder-files.swift`)

Downloads in the device's backups (iPhone and iPad, Dec 18)
640. Downloads go into the iPhone's iCloud or computer backup, many gigabytes the server can send again: a file written
     anew (packing writes one) without the mark, or a download's file shown in Finder from Documents, which is backed
     up. (The Downloaded folder, each download, each of its files and each kept ebook's folder are marked
     isExcludedFromBackup each time the app opens and as each comes; a file in Finder is the download's own, mark and
     all.) **E2E** (`tests/phone-downloads.py` reads the mark on every file; `tests/finder-files.swift`)
641. A download is taken for deleted in Finder when it wasn't: the record of what Finder shows is lost, or a move to a
     new device gives every file a new number and leaves copies where the links were, or another file gets the number
     a download's file had. (One is said to be deleted only when nothing in the folder is its file, was its file (same
     number and the size it had) or has its name; a copy of the same size where its link was is linked again; a file of
     the person's own in its place is left, and the download shown under another name.) `tests/finder-files.swift`

The list of downloads (Dec 18, from a review of 9d442fd)
642. The list of downloads is there and can't be read (a later build kept it another way, it was cut short, or the phone
     hasn't been unlocked since it started), so the app takes it for empty, deletes every download as a folder nothing
     knows, and keeps an empty list over it. (A list that can't be read is left as it is, with everything in the
     folder: nothing is kept over it, nothing downloads or finishes, and the app says so once each time it runs and
     when a download is asked for. The phone reads it again each time it opens.) **E2E** (`tests/offline.py mac`, `tests/phone-downloads.py`; the phone reading it again once it
     can is not checked)
643. A finished download the list lost (the app quit between moving it into place and keeping the list) is deleted at
     the next launch as a folder nothing knows. (Only what the app names as unfinished goes at launch, and only when
     nothing waits for it: a Mac's partial- folders, a phone's resume- files and arrived- folders without their note.
     A folder the list doesn't name stays.) **E2E** (the same)
644. The folder Finder shows can't be listed when the app opens, so no download's file is found in it, and each one
     whose name isn't there is taken for deleted in Finder and comes off the phone. (A folder that can't be listed is
     left as it is, with the record: nothing is linked, removed or taken for deleted.) `tests/finder-files.swift`

Connect and the ping on a Mac (Dec 18, from the same review)
645. A Mac that connected with Connect loses its key (its Keychain item is gone, or never saved) and, having reached
     the server before, opens offline for ever: Connect showed only on a Mac that had never reached a server, and a Mac
     has no Disconnect. A new Mac with no network never shows Connect either, as its first ping is never sent. (A Mac
     with no key and no helper to run shows Connect at once: nothing could answer it.) Not checked by a script: the
     stand-in always gives the app a helper to run.
646. A download waiting for the server on a Mac with no window on show never goes on: the ping that finds the server
     back was only sent with a window on show, or when the network changed. (While a download waits, the ping goes
     every 15 seconds, window or not.) Checked once by printing each turn of the loop with the window off the screen;
     no script, as a Mac whose network changes often pings anyway.

Device lists, Allow and addresses (Dec 18, from the same review)
647. phones.json or joining.json is there and can't be read (cut short, or not JSON), so the helper takes it for empty
     and, at the next pairing try or request to connect, saves an empty one over every device's key. (Only a file that
     isn't there yet is empty; one that can't be read is left as it is, and the request refused.) **E2E**
     (`tests/frontdoor.py`)
648. A device asking to connect is allowed from a locked phone or Mac by whoever picks it up: Allow on the notification
     ran without unlocking. (Allow needs the device unlocked; Don't Allow doesn't.) To check by hand on a locked device.
649. A pairing link or a typed address names a host that only starts like a tailnet address (100.64.0.1.example.com),
     and the phone takes it for one and sends plain http, with the pairing code, outside the tailnet. (A tailnet
     address is four numbers and nothing else.) Checked once by running the function on a list of hosts, before and
     after.
650. A download arrived on the phone with the app closed, and at the next launch its note can't be read (a later build
     kept it another way), so the whole download is deleted as one that never finished. (Only an arrived- folder with
     no note never finished; one whose note is there stays as it is. The note is written whole or not at all. Nothing
     shows the download, and it takes its room, until a build reads the note.) **E2E** (`tests/phone-downloads.py`)

The rest of the review of 9d442fd (Dec 19, 2026)
651. A download watched or listened to out of reach is removed (Remove Watched set to Right Away, Remove Download,
     Remove All) before the server has had where the person got to, and the place goes with it: the one send fails and
     nothing is left to send. (A download removed with a place the server hasn't had is kept without its file, in
     `owed.json` on the Mac and in the index on the phone, and its place goes with the others whenever the server
     answers again; it leaves once the server has answered for it.) **E2E** (`tests/offline.py mac`,
     `tests/phone-downloads.py`)
652. An ebook's files are kept and its contents (`contents.json`) can't be written after them, as when they took the
     last room: the book shows as downloaded and never opens, online or off, until it is removed. (The contents are
     written with the files, to one side, and the folder moved into place once: it is there whole or not at all.) By
     reading: the failure sits between two writes that are now one.
653. A device disconnects, or is removed, and connects to another server: the screens open on the first server's
     library, and offline a show's page keeps the first server's episodes for good. (The replies kept on the device go
     when its key goes. The phone sends the places it holds first, while its key still works. Downloads stay, and a
     place the next server has no title for is dropped. Not handled: an audiobook downloaded from the first server
     starts from the beginning under the second, as one removed from Audiobookshelf does, 381.) **E2E** for the Mac
     (`tests/onboarding.py`: the kept replies are gone once it is removed); the phone by reading.
654. A Mac with ssh and a key sends a change twice: the front door took it, its reply was lost or late (a 504 too), and
     the same request goes over ssh. (Left as it is. The helper refuses the repeat: 12, 63, a book already on its way,
     a delete whose plan changed, a device already removed, a country already set. So the app can say a change was
     refused that went through, and a restart that had finished runs once more.) Not checked by a script: under the
     stand-in the app never has ssh of its own (`Helper.hasSSH`).
655. Connect finds one server and it isn't the one wanted (one shared into the tailnet, or the person's own answers
     only by address): nothing on the screen takes an address. And a server too old to connect, then updated, keeps
     its warning and a Connect that can't be pressed until Prism is opened again. (Enter Address… is on the server's
     row whenever a server is found, in the Choose menu when several are; and each look at the chosen server keeps
     what it says now.) **E2E** for the button (`tests/screens.py connect`); the second by reading.
656. Connect is pressed and, before the server answers, another server becomes the chosen one (picked in Choose, or
     the first didn't answer a look): the sheet asks the second about a request it never had, and Cancel goes there
     too. (The request keeps the server it went to, and the sheet asks that one.) By reading: the gap is under a
     second.
657. Setup's Done screen shows a pairing code that has run out or been used, because a new one couldn't be had: it
     looks like a good one and the phone that scans it is refused. The first one failing leaves only a spinner. (A
     code due to be replaced goes whether or not another comes, and what the server said shows under the spinner; it
     asks again every 5 seconds. Not handled: a code made on another Mac replaces this one unseen.) **E2E**
     (`tests/setup-screens.py no-code`)
658. On Linux, qBittorrent's DHT stays off for good: port-sync turned it off for a new port and qBittorrent didn't
     take it back on in the ten seconds port-sync tried (restarting, or crashed). Later rounds find the port right
     and do nothing, and the next new port finds DHT off and leaves it. Magnets with no tracker stall. (port-sync
     remembers it turned DHT off and turns it on at the start of each round until qBittorrent takes it. Not handled:
     port-sync itself stopped in the two seconds between off and on.) By reading.
659. settings.json is there and isn't JSON (a stray comma in a part added by hand, or a write cut short), and setup,
     run as every request then says to, takes it for none: new keys for Radarr, Sonarr and Prowlarr that Seerr, Bazarr
     and Prowlarr's own entries don't have, and the file written over without what was added. (One that is there and
     can't be read stops setup and is left as it is. setup's files, this one, setup.json and the LaunchAgents among
     them, are written to one side and moved into place, so a run cut off leaves the one from before.) **E2E** for the
     stop (`tests/native.py`)
660. On Linux, the media folder's path has an apostrophe (`/media/sam/Sam's Drive`), which ends the quote in `.env`
     early: setup makes the folders, then stops at Starting the services with Docker's words. (Setup says so at the
     question and asks again.) By reading; to check by hand in the Docker VM.
661. A device asks the front door for many things at once, or holds connections open, and its threads and helpers
     have no limit. (Left without one: every request needs the owner's Tailscale login before a helper starts, so
     only the owner's own devices can. Calls over ssh go eight at a time, the ping is answered without the helper, a
     connection that sends nothing is dropped after two minutes, and an unknown `/join` ID is answered at once.)
662. A download going on while its file is still being made is answered with `Content-Range: bytes N-*/*`, and one
     asked for from exactly its end with `bytes N-(N-1)/N` and no bytes; HTTP allows neither. (Left as they are: the
     end of a file still being made isn't known, and the Mac takes a 206 only when the header starts `bytes N-`.
     Asked from its end, a Mac that has every byte but missed the last chunk finishes with nothing more sent, where a
     200 would send it all again. Only Prism's apps ask.) **E2E** for the answer from the end (`tests/resume.py`)
663. Homebrew upgrades Python while the front door and its kept helper run: the old version's files are deleted, each
     forked copy can't load `encodings.idna` on its first web request, and every call that reaches a service (Discover
     search, a title's page) gets "A service on the server did not answer". The front door can't start the helper anew
     either, as its `sys.executable` is gone. (The kept helper also watches a file of its Python and ends at the next
     call once it's gone; the front door checks every minute and ends itself, for launchd to start it on the new one.)
     **E2E** (`tests/kept-helper.py`)

What to watch next and what can play (Dec 23, 2026, from a review of 809d4a4)
664. A movie that has just finished downloading offers Play and Download, and both are refused: Jellyfin hasn't added it,
     and by itself can take half an hour to look. (The helper has Jellyfin look as soon as Radarr or Sonarr has other
     files, again every two minutes while a new movie isn't there, and says which movies are `ready`; the apps say
     Getting Ready in place of Play. After an hour it no longer calls it new.) **E2E** (`tests/watching.py`)
665. The same for a better copy that replaced one: Jellyfin still has the old file, which is gone. (Ready only once
     Jellyfin has the new file's name.) **E2E** (`tests/watching.py`)
666. Continue Watching puts a movie from last month before the show watched last night, and what nobody means to finish
     stays there for good. (Ordered by when each was last played; Mark as Watched and Remove from Continue Watching in a
     card's menu, kept on the server for every device, until it is played again.) **E2E** for the helper
     (`tests/watching.py`)
667. Radarr, Sonarr or Jellyfin stops, and the iPhone and iPad lose the whole library, or every movie its place. (Its part
     of the library stays as last read, and `errors` names it.) **E2E** (`tests/watching.py`)
668. A book's download fails and nothing says why, or can be done about it. (Shelfmark's own words, Try Again and Remove.
     Words with a path or an address in them are left out.) **E2E** for the helper (`tests/book-discover.py`)
669. A request that didn't go through leaves nothing but Close, or a second press asks twice. (Try Again under the
     reason; what Seerr took is read again before anything more can be asked for.) By reading.
670. A title in the library opens the page to ask for it, with nothing to play; or a show with some of its seasons has no
     way to ask for the rest. (Every list opens the library's own page, and a show's page has Request More Seasons.) By
     reading; `tests/screens.py`'s show-page-seasons and `tests/phone-screens.py`'s search-owned.
671. A second search while the first is still running is ignored, or the first one's answer lands on the second's words.
     (The newest search wins, in every search field.) By reading.

The page someone is on (Dec 23, 2026, from the same review)
672. A connection that drops for a second or two (Wi-Fi to cellular, a Mac just woken) puts the app Offline, and the page,
     the sheet and the search that were open are gone. (Away only once nothing has answered for four seconds.) **E2E**
     (`tests/offline.py`, stays-short-drop)
673. The server is away for a while, and the app comes back on the tab's first page, scrolled to its top. (The tabs stay
     as they were under the Offline screen.) **E2E** (`tests/offline.py`, stays-after)
674. A page opened as the connection dropped shows an error, or spins for good, once the server is back. (A read is asked
     for again after a short drop; after a long one, what a page on show was waiting for is.) By reading.
675. The same makes a request twice: a call that changes something reached the server, and only its answer was lost. (Only
     reads are asked for again.) By reading: `Helper.reads`.
676. Pages under the Offline screen still answer the keyboard: ⌘[, ⌘R or a menu command changes a page nobody sees. (The
     Mac's go through the Store, which knows it is away; the iPad's are off while it is.) By reading.

Automatic quality on the iPhone and iPad (Dec 23, 2026, from the same review)
677. The link gets worse a second time and the movie keeps stopping to load, or a movie that started low stays low, as an
     iPhone or iPad changed its stream once a play. (One rule on every device, for as long as the movie plays:
     Sources/AutomaticQuality.swift.) `tests/automatic-quality.swift`
678. On a link that comes and goes, as on a train, the picture restarts over and over. (At most every 10 seconds, and each
     step down makes the next step up wait twice as long, up to five minutes.) `tests/automatic-quality.swift`
679. A change of stream, which can now come at any time, takes away the subtitles picked in a movie, or turns
     picture-based ones that were turned off back on. (Those picked in a title are shown again on each new stream, by
     name, else by language.) By reading.
680. A paused movie starts playing by itself, as each new stream starts by playing. (Automatic leaves a paused one alone.)
     By reading.

What the review of these found (Dec 23, 2026)
681. A notification tapped away from home works on the tabs under the Offline screen: on the iPhone the sheet to ask for a
     movie that is already here comes up over it, or a page is opened that nobody sees. (It waits for the server, a minute
     at most.) By reading: `Store.follow`.
682. A tapped "needs attention" opens Downloads on the iPad without the download's page, as its sheet can't come up from a
     tab that isn't on show yet. (The page takes it once it has come on show.) By hand, in the simulator.
683. A Mac with only its menu bar item stays Offline after the server restarted, and no notification comes, as nothing asks
     whether it is back while no window is open. (Every half a minute.) By reading: `Store.keepRefreshing`.
684. The iPhone's check in the background does nothing, as the app was last open out of reach, where no call is sent. (It
     asks first whether the server is there.) By reading: `Notifier.check`.
685. A choice made, or a place left, in the seconds a connection drops never reaches the server, as the app never went
     Offline and so never came back. (Both go up again after a short drop too.) By reading: `Reach.doubt`.
686. The network goes just as a late reply comes, and the app stays on its tabs, where every call fails, with no Offline
     screen. (A call that fails with no network starts the four seconds again.) By reading: `Reach.check`.
687. A movie paused while Automatic waits for its new stream starts playing again. (It stays paused.) By reading:
     `Player.switchOnce`.

The small ones of the same review (Dec 23, 2026)
688. One title that the app can't read, as an app and a server of different ages can disagree about one, empties the whole
     library and the app says the server isn't answering. (It is left out and the rest shows; a list with nothing left, or a
     reply the app can't read at all, says that both need updating.) `tests/screens.py` movies-odd, movies-apart
689. The question before something is deleted leaves out a part the app couldn't read. (That reply is read whole or not at
     all.) By reading: `Helper.decode`.
690. The iPad's window is made narrow, or wide again, and the page that was open is gone, or its tab. (`Places` keeps both for
     the layout that takes over.) `tests/phone-screens.py`, with the words narrow: and wide:
691. Setup makes a second password, as the one it saved before Prism had its name is in the Keychain as Media Manager's.
     (Both names are looked under.) By reading: `in_keychain`, and `Setup.password` in the app.
692. A movie marked as unwatched, to watch again, is taken off the device by Remove Watched. (Marking it so clears when it was
     watched.) By reading: `Downloaded.unwatched`.
693. Top Rated opens with a new release that only its first fans have rated, or a small genre's list comes up nearly empty.
     `tests/explore.py`
694. Discover, Home or Books on the Mac catches for 50 ms as its big picture leaves the tabs, going down and coming back:
     one flag draws the window again, with every tab it keeps. (`PictureUnderToolbar` and `ToolbarOverPictures` keep it to
     themselves.) `tests/motion.py`
695. A swipe into the next chapter leaves a strip between the two pages, where the new one already stands still while its
     picture slides in over it. (It starts at the old page's edge, over paper.) By hand: a recording of the iPhone's
     simulator, frame by frame.
696. The answer to Request moves the title, the scores and the overview up a line at once, while they are being read. (They
     move over 0.3 s.) By hand, on the iPad and the Mac.
697. The front door's log says that something went wrong but not when, and a phone that hangs up fills it with a page of
     Python for each time. (Every line has its time, and a hang-up is one line.) `tests/frontdoor.py`
698. A movie that refuses to play leaves nothing behind that says why. (`play-times.log` keeps the words the app was given.)
     `tests/play-start.py`
699. The iPad's tabs down the side, in dark: the one on show is a white bar with white words on it. (It is grey there.)
     `tests/phone-screens.py`, sidebar
700. Choose a Copy at the largest text sizes cuts off what tells the copies apart: the end of each name, and its size and
     seeders. (Nothing is cut there, and the line of facts never is.) `tests/phone-screens.py`, request-copies
701. The library's one show can't be read, and takes the movies with it: nothing in the library shows. (A list that only
     ever held the one is left empty. One that loses all it had, or a reply left with nothing, still says that both need
     updating.) `tests/screens.py` movies-alone
702. The app can't read the downloads, and the server is said not to be answering, on its button and on every page. (It
     answered.) By reading: `ServerState`.
703. A download marked as unwatched, here or elsewhere, to watch again, still goes when Remove Watched comes to it. (A reply
     that has it as unwatched clears its mark, and one that comes within two minutes of marking it here and has it as watched
     is from before that.) By reading: `Downloaded.follow`.
704. A limit or the number at once is changed and the page left while another change is on its way, and it is lost, or
     the first change's answer puts the old number back. (They go one after another, also once the page has gone.) By
     hand, on the iPhone: Settings, the server, At Once, then Download Limit and Back at once.
705. A filter hides what a search in the iPhone's library is for, and the page says only that there are no results. (It says
     which filter, with Show All Movies.) By hand.
706. The iPhone's Settings goes back to its first page as the offline screen comes or goes. (The sheet hangs around the
     stack, not inside it.) By hand: open a page of Settings, stop the stand-in, start it again.
707. The iPad's tabs down the side say nothing of a download that needs the person: a badge there is words at the end of the
     row, and the tab bar's is a space. (It is how many.) `tests/phone-screens.py`, sidebar
708. A show opened from the Mac's offline page has no Back button. (The offline page hid its own for good, and with it that
     of the page over it.) `tests/offline.py`, a show's page
709. A movie that was copied into the folder by hand plays in Jellyfin and is nowhere in the apps, as Radarr never looks
     for one it wasn't asked for. (The helper adds it, as it is, with no search.) `tests/watching.py`
710. In light, the first heading under a page's picture on an iPad held sideways is black on the picture's dark foot. (The
     shade turns into the page before it. It was as large as the picture, which is larger than its place.)
     `tests/phone-screens.py`, show and movie, landscape and light
711. The server can't be reached or read, and the iPhone's Movies says that Radarr isn't answering. (It says that it
     couldn't load, and why.) `tests/phone-screens.py` movies with `MEDIA_MANAGER_FIXTURE=apart`
712. A folder holds a movie that was copied there by hand and a second one, which Jellyfin hasn't listed or shows as a
     version of the first ("Title - Another"), or a show's folder a movie; the helper adds it, and Delete, which takes the
     title's folder, takes both. (It adds only a title that has the folder to itself: a movie that is the one video there,
     and a show when each is an episode that Jellyfin has found.) `tests/watching.py`
713. Something is being deleted, and the helper adds it to Radarr again between the title going off the list and its folder
     going. (Neither starts while the other is at it.) `tests/watching.py`
714. The server turns the device away, for another Tailscale login, and the iPhone's Movies says that Radarr isn't
     answering. (Whatever isn't about Radarr is said as it is, under Couldn't Load.) By reading: `EmptyScreen(notAnswering:)`
715. A limit is typed on the iPad's page of the server and Done pressed, and nothing is sent. (The number pad there is a
     popover, and the first press outside only closes it: the keyboard's page of numbers is used instead.) By hand, on an
     iPad: Settings, the server, Download Limit, a number, Done.
716. A title was removed from Radarr with its files kept, and comes back whenever the drive was away or has moved.
     (What was taken on is noted by its folder's path, and forgotten only when that is gone while others are there, or when
     the title is deleted.) `tests/watching.py`
717. At the largest text sizes, "Request Season 2" sticks out of its button, a round button's symbol out of its circle, a
     row's sign lies over its words, and a book's counts of ratings and reviews and a download's time left are cut off.
     (The button's corners stay those of one line, a symbol keeps to its room, and the counts and the time have lines of
     their own.) `tests/phone-screens.py`, home, request-sheet, book-ratings and download-page, once the simulator's text
     is at its largest (`simctl ui`, `content_size`), and the trailer's row on a movie's page by hand
718. With the Mac in light mode, an audiobook opened in the window that last played a movie has white words on its light
     page. (A window that was told to be dark stays so until it is told to be light.) By hand: play a movie, then a book.
719. On an iPad held upright, a page's picture is dark up to its top, far above the words. (Over them it is no darker than
     the status bar needs.) `tests/phone-screens.py`, home, show, movie and request-detail, on an iPad
720. Request on a title's page turns into Requested, and the new button's words are in their place before its shape is, as
     the line under it makes room, or that line comes up over the button. (The button moves as one, and the line fades in
     once it is out of the way.) By hand, on the iPad and the Mac.
721. The round button over a movie on the iPhone and iPad stays for a second after Apple's controls have gone, or goes while
     their slider is still being dragged. By hand.
722. In larger text, the seasons to request touch the lines between them. `tests/phone-screens.py`, request-sheet, with
     the simulator's text at xxxLarge
723. A press beside a number in the iPhone's or iPad's Settings puts the cursor in front of it, and a 5 makes 51 of a 1.
     (All of it is selected, so what is typed takes its place.) By hand: Settings, the server, a sharing ratio.
724. ⌘F or the magnifier opens the Mac's search field, but letters typed then go nowhere until the field is clicked. (AppKit
     puts the keyboard in it: a FocusState doesn't reach a field in the toolbar.) By hand, on each page: ⌘F, two letters.
725. The Mac's search field has no button to clear the words just typed, or stays open and empty after Escape once its page
     has been left and come back to. (It holds the binding to the words itself, as words read through the store are not
     the latest.) By hand: search, another tab and back, Escape.
726. A click on the page leaves the Mac's empty search field open. (While it is open, it looks at every click. In full
     screen the toolbar is in a window of its own.) By hand, in a window, in full screen and with Settings in front.
727. Get the Ebook on a book's page searches for the book in Books, and no field shows what Books is searched for. (Whoever
     puts words in the search opens its field.) By hand, for a book that has only its audiobook.
728. The menu of the round button over a movie closes on a press on Quality, Audio or Subtitles instead of opening its list,
     once the button has gone with Apple's controls. (On an iPad that happens when the button is faded as a whole, so only
     its label is. A menu built again under the finger loses the press too, so it is in a view of its own, which neither a
     subtitle nor the controls change.) By hand: the round button, four seconds, Quality.
729. The round button over a movie on an iPad jumps up by the status bar's height as Apple's slider is dragged. (The bar
     goes, and the safe area with it: the button's distance is from the screen's edge.) By hand.
730. The ✕ in the Mac's search field takes the keyboard out of it, and the next words typed go nowhere. By hand.
731. The iPad's keyboard offers words over a number in Settings. By hand: Settings, the server, Download Limit.
732. At the largest text sizes, words that share a line break in the middle or are cut to a few letters: a service's name
     beside its state, a chapter's beside its time, an episode's beside its picture, and all in the iPad's server popover.
     Explore's filters lose the tops of theirs. (On an iPhone one goes under the other, the popover keeps to its size, and
     a filter is as tall as its word.) By hand, with the simulator's text at its largest.
733. The server has so much to do that Tailscale can't say within ten seconds whose device is calling, and the owner's
     phone is told that it isn't signed in to Tailscale as the owner. (Tailscale's last answer for the address counts for
     an hour. Without one the phone gets a 503, which the apps take as a server that doesn't answer. It has no words: an
     iPhone's download that is refused with words waits for its Try Again.) `tests/frontdoor.py`
734. A Hardcover token added from the apps is kept though Hardcover refuses it, or copied with "Bearer" in front, and
     Discover stays empty; it shows in a reply or a file but its own; or the kept helper goes on without it. (The server
     asks Hardcover whose it is first, keeps it in `hardcover-token.json`, and the kept helper starts again when that
     file changes.) `tests/hardcover.py`
735. A server set up for some kinds of media installs, starts or links what the others need, makes their folders, or
     shows their tabs, Discover or words in the apps; one set up again for fewer keeps the others' services running, and
     one set up before setup asked loses any. (Setup's answers name the kinds; none means all three. Setup stops the
     services the kinds left out and keeps their media, settings and programs. The helper's serverInfo says which kinds
     the server is for, refuses Discover's calls on one for neither movies nor shows, and leaves out of its lists the
     titles of a kind it isn't for, and the media selector's jobs for one.) `tests/kinds.py`; the apps by hand, with
     `MEDIA_MANAGER_STAND_IN_MEDIA`.
736. A server for books has no way to get one: Get Ebook and Get Audiobook are missing, or Shelfmark sends a book
     somewhere the book folder isn't, to a direct-download site, or to AudiobookBay, which a new server never set up; or
     it runs as python3, so macOS can't say which program asks about the media, signs in with its own password, or is
     built again at every run. (Setup builds Shelfmark from its pinned release with uv and Node, runs it on a copy of
     Python named shelfmark, gives it the one password, Prowlarr and qBittorrent, and keeps Prowlarr as the source for
     both formats in `settings.json`. In Docker it is a container in the books profile.) `tests/kinds.py`;
     `tests/vm.py kinds`.
737. On Google TV, a title whose sound the server converts (DTS or TrueHD, say) stops two seconds after Play from its
     start with "This didn't play: io unspecified", though it plays from further in. (A converted sound opens with its
     encoder's delay, before 0 with Jellyfin's -copyts; the first piece holds that time unsigned, and Media3 refuses one
     with its top bit set. The front door passes a TV's pieces of Jellyfin's on with any time below 0 made 0, and the
     server's own encodes drop the sound's frame before 0.) `tests/frontdoor.py`, `tests/away.py`; the Google TV
     emulator by hand.
738. A TV's player that reads two versions of an HDR title, as it is and as Jellyfin's SDR copy, gets one's pieces for
     the other's, and at another place in the title. (Jellyfin keeps one encoding a play session, and its list of streams
     names all its versions under one. The front door gives each version after the first a session of its own. Google
     TV keeps to one version all through: the first, or on a screen without HDR an HDR title's next, Jellyfin's SDR copy
     however its codec is named.) `tests/frontdoor.py`;
     the Google TV emulator by hand, with the preview words screen:hdr and screen:sdr.
739. A failure to play on Google TV says only the player's code ("io unspecified"), and nobody can tell why without a
     computer on the TV. (The cause underneath is in the log, whole, and under the notice.) By hand.
