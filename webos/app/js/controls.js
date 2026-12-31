/*
 * What shows over a movie or an episode, and what the remote does there, as the Google TV app's player
 * (PlayerScreen.kt, PlayerControls.kt, PlayerChoices.kt) made for LG's Magic Remote:
 *
 * - OK (the wheel, pressed) pauses, and the controls come up; OK again plays. Recent Magic Remotes have no Play or
 *   Pause keys, so this is the pause. On Skip Intro, or a slower stream when the network is slow, OK presses it.
 * - Left and Right move the place 10 seconds a press, with Jellyfin's picture of it over the timeline; held, 30
 *   seconds, then a minute, then two at a time. Let go, and it goes there.
 * - Up and Down bring the controls up: Up on the timeline, Down on Pause.
 * - The pointer brings the controls up and keeps them while it's over them. Over the timeline it shows the picture of
 *   that place, and a click plays from there; a click on the picture pauses or plays. The wheel moves the place on the
 *   timeline, 10 seconds a notch, and scrolls a list or the Episodes row.
 * - Back closes a list, then a move of the place, then the controls, then the player.
 * - Play, Pause, Stop, Rewind and Fast Forward, from LG's plain remote or anything on HDMI, work wherever the highlight is.
 *
 * Paused a minute with the controls up, they go, and a small "Paused" mark stays, moving now and then: an OLED keeps
 * no shape of them.
 */
