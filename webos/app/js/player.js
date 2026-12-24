/*
 * What plays, as on the other TVs (the Google TV app's Player.kt): the server picks the stream (`play`), the place is
 * told back to it (`played`) every minute, on pause and at the end, Skip Intro shows over an intro or a recap, and Next
 * Episode once the credits start, counting down when Play Next Episode is on.
 *
 * The stream is HLS, which hls.js plays through the TV's own decoders (Media Source Extensions), as LG's TVs play it
 * best with fragmented MP4; a TV without them plays it itself. The remote, as LG's and Google's players have it: any key
 * brings up the controls, Left and Right skip back and on 10 seconds, OK pauses and plays, Back hides the controls and
 * then closes the player; the remote's own play, pause, stop, rewind and fast-forward keys work throughout.
 *
 * An audiobook plays in the same element, under Now Playing (books.js) rather than the controls, at the person's speed,
 * with its chapters and a sleep timer. Back leaves it playing under the tabs, and it goes on when the app is out of sight,
 * under the TV's screen saver: LG shows its screen saver over anything but a video playing full screen, so the book
 * plays in the full-screen video element. The server hears where the person is, and how long they listened.
 */
var Player = {
    COUNTDOWN: 15,
    SKIP: 10,
    el: null,
    video: null,
    hls: null,
    playback: null,
    starting: false,
    generation: 0,
    watcher: null,
    reported: 0,
    skippable: null,
    upNext: null,
    shown: false,
    hideTimer: null,
    seeking: null,
    seekTimer: null,
    previewAt: null,
    /** Where the stream starts, until the picture is there (`position`), and the native player's wait for it. */
    startAt: null,
    /** A place moved to before the picture or sound was there, taken once it is. */
    pendingSeek: null,
    onMetadata: null,
    fromStart: false,
    parts: {},
    /** What is loaded: "movie", "episode" or "book", its ID, and a book's cover as the library has it. */
    what: null,
    id: null,
    picture: null,
    /** Where a book's chapter asked it to start. */
    wantedAt: null,
    /** A book's Now Playing over the tabs; Back leaves it playing under them. */
    nowShowing: false,
    speed: 1,
    /** A sleep timer: minutes, or 'chapterEnd' for the end of the chapter playing when it was set; null when off. */
    sleep: null,
    sleepLeft: 0,
    sleepChapter: 0,
    /** Seconds heard since the server last heard where the person is, which Audiobookshelf counts as listening time. */
    listened: 0,
    ticked: 0,

    isOpen: function () { return Player.starting || !!Player.playback; },

    isBook: function () { return Player.isOpen() && Player.what === 'book'; },

    /** The book loaded, by its Audiobookshelf item, whether Now Playing shows or not. */
    bookItem: function () { return Player.isBook() ? Player.id : null; },

    /** The player or Now Playing over everything, which the remote speaks to. */
    onScreen: function () { return Player.isOpen() && (Player.what !== 'book' || Player.nowShowing); },

    isPaused: function () { return !Player.playback || Player.video.paused; },

    /** How long what plays is. */
    length: function () {
        var video = Player.video;
        if (video && isFinite(video.duration) && video.duration > 0) return video.duration;
        return Player.playback ? Player.playback.duration : 0;
    },

    start: function () {
        var video = h('video', { attrs: { preload: 'auto' } });
        video.setAttribute('playsinline', '');
        Player.video = video;
        var p = Player.parts;
        p.starting = h('div.player-starting', {}, h('div.spinner'), h('div', { text: 'Starting…' }));
        p.title = h('div.player-title');
        p.subtitle = h('div.player-subtitle');
        p.stream = h('div.player-stream');
        p.played = h('div.timeline-played');
        p.buffered = h('div.timeline-buffered');
        p.knob = h('div.timeline-knob');
        p.elapsed = h('span.time');
        p.remaining = h('span.time');
        p.timeline = focusable(h('div.timeline', {}, h('div.timeline-track', {}, p.buffered, p.played, p.knob)), 'timeline', Player.toggle);
        p.toggle = focusable(h('button.round.big', {}, icon('pause')), 'toggle', Player.toggle);
        p.back = focusable(h('button.round', {}, icon('back10')), 'back10', function () { Player.seekBy(-Player.SKIP); });
        p.forward = focusable(h('button.round', {}, icon('forward10')), 'forward10', function () { Player.seekBy(Player.SKIP); });
        p.subtitles = focusable(h('button.round', {}, icon('subtitles')), 'subtitles', Player.chooseSubtitles);
        p.audio = focusable(h('button.round', {}, icon('audio')), 'audio', Player.chooseAudio);
        p.action = focusable(h('button.button.primary.player-action'), 'action', function () {
            if (Player.skippable) Player.skip();
            else if (Player.upNext !== null) Player.playNext();
        });
        p.overlay = h('div.player-overlay', {},
            h('div.player-top', {}, p.title, p.subtitle),
            h('div.player-bottom', {},
                h('div.timeline-line', { attrs: { 'data-line': '' } }, p.elapsed, p.timeline, p.remaining),
                h('div.player-buttons', { attrs: { 'data-row': '', 'data-key': 'player-buttons' } },
                    h('div.player-side', {}, p.subtitles, p.audio), p.back, p.toggle, p.forward, h('div.player-side', {}, p.stream))));
        Player.el = h('div.player', { attrs: { id: 'player' } }, video, p.starting, p.overlay, p.action, NowPlaying.build());
        Player.el._enter = function () { return Player.what === 'book' ? NowPlaying.parts.toggle : Player.parts.toggle; };
        document.body.appendChild(Player.el);
        // The Magic Remote's pointer moving over the picture brings up the controls.
        Player.el.addEventListener('mousemove', function (event) {
            if ((event.movementX || event.movementY) && Player.playback && Player.what !== 'book') Player.showControls(Player.video.paused);
        });

        video.addEventListener('pause', function () {
            if (Player.playback && !video.ended && Player.seeking === null && !video.seeking) Player.report(false);
            if (Player.what !== 'book') Player.showControls(true);
            Player.draw();
            if (Player.what === 'book') App.changed();
        });
        video.addEventListener('play', function () {
            Player.draw();
            if (Player.what !== 'book') Player.showControls();
            else App.changed();
        });
        video.addEventListener('playing', function () {
            Player.startAt = null;
            if (Player.pendingSeek !== null) {
                video.currentTime = Player.pendingSeek;
                Player.pendingSeek = null;
            }
        });
        video.addEventListener('ended', Player.ended);
        video.addEventListener('timeupdate', Player.draw);
        video.addEventListener('progress', Player.draw);
        video.addEventListener('error', function () {
            if (!Player.playback || Player.hls) return;
            Player.failed('This didn’t play on this TV.');
        });
    },

    /** Plays a title or a book: where the person left it, from its start, or from `at` seconds (a book's chapter).
     *  `picture` is a book's cover, as the library has it. */
    play: function (what, id, fromStart, at, picture) {
        var mine = ++Player.generation;
        var wasOpen = Player.onScreen();
        Player.report(true);
        Player.stopStream();
        Player.starting = true;
        Player.playback = null;
        Player.skippable = null;
        Player.upNext = null;
        Player.fromStart = !!fromStart;
        Player.what = what;
        Player.id = id;
        Player.picture = picture || null;
        Player.wantedAt = typeof at === 'number' && isFinite(at) ? at : null;
        Player.nowShowing = what === 'book';
        Player.setSleep(null);
        Player.opened(wasOpen);
        FrontDoor.call('play', {
            what: what, id: what === 'movie' ? Number(id) || 0 : id, device: (Connection.pairing && Connection.pairing.name) || Connection.name,
            fromStart: !!fromStart, maxBitrate: Preferences.quality, burn: -1, audio: -1,
        }, 60).then(function (reply) {
            var playback = playbackOf(reply);
            if (mine !== Player.generation) {
                // Closed, or another title asked for, while this one started: the server hears it ended where it was.
                if (playback) Player.abandoned(playback);
                return;
            }
            if (!playback) return Player.failed(Connection.serverName() + ' could not play that.');
            Player.begin(playback);
        }, function (error) {
            if (mine !== Player.generation) return;
            Player.failed(error.message);
        });
    },

    opened: function (wasOpen) {
        // The next episode opens over the one before: the highlight still goes back to what started the first.
        if (!wasOpen) Player.parts.opener = Nav.current;
        var book = Player.what === 'book';
        Player.el.classList.add('open');
        Player.el.classList.toggle('book', book);
        if (book) Player.hideControls();
        Player.draw();
        Nav.current = null;
        Nav.focus(book ? NowPlaying.parts.toggle : Player.parts.toggle, { noScroll: true });
    },

    /** A book's Now Playing again, over the tabs. */
    showNowPlaying: function () {
        if (!Player.isBook() || Player.nowShowing) return;
        Player.nowShowing = true;
        Player.opened(false);
    },

    /** Back from Now Playing: the book goes on under the tabs, and the highlight back where it was. */
    hideNowPlaying: function () {
        Player.nowShowing = false;
        Player.el.classList.remove('open');
        App.backTo(Player.parts.opener);
        App.changed();
    },

    begin: function (playback) {
        var at = Player.previewAt !== null ? Player.previewAt : Player.wantedAt !== null ? Player.wantedAt
            : Player.fromStart ? 0 : playback.position;
        Player.previewAt = null;
        Player.wantedAt = null;
        // Where it starts, until the picture is there: a Back before then keeps the place it was left at.
        Player.startAt = at > 0 ? at : null;
        Player.playback = playback;
        Player.starting = false;
        var address = playback.master || playback.url;
        var video = Player.video;
        // A book's speed, as the person's other devices play books; anything else at 1×.
        Player.speed = playback.isBook ? Preferences.bookSpeed : 1;
        video.defaultPlaybackRate = Player.speed;
        video.playbackRate = Player.speed;
        video.volume = 1;
        Player.listened = 0;
        Player.ticked = Date.now();
        var isStream = /\.m3u8(\?|$)/i.test(address) || !playback.isBook;
        if (!isStream) {
            // A book's file as it is, which the TV plays itself.
            video.src = address;
            Player.onMetadata = function () {
                video.removeEventListener('loadedmetadata', Player.onMetadata);
                Player.onMetadata = null;
                var from = Player.pendingSeek !== null ? Player.pendingSeek : at;
                Player.pendingSeek = null;
                if (from > 0) video.currentTime = from;
                video.playbackRate = Player.speed;
            };
            video.addEventListener('loadedmetadata', Player.onMetadata);
        } else if (window.Hls && Hls.isSupported()) {
            var recovered = 0;
            var lastError = 0;
            var hls = new Hls({ startPosition: at, backBufferLength: 60, maxBufferLength: 40, subtitleDisplay: true,
                                renderTextTracksNatively: true, enableWorker: true });
            Player.hls = hls;
            hls.on(Hls.Events.SUBTITLE_TRACKS_UPDATED, function () {
                // English, which the server marks as the default, shows from the start, as on the other apps.
                if (hls.subtitleTrack < 0) {
                    var chosen = hls.subtitleTracks.filter(function (track) { return track.default; })[0];
                    if (chosen) hls.subtitleTrack = hls.subtitleTracks.indexOf(chosen);
                }
                Player.draw();
            });
            hls.on(Hls.Events.AUDIO_TRACKS_UPDATED, Player.draw);
            hls.on(Hls.Events.ERROR, function (event, data) {
                if (!data.fatal || Player.hls !== hls) return;
                // Errors a minute or more apart each recover; one that keeps coming back ends playback.
                if (Date.now() - lastError > 60000) recovered = 0;
                lastError = Date.now();
                if (recovered < 2 && data.type === Hls.ErrorTypes.MEDIA_ERROR) {
                    recovered++;
                    hls.recoverMediaError();
                } else if (recovered < 2 && data.type === Hls.ErrorTypes.NETWORK_ERROR) {
                    recovered++;
                    if (/^manifest/i.test(String(data.details))) hls.loadSource(address);
                    else hls.startLoad();
                } else {
                    Player.failed('This didn’t play: ' + String(data.details || 'an error').replace(/([A-Z])/g, ' $1').toLowerCase().trim() + '.');
                }
            });
            hls.loadSource(address);
            hls.attachMedia(video);
        } else if (video.canPlayType('application/vnd.apple.mpegurl')) {
            video.src = address;
            Player.onMetadata = function () {
                video.removeEventListener('loadedmetadata', Player.onMetadata);
                Player.onMetadata = null;
                if (at > 0) video.currentTime = at;
            };
            video.addEventListener('loadedmetadata', Player.onMetadata);
        } else {
            return Player.failed('This TV can’t play this stream.');
        }
        var started = video.play();
        if (started && started.catch) started.catch(function () {});
        Player.reported = Date.now();
        Player.watch(playback);
        if (!playback.isBook) Player.showControls();
        Player.draw();
        App.changed();
    },

    /** Skip Intro and Up Next follow the picture; the server hears the place every minute. */
    watch: function (playback) {
        clearInterval(Player.watcher);
        Player.watcher = setInterval(function () {
            if (Player.playback !== playback || Player.startAt !== null) return;     // Not there yet.
            var video = Player.video;
            var time = video.currentTime;
            var length = isFinite(video.duration) && video.duration > 0 ? video.duration : playback.duration;
            var now = Date.now();
            var heard = video.paused ? 0 : Math.min((now - Player.ticked) / 1000, 1);
            Player.ticked = now;
            if (playback.isBook) {
                Player.listened += heard;
                Player.sleepFollows(playback, time, length, heard);
                if (now - Player.reported > 60000 && !video.paused) {
                    Player.reported = now;
                    Player.report(false);
                }
                Player.draw();
                return;
            }
            var segment = playback.segments.filter(function (s) { return s.kind !== 'credits' && time >= s.start && time < s.end - 1; })[0] || null;
            if (segment && Preferences.skipIntros && !Player.skippable) {
                video.currentTime = segment.end;
            } else if (segment !== Player.skippable) {
                var was = Player.skippable;
                Player.skippable = segment;
                if (!was && segment) Player.offer();
            }
            if (playback.next && length > 0) {
                var credits = playback.segments.filter(function (s) { return s.kind === 'credits'; })[0];
                var shows = credits ? credits.start : length - Player.COUNTDOWN;
                var plays = Math.min(shows + Player.COUNTDOWN, length);
                if (Preferences.playNextEpisode && time >= plays) return Player.playNext();
                var before = Player.upNext;
                Player.upNext = time < shows ? null : !Preferences.playNextEpisode ? 0 : Math.ceil(plays - time);
                if (before === null && Player.upNext !== null) Player.offer();
            }
            if (Date.now() - Player.reported > 60000 && !video.paused) {
                Player.reported = Date.now();
                Player.report(false);
            }
            Player.draw();
        }, 500);
    },

    /** Skip Intro or Next Episode came up: it takes the highlight, as on Google TV. */
    offer: function () {
        Player.draw();
        if (!App.dialog) Nav.focus(Player.parts.action, { noScroll: true });
    },

    skip: function () {
        var segment = Player.skippable;
        if (!segment) return;
        Player.video.currentTime = segment.end;
        Player.skippable = null;
        Player.afterAction();
    },

    playNext: function () {
        var next = Player.playback && Player.playback.next;
        if (!next) return;
        Player.upNext = null;
        Player.play('episode', next.id, true);
    },

    /** Once Skip Intro or Next Episode goes, the remote speaks to the player again. */
    afterAction: function () {
        if (Nav.current === Player.parts.action) Nav.focus(Player.parts.toggle, { noScroll: true });
        Player.draw();
    },

    ended: function () {
        if (Player.playback && Player.playback.next && Preferences.playNextEpisode) Player.playNext();
        else Player.close();
    },

    /** A sleep timer runs down while the book plays, fading over its last ten seconds, then pauses it. */
    sleepFollows: function (playback, time, length, heard) {
        var video = Player.video;
        if (Player.sleep === null) return;
        if (Player.sleep === 'chapterEnd') {
            var end = chapterEnd(playback, Player.sleepChapter, length);
            video.volume = Math.max(0, Math.min(1, (end - time) / 10 / Player.speed));
            Player.sleepLeft = chapterAt(playback, time) > Player.sleepChapter || time >= end - 0.3 ? 0 : end - time;
        } else {
            Player.sleepLeft -= heard;
            video.volume = Math.max(0, Math.min(1, Player.sleepLeft / 10));
        }
        if (Player.sleepLeft <= 0) {
            video.pause();
            Player.setSleep(null);
        }
    },

    /** Sets the sleep timer, or turns it off, its sound back up. */
    setSleep: function (sleep) {
        Player.sleep = sleep;
        if (sleep === 'chapterEnd') {
            Player.sleepChapter = chapterAt(Player.playback, Player.position());
            Player.sleepLeft = 1;
        } else {
            Player.sleepLeft = sleep ? sleep * 60 : 0;
        }
        if (Player.video) Player.video.volume = 1;
        Player.draw();
    },

    /** A book's speed, which the person's other devices then play books at too. */
    changeSpeed: function (speed) {
        Player.speed = speed;
        Player.video.defaultPlaybackRate = speed;
        Player.video.playbackRate = speed;
        Preferences.bookSpeed = speed;
        FrontDoor.call('setPreferences', { changes: { bookSpeed: speed } }).catch(function () {});
        Player.draw();
    },

    togglePlay: function () {
        if (Player.isPaused()) Player.resume();
        else Player.video.pause();
    },

    resume: function () {
        if (!Player.playback) return;
        var started = Player.video.play();
        if (started && started.catch) started.catch(function () {});
    },

    seekTo: function (seconds) {
        if (!Player.playback) return;
        var end = Player.length();
        var to = Math.max(0, Math.min(seconds, Math.max(end - 1, 0)));
        if (Player.startAt !== null || Player.onMetadata || Player.video.readyState < 1) {
            // Still starting: it starts from there instead.
            Player.pendingSeek = to;
            Player.startAt = to;
        } else {
            Player.video.currentTime = to;
        }
        // End of Chapter is then the end of the chapter the person moved to.
        if (Player.sleep === 'chapterEnd') Player.sleepChapter = chapterAt(Player.playback, to);
        Player.draw();
    },

    /** Back or on by the person's skips; presses run together, as on the player's timeline. */
    skipBy: function (seconds) {
        if (Player.what === 'book') Player.seekTo(Player.position() + seconds);
        else Player.seekBy(seconds);
    },

    /** To the start of the chapter playing, or, near its start already, of the one before. */
    previousChapter: function () {
        var playback = Player.playback;
        if (!playback || playback.chapters.length < 2) return;
        var now = Player.position();
        var index = chapterAt(playback, now);
        var start = playback.chapters[index].start;
        Player.seekTo(now - start > 3 || index === 0 ? start : playback.chapters[index - 1].start);
    },

    nextChapter: function () {
        var playback = Player.playback;
        if (!playback || playback.chapters.length < 2) return;
        var next = playback.chapters[chapterAt(playback, Player.position()) + 1];
        if (next) Player.seekTo(next.start);
    },

    /** Closes the player, which ends what plays; the server hears where the person stopped. */
    close: function () {
        if (!Player.isOpen()) return;
        var wasShown = Player.onScreen();
        var wasBook = Player.what === 'book';
        Player.generation++;
        Player.report(true);
        Player.stopStream();
        Player.playback = null;
        Player.starting = false;
        Player.skippable = null;
        Player.upNext = null;
        Player.what = null;
        Player.id = null;
        Player.nowShowing = false;
        Player.setSleep(null);
        Player.hideControls();
        clearTimeout(Player.hideTimer);
        Player.el.classList.remove('open');
        Player.el.classList.remove('book');
        Player.draw();
        if (wasShown) App.backTo(Player.parts.opener);
        App.changed();
        // Where the person got to, read again.
        if (Connection.pairing) {
            if (wasBook) Books.load();
            else Store.loadLibrary().then(Store.loadContinueWatching);
        }
    },

    failed: function (message) {
        Player.close();
        notice(message);
    },

    stopStream: function () {
        clearInterval(Player.watcher);
        clearTimeout(Player.seekTimer);
        Player.seeking = null;
        Player.startAt = null;
        Player.pendingSeek = null;
        if (Player.hls) {
            Player.hls.destroy();
            Player.hls = null;
        }
        var video = Player.video;
        if (video && Player.onMetadata) {
            video.removeEventListener('loadedmetadata', Player.onMetadata);
            Player.onMetadata = null;
        }
        if (video) {
            video.pause();
            video.removeAttribute('src');
            try { video.load(); } catch (error) { /* Nothing to unload. */ }
        }
    },

    fields: function (playback, position, paused, done) {
        return {
            what: playback.what, id: playback.id, session: playback.session, source: playback.source,
            position: Math.max(0, Math.min(position, 1000000)), listened: Math.min(Player.listened, 100000), paused: paused, done: done,
            device: (Connection.pairing && Connection.pairing.name) || Connection.name,
        };
    },

    report: function (done) {
        var playback = Player.playback;
        if (!playback || !Player.video) return;
        var position = Player.position();
        var fields = Player.fields(playback, position, Player.video.paused, done);
        Player.listened = 0;
        FrontDoor.call('played', fields, done ? 10 : 25).catch(function () {});
    },

    abandoned: function (playback) {
        var fields = Player.fields(playback, playback.position, true, true);
        fields.listened = 0;
        FrontDoor.call('played', fields, 10).catch(function () {});
    },

    /** Where the picture is, or is going: a seek still gathering presses, or the start, until the picture gets there. */
    position: function () {
        if (Player.seeking !== null) return Player.seeking;
        if (Player.startAt !== null) return Player.startAt;
        return Player.video.currentTime || 0;
    },

    toggle: function () {
        var video = Player.video;
        if (!Player.playback) return;
        if (video.paused) {
            var started = video.play();
            if (started && started.catch) started.catch(function () {});
        } else {
            video.pause();
        }
        Player.showControls();
    },

    /** Back and on: presses run together, and the picture moves once they stop. */
    seekBy: function (seconds) {
        var video = Player.video;
        if (!Player.playback) return;
        var length = isFinite(video.duration) && video.duration > 0 ? video.duration : Player.playback.duration;
        var from = Player.position();
        Player.seeking = Math.max(0, Math.min(from + seconds, Math.max(0, length - 1)));
        clearTimeout(Player.seekTimer);
        Player.seekTimer = setTimeout(function () {
            if (Player.seeking !== null) video.currentTime = Player.seeking;
            Player.seeking = null;
            Player.startAt = null;
            Player.draw();
        }, 400);
        Player.showControls();
        Player.draw();
    },

    showControls: function (stay) {
        if (!Player.isOpen() || Player.what === 'book') return;
        Player.shown = true;
        Player.el.classList.add('controls');
        clearTimeout(Player.hideTimer);
        if (!stay) {
            Player.hideTimer = setTimeout(function hide() {
                if (Player.video.paused) return;
                if (App.dialog) return (Player.hideTimer = setTimeout(hide, 5000));     // Once the menu closes.
                Player.hideControls();
            }, 5000);
        }
    },

    hideControls: function () {
        Player.shown = false;
        Player.el.classList.remove('controls');
    },

    back: function () {
        if (Player.what === 'book') return Player.hideNowPlaying();
        if (Player.shown && Player.playback && !Player.video.paused) return Player.hideControls();
        Player.close();
    },

    /** The remote's media keys while a book is loaded, from anywhere in the app: play, pause, back and on by the person's
     *  skips. True when the key was one of them. */
    bookKey: function (key) {
        if (key === 'play') { if (Player.isPaused()) Player.resume(); return true; }
        if (key === 'pause') { if (!Player.isPaused()) Player.video.pause(); return true; }
        if (key === 'playPause') { Player.togglePlay(); return true; }
        if (key === 'stop') { Player.close(); return true; }
        if (key === 'rewind') { Player.skipBy(-Preferences.skipBack); return true; }
        if (key === 'forward') { Player.skipBy(Preferences.skipForward); return true; }
        return false;
    },

    /** The remote while the player is open: true when the player took the key. */
    key: function (key) {
        var video = Player.video;
        if (Player.what === 'book') return Player.bookKey(key);
        if (key === 'play') { if (video.paused) Player.toggle(); return true; }
        if (key === 'pause') { if (!video.paused) Player.toggle(); else Player.showControls(true); return true; }
        if (key === 'playPause') { Player.toggle(); return true; }
        if (key === 'stop') { Player.close(); return true; }
        if (key === 'rewind') { Player.seekBy(-Player.SKIP); return true; }
        if (key === 'forward') { Player.seekBy(Player.SKIP); return true; }
        if (key === 'back') return false;
        if (!Player.playback) return true;     // Starting: only Back.
        var current = Nav.current;
        var onAction = current === Player.parts.action && Player.parts.action.classList.contains('shown');
        if (onAction) {
            if (key === 'ok') return false;
            Player.showControls();
            Nav.focus(Player.parts.toggle, { noScroll: true });
            return true;
        }
        if (!Player.shown) {
            if (key === 'left' || key === 'right') {
                Player.seekBy(key === 'left' ? -Player.SKIP : Player.SKIP);
                Nav.focus(Player.parts.timeline, { noScroll: true });
                return true;
            }
            Player.showControls();
            if (!current || !Player.el.contains(current) || current === Player.parts.action) Nav.focus(Player.parts.toggle, { noScroll: true });
            return true;
        }
        Player.showControls(video.paused);
        if (current === Player.parts.timeline && (key === 'left' || key === 'right')) {
            Player.seekBy(key === 'left' ? -Player.SKIP : Player.SKIP);
            return true;
        }
        return false;
    },

    /** The subtitles the stream has, and Off. */
    chooseSubtitles: function () {
        var hls = Player.hls;
        if (!hls) return;
        var tracks = hls.subtitleTracks || [];
        var list = [['Off', function () { hls.subtitleTrack = -1; hls.subtitleDisplay = false; }, hls.subtitleTrack < 0]];
        tracks.forEach(function (track, index) {
            list.push([trackName(track), function () { hls.subtitleTrack = index; hls.subtitleDisplay = true; },
                       hls.subtitleTrack === index && hls.subtitleDisplay !== false]);
        });
        trackMenu('Subtitles', list);
    },

    chooseAudio: function () {
        var hls = Player.hls;
        if (!hls) return;
        trackMenu('Audio', (hls.audioTracks || []).map(function (track, index) {
            return [trackName(track), function () { hls.audioTrack = index; }, hls.audioTrack === index];
        }));
    },

    /** The player's words and controls, as they are now. */
    draw: function () {
        var p = Player.parts;
        if (!Player.el) return;
        var playback = Player.playback;
        var video = Player.video;
        if (Player.what === 'book') {
            p.starting.classList.remove('shown');
            return NowPlaying.draw();
        }
        p.starting.classList.toggle('shown', Player.starting || (!!playback && video.readyState < 2 && !video.paused));
        if (!playback) return;
        p.title.textContent = playback.title;
        p.subtitle.textContent = playback.subtitle;
        p.stream.textContent = playback.stream || '';
        var length = isFinite(video.duration) && video.duration > 0 ? video.duration : playback.duration;
        var time = Player.position();
        var fraction = length > 0 ? Math.min(1, time / length) : 0;
        p.played.style.width = (fraction * 100) + '%';
        p.knob.style.left = (fraction * 100) + '%';
        var buffered = 0;
        try {
            for (var i = 0; i < video.buffered.length; i++) {
                if (video.buffered.start(i) <= time + 1) buffered = Math.max(buffered, video.buffered.end(i));
            }
        } catch (error) { /* Nothing buffered yet. */ }
        p.buffered.style.width = (length > 0 ? Math.min(1, buffered / length) * 100 : 0) + '%';
        p.elapsed.textContent = clock(time);
        p.remaining.textContent = '-' + clock(Math.max(0, length - time));
        var state = video.paused ? 'play' : 'pause';
        if (p.toggle._state !== state) {
            p.toggle._state = state;
            p.toggle.innerHTML = '';
            p.toggle.appendChild(icon(state));
        }
        var hls = Player.hls;
        p.subtitles.classList.toggle('disabled', !hls || !(hls.subtitleTracks || []).length);
        p.audio.classList.toggle('disabled', !hls || (hls.audioTracks || []).length < 2);
        var segment = Player.skippable;
        var upNext = Player.upNext;
        var words = segment ? (segment.kind === 'recap' ? 'Skip Recap' : 'Skip Intro')
            : upNext !== null && playback.next ? (Preferences.playNextEpisode && upNext > 0 ? 'Next Episode in ' + upNext : 'Next Episode')
            : null;
        p.action.classList.toggle('shown', !!words);
        p.action.classList.toggle('disabled', !words);
        if (words && p.action.textContent !== words) p.action.textContent = words;
        if (!words && Nav.current === p.action) Nav.focus(p.toggle, { noScroll: true });
    },
};

/** "English", or the track's own name. */
function trackName(track) {
    var name = String(track.name || '').replace(/ - (Default|Forced|SUBRIP|SRT|ASS|SSA|WEBVTT|VTT)\b/gi, '').trim();
    return name || languageName(track.lang) || 'Track';
}

/** A list of tracks to choose from, over the player. */
function trackMenu(title, list) {
    var rows = list.map(function (choice, index) {
        var row = focusable(h('div.list-row.compact', {}, h('div.list-words', {}, h('div.list-title', { text: choice[0] })),
            choice[2] ? icon('check') : null), 'track-' + index, function () {
            choice[1]();
            App.closeDialog();
            Player.showControls();
            Player.draw();
        });
        if (choice[2]) row.setAttribute('data-first', '');
        return row;
    });
    App.showDialog(h('div.dialog.side', {}, h('div.panel.tracks', {}, h('h3', { text: title }), h('div.list', {}, rows))));
    Player.showControls();
}
