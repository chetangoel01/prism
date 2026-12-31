/*
 * Which audio and subtitles a title starts with, and the pictures over the timeline: as the Google TV app's TrackRules
 * and Thumbs (PlayerChoices.kt).
 */

/**
 * The audio and subtitles a title starts with, as the other players pick them: the language last picked in its show,
 * else Settings' Audio and Subtitles rules. And which of the stream's text tracks are which of the server's subtitles,
 * as hls.js names them by language, name and forced only.
 */
var TrackRules = {
    /** Jellyfin's bibliographic codes, as the terminology ones the rest of the world uses. */
    BIBLIOGRAPHIC: {
        alb: 'sqi', arm: 'hye', baq: 'eus', bur: 'mya', chi: 'zho', cze: 'ces', dut: 'nld', fre: 'fra', geo: 'kat', ger: 'deu',
        gre: 'ell', ice: 'isl', mac: 'mkd', mao: 'mri', may: 'msa', per: 'fas', rum: 'ron', slo: 'slk', tib: 'bod', wel: 'cym',
    },
    /** Two letters as three, for a stream that names its languages the short way. */
    SHORT: {
        en: 'eng', fr: 'fra', de: 'deu', es: 'spa', it: 'ita', ja: 'jpn', ko: 'kor', zh: 'zho', pt: 'por', ru: 'rus', ar: 'ara',
        hi: 'hin', ta: 'tam', te: 'tel', nl: 'nld', sv: 'swe', no: 'nor', nb: 'nob', nn: 'nno', da: 'dan', pl: 'pol', tr: 'tur',
        th: 'tha', el: 'ell', he: 'heb', fi: 'fin', cs: 'ces', hu: 'hun', uk: 'ukr', vi: 'vie', id: 'ind', ro: 'ron', ml: 'mal',
        kn: 'kan', bn: 'ben', mr: 'mar', pa: 'pan', gu: 'guj', ur: 'urd', fa: 'fas', ms: 'msa', sk: 'slk', bg: 'bul', hr: 'hrv',
        sr: 'srp', sl: 'slv', et: 'est', lv: 'lav', lt: 'lit', is: 'isl', ca: 'cat', eu: 'eus', gl: 'glg', tl: 'tgl', fil: 'fil',
    },

    code: function (tag) {
        var lower = String(tag || '').toLowerCase().split('-')[0];
        return TrackRules.BIBLIOGRAPHIC[lower] || TrackRules.SHORT[lower] || lower;
    },

    /** "eng" and "en" alike, as Jellyfin and hls.js name languages, and "fre" and "fra". */
    sameLanguage: function (one, other) {
        return !!one && TrackRules.code(one) === TrackRules.code(other);
    },

    /** "Japanese"; nothing for no language. */
    languageName: function (code) {
        return code ? languageName(TrackRules.code(code)) : '';
    },

    /** The subtitles to start with when none were picked, as Settings' Subtitles has them, in its language: Always,
     *  those; Off, none; Automatic, those when the audio is in another language, else only its forced subtitles, which
     *  translate the lines spoken in other languages. Audio with no language is taken to be in the title's original. */
    automaticSubtitles: function (playback) {
        var rule = Preferences.subtitles;
        var language = Preferences.subtitleLanguage;
        if (rule === 'off') return null;
        var audio = TrackRules.playingAudio(playback);
        var spoken = (audio && audio.language) || playback.original;
        var inLanguage = playback.subtitles.filter(function (s) { return TrackRules.sameLanguage(s.language, language); });
        if (rule === 'automatic' && (!spoken || TrackRules.sameLanguage(spoken, language))) {
            return inLanguage.filter(function (s) { return s.forced && !s.burnIn; })[0] || null;
        }
        return TrackRules.best(inLanguage);
    },

    /** Of subtitles in one language, the ones to show: plain text first, then picture ones, then forced. */
    best: function (subtitles) {
        var score = function (s) { return (s.forced ? 2 : 0) + (s.burnIn ? 1 : 0); };
        return subtitles.slice().sort(function (a, b) { return score(a) - score(b); })[0] || null;
    },

    playingAudio: function (playback) {
        return playback ? playback.audio.filter(function (a) { return a.index === playback.audioIndex; })[0] || null : null;
    },

    /** What a track's name says beyond its language: "English - AAC - Stereo - Default" is "AAC · Stereo". */
    details: function (title, language) {
        var name = TrackRules.languageName(language).toLowerCase();
        return String(title || '').split(' - ').map(function (part) { return part.trim(); }).filter(function (part) {
            var lower = part.toLowerCase();
            return part && lower !== name && lower !== 'default' && lower !== 'und';
        }).join(' · ');
    },

    audioName: function (audio, playback) {
        return TrackRules.languageName(audio.language) || String(audio.title || '').split(' - ')[0]
            || 'Audio ' + (playback.audio.indexOf(audio) + 1);
    },

    /** Subtitles as their pill says them: "English", or the track's own name. */
    subtitlesName: function (subtitles) {
        return TrackRules.languageName(subtitles.language) || String(subtitles.title || '').split(' - ')[0] || 'Subtitles';
    },

    isForDeaf: function (name) {
        var lower = String(name || '').toLowerCase();
        return ['sdh', 'hearing', 'deaf', '(cc)'].some(function (word) { return lower.indexOf(word) >= 0; });
    },

    /** The stream's text track for these subtitles, by its place in hls.js's list: by language and forced, then plain
     *  or for the deaf, then in order. -1 when the stream has none. */
    textTrack: function (wanted, playback, tracks) {
        var indexed = tracks.map(function (track, index) { return { track: track, index: index }; });
        var inLanguage = indexed.filter(function (t) {
            var language = t.track.lang || '';
            return wanted.language ? TrackRules.sameLanguage(language, wanted.language) : !language || language === 'und';
        });
        var forced = inLanguage.filter(function (t) { return !!t.track.forced === wanted.forced; });
        if (!forced.length) forced = inLanguage;
        var deaf = TrackRules.isForDeaf(wanted.title);
        var kind = forced.filter(function (t) { return TrackRules.isForDeaf(t.track.name) === deaf; });
        if (!kind.length) kind = forced;
        var peers = playback.subtitles.filter(function (s) {
            return !s.burnIn && s.forced === wanted.forced && TrackRules.isForDeaf(s.title) === deaf &&
                (wanted.language ? TrackRules.sameLanguage(s.language, wanted.language) : !s.language);
        });
        var found = kind[Math.max(0, peers.indexOf(wanted))] || kind[0];
        return found ? found.index : -1;
    },
};