var PlayerUi = {
    parts: {},
    /** What had the highlight when the player opened, which gets it back. */
    opener: null,
    controls: false,
    /** "subtitles", "audio", "quality", "chapters" or "episodes", over the picture; the pill that opened it. */
    panel: null,
    panelFrom: null,
    /** The season the Episodes row shows. */
    season: null,
    /** Where Left, Right or the wheel moved the place to, before it goes there, and where it was. */
    scrubTo: null,
    scrubFrom: 0,
    going: null,
    lastStep: 0,
    wheelSum: 0,
    /** When the remote was last used, which keeps the controls up for five seconds more. */
    touched: 0,
    /** Paused a minute: only the "Paused" mark shows. */
    resting: false,
    restMoved: 0,
    /** The place under the pointer on the timeline, and when the timeline was last clicked there. */
    hover: null,
    clicked: null,
    /** The pointer is over the controls, which keeps them up. */
    pointerOver: false,
    /** Keys held down: when each went down, and when it last came again. */
    held: {},
    seen: {},
    /** A preview's slow network, which the stream's own coming doesn't end; its controls, which stay up. */
    previewSlow: false,
    previewHeld: false,
    /** What the starting screen, the trouble screen, Up Next and the ticks were drawn for. */
    drawn: {},

    build: function () {
        var p = PlayerUi.parts;
        p.idle = h('div.pl-idle');

        p.kicker = h('div.pl-kicker');
        p.title = h('div.pl-title');
        p.now = h('div.pl-now');
        p.ends = h('div.pl-ends');
        p.stream = h('div.pl-stream');
        p.top = h('div.pl-top', {}, h('div.pl-heading', {}, p.kicker, p.title), h('div.pl-clock', {}, p.now, p.ends, p.stream));

        p.buffered = h('div.pl-buffered');
        p.hoverFill = h('div.pl-hover-fill');
        p.played = h('div.pl-played');
        p.ticks = h('div.pl-ticks');
        p.ghost = h('div.pl-ghost');
        p.hoverLine = h('div.pl-hover-line');
        p.knob = h('div.pl-knob');
        p.bar = h('div.pl-bar', {}, p.buffered, p.hoverFill, p.played, p.ticks, p.ghost, p.hoverLine, p.knob);
        p.timeline = focusable(h('div.pl-timeline', {}, p.bar), 'pl-timeline', PlayerUi.timelineOk);
        // Down always goes to Pause, wherever the place is along the timeline; nothing is above it.
        p.timeline._move = function (direction) {
            if (direction === 'down') Nav.focus(p.toggle, { noScroll: true });
            return direction !== 'left' && direction !== 'right';
        };
        p.timeline._blur = function () {
            if (PlayerUi.scrubTo !== null && PlayerUi.controls) PlayerUi.cancelScrub();
        };
        p.elapsed = h('span.pl-time');
        p.chapter = h('span.pl-chapter');
        p.remaining = h('span.pl-time.pl-left');
        p.shot = h('div.pl-shot');
        p.at = h('span.pl-at');
        p.where = h('span.pl-where');
        p.preview = h('div.pl-preview', {}, p.shot, h('div.pl-place', {}, p.at, p.where));
        p.line = h('div.pl-line', {}, p.preview, p.timeline, h('div.pl-times', {}, p.elapsed, p.chapter, p.remaining));

        p.toggle = focusable(h('button.pl-round.big', {}, icon('pause')), 'pl-toggle', function () { PlayerUi.toggle(); });
        p.back10 = focusable(h('button.pl-round', {}, icon('back10')), 'pl-back10', function () { Player.skipBy(-10); });
        p.forward10 = focusable(h('button.pl-round', {}, icon('forward10')), 'pl-forward10', function () { Player.skipBy(10); });
        p.subtitles = PlayerUi.pill('pl-subtitles', 'subtitles', 'Subtitles', 'subtitles');
        p.audio = PlayerUi.pill('pl-audio', 'audiotrack', 'Audio', 'audio');
        p.quality = PlayerUi.pill('pl-quality', 'tune', 'Quality', 'quality');
        p.episodes = PlayerUi.pill('pl-episodes', 'episodes', 'Episodes', 'episodes');
        p.chapters = PlayerUi.pill('pl-chapters', 'list', 'Chapters', 'chapters');
        p.buttons = h('div.pl-buttons', { attrs: { 'data-row': '', 'data-key': 'pl-buttons' } },
            p.toggle, p.back10, p.forward10, h('div.pl-spacer'), p.subtitles, p.audio, p.quality, p.episodes, p.chapters);
        p.bottom = h('div.pl-bottom', {}, p.line, p.buttons);
        p.controls = h('div.pl-controls', {}, h('div.pl-shade-top'), h('div.pl-shade-bottom'), p.top, p.bottom);
        p.controls._enter = function () { return p.toggle; };
        [p.top, p.bottom].forEach(function (bar) {
            bar.addEventListener('mouseenter', function () { PlayerUi.pointerOver = true; });
            bar.addEventListener('mouseleave', function () { PlayerUi.pointerOver = false; });
        });

        // The pointer over the timeline: the place under it, which a click plays from; the wheel moves the place.
        p.timeline.addEventListener('mousemove', function (event) {
            PlayerUi.hover = PlayerUi.timeAt(event.clientX);
            Player.draw();
        });
        p.timeline.addEventListener('mouseleave', function () {
            PlayerUi.hover = null;
            Player.draw();
        });
        p.timeline.addEventListener('click', function (event) {
            PlayerUi.clicked = { at: PlayerUi.timeAt(event.clientX), when: Date.now() };
        });
        p.timeline.addEventListener('wheel', function (event) {
            event.preventDefault();
            PlayerUi.wheel(event.deltaY);
        });

        p.corner = h('div.pl-corner');
        p.loadingWords = h('div.pl-loading-words');
        p.loading = h('div.pl-loading', {}, h('div.spinner'), p.loadingWords);
        p.notice = h('div.pl-notice');
        p.restWhat = h('span.pl-rest-what');
        p.rest = h('div.pl-rest', {}, icon('pause'), h('span', { text: 'Paused' }), p.restWhat);
        p.panel = h('div.pl-panel');
        p.shelf = h('div.pl-shelf');
        p.starting = h('div.pl-starting');
        p.trouble = h('div.pl-trouble');
        var root = h('div.pl', {}, p.controls, p.corner, p.loading, p.notice, p.rest, p.panel, p.shelf, p.starting, p.trouble, p.idle);

        root.addEventListener('mousemove', function (event) {
            if (!event.movementX && !event.movementY) return;
            if (!PlayerUi.ready()) return;
            if (PlayerUi.resting) return PlayerUi.wake();
            PlayerUi.touch();
            if (!PlayerUi.controls && !PlayerUi.panel) PlayerUi.show(null);
        });
        // A click on the picture pauses or plays; outside a list, it closes the list.
        root.addEventListener('click', function (event) {
            if (!PlayerUi.ready() || (event.target.closest && event.target.closest('.f, .pl-panel, .pl-shelf, .pl-upnext'))) return;
            if (PlayerUi.panel) return PlayerUi.closePanel();
            if (PlayerUi.resting) return PlayerUi.wake();
            PlayerUi.toggle();
        });
        // The wheel scrolls the Episodes row across.
        p.shelf.addEventListener('wheel', function (event) {
            var row = p.shelf.querySelector('.pl-cards');
            if (!row || !event.deltaY) return;
            event.preventDefault();
            row._left = undefined;
            row.scrollLeft += event.deltaY * 2;
        });
        return root;
    },

    /** A pill under the timeline: its icon, its name and what it's set to; OK opens its list. */
    pill: function (key, glyph, name, panel) {
        var value = h('span.pl-pill-value');
        var el = focusable(h('button.pl-pill', {}, icon(glyph), h('span', { text: name }), value), key, function () { PlayerUi.open(panel); });
        el._value = value;
        return el;
    },

    /** A movie or an episode playing, its picture there and nothing wrong. */
    ready: function () {
        return Player.what !== 'book' && !!Player.playback && !Player.trouble && Player.pictureShown;
    },

    /** What the remote speaks to: the trouble screen, a list, the controls, or what's in the corner. */
    layer: function () {
        var p = PlayerUi.parts;
        if (Player.trouble) return p.trouble;
        if (!PlayerUi.ready()) return p.idle;
        if (PlayerUi.panel === 'episodes') return p.shelf;
        if (PlayerUi.panel) return p.panel;
        if (PlayerUi.controls) return p.controls;
        return p.corner;
    },

    /** Drawn, and the highlight in what the remote now speaks to. */
    update: function () {
        Player.draw();
        var layer = PlayerUi.layer();
        if (!Player.onScreen() || App.dialog) return;
        if (!Nav.current || !layer.contains(Nav.current) || !Nav.visible(Nav.current)) {
            if (Nav.current && !layer.contains(Nav.current)) {
                Nav.current.classList.remove('focused');
                Nav.current = null;
            }
            Nav.enter(layer);
        }
    },

    touch: function () {
        PlayerUi.touched = Date.now();
    },

    /** The controls up, the highlight on Pause ("play") or the timeline ("timeline"), or where it was (null). */
    show: function (focus) {
        PlayerUi.controls = true;
        PlayerUi.resting = false;
        PlayerUi.touch();
        Player.draw();
        var p = PlayerUi.parts;
        if (focus === 'timeline') Nav.focus(p.timeline, { noScroll: true });
        else if (focus === 'play' || !Nav.current || !p.controls.contains(Nav.current)) Nav.focus(p.toggle, { noScroll: true });
        PlayerUi.update();
    },

    hide: function () {
        PlayerUi.controls = false;
        PlayerUi.panel = null;
        PlayerUi.hover = null;
        if (PlayerUi.scrubTo !== null) PlayerUi.cancelScrub();
        PlayerUi.update();
    },

    /** Paused a minute: the controls go, the mark stays. */
    rest: function () {
        PlayerUi.resting = true;
        PlayerUi.controls = false;
        PlayerUi.moveRest();
        PlayerUi.update();
    },

    wake: function () {
        PlayerUi.resting = false;
        PlayerUi.show('play');
    },

    /** It plays again: the Paused mark, if it showed, goes. */
    played: function () {
        if (!PlayerUi.resting) return;
        PlayerUi.resting = false;
        PlayerUi.update();
    },

    /** The mark somewhere else in the top left, so no part of the screen shows it for long. */
    moveRest: function () {
        PlayerUi.restMoved = Date.now();
        var el = PlayerUi.parts.rest;
        el.style.left = (96 + Math.round(Math.random() * 320)) + 'px';
        el.style.top = (64 + Math.round(Math.random() * 160)) + 'px';
    },

    open: function (panel) {
        PlayerUi.panelFrom = Nav.current;
        PlayerUi.panel = panel;
        PlayerUi.touch();
        var p = PlayerUi.parts;
        if (panel === 'episodes') {
            var found = PlayerLibrary.episodes(Player.playback.id);
            var playing = found && found.episodes.filter(function (e) { return e.id === Player.playback.id; })[0];
            PlayerUi.season = playing ? playing.season : found && found.episodes.length ? found.episodes[0].season : 1;
            PlayerUi.buildShelf();
        } else {
            p.panel.textContent = '';
            p.panel.appendChild(PlayerUi.buildPanel(panel));
        }
        Player.draw();
        var layer = PlayerUi.layer();
        if (Nav.current) Nav.current.classList.remove('focused');
        Nav.current = null;
        Nav.enter(layer);
    },

    closePanel: function () {
        var from = PlayerUi.panelFrom;
        PlayerUi.panel = null;
        PlayerUi.controls = true;
        PlayerUi.touch();
        Player.draw();
        if (from && PlayerUi.parts.controls.contains(from) && Nav.visible(from)) Nav.focus(from, { noScroll: true });
        PlayerUi.update();
    },

    /** Pause or play, from Pause, OK or a click: paused, the controls stay up. */
    toggle: function () {
        var pausing = !Player.video.paused;
        Player.togglePlay();
        if (pausing && !PlayerUi.controls) PlayerUi.show(null);
        PlayerUi.touch();
    },

    /** The first picture of a title came. A preview's "ask:" words show a state of the player for its picture. */
    started: function () {
        PlayerUi.update();
        if (Player.asked) return;
        Player.asked = true;
        var ask = Preview.word('ask');
        var length = Player.length();
        if (ask === 'paused') {
            Player.pause();
        } else if (ask === 'controls') {
            PlayerUi.previewHeld = true;
            PlayerUi.show('play');
        } else if (['subtitles', 'audio', 'quality', 'chapters', 'episodes'].indexOf(ask) >= 0) {
            Player.pause();
            setTimeout(function () {
                PlayerUi.show('play');
                // Opened from its pill, as the remote would, so closing it goes back there.
                if (Nav.visible(PlayerUi.parts[ask])) Nav.focus(PlayerUi.parts[ask], { noScroll: true });
                PlayerUi.open(ask);
            }, 300);
        } else if (ask === 'trouble') {
            Player.previewTrouble();
        } else if (ask === 'rest') {
            Player.pause();
            setTimeout(PlayerUi.rest, 300);
        } else if (ask === 'scrub') {
            PlayerUi.scrubFrom = Player.position();
            PlayerUi.scrubTo = Math.min(Player.position() + 360, length - 1);
            Player.draw();
        } else if (ask === 'pointer') {
            Nav.pointer = true;
            PlayerUi.show(null);
            PlayerUi.hover = length * 0.7;
            PlayerUi.pointerOver = true;
            Player.draw();
        } else if (ask === 'slow') {
            PlayerUi.previewSlow = true;
            Player.draw();
        }
    },

    /** Paused, the controls come up, unless Back put them away. */
    paused: function () {
        if (!PlayerUi.ready() || PlayerUi.controls || PlayerUi.resting || PlayerUi.panel) return;
        PlayerUi.show(null);
    },

    /** Skip Intro or Up Next came or went: it takes the highlight, as on Google TV. */
    offered: function () {
        PlayerUi.update();
        if (PlayerUi.ready() && !PlayerUi.controls && !PlayerUi.panel) {
            var layer = PlayerUi.layer();
            if (!Nav.current || !layer.contains(Nav.current)) Nav.enter(layer);
        }
    },

    troubled: function () {
        PlayerUi.controls = false;
        PlayerUi.panel = null;
        PlayerUi.resting = false;
        PlayerUi.hover = null;
        clearTimeout(PlayerUi.going);
        PlayerUi.scrubTo = null;
        Player.draw();
        if (Nav.current) Nav.current.classList.remove('focused');
        Nav.current = null;
        Nav.enter(PlayerUi.parts.trouble);
    },

    reset: function () {
        PlayerUi.controls = false;
        PlayerUi.panel = null;
        PlayerUi.panelFrom = null;
        PlayerUi.resting = false;
        PlayerUi.hover = null;
        PlayerUi.pointerOver = false;
        PlayerUi.previewSlow = false;
        PlayerUi.previewHeld = false;
        clearTimeout(PlayerUi.going);
        PlayerUi.scrubTo = null;
        PlayerUi.held = {};
        PlayerUi.seen = {};
        PlayerUi.drawn = {};
    },

    /** Every half second while a title plays: the controls go after five seconds, or a minute paused. */
    tick: function () {
        if (!PlayerUi.ready()) return;
        var now = Date.now();
        var idle = !PlayerUi.panel && PlayerUi.scrubTo === null;
        if (PlayerUi.controls && idle && !Player.video.paused && now - PlayerUi.touched > 5000 && !(Nav.pointer && PlayerUi.pointerOver)
                && !PlayerUi.previewHeld) {
            PlayerUi.hide();
        } else if (!PlayerUi.resting && idle && Player.video.paused && now - PlayerUi.touched > 60000) {
            // Paused a minute, with the controls up or put away: only the small moving mark stays on the screen.
            PlayerUi.rest();
        } else if (PlayerUi.resting && now - PlayerUi.restMoved > 20000) {
            PlayerUi.moveRest();
        }
    },

    back: function () {
        if (Player.trouble || !PlayerUi.ready()) return Player.close();
        if (PlayerUi.resting) return PlayerUi.wake();
        if (PlayerUi.panel) return PlayerUi.closePanel();
        if (PlayerUi.scrubTo !== null) return PlayerUi.cancelScrub();
        if (PlayerUi.controls) return PlayerUi.hide();
        Player.close();
    },

    /** Up Next shows in the corner, and has the remote. */
    upNextShown: function () {
        return Player.upNext !== null && !!Player.playback && !!Player.playback.next;
    },

    /** A slower stream to offer once the picture has waited six seconds for this one. */
    slowOffer: function () {
        var waited = PlayerUi.previewSlow ? 7000 : Player.waitingSince ? Date.now() - Player.waitingSince : 0;
        return waited > 6000 ? Player.lowerQuality() : null;
    },

    /** The remote: true when the player took the key, false for the highlight to move or OK to press. */
    key: function (key, event) {
        var now = Date.now();
        var repeat = !!(event && event.repeat) || (PlayerUi.held[key] !== undefined && now - (PlayerUi.seen[key] || 0) < 400);
        if (!repeat) PlayerUi.held[key] = now;
        PlayerUi.seen[key] = now;
        var ready = PlayerUi.ready();
        var video = Player.video;
        // The media keys, wherever the highlight is.
        if (key === 'playPause') {
            if (!repeat && ready) PlayerUi.toggle();
            return true;
        }
        if (key === 'play') { if (ready) Player.resume(); return true; }
        if (key === 'pause') {
            if (ready) {
                Player.pause();
                if (!PlayerUi.controls) PlayerUi.show('play');
            }
            return true;
        }
        if (key === 'stop') { Player.close(); return true; }
        if (key === 'rewind' || key === 'forward') {
            if (ready) {
                // From the Paused mark: the controls come back, so the mark returns a minute after the move.
                if (PlayerUi.resting) PlayerUi.wake();
                PlayerUi.nudge(key === 'forward', key, repeat);
            }
            return true;
        }
        if (key === 'back') return false;
        if (Player.trouble) return false;
        if (!ready) return true;     // Starting: only Back.
        if (PlayerUi.resting) {
            if (!repeat) PlayerUi.wake();
            return true;
        }
        PlayerUi.touch();
        if (PlayerUi.panel) return false;
        if (!PlayerUi.controls) {
            if (PlayerUi.upNextShown()) {
                if (key === 'up' || key === 'down') {
                    if (!repeat) PlayerUi.show(key === 'up' ? 'timeline' : 'play');
                    return true;
                }
                return false;
            }
            if (key === 'ok') {
                // With the pointer showing, OK is a click where it points: on the picture, that pauses or plays.
                if (Nav.pointer || repeat) return Nav.pointer ? false : true;
                var offer = PlayerUi.slowOffer();
                if (PlayerUi.scrubTo !== null) PlayerUi.go();
                else if (Player.skippable) Player.skip();
                else if (offer) Player.chooseQuality(offer);
                // Paused with the controls put away by Back, OK plays on.
                else if (video.paused) Player.resume();
                else {
                    Player.pause();
                    PlayerUi.show('play');
                }
                return true;
            }
            if (key === 'left' || key === 'right') {
                PlayerUi.nudge(key === 'right', key, repeat);
                return true;
            }
            if (key === 'up' || key === 'down') {
                if (!repeat) PlayerUi.show(key === 'up' ? 'timeline' : 'play');
                return true;
            }
            return true;
        }
        if (Nav.current === PlayerUi.parts.timeline) {
            if (key === 'left' || key === 'right') {
                PlayerUi.nudge(key === 'right', key, repeat);
                return true;
            }
            if (key === 'ok' && !Nav.pointer) {
                if (!repeat) PlayerUi.timelineOk();
                return true;
            }
        }
        return false;
    },

    keyUp: function (key) {
        delete PlayerUi.held[key];
        if (PlayerUi.scrubTo === null) return false;
        if (((key === 'left' || key === 'right') && !PlayerUi.controls) || key === 'rewind' || key === 'forward') PlayerUi.letGo();
        return false;
    },

    /** Left or Right: ten seconds a press; held, 30 seconds, then a minute, then two, four times a second. */
    nudge: function (forward, key, repeat) {
        var length = Math.max(Player.length(), 1);
        var now = Date.now();
        if (repeat && now - PlayerUi.lastStep < 250) return;
        PlayerUi.lastStep = now;
        var held = repeat ? now - (PlayerUi.held[key] || now) : 0;
        var step = !repeat ? 10 : held < 2500 ? 30 : held < 5000 ? 60 : 120;
        PlayerUi.step(forward ? step : -step, length);
    },

    step: function (seconds, length) {
        if (PlayerUi.scrubTo === null) PlayerUi.scrubFrom = Player.position();
        var from = PlayerUi.scrubTo !== null ? PlayerUi.scrubTo : Player.position();
        PlayerUi.scrubTo = Math.max(0, Math.min(from + seconds, Math.max(length - 1, 0)));
        clearTimeout(PlayerUi.going);
        PlayerUi.touch();
        Player.draw();
    },

    /** The wheel over the timeline: ten seconds a notch, and it goes there once the wheel stops. */
    wheel: function (delta) {
        if (!PlayerUi.ready() || !delta) return;
        PlayerUi.wheelSum += delta;
        var notches = 0;
        while (Math.abs(PlayerUi.wheelSum) >= 40) {
            notches += PlayerUi.wheelSum > 0 ? 1 : -1;
            PlayerUi.wheelSum -= (PlayerUi.wheelSum > 0 ? 1 : -1) * Math.max(40, Math.min(Math.abs(PlayerUi.wheelSum), 120));
        }
        if (!notches) return;
        PlayerUi.wheelSum = 0;
        PlayerUi.step(notches * 10, Math.max(Player.length(), 1));
        PlayerUi.letGo();
    },

    /** Let go: it goes there a moment later, so presses in a row add up. */
    letGo: function () {
        clearTimeout(PlayerUi.going);
        PlayerUi.going = setTimeout(PlayerUi.go, 600);
    },

    go: function () {
        clearTimeout(PlayerUi.going);
        var to = PlayerUi.scrubTo;
        PlayerUi.scrubTo = null;
        if (to !== null) Player.seekTo(to);
        Player.draw();
    },

    cancelScrub: function () {
        clearTimeout(PlayerUi.going);
        PlayerUi.scrubTo = null;
        Player.draw();
    },

    /** OK or a click on the timeline: plays from the place clicked or moved to, else pauses or plays. */
    timelineOk: function () {
        var clicked = PlayerUi.clicked;
        PlayerUi.clicked = null;
        if (clicked && Date.now() - clicked.when < 600) {
            PlayerUi.cancelScrub();
            Player.seekTo(clicked.at);
            Player.resume();
        } else if (PlayerUi.scrubTo !== null) {
            PlayerUi.go();
            Player.resume();
        } else {
            PlayerUi.toggle();
        }
        PlayerUi.touch();
    },

    /** The place at a point across the timeline. */
    timeAt: function (x) {
        var r = PlayerUi.parts.bar.getBoundingClientRect();
        var fraction = r.width > 0 ? Math.max(0, Math.min(1, (x - r.left) / r.width)) : 0;
        return fraction * Math.max(Player.length(), 0);
    },

    // Drawing

    hideAll: function () {
        var p = PlayerUi.parts;
        Player.el.classList.remove('controls', 'scrub-only', 'resting', 'lifted', 'shelf-open', 'panel-open', 'waiting', 'previewing');
        [p.starting, p.trouble, p.loading, p.notice, p.rest, p.panel, p.shelf, p.corner].forEach(function (el) { el.classList.remove('shown'); });
    },

    draw: function () {
        var p = PlayerUi.parts;
        var el = Player.el;
        var playback = Player.playback;
        var trouble = Player.trouble;
        var ready = PlayerUi.ready();
        var startingShown = !trouble && (Player.starting || (!!playback && !Player.pictureShown) || Preview.word('ask') === 'starting');
        p.starting.classList.toggle('shown', startingShown);
        if (startingShown) PlayerUi.drawStarting();
        p.trouble.classList.toggle('shown', !!trouble);
        if (trouble) PlayerUi.drawTrouble();
        var scrubOnly = ready && !PlayerUi.controls && PlayerUi.scrubTo !== null;
        el.classList.toggle('controls', ready && PlayerUi.controls);
        el.classList.toggle('scrub-only', scrubOnly);
        el.classList.toggle('resting', ready && PlayerUi.resting);
        el.classList.toggle('panel-open', ready && !!PlayerUi.panel && PlayerUi.panel !== 'episodes');
        el.classList.toggle('shelf-open', ready && PlayerUi.panel === 'episodes');
        el.classList.toggle('lifted', ready && (PlayerUi.controls || scrubOnly));
        p.panel.classList.toggle('shown', ready && !!PlayerUi.panel && PlayerUi.panel !== 'episodes');
        p.shelf.classList.toggle('shown', ready && PlayerUi.panel === 'episodes');
        p.rest.classList.toggle('shown', ready && PlayerUi.resting);
        var loading = playback && !trouble && (Player.switching || (Player.pictureShown && Player.waitingSince && Date.now() - Player.waitingSince > 1000))
            ? Player.switching || 'Loading…' : null;
        p.loading.classList.toggle('shown', !!loading && !startingShown);
        if (loading) set(p.loadingWords, loading);
        p.notice.classList.toggle('shown', !!Player.notice && ready && !PlayerUi.resting);
        if (Player.notice) set(p.notice, Player.notice);
        if (!playback || !ready && !Player.switching) {
            p.corner.classList.remove('shown');
            el.classList.remove('previewing');
            return;
        }
        PlayerUi.drawControls(playback);
        PlayerUi.drawCorner(playback);
        if (PlayerUi.resting) set(p.restWhat, clock(Player.position()) + ' · ' + playback.title);
    },

    drawControls: function (playback) {
        var p = PlayerUi.parts;
        var video = Player.video;
        set(p.kicker, playback.subtitle);
        set(p.title, playback.title);
        var now = new Date();
        var length = Math.max(Player.length(), 1);
        var time = Player.position();
        set(p.now, timeOfDay(now));
        set(p.ends, 'Ends at ' + timeOfDay(new Date(now.getTime() + Math.max(0, length - time) * 1000)));
        set(p.stream, [playback.stream, playback.network === 'home' ? 'Home network' : playback.network === 'away' ? 'Away' : null]
            .filter(Boolean).join(' · '));

        var scrub = PlayerUi.scrubTo;
        var shownAt = Math.max(0, Math.min(scrub !== null ? scrub : time, length));
        var percent = function (seconds) { return (Math.max(0, Math.min(1, seconds / length)) * 100) + '%'; };
        p.played.style.width = percent(shownAt);
        p.knob.style.left = percent(shownAt);
        var buffered = 0;
        try {
            for (var i = 0; i < video.buffered.length; i++) {
                if (video.buffered.start(i) <= time + 1) buffered = Math.max(buffered, video.buffered.end(i));
            }
        } catch (error) { /* Nothing buffered yet. */ }
        p.buffered.style.width = percent(buffered);
        // Where it plays now, while the place moves.
        p.ghost.classList.toggle('shown', scrub !== null);
        p.ghost.style.left = percent(time);
        var hover = Nav.pointer && PlayerUi.controls ? PlayerUi.hover : null;
        p.hoverLine.classList.toggle('shown', hover !== null);
        p.hoverFill.classList.toggle('shown', hover !== null && hover > time);
        if (hover !== null) {
            p.hoverLine.style.left = percent(hover);
            p.hoverFill.style.width = percent(hover);
        }
        p.bar.classList.toggle('hover', hover !== null);
        p.timeline.classList.toggle('moving', scrub !== null);
        // The chapters' starts, as gaps in the bar.
        var ticks = playback.chapters.length > 1 ? playback.chapters.slice(1).map(function (c) { return c.start; }).join(',') + '/' + Math.round(length) : '';
        if (PlayerUi.drawn.ticks !== ticks) {
            PlayerUi.drawn.ticks = ticks;
            p.ticks.textContent = '';
            if (ticks) playback.chapters.slice(1).forEach(function (chapter) {
                p.ticks.appendChild(h('div.pl-tick', { style: { left: percent(chapter.start) } }));
            });
        }
        set(p.elapsed, clock(shownAt));
        set(p.chapter, playback.chapters.length > 1 ? (playback.chapters[chapterAt(playback, shownAt)] || {}).title || '' : '');
        set(p.remaining, '-' + clock(Math.max(0, length - shownAt)));

        // The picture of the place moved to, or under the pointer.
        var previewAt = scrub !== null ? scrub : hover;
        p.preview.classList.toggle('shown', previewAt !== null);
        // The subtitles there would be under the picture of the place, and are of where it was anyway.
        Player.el.classList.toggle('previewing', previewAt !== null);
        if (previewAt !== null) {
            var picture = Thumbs.at(playback, previewAt, 448);
            p.shot.classList.toggle('shown', !!picture);
            if (picture) {
                p.shot.style.backgroundImage = picture.image;
                p.shot.style.backgroundSize = picture.size;
                p.shot.style.backgroundPosition = picture.position;
            }
            set(p.at, clock(previewAt));
            if (scrub !== null) {
                var moved = scrub - PlayerUi.scrubFrom;
                set(p.where, (moved < 0 ? '−' : '+') + distance(Math.abs(moved)));
            } else {
                set(p.where, 'Click to play from here');
            }
            var width = p.bar.offsetWidth || 1728;
            var x = Math.max(0, Math.min(1, previewAt / length)) * width;
            p.preview.style.left = Math.max(0, Math.min(width - 448, x - 224)) + 'px';
        }

        var state = video.paused ? 'play' : 'pause';
        if (p.toggle._state !== state) {
            p.toggle._state = state;
            p.toggle.textContent = '';
            p.toggle.appendChild(icon(state));
        }
        PlayerUi.showPill(p.subtitles, playback.subtitles.length > 0, Player.subtitles ? TrackRules.subtitlesName(Player.subtitles) : 'Off');
        var audio = TrackRules.playingAudio(playback);
        PlayerUi.showPill(p.audio, playback.audio.length > 1, audio ? TrackRules.audioName(audio, playback) : '');
        PlayerUi.showPill(p.quality, true, Player.qualityName(Player.cap));
        var episodes = playback.what === 'episode' && !!PlayerLibrary.episodes(playback.id);
        PlayerUi.showPill(p.episodes, episodes, '');
        PlayerUi.showPill(p.chapters, !episodes && playback.chapters.length > 1, '');
    },

    showPill: function (pill, shown, value) {
        pill.classList.toggle('hidden', !shown);
        set(pill._value, value);
    },

    /** Skip Intro, Up Next or a slower stream, bottom right, while the controls are down. */
    drawCorner: function (playback) {
        var p = PlayerUi.parts;
        var open = !PlayerUi.controls && !PlayerUi.panel && PlayerUi.scrubTo === null && !PlayerUi.resting;
        var segment = Player.skippable;
        var offer = PlayerUi.slowOffer();
        var kind = !open ? '' : PlayerUi.upNextShown() ? 'next:' + playback.next.id : segment ? 'skip:' + segment.kind
            : offer ? 'slow:' + offer : '';
        p.corner.classList.toggle('shown', !!kind);
        if (PlayerUi.drawn.corner !== kind) {
            PlayerUi.drawn.corner = kind;
            p.corner.textContent = '';
            if (kind.indexOf('next:') === 0) p.corner.appendChild(PlayerUi.buildUpNext(playback.next));
            else if (kind.indexOf('skip:') === 0) {
                p.drain = h('div.pl-drain');
                p.corner.appendChild(focusable(h('button.pl-action', {}, p.drain, icon('next'),
                    h('span', { text: segment.kind === 'recap' ? 'Skip Recap' : 'Skip Intro' })), 'pl-skip', Player.skip));
            } else if (kind.indexOf('slow:') === 0) {
                p.corner.appendChild(h('div.pl-slow', {}, h('div.pl-note', { text: 'The network is slow here.' }),
                    focusable(h('button.pl-action', {}, icon('tune'), h('span', { text: 'Play at ' + Math.round(offer / 1000000) + ' Mbps' })),
                        'pl-slower', function () { Player.chooseQuality(offer); })));
            }
            if (kind && !PlayerUi.controls) {
                var layer = PlayerUi.layer();
                if (layer === p.corner && Player.onScreen() && !App.dialog) {
                    if (Nav.current) Nav.current.classList.remove('focused');
                    Nav.current = null;
                    Nav.enter(p.corner);
                }
            }
        }
        if (kind.indexOf('skip:') === 0 && segment) {
            var left = (segment.end - Player.position()) / Math.max(segment.end - segment.start, 1);
            p.drain.style.width = (Math.max(0, Math.min(1, left)) * 100) + '%';
        }
        if (kind.indexOf('next:') === 0) {
            var count = Preferences.playNextEpisode && Player.upNext > 0;
            set(p.nextPlay._words, count ? 'Play in ' + Player.upNext : 'Play');
            p.nextPlay._fill.style.width = count ? ((1 - Player.upNext / Player.COUNTDOWN) * 100) + '%' : '0';
        }
    },

    /** The next episode, once the credits start: its picture and name, Play with the seconds left filling it, and
     *  Watch Credits. Play has the remote. */
    buildUpNext: function (next) {
        var p = PlayerUi.parts;
        var found = PlayerLibrary.episode(next.id);
        var episode = found && found.episode;
        var still = (episode && episode.still) || (found && found.show && found.show.backdrop ? 'wide:' + found.show.backdrop : null);
        var fill = h('div.pl-fill');
        var words = h('span', { text: 'Play' });
        p.nextPlay = focusable(h('button.pl-card-button.primary', {}, fill, icon('play'), words), 'pl-next-play', Player.playNext);
        p.nextPlay._fill = fill;
        p.nextPlay._words = words;
        p.nextPlay.setAttribute('data-first', '');
        return h('div.pl-upnext', {},
            h('div.pl-upnext-still', {}, picture(pictureUrl(still)),
                episode && episode.runtime > 0 ? h('span.pl-upnext-length', { text: runtime(episode.runtime) }) : null),
            h('div.pl-upnext-body', {},
                h('div.pl-upnext-label', { text: 'Up next · ' + next.subtitle.split(' · ').pop() }),
                h('div.pl-upnext-name', { text: next.title }),
                h('div.pl-upnext-buttons', { attrs: { 'data-row': '' } }, p.nextPlay,
                    focusable(h('button.pl-card-button', {}, h('span', { text: 'Watch Credits' })), 'pl-credits', Player.watchCredits))));
    },

    /** The title's own picture with its name, where it starts and a spinner, until the first frame of it comes. */
    drawStarting: function () {
        var shown = PlayerLibrary.shown(Player.what, Player.id, Player.playback) || { kicker: '', title: '', backdrop: null };
        var playback = Player.playback;
        var at = Player.startsAt > 1 ? Player.startsAt
            : !playback && !Player.fromStart && shown.resume > 1 ? shown.resume : null;
        var length = playback && playback.duration > 0 ? playback.duration : shown.length || null;
        var key = [Player.what, Player.id, shown.title, shown.backdrop, at && Math.floor(at), length && Math.floor(length)].join('|');
        if (PlayerUi.drawn.starting === key) return;
        PlayerUi.drawn.starting = key;
        var p = PlayerUi.parts;
        p.starting.textContent = '';
        add(p.starting, [
            picture(pictureUrl(shown.backdrop), 'pl-backdrop'),
            h('div.pl-starting-shade'),
            h('div.pl-over', {},
                shown.kicker ? h('div.pl-over-kicker', { text: shown.kicker }) : null,
                h('div.pl-over-title', { text: shown.title }),
                h('div.pl-over-line', {}, h('div.spinner'),
                    h('span', { text: at !== null && length ? 'Resuming at ' + clock(at) + ' · ' + timeLeft(length - at)
                        : at !== null ? 'Resuming at ' + clock(at) : 'From the start' })),
                at !== null && length ? h('div.pl-resume', {}, h('div', { style: { width: Math.max(2, Math.min(100, at / length * 100)) + '%' } })) : null),
            h('div.pl-hint', {}, h('span.pl-key', { text: 'BACK' }), h('span', { text: 'Cancel' })),
        ]);
    },

    /** Why it isn't playing, over the title's picture: plain words, the cause in small ones, and what can be done. */
    drawTrouble: function () {
        var trouble = Player.trouble;
        var lower = Player.lowerQuality();
        var key = [trouble.words, trouble.detail, trouble.at, lower].join('|');
        if (PlayerUi.drawn.trouble === key) return;
        PlayerUi.drawn.trouble = key;
        var shown = PlayerLibrary.shown(Player.what, Player.id, Player.playback) || {};
        var playback = Player.playback;
        // What it was: the film's name, or the show's with the episode ("Show · S1 E3").
        var name = Player.what === 'episode' ? shown.kicker || (playback && playback.subtitle) : shown.title || (playback && playback.title);
        var kicker = [name, trouble.at > 1 ? 'stopped at ' + clock(trouble.at) : null].filter(Boolean).join(' · ');
        var again = focusable(h('button.pl-card-button.primary.big', {}, icon('again'), h('span', { text: 'Try Again' })), 'pl-again',
            function () { Player.tryAgain(); });
        again.setAttribute('data-first', '');
        var p = PlayerUi.parts;
        p.trouble.textContent = '';
        add(p.trouble, [
            picture(pictureUrl(shown.backdrop), 'pl-backdrop.blurred'),
            h('div.pl-trouble-shade'),
            h('div.pl-trouble-words', {},
                kicker ? h('div.pl-over-kicker', { text: kicker }) : null,
                h('div.pl-fail', {}, icon('warning'), h('span', { text: 'This didn’t play' })),
                h('p.pl-fail-words', { text: trouble.words }),
                trouble.detail ? h('p.pl-fail-detail', { text: trouble.detail }) : null,
                h('div.pl-fail-buttons', { attrs: { 'data-row': '' } }, again,
                    lower ? focusable(h('button.pl-card-button.big', {}, h('span', { text: 'Play at ' + Math.round(lower / 1000000) + ' Mbps' })),
                        'pl-lower', function () { Player.tryAgain(lower); }) : null,
                    focusable(h('button.pl-card-button.big', {}, h('span', { text: 'Back' })), 'pl-leave', function () { Player.close(); }))),
        ]);
        if (Player.onScreen() && !App.dialog && (!Nav.current || !p.trouble.contains(Nav.current))) {
            if (Nav.current) Nav.current.classList.remove('focused');
            Nav.current = null;
            Nav.focus(again, { noScroll: true });
        }
    },

    /** A list of choices over the right of the picture, the one playing ticked and highlighted first. */
    buildPanel: function (panel) {
        var playback = Player.playback;
        var show = playback.what === 'episode' && playback.subtitle ? playback.subtitle.split(' · ')[0] : null;
        var choices = [];
        var title, under = null, foot = null;
        var choose = function (pick) {
            return function () {
                PlayerUi.closePanel();
                pick();
            };
        };
        if (panel === 'subtitles') {
            title = 'Subtitles';
            var now = Player.subtitles;
            choices.push({ name: 'Off', chosen: !now, pick: choose(function () { Player.chooseSubtitles(null); }) });
            playback.subtitles.filter(function (s) { return !s.burnIn; }).forEach(function (s) {
                choices.push({ name: s.title || TrackRules.subtitlesName(s), chosen: now === s,
                               note: s.forced ? 'Only lines in other languages' : TrackRules.isForDeaf(s.title) ? 'With sounds, for the deaf and hard of hearing' : null,
                               pick: choose(function () { Player.chooseSubtitles(s); }) });
            });
            playback.subtitles.filter(function (s) { return s.burnIn; }).forEach(function (s) {
                choices.push({ name: TrackRules.subtitlesName(s), chosen: now === s, group: 'In the picture',
                               note: 'Drawn into the picture, so the stream starts again from here',
                               pick: choose(function () { Player.chooseSubtitles(s); }) });
            });
            var language = TrackRules.languageName(Preferences.subtitleLanguage);
            under = show ? 'For ' + show + ', kept for its other episodes too.' : null;
            foot = 'Settings: ' + (Preferences.subtitles === 'always' ? 'Always, in ' + language
                : Preferences.subtitles === 'off' ? 'Off' : 'Automatic, in ' + language + ': on when the audio is in another language') + '.';
        } else if (panel === 'audio') {
            title = 'Audio';
            playback.audio.forEach(function (audio) {
                var original = playback.original && TrackRules.sameLanguage(audio.language, playback.original);
                choices.push({ name: TrackRules.audioName(audio, playback), chosen: audio.index === Player.audioChoice,
                               note: [original ? 'Original' : null, TrackRules.details(audio.title, audio.language) || null].filter(Boolean).join(' · ') || null,
                               pick: choose(function () { Player.chooseAudio(audio); }) });
            });
            under = Connection.serverName() + ' streams one language at a time.';
            foot = 'Another language starts the stream again from ' + clock(Player.position()) + ', in a second or two.' +
                (show ? ' Kept for ' + show + '.' : '');
        } else if (panel === 'quality') {
            title = 'Quality';
            Preferences.qualities.forEach(function (quality) {
                var value = quality[0];
                choices.push({ name: quality[1], chosen: value === Player.cap,
                               note: value === -1 ? (playback.stream ? 'Now: ' + playback.stream : 'The most your connection carries')
                                   : value === 0 ? 'The file as it is' : 'At most ' + (value / 1000000) + ' megabits a second',
                               pick: choose(function () { Player.chooseQuality(value); }) });
            });
            under = playback.network === 'home' ? 'On the home network.' : playback.network === 'away' ? 'Away from home.' : null;
            foot = 'Changes what plays from here. Settings’ Quality stays as it is.';
        } else {
            title = 'Chapters';
            var playing = chapterAt(playback, Player.position());
            playback.chapters.forEach(function (chapter, index) {
                choices.push({ name: chapter.title || 'Chapter ' + (index + 1), note: clock(chapter.start), chosen: index === playing,
                               pick: choose(function () { Player.seekTo(chapter.start); }) });
            });
        }
        var list = h('div.pl-choices', { attrs: { 'data-scroll': 'y', 'data-follow': 'needed', 'data-margin': '96' } });
        var group = null;
        choices.forEach(function (choice, index) {
            if (choice.group && choice.group !== group) list.appendChild(h('div.pl-group', { text: choice.group }));
            group = choice.group || null;
            var row = focusable(h('div.pl-choice' + (choice.chosen ? '.chosen' : ''), {},
                h('div.pl-choice-words', {}, h('div.pl-choice-name', { text: choice.name }),
                    choice.note ? h('div.pl-choice-note', { text: choice.note }) : null),
                choice.chosen ? icon('check') : null), 'pl-choice-' + index, choice.pick);
            if (choice.chosen) row.setAttribute('data-first', '');
            list.appendChild(row);
        });
        var el = h('div.pl-panel-in', {}, h('h3', { text: title }), under ? h('div.pl-panel-under', { text: under }) : null, list,
            foot ? h('div.pl-panel-foot', { text: foot }) : null);
        el._enter = function () { return list.querySelector('.f[data-first]') || list.querySelector('.f'); };
        return el;
    },

    /** The season's episodes along the bottom, the one playing marked; choosing one plays it. Other seasons above them. */
    buildShelf: function () {
        var p = PlayerUi.parts;
        var playback = Player.playback;
        var found = PlayerLibrary.episodes(playback.id);
        p.shelf.textContent = '';
        if (!found) return;
        var seasons = [];
        found.episodes.forEach(function (e) { if (seasons.indexOf(e.season) < 0) seasons.push(e.season); });
        seasons.sort(function (a, b) { return (a === 0 ? 1e9 : a) - (b === 0 ? 1e9 : b); });
        var inSeason = found.episodes.filter(function (e) { return e.season === PlayerUi.season; });
        var start = null;
        var cards = inSeason.map(function (episode) {
            var playing = episode.id === playback.id;
            var span = episode.runtime * 60;
            var part = playing ? Player.position() / Math.max(Player.length(), 1) : episode.played ? 1
                : episode.position > 0 && span > 0 ? episode.position / span : null;
            var note = playing ? timeLeft(Player.length() - Player.position())
                : episode.position > 0 && !episode.played && span > 0 ? timeLeft(span - episode.position)
                : runtime(episode.runtime);
            var card = focusable(h('div.pl-ep', {},
                h('div.pl-ep-still', {}, picture(pictureUrl(episode.still || (found.show && found.show.backdrop ? 'wide:' + found.show.backdrop : null))),
                    part !== null ? h('div.pl-ep-progress', {}, h('div', { style: { width: Math.max(2, Math.min(100, part * 100)) + '%' } })) : null,
                    playing ? h('span.pl-ep-tag', { text: 'Playing' }) : null),
                h('div.pl-ep-title', { text: episode.title || 'Episode ' + episode.number }),
                h('div.pl-ep-line', { text: 'E' + episode.number + (note ? ' · ' + note : '') })), 'pl-ep-' + episode.id, function () {
                PlayerUi.closePanel();
                if (!playing) Player.play('episode', episode.id);
            });
            if (playing) start = card;
            return card;
        });
        if (!start && cards.length) start = cards[0];
        if (start) start.setAttribute('data-first', '');
        var name = function (number) { return number === 0 ? 'Specials' : 'Season ' + number; };
        var chips = seasons.map(function (number) {
            return focusable(h('button.pl-chip' + (number === PlayerUi.season ? '.chosen' : ''), { text: name(number) }), 'pl-season-' + number, function () {
                if (number === PlayerUi.season) return;
                PlayerUi.season = number;
                PlayerUi.buildShelf();
                Nav.current = null;
                Nav.enter(p.shelf);
            });
        });
        var row = h('div.pl-cards', { attrs: { 'data-row': '', 'data-key': 'pl-cards', 'data-scroll': 'x', 'data-margin': '96' } }, cards);
        add(p.shelf, [h('div.pl-seasons', { attrs: { 'data-row': '', 'data-key': 'pl-seasons' } }, chips), row]);
        p.shelf._enter = function () { return start; };
        if (start) setTimeout(function () { Nav.scrollAcross(row, start, true); }, 0);
    },
};

