/*
 * The server's downloads, as the Google TV app's Downloads (Downloads.kt): what it is downloading and finding copies of,
 * and what finished lately. A download can be paused, resumed or taken off the list; its files always stay, and a TV
 * can't delete anything.
 */

/** "99%" for something not yet done: rounded down, so it never reads 100% while it still goes. */
function percentDone(fraction) {
    return Math.max(0, Math.min(Math.floor(fraction * 100), 99)) + '%';
}

/** A download to the server, in qBittorrent. `group` is active, paused, finished or problem. */
function downloadOf(o) {
    var d = {
        hash: String(o.hash || ''), title: String(o.title || ''), group: String(o.group || ''), detail: String(o.detail || ''),
        paused: o.paused === true, progress: Number(o.progress) || 0, size: Number(o.size) || 0, added: Number(o.added) || 0,
        completed: Number(o.completed) || 0,
    };
    d.isComplete = d.progress >= 1;
    /** Still downloading, whether it is going, waiting or paused. */
    d.isUnfinished = !d.isComplete && d.group !== 'problem';
    /** When it finished; from an older helper, when it was added. */
    d.finishedAt = d.completed > 0 ? d.completed : d.added;
    var amount = percentDone(d.progress) + ' of ' + fileSize(d.size);
    var finished = new Date(d.finishedAt * 1000);
    /** How far it is, how fast it goes and the time left, or what it waits for; when finished, its size and state. */
    d.words = d.group === 'problem' ? d.detail
        : d.isComplete ? facts(fileSize(d.size), d.detail, MONTHS[finished.getMonth()] + ' ' + finished.getDate())
        : d.paused ? 'Paused · ' + amount
        : facts(amount, d.detail);
    return d;
}

/** "at 7:40 PM", "tomorrow at 7:40 PM" or "Mon at 7:40 PM". */
function atTime(seconds) {
    var date = new Date(seconds * 1000);
    var hours = date.getHours();
    var clockWords = ((hours + 11) % 12 + 1) + ':' + (date.getMinutes() < 10 ? '0' : '') + date.getMinutes() + (hours < 12 ? ' AM' : ' PM');
    var today = new Date();
    var tomorrow = new Date(today.getTime() + 86400000);
    var same = function (a, b) { return a.toDateString() === b.toDateString(); };
    if (same(date, today)) return 'at ' + clockWords;
    if (same(date, tomorrow)) return 'tomorrow at ' + clockWords;
    return ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'][date.getDay()] + ' at ' + clockWords;
}

function findingWords(state, next, reason) {
    switch (state) {
        case 'searching': return 'Looking for copies';
        case 'probing': return 'Checking the copies';
        case 'moving': case 'grabbing': return 'Starting the download';
        case 'waiting': return next > 0 ? 'Looking again ' + atTime(next) : 'Waiting its turn';
        case 'cooldown': return 'No copy found yet' + (next > 0 ? ' · looking again ' + atTime(next) : '');
        case 'stopped': return reason ? 'Stopped looking: ' + reason : 'Stopped looking';
        default: return 'Finding a copy';
    }
}

/** A title the selector is finding a copy of, before it is a download. As the iPhone's Finding. */
function findingOf(o) {
    var f = {
        id: String(o.id || ''), kind: String(o.kind || ''), state: String(o.state || ''), title: String(o.title || ''),
        picture: o.picture || null, tmdbId: Number(o.tmdbId) || null, season: o.season === undefined || o.season === null ? null : Number(o.season),
        episodes: (o.episodes || []).map(Number), episode: o.episode === undefined || o.episode === null ? null : Number(o.episode),
        upgrade: o.upgrade === true, copies: Number(o.copies) || 0, speed: Number(o.speed) || 0, next: Number(o.next) || 0,
        waits: String(o.waits || ''), after: String(o.after || ''), afterUpgrade: o.afterUpgrade === true, reason: String(o.reason || ''),
    };
    f.isStopped = f.state === 'stopped';
    /** Searching, trying copies or starting the download: the selector works on one title at a time. */
    f.isWorking = ['searching', 'probing', 'moving', 'grabbing'].indexOf(f.state) >= 0;
    /** "Season 1, Episodes 1–8", "A 4K copy", or nothing for a movie. */
    var what = '';
    if (f.kind === 'tv' && f.season !== null) {
        var list = f.episodes;
        var run = list.length && list[list.length - 1] - list[0] === list.length - 1;
        what = 'Season ' + f.season + (!list.length ? ''
            : ', ' + (list.length === 1 ? 'Episode ' + list[0] : run ? 'Episodes ' + list[0] + '–' + list[list.length - 1] : 'Episodes ' + list.join(', ')));
    } else if (f.upgrade) {
        what = 'A 4K copy';
    }
    var said = findingWords(f.state, f.next, '');
    if (f.state === 'probing' && f.copies > 0) {
        said = 'Trying ' + f.copies + ' ' + (f.copies === 1 ? 'copy' : 'copies') + (f.speed > 0 ? ' · ' + fileSize(f.speed) + '/s' : '');
    } else if (f.state === 'waiting' && f.waits === 'downloads') {
        said = 'Waiting for other downloads to finish';
    } else if (f.state === 'waiting' && f.waits === 'turn' && f.after) {
        said += ', after ' + f.after + (f.afterUpgrade ? '’s 4K check' : '');
    }
    if (f.isWorking && f.episodes.length > 1 && f.episode !== null) said = 'Episode ' + f.episode + ': ' + said.charAt(0).toLowerCase() + said.slice(1);
    /** What the selector is doing: "Trying 3 copies · 12 MB/s", "Waiting its turn, after …", "No copy found yet". */
    f.words = facts(what, f.isStopped ? findingWords(f.state, f.next, f.reason) : said);
    /** As Discover lists it, for its page; none without a TMDB number. */
    f.found = f.tmdbId ? foundOf({ id: f.tmdbId, type: f.kind === 'tv' ? 'tv' : 'movie', title: f.title, status: 2, picture: f.picture }) : null;
    return f;
}

