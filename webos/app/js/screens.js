/*
 * The screens, as the Google TV app has them (Connect.kt, Home.kt, Library.kt, Title.kt, Settings.kt), drawn for an LG
 * TV's 1920 by 1080: Connect, the tabs and what's under each, a title's page, and the dialogs.
 */

var ICONS = {
    play: '<path d="M8 5v14l11-7z"/>',
    again: '<path d="M12 5V1L7 6l5 5V7c3.3 0 6 2.7 6 6s-2.7 6-6 6-6-2.7-6-6H4c0 4.4 3.6 8 8 8s8-3.6 8-8-3.6-8-8-8z"/>',
    check: '<path d="M9 16.2L4.8 12l-1.4 1.4L9 19 21 7l-1.4-1.4z"/>',
    close: '<path d="M19 6.4L17.6 5 12 10.6 6.4 5 5 6.4 10.6 12 5 17.6 6.4 19 12 13.4 17.6 19 19 17.6 13.4 12z"/>',
    chevron: '<path d="M8.6 16.6L13.2 12 8.6 7.4 10 6l6 6-6 6z"/>',
    pause: '<path d="M6 19h4V5H6v14zm8-14v14h4V5h-4z"/>',
    back10: '<path d="M11.99 5V1l-5 5 5 5V7c3.31 0 6 2.69 6 6s-2.69 6-6 6-6-2.69-6-6h-2c0 4.42 3.58 8 8 8s8-3.58 8-8-3.58-8-8-8z"/><text x="12" y="16" font-size="7" text-anchor="middle" fill="currentColor">10</text>',
    forward10: '<path d="M12.01 5V1l5 5-5 5V7c-3.31 0-6 2.69-6 6s2.69 6 6 6 6-2.69 6-6h2c0 4.42-3.58 8-8 8s-8-3.58-8-8 3.58-8 8-8z"/><text x="12" y="16" font-size="7" text-anchor="middle" fill="currentColor">10</text>',
    subtitles: '<path d="M20 4H4c-1.1 0-2 .9-2 2v12c0 1.1.9 2 2 2h16c1.1 0 2-.9 2-2V6c0-1.1-.9-2-2-2zM4 12h4v2H4v-2zm10 6H4v-2h10v2zm6 0h-4v-2h4v2zm0-4H10v-2h10v2z"/>',
    audio: '<path d="M3 9v6h4l5 5V4L7 9H3zm13.5 3c0-1.77-1.02-3.29-2.5-4.03v8.05c1.48-.73 2.5-2.25 2.5-4.02zM14 3.23v2.06c2.89.86 5 3.54 5 6.71s-2.11 5.85-5 6.71v2.06c4.01-.91 7-4.49 7-8.77s-2.99-7.86-7-8.77z"/>',
    back: '<path d="M11.99 5V1l-5 5 5 5V7c3.31 0 6 2.69 6 6s-2.69 6-6 6-6-2.69-6-6h-2c0 4.42 3.58 8 8 8s8-3.58 8-8-3.58-8-8-8z"/>',
    forward: '<path d="M12.01 5V1l5 5-5 5V7c-3.31 0-6 2.69-6 6s2.69 6 6 6 6-2.69 6-6h2c0 4.42-3.58 8-8 8s-8-3.58-8-8 3.58-8 8-8z"/>',
    previous: '<path d="M6 6h2v12H6zm3.5 6l8.5 6V6z"/>',
    next: '<path d="M6 18l8.5-6L6 6v12zM16 6v12h2V6h-2z"/>',
    plus: '<path d="M19 13h-6v6h-2v-6H5v-2h6V5h2v6h6v2z"/>',
    list: '<path d="M4 10.5c-.83 0-1.5.67-1.5 1.5s.67 1.5 1.5 1.5 1.5-.67 1.5-1.5-.67-1.5-1.5-1.5zm0-6c-.83 0-1.5.67-1.5 1.5S3.17 7.5 4 7.5 5.5 6.83 5.5 6 4.83 4.5 4 4.5zm0 12c-.83 0-1.5.68-1.5 1.5s.68 1.5 1.5 1.5 1.5-.68 1.5-1.5-.67-1.5-1.5-1.5zM7 19h14v-2H7v2zm0-6h14v-2H7v2zm0-8v2h14V5H7z"/>',
    audiotrack: '<path d="M12 3v9.28a4.39 4.39 0 0 0-1.5-.28C8.01 12 6 14.01 6 16.5S8.01 21 10.5 21c2.31 0 4.2-1.75 4.45-4H15V6h4V3h-7z"/>',
    tune: '<path d="M3 17v2h6v-2H3zM3 5v2h10V5H3zm10 16v-2h8v-2h-8v-2h-2v6h2zM7 9v2H3v2h4v2h2V9H7zm14 4v-2H11v2h10zm-6-4h2V7h4V5h-4V3h-2v6z"/>',
    episodes: '<path d="M4 6H2v14c0 1.1.9 2 2 2h14v-2H4V6zm16-4H8c-1.1 0-2 .9-2 2v12c0 1.1.9 2 2 2h12c1.1 0 2-.9 2-2V4c0-1.1-.9-2-2-2zm-8 12.5v-9l6 4.5-6 4.5z"/>',
    warning: '<path d="M1 21h22L12 2 1 21zm12-3h-2v-2h2v2zm0-4h-2v-4h2v4z"/>',
    movie: '<path d="M18 4l2 4h-3l-2-4h-2l2 4h-3l-2-4H8l2 4H7L5 4H4c-1.1 0-1.99.9-1.99 2L2 18c0 1.1.9 2 2 2h16c1.1 0 2-.9 2-2V4h-4z"/>',
    tv: '<path d="M21 3H3c-1.1 0-2 .9-2 2v12c0 1.1.9 2 2 2h5v2h8v-2h5c1.1 0 1.99-.9 1.99-2L23 5c0-1.1-.9-2-2-2zm0 14H3V5h18v12z"/>',
    sleep: '<path d="M12.34 2.02C6.59 1.82 2 6.42 2 12c0 5.52 4.48 10 10 10 3.71 0 6.93-2.02 8.66-5.02-7.51-.25-12.09-8.43-8.32-14.96z"/>',
};

function icon(name) {
    var span = h('span.icon');
    span.innerHTML = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">' + ICONS[name] + '</svg>';
    return span;
}

/** A button: `key` for the highlight to find it again, `act` for OK. */
function button(key, label, act, options) {
    options = options || {};
    var el = h('button.button' + (options.primary ? '.primary' : '') + (options.danger ? '.danger' : '')
               + (options.cls ? '.' + options.cls : ''), {},
        options.icon ? icon(options.icon) : null, h('span', { text: label }));
    if (options.disabled) el.classList.add('disabled');
    if (options.first) el.setAttribute('data-first', '');
    return focusable(el, key, act, options.hold);
}

/** A row of buttons, which the remote moves along in order. */
function buttons(key) {
    return h('div.buttons', { attrs: { 'data-row': '', 'data-key': key } }, Array.prototype.slice.call(arguments, 1));
}

