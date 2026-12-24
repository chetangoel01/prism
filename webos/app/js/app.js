/*
 * Prism on an LG TV: Connect until the TV has a key, then the tabs (Home, Movies, TV Shows, Search, Settings), with a
 * title's page over them, and the player over everything while something plays. As the Google TV app's MainActivity.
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
        // Leaving the app (Home, another input) ends what plays, as the TV's own apps do; coming back reads it all again.
        document.addEventListener('visibilitychange', function () {
            if (document.hidden) {
                if (Player.isOpen()) Player.close();
            } else if (Connection.pairing) {
                Store.refreshEverything();
            }
        });
        if (Connection.pairing) App.connected();
        else App.disconnected();
    },

    /** The layer the remote speaks to: a dialog, the player, the newest page, else the screen under them. */
    layer: function () {
        if (App.dialog) return App.dialog.el;
        if (Player.isOpen()) return Player.el;
        if (App.pages.length) return App.pages[App.pages.length - 1].el;
        return App.main;
    },

    connected: function () {
        App.pages.forEach(function (page) { page.el.remove(); });
        App.pages = [];
        App.view = 'tabs';
        Tabs.reset();
        App.draw();
        Store.refreshEverything().then(App.openPreview);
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
        Array.prototype.forEach.call(old.querySelectorAll('[data-scroll][data-key]'), function (scroller) {
            scrolled[scroller.getAttribute('data-key')] = [scroller.scrollLeft, scroller.scrollTop, scroller._left, scroller._top];
        });
        old.replaceWith(fresh);
        Array.prototype.forEach.call(fresh.querySelectorAll('[data-scroll][data-key]'), function (scroller) {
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
        if (Player.isOpen()) return Player.back();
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

    /** A preview's "open:movie", "open:show", "play:movie" and "play:episode", once the library is read. */
    openPreview: function () {
        var library = Store.library;
        if (!library) return;
        var at = Preview.word('at');
        if (at) Player.previewAt = Number(at);
        var open = Preview.word('open');
        var play = Preview.word('play');
        Preview.words.open = null;
        Preview.words.play = null;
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
        }
    },
};

/** A message over everything, gone with OK or Back. */
function notice(message) {
    var ok = focusable(h('button.button.primary', { text: 'OK' }), 'notice-ok', function () { App.closeDialog(); });
    App.showDialog(h('div.dialog', {}, h('div.panel.notice', {}, h('p', { text: message }), h('div.buttons', { attrs: { 'data-row': '' } }, ok))));
}

window.addEventListener('load', App.start);
