/*
 * The server, as the LG TV app reaches it: through the app's own service on the TV (webos/service), which speaks the
 * door's HTTPS with the certificate pinned. As the Google TV app's FrontDoor.kt, Store.kt and Models.kt.
 */

/**
 * Words a preview starts the app with, for tests/lgtv-screens.py: ?state=tab:movies%20open:movie, or the launch's
 * {"state": ...}. Only when the app is served for trying it (webos/serve.js) or built for testing (webos/build.sh
 * --test), never in the app for a TV, where another app could start Prism with its own server.
 */
var Preview = {
    words: {},
    read: function () {
        if (!Bridge.isDev() && !window.PRISM_TESTING) return;
        var state = new URLSearchParams(location.search).get('state') || '';
        if (!state) {
            try {
                var system = window.webOSSystem || window.PalmSystem;
                state = String(JSON.parse((system && system.launchParams) || '{}').state || '');
            } catch (error) { /* No words. */ }
        }
        state.split(' ').forEach(function (word) {
            var colon = word.indexOf(':');
            if (colon > 0) Preview.words[word.slice(0, colon)] = word.slice(colon + 1);
        });
    },
    word: function (key) { return Object.prototype.hasOwnProperty.call(Preview.words, key) ? Preview.words[key] : null; },
};

/**
 * The TV's bus (Luna), to the app's service and the TV's own: as LG's webOSTV.js does it, with PalmServiceBridge. Served
 * for trying in a browser (webos/serve.js), the service's methods are its /luna/ addresses instead.
 */
var Bridge = {
    isDev: function () {
        return (location.protocol === 'http:' && (location.hostname === '127.0.0.1' || location.hostname === 'localhost'));
    },

    appId: function () {
        var system = window.webOSSystem || window.PalmSystem;
        var id = system && system.identifier ? String(system.identifier).split(' ')[0] : '';
        return id || 'com.example.prism';
    },

    /** One call: resolves the reply, or rejects with {errorCode, errorText}. */
    luna: function (uri, parameters, seconds) {
        return new Promise(function (resolve, reject) {
            if (typeof PalmServiceBridge === 'undefined') return reject({ errorCode: 'noBus', errorText: 'Not on a TV.' });
            var done = false;
            var bridge = new PalmServiceBridge();
            var timer = setTimeout(function () {
                if (done) return;
                done = true;
                try { bridge.cancel(); } catch (error) { /* Gone already. */ }
                reject({ errorCode: 'noAnswer', errorText: 'No answer in time.' });
            }, (seconds || 30) * 1000);
            bridge.onservicecallback = function (text) {
                if (done) return;
                done = true;
                clearTimeout(timer);
                var reply;
                try { reply = JSON.parse(text); } catch (error) { return reject({ errorCode: 'noAnswer', errorText: 'Unreadable.' }); }
                if (reply.returnValue === false) reject(reply);
                else resolve(reply);
            };
            bridge.call(uri, JSON.stringify(parameters || {}));
            Bridge.keep.push(bridge);     // Kept until it answers, so it isn't collected first.
            setTimeout(function () { Bridge.keep.splice(Bridge.keep.indexOf(bridge), 1); }, (seconds || 30) * 1000 + 1000);
        });
    },
    keep: [],

    /** The app's own service: "request" or "discover". */
    service: function (method, parameters, seconds) {
        if (!Bridge.isDev()) return Bridge.luna('luna://' + Bridge.appId() + '.service/' + method, parameters, seconds);
        return fetch('/luna/' + method, {
            method: 'POST', body: JSON.stringify(parameters),
            headers: { 'Content-Type': 'application/json', 'X-Prism-Dev': '1' },
        }).then(function (response) { return response.json(); }).then(function (reply) {
            if (reply.returnValue === false) throw reply;
            return reply;
        }, function () { throw { errorCode: 'noAnswer', errorText: 'The service is not running.' }; });
    },
};

/** Why the server gave no answer, in words the screens show. */
function Failure(kind, message) {
    var error = new Error(message);
    error.kind = kind;
    return error;
}

