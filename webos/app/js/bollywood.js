/*
 * Bollywood: Discover narrowed by its switch to titles made in Hindi, as the Google TV app's (DiscoverModels.kt's
 * Bollywood and Discover.kt's bollywood rows). The most popular large at the top, the switch under them, then the movies
 * and shows the library has, then rows of them to ask for (popular, new, top rated and the best of each decade back to
 * the '70s), each ending in See All, which lists it with every filter, then the streaming services' and the genres'
 * Hindi titles. A title the library has opens its own page, where it plays; any other opens Discover's page for it,
 * where it is asked for, and holding OK on it asks from the row.
 */

/** Bollywood's movies and shows, by the language TMDB says they were made in. */
var BOLLYWOOD = 'hi';

var Bollywood = {
    /** Whether Discover shows Bollywood's titles, not everything: kept while the app runs, forgotten with the server. */
    on: false,
    /** Each row: its name and the choice behind it, which See All opens with every filter. */
    ROWS: [
        { name: 'Popular Movies', choice: { language: BOLLYWOOD } },
        { name: 'Popular Shows', choice: { type: 'tv', language: BOLLYWOOD } },
        { name: 'New Movies', choice: { sort: 'new', language: BOLLYWOOD } },
        { name: 'New Shows', choice: { type: 'tv', sort: 'new', language: BOLLYWOOD } },
        { name: 'Top Rated Movies', choice: { sort: 'top', language: BOLLYWOOD } },
        { name: 'Top Rated Shows', choice: { type: 'tv', sort: 'top', language: BOLLYWOOD } },
        { name: 'Best of the 2010s', choice: { sort: 'top', decade: 2010, language: BOLLYWOOD } },
        { name: 'Best of the 2000s', choice: { sort: 'top', decade: 2000, language: BOLLYWOOD } },
        { name: 'Best of the \u201990s', choice: { sort: 'top', decade: 1990, language: BOLLYWOOD } },
        { name: 'Best of the \u201970s', choice: { sort: 'top', decade: 1970, language: BOLLYWOOD } },
    ],
    /** The genres it offers to browse, as TMDB names them, where the server's list has them. */
    GENRES: ['Romance', 'Comedy', 'Drama', 'Action', 'Thriller', 'Crime', 'Family', 'Music', 'History'],

    /** Each row's titles, by its name, once read; a row Seerr gave nothing for is empty, and one it couldn't read is
     *  missing (or as it was last read). */
    rows: null,
    failure: null,
    loading: false,
    reading: null,     // The read under way, so one for a server since forgotten changes nothing.
    readAt: 0,
    /** The big picture showing at the top, and when it last moved on by itself. */
    featured: 0,
    featuredAt: 0,

    clear: function () {
        Bollywood.on = false;
        Bollywood.rows = null;
        Bollywood.failure = null;
        Bollywood.loading = false;
        Bollywood.reading = null;
        Bollywood.readAt = 0;
        Bollywood.featured = 0;
    },

    /** Shown: its rows read, once for each server and again after an hour. */
    entered: function () {
        Discover.loadGenres();
        if (Bollywood.loading || (Bollywood.rows && Date.now() - Bollywood.readAt < 3600000)) return;
        Bollywood.load();
    },

    /** The movies and shows in the library made in Hindi, as the server names the language, newest first: a show once
     *  it has an episode. */
    owned: function () {
        var library = Store.library;
        if (!library) return [];
        var hindi = function (item) { return item.language === 'Hindi'; };
        return library.movies.filter(hindi).concat(library.shows.filter(function (show) { return hindi(show) && show.owned > 0; }))
            .sort(function (a, b) { return b.added - a.added; });
    },

    /** The big pictures: the most popular movies and shows with a backdrop. */
    featuredList: function () {
        function popular(name, most) {
            return ((Bollywood.rows && Bollywood.rows[name]) || []).filter(function (title) { return title.backdrop; }).slice(0, most);
        }
        var seen = {};
        return popular('Popular Movies', 4).concat(popular('Popular Shows', 2)).filter(function (title) {
            if (seen[title.key]) return false;
            seen[title.key] = true;
            return true;
        });
    },

    /** Every row, a few at a time; Discover shows them once they have all come. */
    load: function () {
        var reading = Bollywood.reading = {};
        Bollywood.loading = true;
        Bollywood.failure = null;
        var pairing = Connection.pairing;
        var read = {};
        var failures = [];
        var queue = Bollywood.ROWS.slice();
        function next() {
            var row = queue.shift();
            if (!row) return Promise.resolve();
            return FrontDoor.call('explore', exploreFields(exploreChoice(row.choice), 1), 60).then(function (reply) {
                read[row.name] = foundList(reply && reply.results);
            }, function (error) {
                failures.push(error.message);
            }).then(next);
        }
        return Promise.all([next(), next(), next()]).then(function () {
            if (reading !== Bollywood.reading) return;
            Bollywood.loading = false;
            if (pairing !== Connection.pairing) return;
            if (!Object.keys(read).length) {
                if (!Bollywood.rows) Bollywood.failure = failures[0] || 'Bollywood couldn’t be read from ' + Connection.serverName() + '.';
            } else {
                // A row that couldn't be read keeps what it had, and is read again the next time Bollywood shows.
                var rows = {};
                Bollywood.ROWS.forEach(function (row) {
                    var found = read[row.name] || (Bollywood.rows && Bollywood.rows[row.name]);
                    if (found) rows[row.name] = found;
                });
                Bollywood.rows = rows;
                Bollywood.readAt = failures.length ? 0 : Date.now();
            }
            App.changed();
            App.openPreview();
        });
    },
};