/** A field to type in with the TV's keyboard: the highlight lands on it, and OK brings up the keyboard. */
function field(key, value, placeholder, typed, go, options) {
    options = options || {};
    var input = h('input', { attrs: { type: 'text', value: value, placeholder: placeholder, autocomplete: 'off',
                                      autocapitalize: options.capitals ? 'characters' : 'off', spellcheck: 'false',
                                      maxlength: String(options.most || 64), 'data-input': key } });
    input.value = value;
    input._go = go || null;
    input.addEventListener('input', function () {
        var text = options.capitals ? input.value.toUpperCase() : input.value;
        if (text !== input.value) input.value = text;
        typed(text);
    });
    input.addEventListener('blur', function () {
        wrapper.classList.remove('typing');
        // What changed while typing is drawn now (App.redraw waits, so the field isn't replaced under the keyboard).
        if (App.later) {
            App.later = false;
            App.changed();
        }
    });
    var wrapper = focusable(h('div.field' + (options.cls ? '.' + options.cls : ''), {}, input), key, function () {
        wrapper.classList.add('typing');
        input.focus({ preventScroll: true });
        var end = input.value.length;
        try { input.setSelectionRange(end, end); } catch (error) { /* Not every input has a caret. */ }
    });
    return wrapper;
}

/** While the library loads, or why it didn't. */
function waitingView(failure) {
    return h('div.waiting', { text: failure || 'Loading…' });
}

/**
 * What a tab with nothing to show says, rather than a screen that looks as if it broke, as the Apple TV's and the
 * iPhone's do: a picture, why, and the way on (a button), in the middle of the screen under the tabs. Down from the
 * tabs lands on the button.
 */
function nothingView(symbol, title, message, action) {
    return h('div.nothing-here', {},
        h('div.nothing-symbol', {}, icon(symbol)),
        h('h2', { text: title }),
        h('p.quiet', { text: message }),
        action ? buttons('nothing-buttons', action) : null);
}

/** While the library loads; once it couldn't be read, why, with Try Again. */
function libraryWaiting() {
    if (!Store.failure) return waitingView(null);
    return nothingView('warning', 'Couldn’t Load Your Library', Store.failure, tryLibraryAgain());
}

/**
 * Try Again: the library read from the server again, which its words say while it is. Where it came, the button goes,
 * and the highlight with it to the tab's name, over what the tab shows now.
 */
function tryLibraryAgain() {
    return button('try-again', Store.trying ? 'Trying Again…' : 'Try Again', function () {
        if (Store.trying) return;
        Store.trying = true;
        App.changed();
        var done = function () {
            Store.trying = false;
            App.changed();
        };
        Store.refreshEverything(done).then(done, done);
    }, { primary: true, icon: 'again', cls: Store.trying ? 'dim' : null });
}

/** Go to Discover: that tab, with the highlight on its name, as moving along the tabs leaves it. */
function goToDiscover() {
    return button('go-to-discover', 'Go to Discover', function () {
        var index = Tabs.names.map(function (name) { return name[0]; }).indexOf('discover');
        Nav.focus(Tabs.tab(index));
    }, { primary: true });
}

// Cards

/** A poster that grows when it has the highlight, with its title under it. */
function posterCard(key, item, subtitle, act, hold) {
    return focusable(h('div.card.poster-card', {},
        h('div.art.poster', {}, h('span.fallback', { text: item.title }), picture(pictureUrl(item.picture), null, item.title)),
        h('div.card-title', { text: item.title }),
        subtitle ? h('div.card-subtitle', { text: subtitle }) : null), key, act, hold);
}

/** A 16:9 picture with its title under it and how far the person is, for Continue Watching and episodes. */
function wideCard(key, art, title, subtitle, progress, act, hold) {
    return focusable(h('div.card.wide-card', {},
        h('div.art.wide', {}, picture(pictureUrl(art), null, title),
            progress !== null && progress !== undefined
                ? h('div.progress', {}, h('div.progress-done', { style: { width: Math.max(2, Math.min(100, progress * 100)) + '%' } }))
                : null),
        h('div.card-title', { text: title }),
        subtitle ? h('div.card-subtitle', { text: subtitle }) : null), key, act, hold);
}

/** A row of cards under its heading, scrolled sideways by the remote. */
function shelf(title, key, cards) {
    return h('section.shelf', { attrs: { 'data-line': '' } },
        h('h2.shelf-title', { text: title }),
        h('div.row', { attrs: { 'data-row': '', 'data-scroll': 'x', 'data-key': key } }, h('div.row-inner', {}, cards)));
}

function movieSubtitle(movie) {
    if (!movie.canPlay) return 'Not ready yet';
    if (movie.viewing && movie.viewing.played) return 'Watched';
    return movie.year > 0 ? String(movie.year) : '';
}

function showSubtitle(show) {
    return show.owned === 0 ? 'No episodes yet' : plural(show.seasons, 'season');
}

function titleCard(prefix, item) {
    if (item.kind === 'movie') {
        return posterCard(prefix + '-m' + item.tmdbId, item, movieSubtitle(item), function () { App.open({ kind: 'movie', movie: item }); });
    }
    return posterCard(prefix + '-s' + item.tvdbId, item, showSubtitle(item), function () { App.open({ kind: 'show', show: item }); });
}

/** A backdrop from edge to edge behind the top of a page, darker to the left for the words over it, fading below. */
function backdrop(id) {
    return h('div.backdrop', {}, picture(id ? pictureUrl('wide:' + id) : null), h('div.shade-left'), h('div.shade-bottom'));
}

/** A title's logo where it has one, else its name, large. */
function titleMark(logo, title) {
    var name = h('div.title-name', { text: title });
    if (!logo) return name;
    var img = picture(pictureUrl(logo), 'logo', title);
    if (!img) return name;
    var box = h('div.title-mark', {}, img);
    img.addEventListener('error', function () { box.replaceWith(name); });
    return box;
}

/** A title's details in two columns, leaving out what the library doesn't know. The remote can move down to it. */
function information(key, rows) {
    return focusable(h('div.information', {}, h('h3', { text: 'Information' }),
        rows.filter(function (row) { return row[1]; }).map(function (row) {
            return h('div.info-row', {}, h('span.info-name', { text: row[0] }), h('span.info-value', { text: row[1] }));
        })), key);
}

// Connect

/**
 * Connect, as on the other TVs: the server (found on the home network, the last one, or typed with the remote), then
 * Connect, which asks the devices already connected to allow this TV by matching a number; or a code from Prism on a Mac.
 */