/**
 * A server's door for TVs on the home network: this TV trusts the certificate it sees the first time it reaches the
 * server, keeps it with its pairing, and refuses any other after, as the Google TV and Apple TV apps do.
 */
var Pins = {
    PORT: 4173,
    seen: {},

    origin: function (server) {
        var match = /^https:\/\/(\[[^\]]+\]|[^\/:]+)(?::(\d+))?/i.exec(server || '');
        return match ? 'https://' + match[1].toLowerCase() + ':' + (match[2] || '443') : null;
    },

    /** The certificate to ask for: the pairing's for its server, else the one seen there since the app started. */
    expected: function (server) {
        var origin = Pins.origin(server);
        var pairing = Connection.pairing;
        if (pairing && pairing.pin && Pins.origin(pairing.server) === origin) return pairing.pin;
        return Pins.seen[origin] || null;
    },

    saw: function (server, pin) {
        var origin = Pins.origin(server);
        if (origin && pin && !Pins.seen[origin]) Pins.seen[origin] = pin;
    },

    forget: function (server) {
        delete Pins.seen[Pins.origin(server)];
    },

    /** "192.168.1.20", a private address on a home network (10/8, 172.16/12, 192.168/16), or this TV (127.0.0.1). */
    isHomeNetwork: function (host) {
        var parts = host.split('.');
        if (parts.length !== 4 || !parts.every(function (p) { return /^\d{1,3}$/.test(p) && Number(p) <= 255; })) return false;
        var a = Number(parts[0]), b = Number(parts[1]);
        return a === 10 || a === 127 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168);
    },
};

/**
 * The front door's HTTP, as the other apps use it: /call with this TV's key, and the addresses that need none (/hello,
 * /join, /pair). Every reply is {ok, message, data}.
 */
var FrontDoor = {
    KIND: 'lgtv',

    /** One of the front door's own addresses, which need no key. Resolves the reply's data. */
    ask: function (server, method, path, body, seconds) {
        return FrontDoor.send(server, method, path, body, null, seconds || 20, path === 'hello' || path === 'join');
    },

    /** A helper action through /call, with this TV's key. */
    call: function (action, fields, seconds) {
        var pairing = Connection.pairing;
        if (!pairing) return Promise.reject(Failure('notPaired', 'This TV isn’t connected to ' + Connection.serverName() + '.'));
        var body = Object.assign({}, fields || {}, { action: action });
        return FrontDoor.send(pairing.server, 'POST', 'call', body, pairing.key, seconds || 25, false);
    },

    send: function (server, method, path, body, key, seconds, oldServerOn404) {
        var address = server.replace(/\/+$/, '') + '/' + path;
        var pin = Pins.expected(server);
        var asked = { url: address, method: method, timeout: seconds, pin: pin, key: key };
        if (body !== null && body !== undefined) asked.body = JSON.stringify(body);
        else if (method === 'POST') asked.body = '{}';
        return Bridge.service('request', asked, seconds + 5).then(function (answer) {
            if (!pin) Pins.saw(server, answer.pin);
            var reply = null;
            try { reply = JSON.parse(answer.text); } catch (error) { reply = null; }
            var status = answer.status;
            var said = reply && typeof reply.message === 'string' && reply.message ? reply.message : null;
            if (status === 401) {
                Connection.removed(reply && reply.by ? reply.by : null);
                throw Failure('notPaired', 'This TV isn’t connected to ' + Connection.serverName() + '.');
            }
            if (status === 403) throw Failure('refused', said || Connection.serverName() + ' refused that.');
            if (status === 404 && oldServerOn404) throw Failure('oldServer', Connection.serverName() + ' runs an older Prism.');
            if (status >= 400 && status < 500) throw Failure('refused', said || Connection.serverName() + ' refused that.');
            if (status === 502) throw Failure('missing', 'The helper is not installed on ' + Connection.serverName() + '.');
            if (status !== 200 || !reply) throw Failure('noAnswer', Connection.serverName() + ' is not answering.');
            if (!reply.ok) throw Failure('refused', said || Connection.serverName() + ' could not do that.');
            return reply.data === undefined ? null : reply.data;
        }, function (error) {
            if (error && error.kind) throw error;
            var code = error && error.errorCode;
            if (code === 'notPinned') {
                throw Failure('refused', 'This isn’t the server this TV connected to. If ' + Connection.serverName()
                    + ' was set up again, choose Disconnect in Settings, then connect again.');
            }
            if (code === 'refused') throw Failure('refused', 'That isn’t a server on this network.');
            throw Failure('noAnswer', Connection.serverName() + ' is not answering.');
        });
    },
};