/** The server's downloads, read again every three seconds while Downloads shows, and each one's poster. */
var Downloads = {
    downloads: null,
    finding: [],
    warnings: [],
    freeSpace: 0,
    speed: 0,
    failure: null,
    pictures: {},
    loading: false,

    clear: function () {
        Downloads.downloads = null;
        Downloads.finding = [];
        Downloads.warnings = [];
        Downloads.failure = null;
        Downloads.pictures = {};
    },

    load: function () {
        if (Downloads.loading) return Promise.resolve();
        Downloads.loading = true;
        var pairing = Connection.pairing;
        return FrontDoor.call('downloads', {}, 30).then(function (reply) {
            if (!reply || pairing !== Connection.pairing) return;
            var listed = (reply.downloads || []).map(downloadOf);
            Downloads.downloads = listed;
            Downloads.finding = (reply.finding || []).map(findingOf);
            Downloads.warnings = reply.warnings || [];
            Downloads.freeSpace = Number(reply.freeSpace) || 0;
            Downloads.speed = Number(reply.downloadSpeed) || 0;
            Downloads.failure = null;
            if (listed.some(function (d) { return Downloads.pictures[d.hash] === undefined; })) return Downloads.loadPictures();
        }, function (error) {
            if (pairing === Connection.pairing) Downloads.failure = error.message;
        }).then(function () {
            Downloads.loading = false;
            App.changed();
        });
    },

    loadPictures: function () {
        return FrontDoor.call('pictures', {}, 30).then(function (reply) {
            var read = (reply && reply.pictures) || {};
            Object.keys(read).forEach(function (hash) { if (typeof read[hash] === 'string') Downloads.pictures[hash] = read[hash]; });
            // Those the server has none for aren't asked about again each time.
            (Downloads.downloads || []).forEach(function (d) { if (Downloads.pictures[d.hash] === undefined) Downloads.pictures[d.hash] = ''; });
        }, function () {});
    },

    /** Pause, resume or remove (off the list; its files stay); resolves why not, when the server refused. */
    change: function (action, download) {
        var failed = null;
        return FrontDoor.call(action, { hashes: [download.hash] }).catch(function (error) { failed = error.message; })
            .then(function () { return Downloads.load(); })
            .then(function () { return failed; });
    },

    /** Read again every three seconds while Downloads shows: not under a page, the player or Now Playing, nor while the
     *  app is away. */
    watch: function () {
        setInterval(function () {
            if (App.view !== 'tabs' || App.pages.length || Player.onScreen() || document.hidden) return;
            if (Tabs.names[Tabs.selected][0] !== 'downloads') return;
            Downloads.load();
        }, 3000);
    },
};

/**
 * Downloads: problems first, then what is under way, waiting or paused; what the selector stopped looking for and the
 * one it is busy with before the downloads, the ones waiting their turn after them; then what finished, newest first.
 * A download opens its choices.
 */