var ConnectFlow = {
    state: null,
    view: null,

    reset: function () {
        var start = Preview.word('connect') || Connection.lastServer;
        ConnectFlow.go(start ? { step: 'server', server: start } : { step: 'address' }, true);
    },

    /** Another step: what the last one was doing stops (its state is no longer the current one). */
    go: function (state, quiet) {
        ConnectFlow.state = state;
        if (!quiet) App.draw();
        if (state.step === 'address') ConnectFlow.look(state);
        else if (state.step === 'server') ConnectFlow.hello(state);
        else if (state.step === 'waiting') ConnectFlow.wait(state);
    },

    build: function () {
        App.main._enter = null;
        var state = ConnectFlow.state;
        var view = state.step === 'address' ? addressScreen(state) : state.step === 'server' ? serverScreen(state)
            : state.step === 'waiting' ? waitingScreen(state) : codeScreen(state);
        ConnectFlow.view = h('div.connect', {}, view);
        return ConnectFlow.view;
    },

    redraw: function () {
        if (!ConnectFlow.view) return;
        var old = ConnectFlow.view;
        App.swap(old, ConnectFlow.build());
    },

    current: function (state) { return ConnectFlow.state === state && App.view === 'connect'; },

    back: function () {
        var state = ConnectFlow.state;
        if (state.step === 'waiting') return ConnectFlow.cancel(state);
        if (state.step === 'code') return ConnectFlow.go({ step: 'server', server: state.server });
        if (state.step === 'address' && state.from) return ConnectFlow.go({ step: 'server', server: state.from });
        App.exit();
    },

    /** The servers that say on this network where their door for TVs is, while Address shows. */
    look: function (state) {
        state.found = state.found || [];
        state.typed = state.typed || '';
        var first = true;
        (function again() {
            if (!ConnectFlow.current(state)) return;
            Bridge.service('discover', { seconds: first ? 1.5 : 2.5 }, 15).then(function (reply) {
                if (!ConnectFlow.current(state)) return;
                var had = state.found.length;
                state.found = reply.servers || [];
                App.changed();
                // The first server found takes the highlight while nothing is typed, which puts the keyboard away.
                if (!had && state.found.length && !state.typed && document.activeElement.tagName !== 'INPUT') {
                    requestAnimationFrame(function () {
                        var button = App.main.querySelector('[data-key="found-0"]');
                        if (button) Nav.focus(button);
                    });
                }
            }, function () {}).then(function () {
                first = false;
                setTimeout(again, 1500);
            });
        })();
    },

    hello: function (state) {
        state.trouble = null;
        state.hello = null;
        var isHome = /^https:\/\//.test(state.server);
        FrontDoor.ask(state.server, 'GET', 'hello', null, 8).then(function (hello) {
            if (!ConnectFlow.current(state)) return;
            hello = hello || {};
            state.hello = hello;
            if (!hello.version || !(hello.kinds || []).some(function (kind) { return kind === FrontDoor.KIND; })) {
                state.trouble = (hello.name || 'The server') + ' runs an older Prism. Update it by running setup on it again, or connect with a code from Prism on a Mac.';
            } else if (Preview.word('join') && !ConnectFlow.previewAsked) {
                ConnectFlow.previewAsked = true;
                ConnectFlow.connect(state);
            }
            App.changed();
            ConnectFlow.focusConnect(state);
        }, function (error) {
            if (!ConnectFlow.current(state)) return;
            var name = hostOf(state.server);
            state.trouble = error.kind === 'oldServer' ? name + ' runs an older Prism. Connect with a code from Prism on a Mac.'
                : error.kind === 'refused' ? error.message
                : isHome ? name + ' isn’t answering. Check that it’s on, and on the same network as this TV.'
                : name + ' isn’t answering.';
            App.changed();
        });
    },

    focusConnect: function (state) {
        requestAnimationFrame(function () {
            if (!ConnectFlow.current(state) || state.trouble) return;
            var connect = App.main.querySelector('[data-key="connect"]');
            // Only while the highlight is still on Connect (or nowhere): not once the person has moved on.
            var current = Nav.current && App.layer().contains(Nav.current) ? Nav.current.getAttribute('data-key') : null;
            if (connect && (current === null || current === 'connect')) Nav.focus(connect);
        });
    },

    connect: function (state) {
        if (state.isAsking) return;
        state.isAsking = true;
        state.failure = null;
        Connection.notice = null;
        App.changed();
        FrontDoor.ask(state.server, 'POST', 'join', { name: Connection.name, model: Connection.model, kind: FrontDoor.KIND })
            .then(function (asking) {
                if (!ConnectFlow.current(state)) return;
                state.isAsking = false;
                if (asking) ConnectFlow.go({ step: 'waiting', server: state.server, asking: asking });
            }, function (error) {
                if (!ConnectFlow.current(state)) return;
                state.isAsking = false;
                state.failure = error.message;
                App.changed();
            });
    },

    /** Waits for the answer, a long ask at a time, until it's allowed, denied or runs out. */
    wait: function (state) {
        (function again() {
            if (!ConnectFlow.current(state)) return;
            FrontDoor.ask(state.server, 'GET', 'join/' + state.asking.id, null, 40).then(function (answer) {
                if (!ConnectFlow.current(state)) return;
                answer = answer || {};
                if (answer.state === 'allowed') {
                    ConnectFlow.paired(state, answer);
                } else if (answer.state === 'denied') {
                    Connection.notice = answer.by ? answer.by + ' didn’t allow this TV.' : 'This TV wasn’t allowed.';
                    ConnectFlow.go({ step: 'server', server: state.server });
                } else if (answer.state === 'expired') {
                    Connection.notice = 'Nobody allowed this TV in time. Connect to ask again.';
                    ConnectFlow.go({ step: 'server', server: state.server });
                } else {
                    state.failure = null;
                    again();
                }
            }, function (error) {
                if (!ConnectFlow.current(state)) return;
                state.failure = error.message;
                App.changed();
                setTimeout(again, 3000);
            });
        })();
    },

    cancel: function (state) {
        FrontDoor.ask(state.server, 'DELETE', 'join/' + state.asking.id, null, 5).catch(function () {});
        ConnectFlow.go({ step: 'server', server: state.server });
    },

    /** Connected: the pairing keeps the server's certificate as this TV saw it, without which it isn't kept. */
    paired: function (state, answer) {
        var server = state.server;
        FrontDoor.ask(server, 'GET', 'hello').catch(function () { return null; }).then(function (hello) {
            if (!ConnectFlow.current(state)) return;
            var pin = Pins.seen[Pins.origin(server)] || null;
            if (!pin || !answer.key) {
                Connection.notice = 'This TV couldn’t finish connecting. Connect to ask again.';
                return ConnectFlow.go({ step: 'server', server: server });
            }
            Connection.paired({ server: server, key: String(answer.key), id: String(answer.id || ''),
                                name: String(answer.name || ''), serverName: hello && hello.name ? hello.name : null,
                                pin: pin });
        });
    },

    pair: function (state) {
        if (state.isPairing) return;
        state.isPairing = true;
        state.failure = null;
        App.changed();
        FrontDoor.ask(state.server, 'POST', 'pair', { code: state.code, name: Connection.name, kind: FrontDoor.KIND })
            .then(function (paired) {
                if (!ConnectFlow.current(state)) return;
                ConnectFlow.paired(state, paired || {});
            }, function (error) {
                if (!ConnectFlow.current(state)) return;
                state.isPairing = false;
                state.failure = error.message;
                App.changed();
            });
    },
};

function connectHeader(title, line) {
    return h('div.connect-header', {}, mark(), h('h1', { text: title }), h('p', { text: line }));
}

function addressScreen(state) {
    function go() {
        var server = Connection.address(state.typed);
        if (!server) {
            state.failure = 'That isn’t a server’s address on this network. It looks like 192.168.1.20.';
            App.changed();
        } else {
            ConnectFlow.go({ step: 'server', server: server });
        }
    }
    var found = (state.found || []).map(function (server, index) {
        return button('found-' + index, server.name, function () { ConnectFlow.go({ step: 'server', server: server.address }); },
                      { cls: 'server-found', first: index === 0 });
    });
    return h('div.connect-page', {},
        connectHeader('Prism', 'Your movies and shows, on this TV. Choose your server, or type its address.'),
        found.length ? h('div.found', {}, found) : h('p.quiet', { text: 'Looking for servers on this network…' }),
        h('p.quiet.or', { text: 'Or type its address' }),
        field('address', state.typed || '', '192.168.1.20', function (text) { state.typed = text; state.failure = null; }, go,
              { cls: 'address', most: 21 }),
        state.failure ? h('p.warning', { text: state.failure }) : null,
        buttons('address-buttons', button('continue', 'Continue', go, { primary: true })));
}