/** Discover under its switch: Bollywood's titles. The library's show at once, without waiting for (or on) Seerr's rows;
 *  the switch stays on screen, with the highlight, while they are read. The top lists and Your Requests aren't narrowed
 *  by language, so they stay under Everything. */
function bollywoodView() {
    var rows = Bollywood.rows;
    var owned = Bollywood.owned();
    if (!rows && !Bollywood.loading && !Bollywood.failure) Bollywood.load();
    var scroller = discoverScroller();
    var featured = Bollywood.featuredList();
    if (featured.length) scroller.appendChild(featuredView(featured, Bollywood, 'Popular in Bollywood'));
    else scroller.classList.add('no-hero');
    scroller.appendChild(bollywoodSwitch());
    if (owned.length) {
        scroller.appendChild(shelf('In Your Library', 'row-bollywood-owned', owned.map(function (item) {
            return titleCard('bollywood-owned', item);
        })));
    }
    if (!rows) {
        scroller.appendChild(h('p.quiet.empty', { text: Bollywood.failure || 'Loading…' }));
        return scroller;
    }
    var any = owned.length > 0;
    Bollywood.ROWS.forEach(function (row, index) {
        var titles = rows[row.name] || [];
        if (!titles.length) return;
        any = true;
        var key = 'row-bollywood-' + index;
        scroller.appendChild(shelf(row.name, key, titles.map(function (title) { return foundCard(key, title); }).concat([
            seeAllCard(key + '-all', function () { App.open({ kind: 'list', name: 'Bollywood', bollywood: true, start: row.choice }); }),
        ])));
    });
    if (!any) {
        scroller.appendChild(h('p.quiet.empty', { text: Connection.serverName() + ' found no Hindi movies or shows.' }));
        return scroller;
    }
    var services = (Discover.rows && Discover.rows.services) || [];
    if (services.length) {
        scroller.appendChild(shelf('Streaming Services', 'row-bollywood-services', services.map(function (service) {
            return serviceCard('bollywood-service-' + service.id, service, function () {
                App.open({ kind: 'list', name: 'Bollywood on ' + service.name, bollywood: true, service: service });
            });
        })));
    }
    var genres = Bollywood.GENRES.map(function (name) {
        return Discover.genres.filter(function (genre) { return genre.name === name; })[0];
    }).filter(Boolean);
    scroller.appendChild(shelf('Browse', 'row-bollywood-genres', [
        genreCard('bollywood-all-movies', 'All Movies', function () { App.open({ kind: 'list', name: 'Bollywood', bollywood: true }); }),
        genreCard('bollywood-all-shows', 'All Shows', function () {
            App.open({ kind: 'list', name: 'Bollywood', bollywood: true, start: { type: 'tv', language: BOLLYWOOD } });
        }),
    ].concat(genres.map(function (genre) {
        return genreCard('bollywood-genre-' + genre.name, genre.name, function () {
            App.open({ kind: 'list', name: 'Bollywood', bollywood: true, genre: genre });
        });
    }))));
    return scroller;
}

/** Under Discover's big pictures: everything, or only Bollywood's titles (made in Hindi), movies and shows alike. The
 *  highlight stays on it while the screen under it changes. */
function bollywoodSwitch() {
    function chip(key, words, on) {
        return focusable(h('div.chip.filter' + (Bollywood.on === on ? '.chosen' : ''), {}, h('span', { text: words })), key, function () {
            if (Bollywood.on === on) return;
            Bollywood.on = on;
            if (on) Bollywood.entered();
            App.changed();
        });
    }
    return h('div.filter-bar.discover-switch', { attrs: { 'data-top': '', 'data-line': '' } },
        h('div.row', { attrs: { 'data-row': '', 'data-scroll': 'x', 'data-key': 'discover-switch', 'data-margin': '96' } },
            h('div.row-inner.filter-inner', {}, chip('switch-everything', 'Everything', false), chip('switch-bollywood', 'Bollywood', true))));
}

/** At the end of a row: the whole list behind it, with its filters. A poster's size, so the row keeps its line. */
function seeAllCard(key, act) {
    return focusable(h('div.card.poster-card.see-all', {}, h('div.art.poster', {}, h('span.see-all-words', { text: 'See All' }))), key, act);
}