/** The pairing with the server, and what the Connect screens say. As the Google TV's Connection. */
var Connection = {
    pairing: null,
    /** Shown on Connect: why this TV is there again. */
    notice: null,
    /** The server Connect shows: the one last connected to, or a preview's. */
    lastServer: null,
    name: 'LG TV',
    model: 'LG TV',

    start: function () {
        try { Connection.pairing = JSON.parse(localStorage.getItem('prism.pairing') || 'null'); } catch (error) { Connection.pairing = null; }
        // A pairing is the server's certificate and this TV's key: one without either can't be used.
        if (Connection.pairing && (!Connection.pairing.pin || !Connection.pairing.key)) Connection.pairing = null;
        Connection.lastServer = localStorage.getItem('prism.lastServer');
        // The TV's own name (Settings → General → Devices → TV Name) and model, for the device that allows it.
        Bridge.luna('luna://com.webos.service.tv.systemproperty/getSystemInfo', { keys: ['modelName'] }, 5)
            .then(function (info) { if (info.modelName) Connection.model = String(info.modelName); }, function () {});
        Bridge.luna('luna://com.webos.settingsservice/getSystemSettings', { category: 'network', keys: ['deviceName'] }, 5)
            .then(function (info) {
                var name = info.settings && info.settings.deviceName;
                if (name) Connection.name = String(name);
            }, function () {});
    },

    /** The server's own name, for everything the app says about it. */
    serverName: function () {
        var pairing = Connection.pairing;
        if (pairing && pairing.serverName) return pairing.serverName;
        if (pairing) return hostOf(pairing.server);
        return 'the server';
    },

    paired: function (pairing) {
        localStorage.setItem('prism.pairing', JSON.stringify(pairing));
        localStorage.setItem('prism.lastServer', pairing.server);
        Connection.pairing = pairing;
        Connection.lastServer = pairing.server;
        Connection.notice = null;
        App.connected();
    },

    /** This TV forgets the server: Connect shows again, with the server it was connected to. */
    forget: function () {
        Player.close();
        if (Connection.pairing) Pins.forget(Connection.pairing.server);
        localStorage.removeItem('prism.pairing');
        Connection.pairing = null;
        Store.clear();
        App.disconnected();
    },

    /** The server refused this TV's key: another device removed it (`by`, when the server knows). */
    removed: function (by) {
        if (!Connection.pairing) return;
        Connection.notice = by ? by + ' removed this TV.' : 'This TV was removed from ' + Connection.serverName() + '.';
        Connection.forget();
    },

    /**
     * A typed address as the server's door for TVs: "192.168.1.20" as https://192.168.1.20:4173, with its port if it
     * says one. Only an address on this network, as an LG TV can't use Tailscale.
     */
    address: function (text) {
        var trimmed = String(text || '').trim().replace(/\/+$/, '').replace(/^https?:\/\//i, '');
        var match = /^(\d{1,3}(?:\.\d{1,3}){3})(?::(\d{1,5}))?$/.exec(trimmed);
        if (!match || !Pins.isHomeNetwork(match[1])) return null;
        var port = match[2] ? Number(match[2]) : Pins.PORT;
        if (!(port > 0 && port < 65536)) return null;
        return 'https://' + match[1] + ':' + port;
    },
};

function hostOf(server) {
    var match = /^[a-z]+:\/\/(\[[^\]]+\]|[^\/:]+)/i.exec(server || '');
    return match ? match[1] : server;
}

/**
 * How the person likes things played, kept on the server so every device uses the same (the helper's `preferences`),
 * and this TV's own streaming quality.
 */
