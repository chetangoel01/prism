/*
 * What plays, as on the Google TV app (Player.kt): the server picks the stream (`play`), the place is told back to it
 * (`played`) every minute, on pause and at the end. A movie or an episode starts in the audio and subtitles the
 * person's rules ask for (tracks.js); another audio, picture subtitles or another quality is a new stream from the same
 * spot. A stream that breaks is asked for again twice, then the player says so and offers to try again.
 *
 * The stream is HLS, which hls.js plays through the TV's own decoders (Media Source Extensions), as LG's TVs play it
 * best with fragmented MP4; a TV without them plays it itself. What shows over the picture, and what the remote does
 * there, is controls.js.
 *
 * An audiobook plays in the same element, under Now Playing (books.js) rather than the controls, at the person's speed,
 * with its chapters and a sleep timer. Back leaves it playing under the tabs, and it goes on when the app is out of sight,
 * under the TV's screen saver: LG shows its screen saver over anything but a video playing full screen, so the book
 * plays in the full-screen video element. The server hears where the person is, and how long they listened.
 */
var Player = {
    COUNTDOWN: 15,
    el: null,
    video: null,
    hls: null,
    playback: null,
    starting: false,
    generation: 0,
    watcher: null,
    reported: 0,
    skippable: null,
    /** Seconds until the next episode plays (0 when it waits for the person), once the credits start; else null. */
    upNext: null,
    /** Watch Credits: Up Next stays away until the place goes back before the credits. */
    creditsWatched: false,
    seeking: null,
    seekTimer: null,
    previewAt: null,
    /** Where the stream starts, until the picture is there (`position`), and the native player's wait for it. */
    startAt: null,
    /** A place moved to before the picture or sound was there, taken once it is. */
    pendingSeek: null,
    onMetadata: null,
    fromStart: false,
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

    /** The first picture of the stream came: until then the starting screen shows. */
    pictureShown: false,
    /** Where the title starts, for the starting screen. */
    startsAt: 0,
    /** When the picture began to wait for the stream (0 while it plays), for "Loading…" and a slower stream. */
    waitingSince: 0,
    /** Words over the picture while a new stream of it comes ("Switching to French…"), else null. */
    switching: null,
    /** The restream asked for and not yet answered (its ticket), else 0. */
    restreaming: 0,
    /** A few words over the picture, for a few seconds ("Skipped the intro"). */
    notice: null,
    noticeTimer: null,
    /** Why a movie or an episode isn't playing, said in the player: {words, detail, at}; null while all is well. */
    trouble: null,
    /** The tries left a stream that broke gets, and since when it has played on steadily. */
    retries: 0,
    steadySince: 0,
    /** The audio streaming (Jellyfin's number), the picture subtitles burned in (-1 for none), and the cap it streams
     *  under (-1 for Automatic): kept while the player is open, the cap for the next episode too. */
    audioChoice: -1,
    burn: -1,
    cap: -1,
    /** The subtitles shown, one of playback.subtitles, or null; and whether the person picked them here. */
    subtitles: null,
    subtitlesPicked: false,
    /** What the newest stream asked for, before it comes: a later change builds on it. */
    wantedAudio: -1,
    wantedBurn: -1,
    wantedCap: -1,
    restreams: 0,
    /** What the server said when it last refused a new stream. */
    lastRefusal: null,
    /** A preview's "ask:" words were followed, once. */
    asked: false,

    isOpen: function () { return Player.starting || !!Player.playback || !!Player.trouble; },

    isBook: function () { return Player.isOpen() && Player.what === 'book'; },

    /** The book loaded, by its Audiobookshelf item, whether Now Playing shows or not. */
    bookItem: function () { return Player.isBook() ? Player.id : null; },

    /** The player or Now Playing over everything, which the remote speaks to. */
    onScreen: function () { return Player.isOpen() && (Player.what !== 'book' || Player.nowShowing); },

    isPaused: function () { return !Player.playback || Player.video.paused; },

    /** What the remote speaks to in the player: Now Playing, or what controls.js shows. */
    layer: function () {
        return Player.what === 'book' ? Player.el : PlayerUi.layer();
    },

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
        Player.el = h('div.player', { attrs: { id: 'player' } }, video, PlayerUi.build(), NowPlaying.build());
        Player.el._enter = function () { return Player.what === 'book' ? NowPlaying.parts.toggle : null; };
        document.body.appendChild(Player.el);

        video.addEventListener('pause', function () {
            if (Player.playback && !video.ended && Player.seeking === null && !video.seeking) Player.report(false);
            if (Player.what !== 'book') PlayerUi.paused();
            Player.draw();
            if (Player.what === 'book') App.changed();
        });
        video.addEventListener('play', function () {
            // Played by a media key while only the Paused mark showed: the mark goes with the pause.
            if (Player.what !== 'book') PlayerUi.played();
            Player.draw();
            if (Player.what === 'book') App.changed();
        });
        video.addEventListener('playing', function () {
            Player.startAt = null;
            Player.waitingSince = 0;
            // The stream that plays on while another is asked for keeps the words saying so.
            if (!Player.restreaming) Player.switching = null;
            if (Player.pendingSeek !== null) {
                video.currentTime = Player.pendingSeek;
                Player.pendingSeek = null;
            }
            if (!Player.pictureShown && Player.playback) {
                Player.pictureShown = true;
                if (Player.what !== 'book') PlayerUi.started();
            }
            Player.draw();
        });
        // A new stream of a paused title: its picture is there, though it doesn't play.
        video.addEventListener('canplay', function () {
            Player.waitingSince = 0;
            if (Player.switching && video.paused && !Player.restreaming) Player.switching = null;
            // A new stream while paused is at its start without playing: a seek now moves the picture, not the start.
            if (video.paused && Player.startAt !== null && !Player.onMetadata && Player.playback) {
                Player.startAt = null;
                if (Player.pendingSeek !== null) {
                    video.currentTime = Player.pendingSeek;
                    Player.pendingSeek = null;
                }
            }
            if (Player.switching === null && !Player.pictureShown && video.paused && Player.playback && Player.what !== 'book') {
                Player.pictureShown = true;
                PlayerUi.started();
            }
            Player.draw();
        });
        video.addEventListener('waiting', function () {
            if (Player.pictureShown && !Player.waitingSince) Player.waitingSince = Date.now();
        });
        video.addEventListener('ended', Player.ended);
        video.addEventListener('timeupdate', Player.draw);
        video.addEventListener('progress', Player.draw);
        video.addEventListener('error', function () {
            if (!Player.playback || Player.hls) return;
            if (Player.what === 'book') return Player.failed('This didn’t play on this TV.');
            Player.broke('media', 'media error ' + ((video.error && video.error.code) || ''));
        });
    },

    /** Plays a title or a book: where the person left it, from its start, or from `at` seconds (a book's chapter).
     *  `picture` is a book's cover, as the library has it. */
    play: function (what, id, fromStart, at, picture) {
        // A title from the tabs starts at Settings' quality; the next episode, or another picked in the player, keeps
        // what the person picked there.
        if (!Player.isOpen() || what === 'book' || Player.what === 'book') Player.cap = Preferences.quality;
        var mine = ++Player.generation;
        var wasOpen = Player.onScreen();
        Player.report(true);
        Player.stopStream();
        Player.starting = true;
        Player.playback = null;
        Player.skippable = null;
        Player.upNext = null;
        Player.creditsWatched = false;
        Player.trouble = null;
        Player.retries = 0;
        Player.pictureShown = false;
        Player.waitingSince = 0;
        Player.switching = null;
        Player.restreaming = 0;
        Player.subtitles = null;
        Player.subtitlesPicked = false;
        Player.audioChoice = -1;
        Player.burn = -1;
        Player.wantedAudio = -1;
        Player.wantedBurn = -1;
        Player.wantedCap = Player.cap;
        Player.fromStart = !!fromStart;
        Player.what = what;
        Player.id = id;
        Player.picture = picture || null;
        Player.wantedAt = typeof at === 'number' && isFinite(at) ? at : null;
        Player.startsAt = Player.previewAt !== null ? Player.previewAt : Player.wantedAt !== null ? Player.wantedAt : 0;
        Player.nowShowing = what === 'book';
        Player.setSleep(null);
        PlayerUi.reset();
        Player.opened(wasOpen);
        Player.ask(what, id, !!fromStart, Player.cap, -1, -1).then(function (reply) {
            var playback = playbackOf(reply);
            if (mine !== Player.generation) {
                // Closed, or another title asked for, while this one started: the server hears it ended where it was.
                if (playback) Player.abandoned(playback);
                return;
            }
            if (!playback) {
                if (what === 'book') return Player.failed(Connection.serverName() + ' could not play that.');
                return Player.stopped(Connection.serverName() + ' could not play that.', null, Player.wantedAt || 0);
            }
            Player.begin(playback, mine);
        }, function (error) {
            if (mine !== Player.generation) return;
            if (what === 'book') return Player.failed(error.message);
            Player.stopped(error.message || Connection.serverName() + ' didn’t answer.', null, Player.wantedAt || 0);
        });
    },

    /** The server's `play`: a stream of a title from where the person left it or its start, under a cap, with these
     *  picture subtitles burned in and this audio (-1 for none and for the server's pick). */
    ask: function (what, id, fromStart, cap, burn, audio) {
        return FrontDoor.call('play', {
            what: what, id: what === 'movie' ? Number(id) || 0 : id, device: (Connection.pairing && Connection.pairing.name) || Connection.name,
            fromStart: !!fromStart, maxBitrate: cap, burn: burn, audio: audio,
        }, 60);
    },

    opened: function (wasOpen) {
        // The next episode opens over the one before: the highlight still goes back to what started the first.
        if (!wasOpen) PlayerUi.opener = Nav.current;
        var book = Player.what === 'book';
        Player.el.classList.add('open');
        Player.el.classList.toggle('book', book);
        Player.draw();
        Nav.current = null;
        if (book) Nav.focus(NowPlaying.parts.toggle, { noScroll: true });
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
        App.backTo(PlayerUi.opener);
        App.changed();
    },

    begin: function (playback, mine) {
        var at = Player.previewAt !== null ? Player.previewAt : Player.wantedAt !== null ? Player.wantedAt
            : Player.fromStart ? 0 : playback.position;
        Player.previewAt = null;
        Player.wantedAt = null;
        // Where it starts, until the picture is there: a Back before then keeps the place it was left at.
        Player.startAt = at > 0 ? at : null;
        Player.startsAt = at;
        Player.playback = playback;
        Player.starting = false;
        var video = Player.video;
        // A book's speed, as the person's other devices play books; anything else at 1×.
        Player.speed = playback.isBook ? Preferences.bookSpeed : 1;
        video.volume = 1;
        Player.listened = 0;
        Player.ticked = Date.now();
        Player.audioChoice = playback.audioIndex !== null ? playback.audioIndex : -1;
        Player.wantedAudio = Player.audioChoice;
        // The audio the person's rules ask for, when this stream has another: that stream is asked for in its place,
        // before this one loads, so the title starts in it.
        var audio = playback.isBook ? null : Player.startingAudio(playback);
        if (audio) Player.startAt = at;     // Nothing loaded says where it is, even at the start.
        else if (!Player.attach(playback, at, true)) return;
        Player.reported = Date.now();
        Player.watch(playback);
        // And the subtitles the person's rules ask for.
        if (!playback.isBook) Player.startingTracks(mine, playback, at, audio);
        Player.draw();
        App.changed();
    },

    /** Plays `playback`'s stream from `at`, in place of what played: hls.js, or the TV's own player. False if it can't. */
    attach: function (playback, at, playing) {
        var video = Player.video;
        Player.detach();
        var address = playback.master || playback.url;
        video.defaultPlaybackRate = Player.speed;
        video.playbackRate = Player.speed;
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
            var hls = new Hls({ startPosition: at, backBufferLength: 60, maxBufferLength: 40, subtitleDisplay: false,
                                renderTextTracksNatively: true, enableWorker: true });
            Player.hls = hls;
            hls.on(Hls.Events.SUBTITLE_TRACKS_UPDATED, function () {
                // As the person's rules or picks have them, not the stream's default, which hls.js picks right after
                // it says the tracks changed: so once it has.
                setTimeout(function () {
                    if (Player.hls !== hls) return;
                    Player.showTextSubtitles();
                    Player.draw();
                }, 0);
            });
            hls.on(Hls.Events.ERROR, function (event, data) {
                if (!data.fatal || Player.hls !== hls) return;
                var detail = String(data.type || '').toLowerCase().replace(/error$/, ' error') + ' · ' +
                    String(data.details || 'an error').replace(/([A-Z])/g, ' $1').toLowerCase().trim();
                if (playback.isBook) {
                    // Errors a minute or more apart each recover in place; one that keeps coming back ends the book.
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
                    return;
                }
                // A picture the TV couldn't make out is tried again on the spot, once; anything else is a new stream.
                if (recovered < 1 && data.type === Hls.ErrorTypes.MEDIA_ERROR) {
                    recovered++;
                    hls.recoverMediaError();
                    return;
                }
                Player.broke(data.type === Hls.ErrorTypes.MEDIA_ERROR ? 'media' : data.type === Hls.ErrorTypes.NETWORK_ERROR ? 'network' : 'other', detail);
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
            if (playback.isBook) Player.failed('This TV can’t play this stream.');
            else Player.stopped('This TV can’t play this stream.', null, at);
            return false;
        }
        if (playing) {
            var started = video.play();
            if (started && started.catch) started.catch(function () {});
        }
        return true;
    },

    /** The stream let go of, the element kept. */
    detach: function () {
        clearTimeout(Player.seekTimer);
        Player.seeking = null;
        if (Player.hls) {
            Player.hls.destroy();
            Player.hls = null;
        }
        var video = Player.video;
        if (video && Player.onMetadata) {
            video.removeEventListener('loadedmetadata', Player.onMetadata);
            Player.onMetadata = null;
        }
    },

    /**
     * A new stream of what plays, from `at`: in another audio, with other picture subtitles burned in, or under another
     * cap. The picture plays on, with `saying` over it, until the new one comes; the old stream's session is told it
     * ended. It plays if `playing` says so, else as the picture was. A promise of true, false if the server refused
     * (and then the old stream plays on), or null if something newer came first.
     */
    restream: function (saying, at, audio, burn, cap, playing) {
        if (!Player.playback || Player.what === 'book') return Promise.resolve(false);
        if (at === undefined || at === null) at = Player.trouble ? Player.trouble.at : Player.position();
        if (audio === undefined) audio = Player.wantedAudio;
        if (burn === undefined) burn = Player.wantedBurn;
        if (cap === undefined) cap = Player.wantedCap;
        var mine = Player.generation;
        var ticket = ++Player.restreams;
        Player.wantedAudio = audio;
        Player.wantedBurn = burn;
        Player.wantedCap = cap;
        Player.switching = saying;
        Player.restreaming = ticket;
        Player.draw();
        return Player.ask(Player.what, Player.id, false, cap, burn, audio).then(function (reply) {
            var next = playbackOf(reply);
            if (mine !== Player.generation || ticket !== Player.restreams) {
                if (next) Player.abandoned(next);
                return null;
            }
            Player.restreaming = 0;
            if (!next) {
                Player.switching = null;
                Player.unwant();
                Player.draw();
                return false;
            }
            var keepPlaying = typeof playing === 'boolean' ? playing : !Player.video.paused || !!Player.trouble || Player.waitingSince > 0;
            Player.report(true);
            clearInterval(Player.watcher);
            Player.playback = next;
            // The subtitles shown, as the new stream lists them.
            if (Player.subtitles) Player.subtitles = Player.sameSubtitles(next, Player.subtitles);
            Player.audioChoice = next.audioIndex !== null ? next.audioIndex : audio;
            Player.burn = burn;
            Player.cap = cap;
            Player.unwant();
            var wasTrouble = !!Player.trouble;
            Player.trouble = null;
            Player.startAt = at > 0 ? at : null;
            if (wasTrouble) PlayerUi.reset();
            if (!Player.attach(next, at, keepPlaying)) return false;
            Player.watch(next);
            Player.draw();
            return true;
        }, function (error) {
            if (mine !== Player.generation || ticket !== Player.restreams) return null;
            Player.restreaming = 0;
            Player.switching = null;
            Player.unwant();
            Player.lastRefusal = error.message;
            Player.draw();
            return false;
        });
    },

    /** Nothing more asked for than what plays. */
    unwant: function () {
        Player.wantedAudio = Player.audioChoice;
        Player.wantedBurn = Player.burn;
        Player.wantedCap = Player.cap;
    },

    /** A movie or an episode stopped playing, or never started: said in the player, which stays open. */
    stopped: function (words, detail, at) {
        Player.starting = false;
        Player.switching = null;
        Player.waitingSince = 0;
        Player.detach();
        Player.video.pause();
        Player.trouble = { words: words, detail: detail || null, at: at || 0 };
        PlayerUi.troubled();
        Player.draw();
        App.changed();
    },

    /** A stream broke: asked for again from where it was, twice, then said. */
    broke: function (kind, detail) {
        var at = Player.position();
        var server = Connection.serverName();
        var words = kind === 'network' ? server + ' stopped sending the stream.'
            : kind === 'media' ? 'This TV couldn’t play the stream ' + server + ' sent.'
            : 'Something went wrong while this played.';
        var playing = !Player.video.paused || Player.waitingSince > 0 || !Player.pictureShown;
        Player.detach();
        // Without its stream the video says 0:00, so a report or a close while waiting keeps where it broke.
        Player.startAt = at;
        if (Player.retries < 2 && Player.playback) {
            Player.retries++;
            var mine = Player.generation;
            var broken = Player.playback;
            Player.switching = 'Trying again…';
            Player.draw();
            setTimeout(function () {
                // A stream asked for before this broke (another audio, say) may have come since: that one plays.
                if (mine !== Player.generation || Player.trouble || Player.playback !== broken) return;
                Player.restream('Trying again…', at, undefined, undefined, undefined, playing).then(function (done) {
                    if (done === false) {
                        Player.stopped(words + (Player.retries >= 2 ? ' Prism tried again twice.' : ''), Player.lastRefusal || detail, at);
                    }
                });
            }, 1500 * Player.retries);
        } else {
            Player.stopped(words + ' Prism tried again twice by itself.', detail, at);
        }
    },

    /** A preview's "ask:trouble": the screen a stream that stopped coming leaves, for its picture. */
    previewTrouble: function () {
        Player.stopped(Connection.serverName() + ' stopped sending the stream. Prism tried again twice by itself.',
            'network error · frag load time out', Player.position());
    },

    /** Try Again: the same stream asked for again from where it stopped, or under `cap`. */
    tryAgain: function (cap) {
        var stopped = Player.trouble;
        if (!stopped) return;
        if (cap === undefined) cap = Player.cap;
        Player.retries = 0;
        if (!Player.playback) {
            // Still open with the trouble shown, so play() keeps this cap; it starts as it was asked to.
            Player.cap = cap;
            Player.play(Player.what, Player.id, Player.fromStart && stopped.at <= 0, stopped.at > 0 ? stopped.at : undefined);
            return;
        }
        // Kept as where it is while the new stream comes, so the old one's last report doesn't say 0:00.
        Player.startAt = stopped.at > 0 ? stopped.at : null;
        Player.trouble = null;
        PlayerUi.reset();
        Player.switching = 'Trying again…';
        Player.draw();
        App.changed();
        Player.restream('Trying again…', stopped.at, undefined, undefined, cap, true).then(function (done) {
            if (done === false) {
                Player.trouble = { words: stopped.words, detail: Player.lastRefusal || stopped.detail, at: stopped.at };
                PlayerUi.troubled();
                Player.draw();
                App.changed();
            }
        });
    },

    /** A step down from what streams now, for a slow network: 20, 8 or 3 Mbps; none below 3. */
    lowerQuality: function () {
        var playback = Player.playback;
        var now = Player.cap > 0 ? Player.cap : playback && playback.bitrate > 0 ? playback.bitrate
            : playback && playback.cap > 0 ? playback.cap : Infinity;
        return [20000000, 8000000, 3000000].filter(function (q) { return q < now * 0.9; })[0] || null;
    },

    qualityName: function (quality) {
        var found = Preferences.qualities.filter(function (q) { return q[0] === quality; })[0];
        return found ? found[1] : Math.round(quality / 1000000) + ' Mbps';
    },

    /** Streams at this quality instead, from where it is. Kept while the player is open, not in Settings. */
    chooseQuality: function (quality) {
        if (quality === Player.wantedCap && !Player.trouble) return;
        Player.restream('Switching to ' + Player.qualityName(quality) + '…', undefined, undefined, undefined, quality).then(function (done) {
            if (done === false) Player.say(Player.lastRefusal || 'That quality didn’t load.');
        });
    },

    /** Streams this audio instead, from where it is, and keeps its language for the show. Subtitles the person hasn't
     *  picked follow it, as Settings has them. */
    chooseAudio: function (audio, remembering) {
        var playback = Player.playback;
        if (!playback || audio.index === Player.wantedAudio) return;
        if (remembering !== false && audio.language && playback.show) Preferences.remember(playback.show, audio.language, null);
        Player.restream('Switching to ' + TrackRules.audioName(audio, playback) + '…', undefined, audio.index).then(function (done) {
            if (done === false) return Player.say(Player.lastRefusal || 'This audio didn’t load.');
            if (done === null) return;
            var now = Player.playback;
            var picks = now && now.show ? Preferences.tracks[now.show] : null;
            if (remembering !== false && !Player.subtitlesPicked && !(picks && picks.subtitles)) {
                Player.showSubtitles(TrackRules.automaticSubtitles(now));
            }
        });
    },

    /** The subtitles the person picked, or Off, kept for the show ("off" for none). */
    chooseSubtitles: function (subtitles) {
        Player.subtitlesPicked = true;
        var show = Player.playback && Player.playback.show;
        if (show && (!subtitles || subtitles.language)) Preferences.remember(show, null, subtitles ? subtitles.language : 'off');
        Player.showSubtitles(subtitles);
    },

    /** Shows these subtitles, or none: text ones by hls.js, picture ones burned into a stream of their own. */
    showSubtitles: function (subtitles) {
        var before = Player.subtitles;
        Player.subtitles = subtitles;
        var wanted = subtitles && subtitles.burnIn ? subtitles.index : -1;
        if (wanted !== Player.wantedBurn) {
            var saying = wanted >= 0 ? 'Adding ' + TrackRules.subtitlesName(subtitles) + ' subtitles…' : 'Taking the subtitles off the picture…';
            Player.restream(saying, undefined, undefined, wanted).then(function (done) {
                if (done === false) {
                    // The stream is as it was, and so are the subtitles on it.
                    Player.subtitles = before;
                    Player.say(Player.lastRefusal || 'These subtitles didn’t load.');
                }
                Player.showTextSubtitles();
                Player.draw();
            });
        }
        Player.showTextSubtitles();
        Player.draw();
    },

    /** The text subtitles chosen, among the stream's, or none drawn. */
    showTextSubtitles: function () {
        var hls = Player.hls;
        var playback = Player.playback;
        if (!hls || !playback || playback.isBook) return;
        var wanted = Player.subtitles && !Player.subtitles.burnIn ? Player.subtitles : null;
        var index = wanted ? TrackRules.textTrack(wanted, playback, hls.subtitleTracks || []) : -1;
        if (hls.subtitleTrack !== index) hls.subtitleTrack = index;
        hls.subtitleDisplay = index >= 0;
    },

    /** The audio a title should start in, when its stream has another: the one last picked in its show, else as
     *  Settings has it. Null when the stream already has it, or the title hasn't got it. */
    startingAudio: function (playback) {
        var picks = (playback.show && Preferences.tracks[playback.show]) || {};
        var wanted = picks.audio || (Preferences.audioLanguage !== 'original' ? Preferences.audioLanguage : null);
        var playing = TrackRules.playingAudio(playback);
        return wanted && !TrackRules.sameLanguage(playing ? playing.language : '', wanted)
            ? playback.audio.filter(function (a) { return TrackRules.sameLanguage(a.language, wanted); })[0] || null : null;
    },

    /**
     * A title's first subtitles, those last picked in its show, else as Settings has them; with `audio`, first the
     * stream in that audio, in place of `playback`'s, which hasn't loaded (it does if that one is refused). Not kept.
     */
    startingTracks: function (mine, playback, at, audio) {
        var picks = (playback.show && Preferences.tracks[playback.show]) || {};
        var then = function () {
            var now = Player.playback;
            if (!now || mine !== Player.generation || Player.subtitlesPicked) return;
            var words = picks.subtitles || '';
            Player.showSubtitles(!words ? TrackRules.automaticSubtitles(now) : words === 'off' ? null
                : TrackRules.best(now.subtitles.filter(function (s) { return TrackRules.sameLanguage(s.language, words); })));
        };
        if (!audio) return then();
        Player.restream('Switching to ' + TrackRules.audioName(audio, playback) + '…', at, audio.index, undefined, undefined, true)
            .then(function (done) {
                if (done === false && mine === Player.generation && Player.playback === playback && !Player.trouble) {
                    // Refused: the stream the title came with, in its own audio.
                    if (!Player.attach(playback, at, true)) return;
                }
                if (done !== null) then();
            });
    },

    /** These subtitles as `playback` lists them: a new stream's are new objects for the same tracks. */
    sameSubtitles: function (playback, subtitles) {
        return playback.subtitles.filter(function (s) {
            return s.index === subtitles.index && !!s.burnIn === !!subtitles.burnIn;
        })[0] || subtitles;
    },

    /** A few words over the picture, for four seconds. */
    say: function (words) {
        Player.notice = words;
        clearTimeout(Player.noticeTimer);
        Player.noticeTimer = setTimeout(function () {
            Player.notice = null;
            Player.draw();
        }, 4000);
        Player.draw();
    },

    /** Skip Intro and Up Next follow the picture; the server hears the place every minute. */
    watch: function (playback) {
        clearInterval(Player.watcher);
        Player.watcher = setInterval(function () {
            if (Player.playback !== playback) return;
            PlayerUi.tick();
            if (Player.startAt !== null) return;     // Not there yet.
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
            // Playing again for a while: a later break gets its tries again.
            if (!video.paused && !Player.waitingSince) {
                if (!Player.steadySince) Player.steadySince = now;
                else if (now - Player.steadySince > 30000) Player.retries = 0;
            } else {
                Player.steadySince = 0;
            }
            var segment = playback.segments.filter(function (s) { return s.kind !== 'credits' && time >= s.start && time < s.end - 1; })[0] || null;
            if (segment && Preferences.skipIntros && !Player.skippable) {
                video.currentTime = segment.end;
                Player.say(segment.kind === 'recap' ? 'Skipped the recap' : 'Skipped the intro');
            } else if (segment !== Player.skippable) {
                Player.skippable = segment;
                PlayerUi.offered();
            }
            if (playback.next && length > 0) {
                var credits = playback.segments.filter(function (s) { return s.kind === 'credits'; })[0];
                var shows = credits ? credits.start : length - Player.COUNTDOWN;
                var plays = Math.min(shows + Player.COUNTDOWN, length);
                // Back before the credits, Up Next comes again when they do.
                if (Player.creditsWatched && time < shows - 1) Player.creditsWatched = false;
                if (Preferences.playNextEpisode && !Player.creditsWatched && time >= plays) return Player.playNext();
                var before = Player.upNext;
                Player.upNext = Player.creditsWatched || time < shows ? null : !Preferences.playNextEpisode ? 0 : Math.ceil(plays - time);
                if ((before === null) !== (Player.upNext === null)) PlayerUi.offered();
            }
            if (now - Player.reported > 60000 && !video.paused) {
                Player.reported = now;
                Player.report(false);
            }
            Player.draw();
        }, 500);
    },

    skip: function () {
        var segment = Player.skippable;
        if (!segment) return;
        Player.seekTo(segment.end);
        Player.skippable = null;
        PlayerUi.offered();
    },

    playNext: function () {
        var next = Player.playback && Player.playback.next;
        if (!next) return;
        Player.upNext = null;
        Player.play('episode', next.id, true);
    },

    /** Watch Credits: Up Next goes, and the episode plays to its end. */
    watchCredits: function () {
        Player.creditsWatched = true;
        Player.upNext = null;
        PlayerUi.offered();
    },

    ended: function () {
        if (Player.playback && Player.playback.next && Preferences.playNextEpisode && !Player.creditsWatched) Player.playNext();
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
        else Player.pause();
    },

    resume: function () {
        if (!Player.playback || Player.trouble) return;
        var started = Player.video.play();
        if (started && started.catch) started.catch(function () {});
    },

    pause: function () {
        if (Player.playback && !Player.video.paused) Player.video.pause();
    },

    seekTo: function (seconds) {
        if (!Player.playback) return;
        var end = Player.length();
        var to = Math.max(0, Math.min(seconds, Math.max(end - 1, 0)));
        clearTimeout(Player.seekTimer);
        Player.seeking = null;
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

    /** Back or on by the person's skips (a book's) or ten seconds; presses run together, and the picture moves once
     *  they stop. */
    skipBy: function (seconds) {
        if (Player.what === 'book') return Player.seekTo(Player.position() + seconds);
        if (!Player.playback) return;
        Player.seeking = Math.max(0, Math.min(Player.position() + seconds, Math.max(0, Player.length() - 1)));
        clearTimeout(Player.seekTimer);
        Player.seekTimer = setTimeout(function () {
            var to = Player.seeking;
            Player.seeking = null;
            if (to !== null) Player.seekTo(to);
        }, 400);
        Player.draw();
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
        Player.trouble = null;
        Player.switching = null;
        Player.restreaming = 0;
        Player.skippable = null;
        Player.upNext = null;
        Player.what = null;
        Player.id = null;
        Player.nowShowing = false;
        Player.pictureShown = false;
        Player.setSleep(null);
        Thumbs.forget();
        PlayerUi.reset();
        Player.el.classList.remove('open');
        Player.el.classList.remove('book');
        Player.draw();
        if (wasShown) App.backTo(PlayerUi.opener);
        App.changed();
        // Where the person got to, read again.
        if (Connection.pairing) {
            if (wasBook) Books.load();
            else Store.loadLibrary().then(Store.loadContinueWatching);
        }
    },

    /** A book that didn't play: the player closes, and a notice says why. */
    failed: function (message) {
        Player.close();
        notice(message);
    },

    stopStream: function () {
        clearInterval(Player.watcher);
        Player.detach();
        Player.startAt = null;
        Player.pendingSeek = null;
        var video = Player.video;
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
        if (Player.trouble && !Player.hls) return Player.trouble.at;
        return Player.video.currentTime || 0;
    },

    back: function () {
        if (Player.what === 'book') return Player.hideNowPlaying();
        PlayerUi.back();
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
    key: function (key, event) {
        if (Player.what === 'book') return Player.bookKey(key);
        return PlayerUi.key(key, event);
    },

    /** A key let go: true when the player took it. */
    keyUp: function (key) {
        if (Player.what === 'book' || !Player.onScreen()) return false;
        return PlayerUi.keyUp(key);
    },

    /** The player's words and controls, as they are now. */
    draw: function () {
        if (!Player.el) return;
        if (Player.what === 'book') {
            PlayerUi.hideAll();
            return NowPlaying.draw();
        }
        PlayerUi.draw();
    },
};