/** What the starting screen and Up Next show of a title before the server answers: from the library this TV read. */
var PlayerLibrary = {
    /** An episode by its ID, and its show: {show, episode}. */
    episode: function (id) {
        var found = null;
        Object.keys(Store.episodes || {}).some(function (tvdb) {
            var episode = (Store.episodes[tvdb].episodes || []).filter(function (e) { return e.id === id; })[0];
            if (episode) found = { show: PlayerLibrary.show(tvdb), episode: episode };
            return !!found;
        });
        return found;
    },

    /** The show an episode is in, by any of its episodes, and its episodes: {show, episodes}. */
    episodes: function (id) {
        var found = null;
        Object.keys(Store.episodes || {}).some(function (tvdb) {
            var episodes = Store.episodes[tvdb].episodes || [];
            if (episodes.some(function (e) { return e.id === id; })) found = { show: PlayerLibrary.show(tvdb), episodes: episodes };
            return !!found;
        });
        return found;
    },

    show: function (tvdb) {
        var shows = (Store.library && Store.library.shows) || [];
        return shows.filter(function (s) { return String(s.tvdbId) === String(tvdb); })[0] || null;
    },

    /** {kicker, title, backdrop, resume, length} of a movie or an episode. */
    shown: function (what, id, playback) {
        if (!id) return null;
        if (what === 'movie') {
            var movie = ((Store.library && Store.library.movies) || []).filter(function (m) { return String(m.tmdbId) === String(id); })[0];
            return {
                kicker: playback ? playback.subtitle : movie && movie.year > 0 ? String(movie.year) : '',
                title: playback ? playback.title : movie ? movie.title : '',
                backdrop: movie && movie.backdrop ? 'wide:' + movie.backdrop : null,
                resume: movie && movie.viewing ? movie.viewing.resumeAt : null,
                length: movie && movie.runtime > 0 ? movie.runtime * 60 : null,
            };
        }
        var found = PlayerLibrary.episode(id);
        var show = found && found.show;
        var episode = found && found.episode;
        return {
            kicker: playback ? playback.subtitle : show && episode ? show.title + ' · S' + episode.season + ' E' + episode.number : '',
            title: playback ? playback.title : episode ? episode.title : '',
            backdrop: show && show.backdrop ? 'wide:' + show.backdrop : episode ? episode.still : null,
            resume: episode && !episode.played && episode.position > 0 ? episode.position : null,
            length: episode && episode.runtime > 0 ? episode.runtime * 60 : null,
        };
    },
};

/** Text, set only when it changed: the player draws several times a second. */
function set(el, text) {
    text = text === null || text === undefined ? '' : String(text);
    if (el.textContent !== text) el.textContent = text;
}

/** "9:12 PM", as this TV shows the time of day. */
function timeOfDay(date) {
    try {
        return date.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
    } catch (error) {
        return date.getHours() + ':' + (date.getMinutes() < 10 ? '0' : '') + date.getMinutes();
    }
}

/** "6 min", "40 s" or "1 hr 5 min": how far the place moved. */
function distance(seconds) {
    if (seconds < 60) return Math.floor(seconds) + ' s';
    if (seconds < 3600) return Math.floor(seconds / 60) + ' min';
    return Math.floor(seconds / 3600) + ' hr ' + Math.floor(seconds / 60 % 60) + ' min';
}