var Preferences = {
    skipIntros: false,
    playNextEpisode: true,
    /** A book's skips, in seconds, and its speed, as the person's other devices play books (Settings' Books there). */
    skipBack: 15,
    skipForward: 30,
    bookSpeed: 1,
    speeds: [0.75, 1, 1.25, 1.5, 1.75, 2],
    /** Which of a show's seasons Request ticks first: "all", "latest" or "first". */
    showSeasons: 'all',
    /** Bits a second the stream may carry: -1 for Automatic, 0 for the original. As the iPhone's Quality. */
    quality: Number(localStorage.getItem('prism.quality') || -1),
    qualities: [[-1, 'Automatic'], [0, 'Original'], [20000000, '20 Mbps'], [8000000, '8 Mbps'], [3000000, '3 Mbps']],
    /** The audio a title starts in: "original", or a language ("eng"), where the title has it. As on the other devices. */
    audioLanguage: 'original',
    /** Subtitles a title starts with: "automatic" (when the audio isn't in `subtitleLanguage`), "always" or "off". */
    subtitles: 'automatic',
    subtitleLanguage: 'eng',
    /** The audio and subtitle languages last picked in each show, by Jellyfin's ID: {audio, subtitles} ("off" for none). */
    tracks: {},
    /** Languages Settings offers, as the server takes them (Jellyfin's three letters). */
    languages: ['eng', 'hin', 'spa', 'fre', 'ger', 'ita', 'jpn', 'kor', 'por', 'chi', 'rus', 'ara', 'tam', 'tel', 'nor', 'swe', 'dan',
                'dut', 'pol', 'tur', 'tha'],

    choose: function (quality) {
        Preferences.quality = quality;
        localStorage.setItem('prism.quality', String(quality));
    },

    read: function () {
        return FrontDoor.call('preferences').then(function (values) {
            if (!values) return;
            Preferences.skipIntros = values.skipIntros === true;
            Preferences.playNextEpisode = values.playNextEpisode !== false;
            var skip = function (value, fallback) { return [10, 15, 30, 45, 60].indexOf(value) >= 0 ? value : fallback; };
            Preferences.skipBack = skip(values.skipBack, 15);
            Preferences.skipForward = skip(values.skipForward, 30);
            Preferences.bookSpeed = Preferences.speeds.indexOf(Number(values.bookSpeed)) >= 0 ? Number(values.bookSpeed) : 1;
            Preferences.showSeasons = ['all', 'latest', 'first'].indexOf(values.showSeasons) >= 0 ? values.showSeasons : 'all';
            Preferences.audioLanguage = typeof values.audioLanguage === 'string' && values.audioLanguage ? values.audioLanguage : 'original';
            Preferences.subtitles = ['automatic', 'always', 'off'].indexOf(values.subtitles) >= 0 ? values.subtitles : 'automatic';
            Preferences.subtitleLanguage = typeof values.subtitleLanguage === 'string' && values.subtitleLanguage ? values.subtitleLanguage : 'eng';
            var tracks = {};
            var shows = values.tracks && typeof values.tracks === 'object' ? values.tracks : {};
            Object.keys(shows).forEach(function (show) {
                var picks = shows[show];
                if (!picks || typeof picks !== 'object') return;
                tracks[show] = { audio: typeof picks.audio === 'string' && picks.audio ? picks.audio : null,
                                 subtitles: typeof picks.subtitles === 'string' && picks.subtitles ? picks.subtitles : null };
            });
            Preferences.tracks = tracks;
        }, function () {});
    },

    /** The audio or the subtitles picked in a show, kept for its other episodes on every device. */
    remember: function (show, audio, subtitles) {
        var was = Preferences.tracks[show] || { audio: null, subtitles: null };
        var now = { audio: audio || was.audio, subtitles: subtitles || was.subtitles };
        if (now.audio === was.audio && now.subtitles === was.subtitles) return;
        Preferences.tracks[show] = now;
        var picks = {};
        if (now.audio) picks.audio = now.audio;
        if (now.subtitles) picks.subtitles = now.subtitles;
        var shows = {};
        shows[show] = picks;
        FrontDoor.call('setPreferences', { changes: { tracks: shows } }).catch(function () {});
    },

    /** The seasons a show's Request ticks first, of those that can be asked for: not the specials, unless only those. */
    startingSeasons: function (requestable) {
        var numbered = requestable.filter(function (n) { return n > 0; });
        if (!numbered.length || Preferences.showSeasons === 'all') return requestable.slice();
        return [Preferences.showSeasons === 'latest' ? Math.max.apply(null, numbered) : Math.min.apply(null, numbered)];
    },

    change: function (key, value) {
        Preferences[key] = value;
        var changes = {};
        changes[key] = value;
        return FrontDoor.call('setPreferences', { changes: changes }).catch(function () {});
    },
};