/** The server's newest posters, dimmed, behind Connect: rows of them, every other row half a poster along. */
function posterWall(posters) {
    if (!posters || !posters.length) return null;
    var wall = h('div.poster-wall');
    for (var row = 0; row < 4; row++) {
        var line = h('div.wall-row' + (row % 2 ? '.offset' : ''));
        for (var column = 0; column < 11; column++) {
            line.appendChild(h('div.wall-poster', {}, picture(pictureUrl('small:tmdb:' + posters[(row * 11 + column) % posters.length]))));
        }
        wall.appendChild(line);
    }
    wall.appendChild(h('div.wall-shade'));
    return wall;
}

function serverScreen(state) {
    var hello = state.hello;
    var name = (hello && hello.name) || hostOf(state.server);
    var status;
    if (state.trouble) status = h('p.warning.trouble', { text: '⚠ ' + state.trouble });
    else if (hello) status = h('div.pill', {}, h('span.dot'), h('b', { text: hello.name }), h('span.quiet', { text: ' · on this network' }));
    else status = h('p.quiet', { text: 'Looking for ' + name + '…' });
    var actions = state.trouble
        ? [button('try-again', 'Try Again', function () { ConnectFlow.go({ step: 'server', server: state.server }); }, { primary: true })]
        : [button('connect', state.isAsking ? 'Asking…' : 'Connect', function () { if (state.hello) ConnectFlow.connect(state); },
                  { primary: true, first: true, cls: hello && !state.isAsking ? null : 'dim' })];
    actions.push(button('use-code', 'Use a Code', function () { ConnectFlow.go({ step: 'code', server: state.server, code: '' }); }));
    actions.push(button('change', 'Change Server', function () { ConnectFlow.go({ step: 'address', from: state.server }); }));
    return h('div.connect-page.with-wall', {},
        posterWall(hello && hello.posters),
        h('div.connect-middle', {},
            connectHeader('Prism', 'Your movies and shows from ' + name + ', on this TV.'),
            status,
            Connection.notice ? h('p.quiet.notice-line', { text: Connection.notice }) : null,
            state.failure ? h('p.warning', { text: state.failure }) : null,
            buttons.apply(null, ['server-buttons'].concat(actions))));
}

function waitingScreen(state) {
    var asking = state.asking;
    var kinds = [['mac', 'Mac'], ['iphone', 'iPhone'], ['ipad', 'iPad']].filter(function (kind) {
        return (asking.devices || {})[kind[0]] > 0;
    }).map(function (kind) { return kind[1]; });
    var devices = kinds.length > 1 ? kinds.slice(0, -1).join(', ') + ' or ' + kinds[kinds.length - 1]
        : kinds[0] || 'Mac, iPhone or iPad';
    return h('div.connect-page', {},
        connectHeader('Allow This TV', 'Open Prism on your ' + devices + '. Check it shows this number, then choose Allow.'),
        h('div.number', {}, String(asking.number || '').split('').map(function (digit) { return h('span', { text: digit }); })),
        h('p.quiet', { text: state.failure || 'Waiting for Allow…' }),
        buttons('waiting-buttons', button('cancel', 'Cancel', function () { ConnectFlow.cancel(state); }, { first: true })));
}

/** A code from Prism on a Mac, in Settings → Devices. */
function codeScreen(state) {
    function go() { if ((state.code || '').length >= 8) ConnectFlow.pair(state); }
    return h('div.connect-page', {},
        connectHeader('Connect with a Code', 'On your Mac, open Prism’s Settings → Devices and choose Add a Device. Type the code it shows.'),
        field('code', state.code || '', '', function (text) { state.code = text.slice(0, 9); state.failure = null; }, go,
              { cls: 'code', capitals: true, most: 9 }),
        state.failure ? h('p.warning', { text: state.failure }) : null,
        buttons('code-buttons',
            button('pair', state.isPairing ? 'Connecting…' : 'Connect', go, { primary: true, cls: state.isPairing ? 'dim' : null }),
            button('code-cancel', 'Cancel', function () { ConnectFlow.go({ step: 'server', server: state.server }); })));
}

// The tabs

/**
 * Along the top, as on Google TV: Home, Movies, TV Shows, Audiobooks, Discover, Downloads, Search and
 * Settings. Each tab keeps its place while another
 * shows. Audiobooks shows once the server has audiobooks, as it had them last time until they are read, so the tabs
 * don't move under the highlight. Moving along the tabs shows each; Down goes into what's under it. Back from a tab's content goes up to the
 * tabs (and its content back to its top), from another tab to Home, and from Home it leaves the app, as LG asks.
 */
var Tabs = {
    names: [['home', 'Home'], ['movies', 'Movies'], ['shows', 'TV Shows'], ['books', 'Audiobooks'],
            ['discover', 'Discover'], ['downloads', 'Downloads'], ['search', 'Search'], ['settings', 'Settings']],
    selected: 0,
    el: null,
    bar: null,
    zones: {},
    views: {},
    stale: {},
    searchText: '',

    reset: function () {
        var wanted = Preview.word('tab');
        var index = Tabs.names.map(function (n) { return n[0]; }).indexOf(wanted);
        Tabs.selected = index >= 0 ? index : 0;
        Tabs.searchText = Preview.word('search') || '';
        Tabs.zones = {};
        Tabs.views = {};
        Tabs.stale = {};
    },

    tab: function (index) { return Tabs.bar && Tabs.bar.children[index]; },

    build: function () {
        Tabs.el = h('div.tabs-view');
        Tabs.zones = {};
        Tabs.views = {};
        Tabs.stale = {};
        Tabs.names.forEach(function (name) {
            var zone = h('div.tab-content', { attrs: { 'data-zone': '', 'data-key': 'zone-' + name[0] } });
            zone._enter = function () { return Nav.remembered(zone) || Nav.first(zone); };
            Tabs.zones[name[0]] = zone;
            Tabs.el.appendChild(zone);
        });
        Tabs.bar = h('nav.tabbar', { attrs: { 'data-zone': '', 'data-row': '', 'data-key': 'tabbar' } },
            Tabs.names.map(function (name, index) {
                var tab = focusable(h('div.tab', { text: name[1] }), 'tab-' + name[0], function () {
                    var into = Tabs.zones[name[0]];
                    Nav.enter(into);
                });
                tab._focus = function () { Tabs.select(index); Tabs.updateAway(); };
                return tab;
            }));
        Tabs.bar._enter = function () { return Tabs.tab(Tabs.selected); };
        Tabs.el.appendChild(h('div.tab-shade'));
        Tabs.el.appendChild(Tabs.bar);
        App.main._enter = function () { return Tabs.tab(Tabs.selected); };
        Tabs.show();
        Tabs.showBooks();
        return Tabs.el;
    },

    select: function (index) {
        if (index === Tabs.selected && Tabs.views[Tabs.names[index][0]]) return;
        Tabs.selected = index;
        Tabs.show();
    },

    show: function () {
        Tabs.names.forEach(function (name, index) {
            Tabs.zones[name[0]].classList.toggle('shown', index === Tabs.selected);
            Tabs.tab(index).classList.toggle('selected', index === Tabs.selected);
        });
        var name = Tabs.names[Tabs.selected][0];
        if (name === 'discover') Discover.entered();
        if (name === 'books') Books.entered();
        if (!Tabs.views[name]) {
            Tabs.views[name] = Tabs.make(name);
            Tabs.zones[name].appendChild(Tabs.views[name]);
        } else if (Tabs.stale[name]) {
            Tabs.remake(name);
        }
        Tabs.updateAway();
    },

    /** The Audiobooks tab, when the server has audiobooks or it is the one showing. */
    showBooks: function () {
        if (!Tabs.bar) return;
        var books = Tabs.names.map(function (n) { return n[0]; }).indexOf('books');
        Tabs.tab(books).classList.toggle('hidden', !Books.has() && Tabs.selected !== books);
    },

    make: function (name) {
        var view = name === 'home' ? homeView() : name === 'movies' ? libraryView(false) : name === 'shows' ? libraryView(true)
            : name === 'books' ? booksView() : name === 'discover' ? discoverView() : name === 'downloads' ? downloadsView()
            : name === 'search' ? searchView() : settingsView();
        Array.prototype.forEach.call(view.querySelectorAll('[data-scroll="y"]'), function (scroller) {
            scroller.addEventListener('scroll', Tabs.updateAway);
        });
        if (view.getAttribute('data-scroll') === 'y') view.addEventListener('scroll', Tabs.updateAway);
        return view;
    },

    /** The tab showing, drawn again in its place; the others when they next show, as a hidden tab's scrollers have no
     *  place to keep until then. */
    redraw: function () {
        var shown = Tabs.names[Tabs.selected][0];
        Object.keys(Tabs.views).forEach(function (name) {
            if (name === shown) Tabs.remake(name);
            else Tabs.stale[name] = true;
        });
        Tabs.showBooks();
        Tabs.updateAway();
    },

    remake: function (name) {
        var old = Tabs.views[name];
        var fresh = Tabs.make(name);
        Tabs.views[name] = fresh;
        Tabs.stale[name] = false;
        App.swap(old, fresh);
    },

    scroller: function () {
        var view = Tabs.views[Tabs.names[Tabs.selected][0]];
        if (!view) return null;
        return view.getAttribute('data-scroll') === 'y' ? view : view.querySelector('[data-scroll="y"]');
    },

    /** Scrolled down into a tab, its content takes the whole screen; the tabs come back with the highlight. */
    updateAway: function () {
        if (!Tabs.el) return;
        var scroller = Tabs.scroller();
        var onTabs = Nav.current && Tabs.bar.contains(Nav.current);
        Tabs.el.classList.toggle('away', !onTabs && !!scroller && scroller.scrollTop > 48);
    },

    back: function () {
        if (Nav.current && !Tabs.bar.contains(Nav.current)) {
            var scroller = Tabs.scroller();
            if (scroller) Nav.scrollTo(scroller, { top: 0 });
            Array.prototype.forEach.call(Tabs.zones[Tabs.names[Tabs.selected][0]].querySelectorAll('[data-scroll="x"]'), function (row) {
                Nav.scrollTo(row, { left: 0 });
            });
            Nav.focus(Tabs.tab(Tabs.selected), { noScroll: true });
            Tabs.updateAway();
            return;
        }
        if (Tabs.selected !== 0) {
            Nav.focus(Tabs.tab(0));
            return;
        }
        App.exit();
    },
};

