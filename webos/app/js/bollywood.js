/*
 * Bollywood: Hindi films in a tab of their own, as the Google TV app's Bollywood.kt. The most popular large at the top,
 * then those the library has, then rows of films to ask for (Popular, New Releases, Top Rated and the best of each decade
 * back to the '70s), each ending in See All, which lists it with every filter, then genres to browse. A film the library
 * has opens its own page, where it plays; any other opens Discover's page for it, where it is asked for, and holding OK
 * on it asks from the row.
 */

/** Bollywood's films, by the language TMDB says they were made in. */
var BOLLYWOOD = 'hi';

var Bollywood = {
    /** Each row: its name and the choice behind it, which See All opens with every filter. */
    ROWS: [
        { name: 'Popular', choice: { language: BOLLYWOOD } },
        { name: 'New Releases', choice: { sort: 'new', language: BOLLYWOOD } },
        { name: 'Top Rated', choice: { sort: 'top', language: BOLLYWOOD } },
        { name: 'Best of the 2010s', choice: { sort: 'top', decade: 2010, language: BOLLYWOOD } },
        { name: 'Best of the 2000s', choice: { sort: 'top', decade: 2000, language: BOLLYWOOD } },
        { name: 'Best of the \u201990s', choice: { sort: 'top', decade: 1990, language: BOLLYWOOD } },
        { name: 'Best of the \u201970s', choice: { sort: 'top', decade: 1970, language: BOLLYWOOD } },
    ],
    /** The genres it offers to browse, as TMDB names them for movies, where the server's list has them. */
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
        Bollywood.rows = null;
        Bollywood.failure = null;
        Bollywood.loading = false;
        Bollywood.reading = null;
        Bollywood.readAt = 0;
        Bollywood.featured = 0;
    },

    /** The tab entered: its rows read, once for each server and again after an hour. */
    entered: function () {
        Discover.loadGenres();
        if (Bollywood.loading || (Bollywood.rows && Date.now() - Bollywood.readAt < 3600000)) return;
        Bollywood.load();
    },

    /** The films in the library made in Hindi, as the server names the language, newest first. */
    owned: function () {
        var library = Store.library;
        return library ? library.movies.filter(function (m) { return m.language === 'Hindi'; })
            .sort(function (a, b) { return b.added - a.added; }) : [];
    },

    /** The big pictures: the most popular with a backdrop. */
    featuredList: function () {
        var popular = (Bollywood.rows && Bollywood.rows[Bollywood.ROWS[0].name]) || [];
        return popular.filter(function (title) { return title.backdrop; }).slice(0, 6);
    },

    /** Every row, a few at a time; the tab shows them once they have all come. */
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
                // A row that couldn't be read keeps what it had, and is read again the next time the tab opens.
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

function bollywoodView() {
    var rows = Bollywood.rows;
    var owned = Bollywood.owned();
    if (!rows) {
        if (!Bollywood.loading && !Bollywood.failure) Bollywood.load();
        // The films the library has show at once, without waiting for (or on) Seerr's rows.
        if (!owned.length) return waitingView(Bollywood.failure);
    }
    var scroller = h('div.scroller.discover', { attrs: { 'data-scroll': 'y', 'data-key': 'bollywood-scroll', 'data-under': '160' } });
    var featured = Bollywood.featuredList();
    if (featured.length) scroller.appendChild(featuredView(featured, Bollywood, 'Popular in Bollywood'));
    else scroller.classList.add('no-hero');
    var any = owned.length > 0;
    if (owned.length) {
        scroller.appendChild(shelf('In Your Library', 'row-bollywood-owned', owned.map(function (movie) {
            return titleCard('bollywood-owned', movie);
        })));
    }
    if (!rows) scroller.appendChild(h('p.quiet.empty', { text: Bollywood.failure || 'Loading…' }));
    Bollywood.ROWS.forEach(function (row, index) {
        var titles = (rows && rows[row.name]) || [];
        if (!titles.length) return;
        any = true;
        var key = 'row-bollywood-' + index;
        scroller.appendChild(shelf(row.name, key, titles.map(function (title) { return foundCard(key, title); }).concat([
            seeAllCard(key + '-all', function () { App.open({ kind: 'list', name: 'Bollywood', bollywood: true, start: row.choice }); }),
        ])));
    });
    if (rows && !any) scroller.appendChild(h('p.quiet.empty', { text: Connection.serverName() + ' found no Hindi films.' }));
    var genres = Bollywood.GENRES.map(function (name) {
        return Discover.genres.filter(function (genre) { return genre.name === name && genre.movie !== null; })[0];
    }).filter(Boolean);
    if (genres.length) {
        scroller.appendChild(shelf('Genres', 'row-bollywood-genres', genres.map(function (genre) {
            return genreCard('bollywood-genre-' + genre.name, genre.name, function () {
                App.open({ kind: 'list', name: 'Bollywood', bollywood: true, genre: genre });
            });
        })));
    }
    return scroller;
}

/** At the end of a row: the whole list behind it, with its filters. A poster's size, so the row keeps its line. */
function seeAllCard(key, act) {
    return focusable(h('div.card.poster-card.see-all', {}, h('div.art.poster', {}, h('span.see-all-words', { text: 'See All' }))), key, act);
}