// The helper's replies, as the other apps read them: only the fields the TV shows.

function viewing(o) {
    if (!o) return null;
    var position = Number(o.position) || 0;
    var played = o.played === true;
    return { position: position, played: played, last: o.last === undefined ? null : o.last,
             resumeAt: position > 0 && !played ? position : null };
}

function movieOf(o) {
    var video = o.video || {};
    var audio = o.audio || {};
    return {
        kind: 'movie', tmdbId: Number(o.tmdbId) || 0, year: Number(o.year) || 0, size: Number(o.size) || 0,
        runtime: Number(o.runtime) || 0, title: String(o.title || ''), certification: String(o.certification || ''),
        overview: String(o.overview || ''), picture: o.picture || null, backdrop: o.backdrop || null,
        added: Number(o.added) || 0, video: [video.resolution, video.range, video.codec].filter(Boolean),
        audio: [audio.codec, audio.channels].filter(Boolean), audioLanguages: audio.languages || [],
        subtitles: o.subtitles || [], genres: o.genres || [], viewing: viewing(o.viewing),
        canPlay: o.ready !== false, left: o.left === true,
        // The language it was made in, as Radarr names it ("Hindi"); empty from a server that doesn't say.
        language: String(o.language || ''),
    };
}

function showOf(o) {
    return {
        kind: 'show', tvdbId: Number(o.tvdbId) || 0, year: Number(o.year) || 0, owned: Number(o.owned) || 0,
        total: Number(o.total) || 0, title: String(o.title || ''), status: String(o.status || ''),
        overview: String(o.overview || ''), picture: o.picture || null, backdrop: o.backdrop || null, logo: o.logo || null,
        added: Number(o.added) || 0, genres: o.genres || [], tmdbId: Number(o.tmdbId) || null,
        seasons: (o.seasons || []).filter(function (s) { return Number(s.number) > 0; }).length,
        language: String(o.language || ''),
    };
}

function episodeOf(o) {
    return {
        id: String(o.id || ''), title: String(o.title || ''), season: Number(o.season) || 0, number: Number(o.number) || 0,
        runtime: Number(o.runtime) || 0, position: Number(o.position) || 0, played: o.played === true,
        still: o.still || null, overview: o.overview || null,
    };
}

function playbackOf(o) {
    if (!o || !o.url) return null;
    return {
        what: String(o.what || ''), id: String(o.id || ''), session: String(o.session || ''), source: String(o.source || ''),
        title: String(o.title || ''), subtitle: String(o.subtitle || ''), url: String(o.url), master: o.master || null,
        position: Number(o.position) || 0, duration: Number(o.duration) || 0,
        next: o.next ? { id: String(o.next.id), title: String(o.next.title || ''), subtitle: String(o.next.subtitle || '') } : null,
        segments: (o.segments || []).map(function (s) { return { kind: s.kind, start: Number(s.start), end: Number(s.end) }; }),
        stream: o.stream || null,
        chapters: (o.chapters || []).map(function (c) { return { title: String(c.title || ''), start: Number(c.start) || 0 }; }),
        picture: o.picture || null,
        isBook: o.what === 'book',
        // The title's audio tracks, the one streaming (Jellyfin's number for it), and its original language ("jpn").
        audio: (o.audio || []).map(function (a) {
            return { title: String(a.title || ''), index: Number(a.index), language: String(a.language || '') };
        }).filter(function (a) { return isFinite(a.index) && a.index >= 0; }),
        audioIndex: typeof o.audioIndex === 'number' ? o.audioIndex : null,
        original: String(o.original || ''),
        // Its subtitles as the players list them: text ones, which the player draws, and picture ones, which the server
        // burns into a stream of their own.
        subtitles: (o.subtitles || []).map(function (s) {
            return { title: String(s.title || ''), index: Number(s.index), burnIn: s.burnIn === true, language: String(s.language || ''),
                     forced: s.forced === true };
        }).filter(function (s) { return isFinite(s.index) && s.index >= 0; }),
        // How Jellyfin's pictures of the title are laid out, for the picture over the timeline; none until it made them.
        thumbnails: thumbnailsOf(o.thumbnails),
        // The cap it streams under, in bits a second (0 for none), what streams, and where the server found the TV.
        cap: typeof o.cap === 'number' ? o.cap : null,
        bitrate: typeof o.bitrate === 'number' ? o.bitrate : null,
        network: o.network === 'home' || o.network === 'away' ? o.network : null,
        // An episode's show, by Jellyfin's ID: what its picks are remembered by.
        show: o.show ? String(o.show) : null,
    };
}