// Home

/** Home: what's newest at the top, with Play; then Continue Watching and Recently Added. */
function homeView() {
    var library = Store.library;
    if (!library) return libraryWaiting();
    if (!library.movies.length && !library.shows.length) return noTitlesView(library);
    var added = Store.added();
    // The newest title with a picture to show that can play now, a movie or a show.
    var hero = added.filter(function (item) {
        return item.backdrop && (item.kind === 'movie' ? item.canPlay : item.owned > 0);
    })[0];
    var scroller = h('div.scroller.home', { attrs: { 'data-scroll': 'y', 'data-key': 'home-scroll', 'data-under': '160' } });
    if (hero) scroller.appendChild(heroView(hero));
    else scroller.classList.add('no-hero');
    if (Store.watching.length) {
        scroller.appendChild(shelf('Continue Watching', 'row-watching', Store.watching.map(watchingCard)));
    }
    if (added.length) {
        scroller.appendChild(shelf('Recently Added', 'row-added', added.slice(0, 20).map(function (item) { return titleCard('added', item); })));
    }
    return scroller;
}

/**
 * Home with no movie and no show: that Radarr or Sonarr didn't answer, with Try Again, or that nothing has come yet,
 * with the way to Discover.
 */
function noTitlesView(library) {
    var silent = [['radarr', 'Radarr'], ['sonarr', 'Sonarr']].filter(function (service) {
        return library.errors.indexOf(service[0]) >= 0;
    }).map(function (service) { return service[1]; });
    if (silent.length) {
        return nothingView('warning', 'Couldn’t Read Your Library',
            silent.length === 1 ? silent[0] + ' isn’t answering.' : 'Radarr and Sonarr aren’t answering.', tryLibraryAgain());
    }
    return nothingView('movie', 'No Movies or Shows Yet', 'Find something to watch in Discover. It shows here once it has downloaded.',
        goToDiscover());
}

/** The newest title, large, from the top of the screen, under the tabs: Play and Details. */
function heroView(item) {
    var isMovie = item.kind === 'movie';
    var logo = isMovie ? Store.logos[item.tmdbId] : item.logo;
    if (isMovie) Store.loadLogo(item.tmdbId);
    var line = isMovie
        ? facts(item.year > 0 ? String(item.year) : '', item.certification, runtime(item.runtime), item.genres.slice(0, 2).join(', '))
        : facts(item.year > 0 ? String(item.year) : '', item.genres.slice(0, 2).join(', '), plural(item.seasons, 'season'));
    var play = isMovie
        ? button('hero-play', item.viewing && item.viewing.resumeAt !== null ? 'Resume' : 'Play', function () {
            Player.play('movie', String(item.tmdbId));
        }, { primary: true, icon: 'play' })
        : button('hero-play', 'Play', function () {
            var start = Store.episodes[item.tvdbId] ? Promise.resolve() : Store.loadEpisodes(item);
            start.then(function () {
                var next = Store.nextEpisode(item);
                if (next) Player.play('episode', next.id);
            });
        }, { primary: true, icon: 'play' });
    var details = button('hero-details', 'Details', function () {
        App.open(isMovie ? { kind: 'movie', movie: item } : { kind: 'show', show: item });
    });
    return h('div.hero', { attrs: { 'data-top': '' } },
        backdrop(item.backdrop),
        h('div.hero-words', {},
            h('div.eyebrow', { text: 'New in Your Library' }),
            titleMark(logo, item.title),
            h('div.facts', { text: line }),
            h('p.overview.two-lines', { text: item.overview }),
            buttons('hero-buttons', play, details)));
}

/** A movie or an episode part way through or up next. Hold OK for Mark as Watched or Remove. */
function watchingCard(watching) {
    if (watching.movie) {
        var movie = watching.movie;
        var position = movie.viewing ? movie.viewing.position : 0;
        var length = movie.runtime * 60;
        return wideCard('watching-' + watching.key, movie.backdrop ? 'wide:' + movie.backdrop : movie.picture, movie.title,
            length > 0 ? timeLeft(length - position) : '', length > 0 ? position / length : null,
            function () { Player.play('movie', String(movie.tmdbId)); },
            function () {
                choices(movie.title, [
                    ['Mark as Watched', function () { return Store.markWatched('movie', String(movie.tmdbId), true); }],
                    ['Remove from Continue Watching', function () { return Store.leaveWatching('movie', movie.tmdbId); }],
                ]);
            });
    }
    var episode = watching.episode;
    var show = watching.show;
    var span = episode.runtime * 60;
    var started = episode.position > 0 && !episode.played;
    var where = 'S' + episode.season + ', E' + episode.number;
    return wideCard('watching-' + watching.key, episode.still || (show.backdrop ? 'wide:' + show.backdrop : null), show.title,
        where + ' · ' + (started && span > 0 ? timeLeft(span - episode.position) : episode.title),
        started && span > 0 ? episode.position / span : null,
        function () { Player.play('episode', episode.id); },
        function () {
            choices(show.title + ' · ' + where, [
                ['Mark ' + where + ' as Watched', function () { return Store.markWatched('episode', episode.id, true, show); }],
                ['Remove from Continue Watching', function () { return Store.leaveWatching('show', show.tvdbId); }],
            ]);
        });
}

