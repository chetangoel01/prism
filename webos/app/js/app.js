/*
 * Prism on an LG TV: Connect until the TV has a key, then the tabs (Home, Movies, TV Shows, Audiobooks,
 * Discover, Downloads, Search, Settings), with pages over them, and the player or an audiobook's Now Playing over everything. As
 * the Google TV app's MainActivity.
 *
 * Each screen is drawn again from what the app knows whenever that changes (App.changed()), keeping the highlight on
 * the same thing (by its data-key) and each scroller where it was.
 */
/** The app's version, as appinfo.json has it (webos/build.sh checks they match). */
var APP_VERSION = '1.0.0';

var App = {
    main: null,
    pagesEl: null,
    dialogEl: null,
    /** 'connect' or 'tabs'. */
    view: null,
    /** Pages open over the tabs, newest last: {kind, title?, opener, el}. */
    pages: [],
    /** A dialog over everything: {el, opener}. */
    dialog: null,
    pending: false,
    /** Something changed while the TV's keyboard was up: drawn once it goes. */
    later: false,

    start: function () {
        App.main = document.getElementById('main');
        App.pagesEl = document.getElementById('pages');
        App.dialogEl = document.getElementById('dialog');
        Preview.read();
        Connection.start();
        if (Preview.word('connect')) Connection.lastServer = Preview.word('connect');
        Keys.start();
        Player.start();
        Downloads.watch();
        // Leaving the app (Home, another input) ends a movie or an episode, as the TV's own apps do; an audiobook that is
        // playing plays on, as music does. Coming back reads it all again.
        document.addEventListener('visibilitychange', function () {
            if (document.hidden) {
                if (Player.isOpen() && !(Player.isBook() && (Player.starting || !Player.isPaused()))) Player.close();
            } else if (Connection.pairing) {
                Store.refreshEverything();
            }
        });
        if (Connection.pairing) App.connected();
        else App.disconnected();
    },

    /** The layer the remote speaks to: a dialog, the player or Now Playing, the newest page, else the screen under them. */
    layer: function () {
        if (App.dialog) return App.dialog.el;
        if (Player.onScreen()) return Player.layer();
        if (App.pages.length) return App.pages[App.pages.length - 1].el;
        return App.main;
    },

    connected: function () {
        App.pages.forEach(function (page) { page.el.remove(); });
        App.pages = [];
        App.view = 'tabs';
        Tabs.reset();
        App.draw();
        App.everythingRead = false;
        var pairing = Connection.pairing;
        Store.refreshEverything().then(function () {
            if (pairing !== Connection.pairing) return;     // Another server's since, with its own read.
            App.everythingRead = true;
            App.openPreview();
        });
    },

    disconnected: function () {
        App.pages.forEach(function (page) { page.el.remove(); });
        App.pages = [];
        App.closeDialog();
        App.view = 'connect';
        ConnectFlow.reset();
        App.draw();
    },

    /** Something the screens show changed: they are drawn again, once, before the next frame. */
    changed: function () {
        if (App.pending) return;
        App.pending = true;
        // Before the next frame; a page the TV hides gets no frames, and is drawn soon anyway, to be right when it shows.
        var draw = function () {
            if (!App.pending) return;
            App.pending = false;
            App.redraw();
        };
        requestAnimationFrame(draw);
        setTimeout(draw, 100);
    },

    draw: function () {
        App.main.textContent = '';
        App.main.appendChild(App.view === 'tabs' ? Tabs.build() : ConnectFlow.build());
        Nav.current = null;
        Nav.enter(App.layer());
    },

    redraw: function () {
        var active = document.activeElement;
        if (active && active.tagName === 'INPUT') {
            App.later = true;
            Player.draw();
            return;
        }
        if (App.view === 'tabs') Tabs.redraw();
        else ConnectFlow.redraw();
        App.pages.forEach(function (page) {
            var fresh = Pages.build(page);
            App.swap(page.el, fresh);
            page.el = fresh;
        });
        if (App.dialog && App.dialog.redraw) {
            var fresh = App.dialog.redraw();
            App.swap(App.dialog.el, fresh);
            App.dialog.el = fresh;
        }
        Player.draw();
        var layer = App.layer();
        if (!Nav.current || !layer.contains(Nav.current) || !Nav.visible(Nav.current)) Nav.enter(layer);
    },

    /**
     * `fresh` in the place of `old`, with the highlight on the same thing and each scroller where it was. Something
     * that's gone takes the highlight to what the layer remembers, or its first thing.
     */
    swap: function (old, fresh) {
        var had = Nav.current && old.contains(Nav.current) ? Nav.current.getAttribute('data-key') : null;
        var scrolled = {};
        App.scrollers(old).forEach(function (scroller) {
            scrolled[scroller.getAttribute('data-key')] = [scroller.scrollLeft, scroller.scrollTop, scroller._left, scroller._top];
        });
        old.replaceWith(fresh);
        App.scrollers(fresh).forEach(function (scroller) {
            var was = scrolled[scroller.getAttribute('data-key')];
            if (!was) return;
            // Where it was going, if it was on its way: a redraw mid-scroll doesn't stop it short.
            scroller.scrollLeft = was[2] !== undefined ? was[2] : was[0];
            scroller.scrollTop = was[3] !== undefined ? was[3] : was[1];
        });
        if (had) {
            var again = fresh.querySelector('.f[data-key="' + cssEscape(had) + '"]');
            if (again && Nav.visible(again)) Nav.focus(again, { noScroll: true });
            else if (fresh.contains(App.layer()) || App.layer() === fresh) Nav.enter(App.layer());
        }
    },

    /** The scrollers in `el`, and `el` itself when it is one, as a tab is (Home, Discover): each keeps its place. */
    scrollers: function (el) {
        var list = Array.prototype.slice.call(el.querySelectorAll('[data-scroll][data-key]'));
        if (el.hasAttribute('data-scroll') && el.hasAttribute('data-key')) list.unshift(el);
        return list;
    },

    /** A page over the tabs; Back closes it, and the highlight goes back to what opened it. */
    open: function (page) {
        page.opener = Nav.current;
        page.el = Pages.build(page);
        App.pagesEl.appendChild(page.el);
        App.pages.forEach(function (other) { other.el.classList.add('under'); });
        App.pages.push(page);
        Nav.current = null;
        Nav.enter(page.el);
        if (page.opened) page.opened();
    },

    closePage: function () {
        var page = App.pages.pop();
        if (!page) return;
        page.el.remove();
        var top = App.pages[App.pages.length - 1];
        if (top) top.el.classList.remove('under');
        App.backTo(page.opener);
    },

    /** The highlight back on `el` if it's still there, else on the layer now on top. */
    backTo: function (el) {
        var layer = App.layer();
        if (el && document.contains(el) && layer.contains(el) && Nav.visible(el)) Nav.focus(el);
        else {
            var key = el && el.getAttribute('data-key');
            var again = key && layer.querySelector('.f[data-key="' + cssEscape(key) + '"]');
            if (again && Nav.visible(again)) Nav.focus(again);
            else Nav.enter(layer);
        }
    },

    showDialog: function (el, redraw) {
        App.closeDialog();
        App.dialog = { el: el, opener: Nav.current, redraw: redraw || null };
        App.dialogEl.appendChild(el);
        Nav.current = null;
        Nav.enter(el);
    },

    closeDialog: function () {
        var dialog = App.dialog;
        if (!dialog) return;
        App.dialog = null;
        dialog.el.remove();
        App.backTo(dialog.opener);
    },

    /** Back: the dialog, then the player (its own way), then the page, then the screen's own. */
    back: function () {
        if (App.dialog) return App.closeDialog();
        if (Player.onScreen()) return Player.back();
        if (App.pages.length) return App.closePage();
        if (App.view === 'tabs') return Tabs.back();
        return ConnectFlow.back();
    },

    /** Leaves the app, as LG asks of Back on its first screen: the TV asks whether to exit. */
    exit: function () {
        var system = window.webOSSystem || window.PalmSystem;
        if (system && system.platformBack) system.platformBack();
        else if (!Bridge.isDev()) window.close();
    },

    /** A preview's "open:" a movie, a show, a title from Discover, a person, a top list, Explore's titles, a Bollywood
     *  row's See All ("open:bollywood-list row:N") or a book, "play:" a movie, an episode or a book, once what they need is
     *  read, and the library's filters. ("bollywood:on", Discover's switch, is read with the tabs.) */
    openPreview: function () {
        var library = Store.library;
        // Not before the first read is all in: Continue Watching, which "play:episode" plays from, comes last.
        if (!library || !App.everythingRead) return;
        // "genre:Comedy", "decade:1920" and "sort:title" set Movies' and TV Shows' filters.
        [LibraryChoices.movies, LibraryChoices.shows].forEach(function (choice) {
            if (Preview.word('genre')) choice.genre = Preview.word('genre');
            if (Preview.word('decade')) choice.decade = Number(Preview.word('decade'));
            if (['added', 'title', 'year'].indexOf(Preview.word('sort')) >= 0) choice.order = Preview.word('sort');
        });
        Preview.words.genre = Preview.words.decade = Preview.words.sort = null;
        var open = Preview.word('open');
        var play = Preview.word('play');
        // Discover's and the books' wait for them.
        if (/^(discover-|list|explore)/.test(open || '') && !Discover.rows) {
            if (!Discover.failure) Discover.load();
            return;
        }
        if ((open === 'book' || play === 'book') && !Books.library) return;
        var at = Preview.word('at');
        if (at) Player.previewAt = Number(at);
        Preview.words.at = null;
        Preview.words.open = null;
        Preview.words.play = null;
        var rows = Discover.rows;
        if (open === 'discover-movie' || open === 'discover-show') {
            var movies = open === 'discover-movie';
            var title = rows.trending.filter(function (t) { return t.isMovie === movies && t.status <= 1; })[0];
            if (title) App.open({ kind: 'title', title: title, askSeasons: Preview.word('ask') === 'seasons' });
        } else if (open === 'person') {
            App.open({ kind: 'person', id: 31, name: '' });
        } else if (open === 'list') {
            var chart = rows.charts[0];
            if (chart) App.open({ kind: 'list', name: chart.name, chart: chart.id });
        } else if (open === 'explore') {
            var service = rows.services[0];
            if (service) App.open({ kind: 'list', name: 'On ' + service.name, service: service });
        } else if (open === 'bollywood-list') {
            var row = Bollywood.ROWS[Number(Preview.word('row')) || 0];
            if (row) App.open({ kind: 'list', name: 'Bollywood', bollywood: true, start: row.choice });
        } else if (open === 'book') {
            var book = Books.listening()[0] || Books.added()[0];
            if (book) App.open({ kind: 'book', book: book });
        }
        if (open === 'movie') {
            var movie = library.movies.filter(function (m) { return m.backdrop; })[0];
            if (movie) App.open({ kind: 'movie', movie: movie });
        } else if (open === 'show') {
            var show = library.shows.filter(function (s) { return s.owned > 0; })[0];
            if (show) App.open({ kind: 'show', show: show });
        }
        if (play === 'movie') {
            var started = library.movies.filter(function (m) { return m.viewing && m.viewing.resumeAt !== null; })[0];
            if (started) Player.play('movie', String(started.tmdbId));
        } else if (play === 'episode') {
            var watching = Store.watching.filter(function (w) { return w.episode; })[0];
            if (watching) Player.play('episode', watching.episode.id);
        } else if (play === 'book') {
            var heard = Books.listening()[0] || Books.added()[0];
            if (heard) listen(heard);
        }
    },
};

/** A message over everything, gone with OK or Back. */
function notice(message) {
    var ok = focusable(h('button.button.primary', { text: 'OK' }), 'notice-ok', function () { App.closeDialog(); });
    App.showDialog(h('div.dialog', {}, h('div.panel.notice', {}, h('p', { text: message }), h('div.buttons', { attrs: { 'data-row': '' } }, ok))));
}

window.addEventListener('load', App.start);