function downloadsView() {
    var all = Downloads.downloads;
    if (!all) {
        // Read once from here; after a failure, the three-second reads try again while Downloads shows.
        if (!Downloads.loading && !Downloads.failure) Downloads.load();
        return waitingView(Downloads.failure);
    }
    var problems = all.filter(function (d) { return d.group === 'problem'; });
    var going = all.filter(function (d) { return d.group === 'active'; }).concat(all.filter(function (d) { return d.group === 'paused'; }));
    var looking = Downloads.finding.filter(function (f) { return !f.isStopped; });
    var finding = Downloads.finding.filter(function (f) { return f.isStopped; }).concat(looking.filter(function (f) { return f.isWorking; }));
    var later = looking.filter(function (f) { return !f.isWorking; });
    var finished = all.filter(function (d) { return d.group === 'finished'; })
        .sort(function (a, b) { return b.finishedAt - a.finishedAt; }).slice(0, 30);
    var name = Connection.serverName();
    var rows = [];
    function findingRow(where, f) {
        return downloadsRow(where + '-' + f.id, f.picture, f.title, f.words, null, false, f.isStopped, function () {
            if (f.found) App.open({ kind: 'title', title: f.found });
        });
    }
    finding.forEach(function (f) { rows.push(findingRow('finding', f)); });
    problems.concat(going).forEach(function (d) { rows.push(downloadRow(d)); });
    later.forEach(function (f) { rows.push(findingRow('later', f)); });
    return h('div.scroller.downloads', { attrs: { 'data-scroll': 'y', 'data-key': 'downloads-scroll', 'data-follow': 'needed', 'data-margin': '170' } },
        h('div.list', {},
            h('div.downloads-header', { attrs: { 'data-top': '' } },
                h('h2', { text: 'Downloading to ' + name }),
                h('div.list-line', { text: facts(Downloads.speed > 0 ? fileSize(Downloads.speed) + '/s in all' : '',
                                                 Downloads.freeSpace > 0 ? fileSize(Downloads.freeSpace) + ' free on ' + name : '') }),
                Downloads.warnings.map(function (warning) { return h('p.warning', { text: warning }); }),
                Downloads.failure ? h('p.warning', { text: Downloads.failure }) : null),
            rows.length ? rows : h('p.quiet.downloads-empty', { text: 'Requested movies and shows download here.' }),
            finished.length ? h('h3.list-heading', { text: 'Finished' }) : null,
            finished.map(downloadRow)));
}

function downloadRow(download) {
    var picture = Downloads.pictures[download.hash] || null;
    return downloadsRow('download-' + download.hash, picture, download.title, download.words,
        download.isUnfinished ? download.progress : null, download.paused && download.isUnfinished, download.group === 'problem',
        function () { downloadChoices(download); });
}

/** A row of Downloads: a small poster, the title, what it is doing, and how far it is. */
function downloadsRow(key, pictureId, title, words, progress, paused, problem, act) {
    var trailing = problem ? h('span.trailing.warning', { text: '⚠' })
        : paused ? h('span.trailing', { text: 'Paused' })
        : progress !== null ? h('span.trailing', { text: percentDone(progress) }) : null;
    return focusable(h('div.list-row.download-row', {},
        h('div.download-poster', {}, picture(pictureUrl(pictureId))),
        h('div.list-words', {},
            h('div.list-title', { text: title }),
            h('div.list-line' + (problem ? '.warning' : ''), { text: words }),
            progress !== null ? h('div.download-bar', {}, h('div.download-done' + (paused ? '.paused' : ''),
                { style: { width: Math.max(1, Math.min(100, progress * 100)) + '%' } })) : null),
        trailing), key, act);
}

/** A download's choices: its movie or show, when the library has it; Pause or Resume; Remove from Downloads, which asks
 *  first while it isn't finished. */
function downloadChoices(download) {
    var pictureId = Downloads.pictures[download.hash] || null;
    var library = Store.library;
    var movie = pictureId && library ? library.movies.filter(function (m) { return m.picture === pictureId; })[0] : null;
    var show = pictureId && library ? library.shows.filter(function (s) { return s.picture === pictureId; })[0] : null;
    var short = download.title.split(' (')[0] || download.title;
    var list = [];
    if (movie) list.push(['Open Movie', function () { App.closeDialog(); App.open({ kind: 'movie', movie: movie }); }]);
    if (show) list.push(['Open Show', function () { App.closeDialog(); App.open({ kind: 'show', show: show }); }]);
    // Resume leaves a finished download alone, as Resume All does: it would start sharing it again.
    if (!download.paused) list.push(['Pause', function () { return Downloads.change('pause', download); }]);
    else if (!download.isComplete) list.push(['Resume', function () { return Downloads.change('resume', download); }]);
    if (download.isComplete && download.group === 'finished') {
        list.push(['Remove from Downloads', function () { return Downloads.change('remove', download); }]);
    } else {
        list.push(['Remove from Downloads…', function () {
            App.closeDialog();
            choices('Remove “' + short + '” from Downloads?', [
                ['Remove from Downloads', function () { return Downloads.change('remove', download); }, true],
            ], 'Downloaded files stay on the drive.' + (download.isComplete ? ''
                : ' An unfinished movie or show won’t download again by itself. To get it later, delete it on another device and request it again.'));
        }]);
    }
    choices(download.title, list);
}