// Movies, TV Shows and Search

/**
 * Movies or TV Shows: every poster in the library, newest first, under filters: the order (Recently Added, Title,
 * Release Year), a genre, a decade, the language it was made in and, for movies, watched or not, from what the library has.
 */
function libraryView(shows) {
    var library = Store.library;
    if (!library) return libraryWaiting();
    var choice = shows ? LibraryChoices.shows : LibraryChoices.movies;
    var all = shows ? library.shows : library.movies;
    if (!all.length) return noLibraryTitlesView(shows, library);
    var titles = chooseTitles(choice, all.slice());
    var kind = shows ? 'show' : 'movie';
    var count = choice.isNarrowed() ? titles.length + ' of ' + all.length + ' ' + kind + 's' : plural(all.length, kind);
    var scroller = h('div.scroller.grid-page.filtered', { attrs: { 'data-scroll': 'y', 'data-key': shows ? 'shows-scroll' : 'movies-scroll', 'data-under': '160' } });
    scroller.appendChild(filterBar(shows ? 'shows-filters' : 'movies-filters', libraryFilters(choice, all, !shows),
        choice.isNarrowed() ? function () { choice.clear(); } : null, count));
    if (!titles.length) {
        scroller.appendChild(h('p.quiet.nothing', { text: 'Nothing in ' + Connection.serverName() + ' matches these filters.' }));
    }
    scroller.appendChild(h('div.grid', {}, titles.map(function (item) { return titleCard(shows ? 'shows' : 'movies', item); })));
    return scroller;
}

/**
 * Movies or TV Shows with none to show: that Radarr or Sonarr didn't answer, with Try Again, or that none has come yet,
 * with the way to Discover.
 */
function noLibraryTitlesView(shows, library) {
    var service = shows ? 'Sonarr' : 'Radarr';
    if (library.errors.indexOf(service.toLowerCase()) >= 0) {
        return nothingView('warning', service + ' Isn’t Answering',
            'Your ' + (shows ? 'TV shows' : 'movies') + ' appear here once it answers again.', tryLibraryAgain());
    }
    return nothingView(shows ? 'tv' : 'movie', shows ? 'No TV Shows Yet' : 'No Movies Yet',
        'Request one in Discover, and it shows here once it has downloaded.', goToDiscover());
}

/**
 * Search, as you type with the TV's keyboard: the library's movies and shows, its audiobooks, then, from Seerr, movies
 * and shows to request and people, read once typing stops. What it found stays while another tab shows.
 */
var Search = {
    words: '',
    results: [],
    people: [],
    failure: null,
    searched: '',
    timer: null,
    pairing: null,
    /** Shows what was found in the Search tab drawn last. */
    show: null,

    /** What was typed: the library at once, Seerr once typing has stopped for a moment. */
    typed: function (text) {
        Tabs.searchText = text;
        var words = text.trim().toLowerCase();
        if (words === Search.words && Search.pairing === Connection.pairing) return;
        clearTimeout(Search.timer);
        Search.words = words;
        Search.pairing = Connection.pairing;
        // What Seerr found for the words before stays until it answers for these.
        if (words.length < 2) {
            Search.results = [];
            Search.people = [];
            Search.searched = '';
            Search.failure = null;
        } else {
            Search.timer = setTimeout(function () { Search.ask(words); }, 700);
        }
    },

    ask: function (words) {
        var library = Store.library;
        var pairing = Connection.pairing;
        FrontDoor.call('search', { query: words }, 30).then(function (reply) {
            if (words !== Search.words || pairing !== Connection.pairing) return;
            var owned = {};
            (library ? library.movies : []).forEach(function (m) { owned['movie:' + m.tmdbId] = true; });
            (library ? library.shows : []).forEach(function (s) { if (s.tmdbId) owned['tv:' + s.tmdbId] = true; });
            var seen = {};
            Search.results = foundList(reply && reply.results).filter(function (t) {
                if (owned[t.key] || seen[t.key]) return false;
                seen[t.key] = true;
                return true;
            });
            var people = {};
            Search.people = ((reply && reply.people) || []).filter(function (o) {
                var id = Number(o && o.id) || 0;
                if (id <= 0 || people[id]) return false;
                people[id] = true;
                return true;
            }).map(function (o) {
                return { id: Number(o.id), name: String(o.name || ''), part: String(o.knownFor || ''), picture: o.picture || null };
            });
            Search.failure = null;
        }, function (error) {
            if (words !== Search.words) return;
            Search.failure = error.message;
            Search.results = [];
            Search.people = [];
        }).then(function () {
            if (words !== Search.words) return;
            Search.searched = words;
            // Shown at once while the TV's keyboard is up, which holds off drawing the screens again; otherwise drawn
            // again as everything is, keeping the highlight where it is.
            var typing = document.activeElement && document.activeElement.tagName === 'INPUT';
            if (typing && Search.show) Search.show();
            App.changed();
        });
    },
};

function searchView() {
    var library = Store.library;
    if (!library) return libraryWaiting();
    var results = h('div.search-results');
    function show() {
        results.textContent = '';
        var words = Tabs.searchText.trim().toLowerCase();
        if (!words) return;
        var found = library.movies.filter(function (m) { return m.title.toLowerCase().indexOf(words) >= 0; })
            .concat(library.shows.filter(function (s) { return s.title.toLowerCase().indexOf(words) >= 0; }));
        var books = (Books.library || []).filter(function (b) {
            return b.title.toLowerCase().indexOf(words) >= 0 || b.author.toLowerCase().indexOf(words) >= 0;
        });
        var titles = Search.results;
        var people = Search.people;
        if (!found.length && !books.length && !titles.length && !people.length) {
            // Nothing yet: said once Seerr has answered too, or at once when the words are too few to ask it.
            if (Search.searched === words || words.length < 2) {
                results.appendChild(h('p.quiet.nothing', { text: Search.failure || 'Nothing found for “' + Tabs.searchText.trim() + '”.' }));
            }
            return;
        }
        if (found.length) {
            results.appendChild(shelf('In ' + Connection.serverName(), 'found-library', found.map(function (item) { return titleCard('found', item); })));
        }
        if (books.length) {
            results.appendChild(shelf('Audiobooks', 'found-books', books.map(function (book) {
                return bookCard('found-book-' + book.id, book, book.author, null, function () { App.open({ kind: 'book', book: book }); });
            })));
        }
        if (titles.length) {
            results.appendChild(shelf('To Request', 'found-request', titles.map(function (title) { return foundCard('found-request', title); })));
        }
        if (people.length) {
            results.appendChild(shelf('People', 'found-people', people.map(function (person) {
                return personCard('found-person-' + person.id, person.picture, person.name, person.part, function () {
                    App.open({ kind: 'person', id: person.id, name: person.name });
                });
            })));
        }
    }
    Search.typed(Tabs.searchText);
    Search.show = show;
    show();
    // The field stays at the top, under the tabs; the results scroll under it.
    return h('div.search-page', {},
        h('div.search-top', {}, field('search', Tabs.searchText,
            Books.has() ? 'Movies, shows, people and audiobooks' : 'Movies, shows and people',
            function (text) { Search.typed(text); show(); }, null, { cls: 'search' })),
        h('div.scroller.search-scroll', { attrs: { 'data-scroll': 'y', 'data-key': 'search-scroll', 'data-under': '40' } }, results));
}