/**
 * Jellyfin's pictures of a title, for the picture over the timeline: sheets of small pictures one every few seconds,
 * fetched through the server (`thumbnails`) as they are needed and kept while the title plays.
 */
var Thumbs = {
    title: null,
    /** Each sheet by its number: {image, width, height} once it has come, null while it comes. */
    sheets: {},
    /** When a sheet last failed to come: asked again only after a while, not each time the place moves. */
    failed: {},

    /** The picture at `seconds`, as a background for an element `width` wide: {image, size, position}, or null. */
    at: function (playback, seconds, width) {
        var laid = playback && playback.thumbnails;
        if (!laid) return null;
        var key = playback.id + '/' + playback.source + '/' + laid.width;
        if (key !== Thumbs.title) {
            Thumbs.forget();
            Thumbs.title = key;
        }
        var index = Math.max(0, Math.min(Math.floor(seconds / laid.interval), laid.count - 1));
        var each = laid.columns * laid.rows;
        var number = Math.floor(index / each);
        if (!(number in Thumbs.sheets)) {
            if (Date.now() - (Thumbs.failed[number] || 0) < 30000) return null;
            Thumbs.sheets[number] = null;
            Thumbs.fetch(playback, laid, number, key);
            return null;
        }
        var sheet = Thumbs.sheets[number];
        if (!sheet) return null;
        var within = index % each;
        var x = within % laid.columns * laid.width;
        var y = Math.floor(within / laid.columns) * laid.height;
        if (x + laid.width > sheet.width || y + laid.height > sheet.height) return null;
        var scale = width / laid.width;
        return { image: 'url(' + sheet.image + ')', size: (sheet.width * scale) + 'px ' + (sheet.height * scale) + 'px',
                 position: (-x * scale) + 'px ' + (-y * scale) + 'px' };
    },

    /** The sheets of the title before, let go. */
    forget: function () {
        Object.keys(Thumbs.sheets).forEach(function (number) {
            if (Thumbs.sheets[number]) URL.revokeObjectURL(Thumbs.sheets[number].image);
        });
        Thumbs.title = null;
        Thumbs.sheets = {};
        Thumbs.failed = {};
    },

    fetch: function (playback, laid, number, key) {
        FrontDoor.call('thumbnails', { id: playback.id, source: playback.source, width: laid.width, sheet: number }, 20).then(function (reply) {
            var data = reply && typeof reply.image === 'string' && /^[A-Za-z0-9+\/=]+$/.test(reply.image) ? reply.image : null;
            if (!data) throw new Error('No picture.');
            // As a file of the page's own, so a redraw sets a short address, not the whole picture again.
            var bytes = atob(data);
            var array = new Uint8Array(bytes.length);
            for (var i = 0; i < bytes.length; i++) array[i] = bytes.charCodeAt(i);
            var address = URL.createObjectURL(new Blob([array], { type: 'image/jpeg' }));
            var image = new Image();
            return new Promise(function (resolve, reject) {
                image.onload = function () { resolve(image); };
                image.onerror = function () { URL.revokeObjectURL(address); reject(new Error('Not a picture.')); };
                image.src = address;
            });
        }).then(function (image) {
            if (Thumbs.title !== key) return URL.revokeObjectURL(image.src);
            Thumbs.sheets[number] = { image: image.src, width: image.naturalWidth, height: image.naturalHeight };
            Player.draw();
        }, function () {
            if (Thumbs.title !== key) return;
            delete Thumbs.sheets[number];
            Thumbs.failed[number] = Date.now();
        });
    },
};