/** Sheets of `columns` by `rows` pictures `width` by `height`, one every `interval` seconds, `count` in all. */
function thumbnailsOf(o) {
    if (!o) return null;
    var laid = { width: Number(o.width) || 0, height: Number(o.height) || 0, columns: Number(o.columns) || 0, rows: Number(o.rows) || 0,
                 count: Number(o.count) || 0, interval: Number(o.interval) || 0 };
    return laid.width > 0 && laid.height > 0 && laid.columns > 0 && laid.rows > 0 && laid.count > 0 && laid.interval > 0 ? laid : null;
}

/** The chapter playing at `time`: the last that starts by then. */
function chapterAt(playback, time) {
    var index = 0;
    (playback && playback.chapters || []).forEach(function (chapter, at) { if (chapter.start <= time + 0.5) index = at; });
    return index;
}

/** Where a chapter ends: the next one's start, else the book's end. */
function chapterEnd(playback, index, length) {
    var next = playback.chapters[index + 1];
    return next ? next.start : length;
}

/** What the screens show, read from the server: the library, each show's episodes and each movie's logo. */
var Store = {
    library: null,
    failure: null,
    /** The library being read again for Try Again. */
    trying: false,
    episodes: {},
    logos: {},
    watching: [],

    clear: function () {
        Store.library = null;
        Store.failure = null;
        Store.trying = false;
        Store.episodes = {};
        Store.logos = {};
        Store.watching = [];
        Discover.clear();
        LibraryChoices.reset();
        Downloads.clear();
        Books.clear();
    },

    /** The library and Continue Watching, with the audiobooks and the person's preferences beside them; `libraryRead`
     *  once the library is, before Continue Watching's episodes. */
    refreshEverything: function (libraryRead) {
        var preferences = Preferences.read();
        var books = Books.load();
        return Store.loadLibrary().then(function () { if (libraryRead) libraryRead(); })
            .then(Store.loadContinueWatching).then(function () { return preferences; })
            .then(function () { return books; })
            .then(function () { App.changed(); });
    },

    loadLibrary: function () {
        var pairing = Connection.pairing;     // A reply after Disconnect, or from the server before, isn't kept.
        return FrontDoor.call('library', {}, 40).then(function (o) {
            if (Connection.pairing !== pairing) return;
            o = o || {};
            Store.library = { movies: (o.movies || []).map(movieOf), shows: (o.shows || []).map(showOf), errors: o.errors || [] };
            Store.failure = null;
            App.changed();
        }, function (error) {
            if (Connection.pairing !== pairing) return;
            if (!Store.library) Store.failure = error.message;
            App.changed();
        });
    },

    loadEpisodes: function (show) {
        var pairing = Connection.pairing;
        return FrontDoor.call('episodes', { tvdb: show.tvdbId }, 40).then(function (o) {
            if (!o || Connection.pairing !== pairing) return;
            Store.episodes[show.tvdbId] = { episodes: (o.episodes || []).map(episodeOf), next: o.next || null,
                                            last: o.last === undefined ? null : o.last, left: o.left === true };
            App.changed();
        }, function () {});
    },

    loadLogo: function (tmdb) {
        if (Object.prototype.hasOwnProperty.call(Store.logos, tmdb)) return Promise.resolve();
        Store.logos[tmdb] = null;
        var pairing = Connection.pairing;
        return FrontDoor.call('movieLogo', { tmdb: tmdb }, 8).then(function (o) {
            if (Connection.pairing !== pairing) return;
            if (o && o.logo) {
                Store.logos[tmdb] = o.logo;
                App.changed();
            }
        }, function () { delete Store.logos[tmdb]; });
    },

    /**
     * Movies part way through, and each started show's episode up next, newest first. Jellyfin keeps where the person
     * is per episode, so each show with episodes is asked, a few at a time. Those taken off Continue Watching stay off.
     */
    loadContinueWatching: function () {
        var library = Store.library;
        var pairing = Connection.pairing;
        if (!library) return Promise.resolve();
        var shows = library.shows.filter(function (show) { return show.owned > 0; }).slice(0, 40);
        return limited(shows, 6, Store.loadEpisodes).then(function () {
            if (Connection.pairing !== pairing) return;
            var movies = library.movies.filter(function (m) { return m.viewing && m.viewing.resumeAt !== null && !m.left; })
                .map(function (m) { return { key: 'movie-' + m.tmdbId, movie: m, last: (m.viewing && m.viewing.last) || 0 }; });
            var next = [];
            shows.forEach(function (show) {
                var list = Store.episodes[show.tvdbId];
                if (!list) return;
                var episode = list.episodes.filter(function (e) { return e.id === list.next; })[0];
                if (!episode || list.left || episode.played) return;
                if (!list.episodes.some(function (e) { return e.played || e.position > 0; })) return;
                next.push({ key: 'episode-' + episode.id, show: show, episode: episode, last: list.last || 0 });
            });
            Store.watching = movies.concat(next).sort(function (a, b) { return b.last - a.last; });
            App.changed();
        });
    },

    /**
     * Marks a movie or an episode watched, as playing it to its end does, or unwatched, as if never started. Resolves
     * why not, when the server refuses.
     */
    markWatched: function (what, id, watched, show) {
        var failed = null;
        return FrontDoor.call('markWatched', { what: what, id: what === 'movie' ? Number(id) || 0 : id, watched: watched })
            .catch(function (error) { failed = error.message; })
            .then(function () { return show ? Store.loadEpisodes(show) : Store.loadLibrary(); })
            .then(Store.loadContinueWatching)
            .then(function () { return failed; });
    },

    /** Off Continue Watching until it's played again; where the person got to stays. */
    leaveWatching: function (what, id) {
        var failed = null;
        return FrontDoor.call('leaveWatching', { what: what, id: id })
            .catch(function (error) { failed = error.message; })
            .then(function () { return what === 'movie' ? Store.loadLibrary() : null; })
            .then(Store.loadContinueWatching)
            .then(function () { return failed; });
    },

    /** The episode a show's Play plays: up next, else the first. */
    nextEpisode: function (show) {
        var list = Store.episodes[show.tvdbId];
        if (!list) return null;
        return list.episodes.filter(function (e) { return e.id === list.next; })[0]
            || list.episodes.filter(function (e) { return e.season > 0; })[0] || list.episodes[0] || null;
    },

    /** Recently added, newest first. */
    added: function () {
        var library = Store.library;
        if (!library) return [];
        return library.movies.concat(library.shows).sort(function (a, b) { return b.added - a.added; });
    },

    movie: function (tmdbId) {
        return Store.library && Store.library.movies.filter(function (m) { return m.tmdbId === tmdbId; })[0];
    },

    /** The library's show for TMDB's number, with episodes on the server. */
    show: function (tmdbId) {
        return Store.library && Store.library.shows.filter(function (s) { return s.tmdbId === tmdbId && s.owned > 0; })[0];
    },
};

/** `work` for each item, at most `count` at once. */
function limited(items, count, work) {
    var queue = items.slice();
    var running = [];
    for (var i = 0; i < Math.min(count, queue.length); i++) {
        running.push((function next() {
            var item = queue.shift();
            if (item === undefined) return Promise.resolve();
            return Promise.resolve(work(item)).catch(function () {}).then(next);
        })());
    }
    return Promise.all(running);
}