// Settings

/** Settings, as a list in the middle of the screen: the player's choices, then the server and this TV. */
function settingsView() {
    var quality = Preferences.qualities.filter(function (q) { return q[0] === Preferences.quality; })[0];
    function row(key, title, line, trailing, act) {
        return focusable(h('div.list-row', {}, h('div.list-words', {}, h('div.list-title', { text: title }),
            line ? h('div.list-line', { text: line }) : null), trailing || null), key, act);
    }
    function toggle(on) {
        return h('div.toggle' + (on ? '.on' : ''), {}, h('div.knob'));
    }
    function chosen(name) {
        return h('div.trailing', {}, h('span', { text: name }), icon('chevron'));
    }
    var pairing = Connection.pairing || {};
    return h('div.scroller.settings', { attrs: { 'data-scroll': 'y', 'data-key': 'settings-scroll', 'data-follow': 'needed', 'data-margin': '170' } },
        h('div.list', {},
            h('h3.list-heading', { text: 'Playback' }),
            row('quality', 'Quality', 'Automatic picks the most your connection carries.',
                h('div.trailing', {}, h('span', { text: quality ? quality[1] : 'Automatic' }), icon('chevron')),
                function () { App.open({ kind: 'quality' }); }),
            row('audio-language', 'Audio', 'The language a title starts in, where it has it.',
                chosen(audioLanguageName(Preferences.audioLanguage)), function () { App.open({ kind: 'pick', key: 'audioLanguage' }); }),
            row('subtitles', 'Subtitles', Preferences.subtitles === 'always' ? 'Always on.'
                : Preferences.subtitles === 'off' ? 'Off unless you turn them on.' : 'On when the audio isn’t in the subtitles’ language.',
                chosen(subtitleRuleName(Preferences.subtitles)), function () { App.open({ kind: 'pick', key: 'subtitles' }); }),
            Preferences.subtitles !== 'off' ? row('subtitle-language', 'Subtitle Language', null,
                chosen(TrackRules.languageName(Preferences.subtitleLanguage)), function () { App.open({ kind: 'pick', key: 'subtitleLanguage' }); }) : null,
            row('skip-intros', 'Skip Intros', 'Skips an episode’s intro without asking.', toggle(Preferences.skipIntros), function () {
                Preferences.change('skipIntros', !Preferences.skipIntros);
                App.changed();
            }),
            row('play-next', 'Play Next Episode', 'Starts the next episode when the credits roll.', toggle(Preferences.playNextEpisode), function () {
                Preferences.change('playNextEpisode', !Preferences.playNextEpisode);
                App.changed();
            }),
            h('h3.list-heading', { text: 'Server' }),
            row('server', Connection.serverName(), 'Connected as ' + (pairing.name || Connection.name), null, null),
            row('disconnect', 'Disconnect', 'Removes this TV from ' + Connection.serverName() + '.', null, function () {
                App.open({ kind: 'disconnect' });
            })),
        h('p.version', { text: 'Prism for LG TV · ' + APP_VERSION }));
}

// Pages over the tabs

var Pages = {
    build: function (page) {
        var el = page.kind === 'movie' ? moviePage(page) : page.kind === 'show' ? showPage(page)
            : page.kind === 'title' ? titlePage(page) : page.kind === 'person' ? personPage(page)
            : page.kind === 'list' ? listPage(page) : page.kind === 'book' ? bookPage(page)
            : page.kind === 'quality' ? qualityPage() : page.kind === 'pick' ? pickPage(page) : disconnectPage(page);
        var root = h('div.page', {}, el);
        root.setAttribute('data-page', page.kind);
        if (App.pages.indexOf(page) >= 0 && App.pages[App.pages.length - 1] !== page) root.classList.add('under');
        return root;
    },
};

/** The top of a title's page: its backdrop, logo or name, facts, overview and buttons. */
function titleTop(item, logo, line, actions) {
    return h('div.title-top', {},
        backdrop(item.backdrop),
        h('div.title-words', {},
            titleMark(logo, item.title),
            h('div.facts', { text: line }),
            h('p.overview.four-lines', { text: item.overview }),
            actions));
}

function moviePage(page) {
    // The library may have changed since the page opened (a Resume after watching), so read the movie again.
    var movie = Store.movie(page.movie.tmdbId) || page.movie;
    Store.loadLogo(movie.tmdbId);
    var resumeAt = movie.viewing ? movie.viewing.resumeAt : null;
    var actions;
    if (!movie.canPlay) {
        actions = h('p.quiet', { text: 'Not ready to play yet. It’s still being prepared on ' + Connection.serverName() + '.' });
    } else {
        var played = !!(movie.viewing && movie.viewing.played);
        var list = [button('play', resumeAt !== null ? 'Resume · ' + timeLeft(movie.runtime * 60 - resumeAt) : 'Play', function () {
            Player.play('movie', String(movie.tmdbId));
        }, { primary: true, icon: 'play', first: true })];
        if (resumeAt !== null) {
            list.push(button('start-over', 'Start Over', function () { Player.play('movie', String(movie.tmdbId), true); }, { icon: 'again' }));
        }
        list.push(button('watched', played ? 'Mark as Unwatched' : 'Mark as Watched', function () {
            Store.markWatched('movie', String(movie.tmdbId), !played).then(function (failure) {
                page.failure = failure;
                App.changed();
            });
        }, { icon: played ? 'close' : 'check' }));
        actions = buttons.apply(null, ['movie-buttons'].concat(list));
    }
    return h('div.scroller.title-page', { attrs: { 'data-scroll': 'y', 'data-key': 'movie-scroll', 'data-follow': 'needed' } },
        titleTop(movie, Store.logos[movie.tmdbId],
            facts(movie.year > 0 ? String(movie.year) : '', movie.certification, runtime(movie.runtime), movie.genres.slice(0, 3).join(', ')),
            actions),
        page.failure ? h('p.warning.page-warning', { text: page.failure }) : null,
        information('movie-info', [
            ['Released', movie.year > 0 ? String(movie.year) : ''],
            ['Runtime', runtime(movie.runtime)],
            ['Rated', movie.certification],
            ['Genres', movie.genres.join(', ')],
            ['Video', movie.video.join(' · ')],
            ['Audio', movie.audio.join(' · ')],
            ['Languages', languageNames(movie.audioLanguages)],
            ['Subtitles', languageNames(movie.subtitles)],
            ['File', movie.size > 0 ? fileSize(movie.size) : ''],
        ]));
}

function showPage(page) {
    var show = page.show;
    if (!page.asked) {
        page.asked = true;
        Store.loadEpisodes(show);
    }
    var list = Store.episodes[show.tvdbId];
    var next = Store.nextEpisode(show);
    var seasons = [];
    (list ? list.episodes : []).forEach(function (e) { if (seasons.indexOf(e.season) < 0) seasons.push(e.season); });
    seasons.sort(function (a, b) { return (a === 0 ? 1e9 : a) - (b === 0 ? 1e9 : b); });
    var shown = seasons.indexOf(page.season) >= 0 ? page.season : next ? next.season : seasons.length ? seasons[0] : 1;
    var actions;
    if (!list) actions = h('p.quiet', { text: 'Loading episodes…' });
    else if (!next) actions = h('p.quiet', { text: 'No episodes on ' + Connection.serverName() + ' yet.' });
    else {
        var started = next.position > 0 && !next.played;
        actions = buttons('show-buttons', button('play', (started ? 'Resume' : 'Play') + ' S' + next.season + ', E' + next.number,
            function () { Player.play('episode', next.id); }, { primary: true, icon: 'play', first: true }));
    }
    var episodes = list ? list.episodes.filter(function (e) { return e.season === shown; }) : [];
    var seasonName = function (number) { return number === 0 ? 'Specials' : 'Season ' + number; };
    return h('div.scroller.title-page', { attrs: { 'data-scroll': 'y', 'data-key': 'show-scroll', 'data-follow': 'needed' } },
        titleTop(show, show.logo,
            facts(show.year > 0 ? String(show.year) : '', plural(show.seasons, 'season'),
                  show.status ? show.status.charAt(0).toUpperCase() + show.status.slice(1) : '', show.genres.slice(0, 2).join(', ')),
            actions),
        seasons.length > 1 ? h('div.chips', { attrs: { 'data-row': '', 'data-key': 'seasons', 'data-line': '' } },
            seasons.map(function (number) {
                var chip = focusable(h('div.chip' + (number === shown ? '.chosen' : ''), { text: seasonName(number) }),
                    'season-' + number, function () { page.season = number; App.changed(); });
                return chip;
            })) : null,
        episodes.length ? shelf(seasonName(shown), 'episodes-' + shown, episodes.map(function (episode) {
            var span = episode.runtime * 60;
            var begun = episode.position > 0 && !episode.played;
            return wideCard('episode-' + episode.id, episode.still || (show.backdrop ? 'wide:' + show.backdrop : null),
                episode.number + '. ' + episode.title,
                episode.played ? 'Watched' : begun && span > 0 ? timeLeft(span - episode.position) : runtime(episode.runtime),
                begun && span > 0 ? episode.position / span : null,
                function () { Player.play('episode', episode.id); },
                function () {
                    choices(show.title + ' · S' + episode.season + ', E' + episode.number, [
                        [episode.played ? 'Mark as Unwatched' : 'Mark as Watched',
                         function () { return Store.markWatched('episode', episode.id, !episode.played, show); }],
                    ]);
                });
        })) : null,
        information('show-info', [
            ['First aired', show.year > 0 ? String(show.year) : ''],
            ['Status', show.status ? show.status.charAt(0).toUpperCase() + show.status.slice(1) : ''],
            ['Genres', show.genres.join(', ')],
            ['Episodes', show.total > 0 ? show.owned + ' of ' + show.total + ' on ' + Connection.serverName() : ''],
        ]));
}

/** Quality: Automatic, Original, or a cap. Kept on this TV, as each device's connection differs. */
function qualityPage() {
    return h('div.choice-page', {}, h('h2', { text: 'Quality' }), h('div.list', {},
        Preferences.qualities.map(function (quality) {
            var chosen = quality[0] === Preferences.quality;
            var line = quality[0] === -1 ? 'The most your connection carries, at home or away.'
                : quality[0] === 0 ? 'The file as it is, when the TV plays it.'
                : 'At most ' + (quality[0] / 1000000) + ' megabits a second.';
            var row = focusable(h('div.list-row', {}, h('div.list-words', {}, h('div.list-title', { text: quality[1] }),
                h('div.list-line', { text: line })), chosen ? icon('check') : null), 'quality-' + quality[0], function () {
                Preferences.choose(quality[0]);
                App.closePage();
                App.changed();
            });
            if (chosen) row.setAttribute('data-first', '');
            return row;
        })));
}

function audioLanguageName(value) {
    return value === 'original' ? 'Original Language' : TrackRules.languageName(value);
}

function subtitleRuleName(value) {
    return value === 'always' ? 'Always' : value === 'off' ? 'Off' : 'Automatic';
}

/** Audio, Subtitles or Subtitle Language: kept on the server, so the person's other devices start titles the same way. */
function pickPage(page) {
    var key = page.key;
    var title = key === 'audioLanguage' ? 'Audio' : key === 'subtitles' ? 'Subtitles' : 'Subtitle Language';
    var values = key === 'audioLanguage' ? ['original'].concat(Preferences.languages)
        : key === 'subtitles' ? ['automatic', 'always', 'off'] : Preferences.languages;
    var name = key === 'audioLanguage' ? audioLanguageName : key === 'subtitles' ? subtitleRuleName : TrackRules.languageName;
    var lines = { original: 'The language it was made in.', automatic: 'On when the audio isn’t in the subtitles’ language.',
                  always: 'On for every title.', off: 'Off unless you turn them on.' };
    var current = Preferences[key];
    return h('div.scroller.choice-page.pick-page', { attrs: { 'data-scroll': 'y', 'data-key': 'pick-scroll', 'data-follow': 'needed' } },
        h('h2', { text: title }),
        h('div.list', {}, values.map(function (value) {
            var row = focusable(h('div.list-row', {}, h('div.list-words', {}, h('div.list-title', { text: name(value) }),
                lines[value] ? h('div.list-line', { text: lines[value] }) : null), value === current ? icon('check') : null),
                'pick-' + value, function () {
                    Preferences.change(key, value);
                    App.closePage();
                    App.changed();
                });
            if (value === current) row.setAttribute('data-first', '');
            return row;
        })));
}

/** Disconnect, asked once: the server forgets this TV's key, then the TV forgets the server. */
function disconnectPage(page) {
    var name = Connection.serverName();
    return h('div.choice-page.centered', {},
        h('h2', { text: 'Disconnect from ' + name + '?' }),
        h('p.quiet', { text: 'To watch again on this TV, connect it again and allow it from another device.' }),
        buttons('disconnect-buttons',
            button('disconnect-cancel', 'Cancel', function () { App.closePage(); }, { first: true }),
            button('disconnect-yes', page.leaving ? 'Disconnecting…' : 'Disconnect', function () {
                if (page.leaving) return;
                page.leaving = true;
                App.changed();
                var id = Connection.pairing && Connection.pairing.id;
                var told = id ? FrontDoor.call('removeDevice', { id: id }, 10).then(function () { return true; }, function () { return false; })
                    : Promise.resolve(false);
                told.then(function (ok) {
                    Connection.forget();
                    Connection.notice = ok ? null
                        : name + ' didn’t answer, so it still lists this TV. Remove it in Settings → Devices on another device.';
                    App.changed();
                });
            }, { danger: true, cls: page.leaving ? 'dim' : null })));
}

/** What holding OK on a card offers: a title, then its choices (one that can't be undone in red), and Cancel; Back closes
 *  it too. A message under the title says what a choice does, where it needs saying. */
function choices(title, list, message) {
    var failure = null;
    var busy = false;
    function draw() {
        return h('div.dialog', {}, h('div.panel.choices', {},
            h('h3', { text: title }),
            message ? h('p.quiet.choices-message', { text: message }) : null,
            h('div.choice-list', {}, list.map(function (choice, index) {
                return button('choice-' + index, choice[0], function () {
                    if (busy) return;
                    busy = true;
                    Promise.resolve(choice[1]()).then(function (why) {
                        busy = false;
                        failure = why || null;
                        if (App.dialog !== mine) return;     // Closed already, maybe with another open since.
                        if (!failure) App.closeDialog();
                        else App.changed();
                    });
                }, { first: index === 0, danger: !!choice[2] });
            }), button('choice-cancel', 'Cancel', function () { App.closeDialog(); })),
            failure ? h('p.warning', { text: failure }) : null));
    }
    App.showDialog(draw(), draw);
    var mine = App.dialog;
}
