/*
 * Audiobooks from Audiobookshelf, as the Google TV app has them (Books.kt, NowPlaying.kt): what the person is listening
 * to, what came last and every audiobook, each with its page, and Now Playing. A TV plays audiobooks; ebooks stay on
 * the person's other devices.
 */

/** An audiobook: Audiobookshelf's item it plays, how long it is, who reads it, and where the person is in it. */
function audiobookOf(o) {
    if (!o || !o.item) return null;
    var a = {
        item: String(o.item), duration: Number(o.duration) || 0, narrators: o.narrators || [], place: Number(o.place) || 0,
        finished: o.finished === true, heard: Number(o.heard) || 0,
    };
    /** Where Listen picks up: nowhere for one not started or finished. */
    a.resumeAt = a.place > 0 && !a.finished ? a.place : null;
    a.left = timeLeft(a.duration - (a.resumeAt || 0));
    /** "42%", or "Finished"; nothing for one not started. */
    a.progress = a.finished ? 'Finished' : a.resumeAt !== null && a.duration > 0 ? Math.floor(Math.min(a.place / a.duration, 0.99) * 100) + '%' : '';
    return a;
}

/** A book in the library, as the helper's `bookLibrary` lists it. */
function bookOf(o) {
    var authors = o.authors || [];
    return {
        id: String(o.id || ''), title: String(o.title || ''), subtitle: String(o.subtitle || ''), authors: authors,
        author: authors.join(', '), year: String(o.year || ''), series: String(o.series || ''), volume: String(o.volume || ''),
        audiobook: audiobookOf(o.audiobook), added: Number(o.added) || 0, picture: o.picture || null,
    };
}

/** The audiobooks on the server, each one's description as its page reads it, and the covers the server keeps. */
var Books = {
    library: null,
    about: {},
    /** Audiobookshelf's own covers ("library:<id>"), by item, as addresses to show; '' where it has none. */
    covers: {},
    reading: {},
    /** Covers to read, a few at a time, in the order the screens asked for them. */
    queue: [],
    active: 0,
    /** The pairing the books are being read for, while they are. */
    loading: null,
    failure: null,

    /** Whether the server has audiobooks, for the Audiobooks tab: as it had last time until they are read. */
    has: function () {
        if (Books.library) return Books.library.length > 0;
        return localStorage.getItem('prism.hasBooks') === '1';
    },

    clear: function () {
        Books.library = null;
        Books.about = {};
        Books.covers = {};
        Books.reading = {};
        Books.queue = [];
        Books.loading = null;
        Books.failure = null;
        localStorage.removeItem('prism.hasBooks');
    },

    /** The audiobooks. A server that refuses, as one without Audiobookshelf does, has none until it answers; one not
     *  answering keeps what was read. */
    load: function () {
        var pairing = Connection.pairing;
        if (!pairing || Books.loading === pairing) return Promise.resolve();
        Books.loading = pairing;
        return FrontDoor.call('bookLibrary', {}, 40).then(function (reply) {
            if (pairing !== Connection.pairing) return;
            if (!reply) {
                if (!Books.library) Books.failure = 'Audiobooks couldn’t be read from ' + Connection.serverName() + '.';
                return;
            }
            Books.library = (reply.books || []).map(bookOf).filter(function (book) { return book.audiobook; });
            Books.failure = null;
            // Covers that didn't come are asked for again.
            Object.keys(Books.covers).forEach(function (id) { if (!Books.covers[id]) delete Books.covers[id]; });
        }, function (error) {
            if (pairing !== Connection.pairing || Books.library) return;
            if (error.kind === 'refused') Books.library = [];
            else Books.failure = error.message;
        }).then(function () {
            if (Books.loading !== pairing) return;     // Another server's since.
            Books.loading = null;
            if (Books.library) localStorage.setItem('prism.hasBooks', Books.library.length ? '1' : '0');
            App.changed();
            App.openPreview();
        });
    },

    loadAbout: function (id) {
        var pairing = Connection.pairing;
        return FrontDoor.call('bookAbout', { id: id }, 60).then(function (o) {
            if (!o || pairing !== Connection.pairing) return;
            Books.about[id] = {
                description: String(o.description || ''), genres: o.genres || [], publisher: String(o.publisher || ''),
                published: String(o.published || ''),
                chapters: (o.chapters || []).map(function (c) { return { title: String(c.title || ''), start: Number(c.start) || 0 }; }),
            };
            App.changed();
        }, function () {});
    },

    /** One of Audiobookshelf's covers, as an address once read; it is read once, four at a time, and drawn again when
     *  it comes. */
    cover: function (id) {
        if (!/^[A-Za-z0-9_-]{1,64}$/.test(id)) return null;
        if (Books.covers[id] !== undefined) return Books.covers[id] || null;
        if (!Books.reading[id] && Connection.pairing) {
            Books.reading[id] = true;
            Books.queue.push(id);
            Books.readCovers();
        }
        return null;
    },

    readCovers: function () {
        function read(id) {
            var pairing = Connection.pairing;
            Books.active++;
            FrontDoor.call('bookLibraryCover', { id: id }, 30).then(function (reply) {
                if (pairing !== Connection.pairing) return;
                var image = reply && typeof reply.image === 'string' && /^[A-Za-z0-9+\/=]+$/.test(reply.image) ? reply.image : null;
                Books.covers[id] = image ? 'data:image/jpeg;base64,' + image : '';
            }, function () {
                // Not asked again with each drawing: the book shows its title until the books are read again.
                if (pairing === Connection.pairing) Books.covers[id] = '';
            }).then(function () {
                Books.active--;
                if (pairing === Connection.pairing) delete Books.reading[id];
                App.changed();
                Books.readCovers();
            });
        }
        while (Books.active < 4 && Books.queue.length) read(Books.queue.shift());
    },

    /** The Audiobooks tab entered: read again if the books weren't. */
    entered: function () {
        if (Books.library || Books.loading) return;
        Books.failure = null;
        Books.load();
    },

    withItem: function (item) {
        return (Books.library || []).filter(function (book) { return book.audiobook.item === item; })[0] || null;
    },

    /** The one playing, then those started and not finished, the last listened to first. */
    listening: function () {
        var playing = Player.bookItem();
        var list = (Books.library || []).filter(function (book) {
            return book.audiobook.resumeAt !== null || book.audiobook.item === playing;
        });
        return list.sort(function (a, b) {
            var heard = function (book) { return book.audiobook.item === playing ? Infinity : book.audiobook.heard; };
            return heard(b) - heard(a);
        });
    },

    added: function () {
        return (Books.library || []).slice().sort(function (a, b) { return b.added - a.added; });
    },

    byTitle: function () {
        var key = function (book) { return book.title.toLowerCase().replace(/^(the|a|an) /, ''); };
        return (Books.library || []).slice().sort(function (a, b) { return key(a) < key(b) ? -1 : key(a) > key(b) ? 1 : 0; });
    },
};

/** Plays a book where the person left it, or from `at`, or from its start; Now Playing shows it. The book playing goes
 *  on in the same listening session, from a chapter if one was chosen. */
function listen(book, fromStart, at) {
    var audio = book.audiobook;
    if (!audio) return;
    if (Player.bookItem() === audio.item && Player.playback && !fromStart) {
        if (at !== undefined && at !== null) {
            Player.seekTo(at);
            Player.resume();
        }
        Player.showNowPlaying();
        return;
    }
    Player.play('book', audio.item, !!fromStart, at, book.picture);
}

/** A book's square cover that grows when it has the highlight, with its title and a line under it, and how far the
 *  person is in it. */
function bookCard(key, book, subtitle, progress, act, hold) {
    var title = book.title;
    return focusable(h('div.card.book-card', {},
        h('div.art.square', {}, h('span.fallback', { text: title }), picture(pictureUrl(book.picture), null, title),
            progress !== null && progress !== undefined
                ? h('div.progress', {}, h('div.progress-done', { style: { width: Math.max(2, Math.min(100, progress * 100)) + '%' } }))
                : null),
        h('div.card-title', { text: title }),
        subtitle ? h('div.card-subtitle', { text: subtitle }) : null), key, act, hold);
}

/**
 * Audiobooks: the one playing and those part way through (Continue Listening), the newest (Recently Added), then every
 * audiobook by title. A book being listened to plays; any other opens its page. Holding OK on one being listened to
 * offers its page and Start Over.
 */
function booksView() {
    var library = Books.library;
    if (!library) {
        if (!Books.loading && !Books.failure) Books.load();
        return waitingView(Books.loading ? null : Books.failure);
    }
    var playing = Player.bookItem();
    var scroller = h('div.scroller.books', { attrs: { 'data-scroll': 'y', 'data-key': 'books-scroll', 'data-under': '160' } });
    var listening = Books.listening();
    if (listening.length) {
        scroller.appendChild(shelf('Continue Listening', 'row-listening', listening.map(function (book) {
            var audio = book.audiobook;
            var now = audio.item === playing;
            var at = now ? Player.position() : audio.resumeAt;
            var length = now ? Player.length() : audio.duration;
            return bookCard('listening-' + book.id, book, now ? (Player.isPaused() ? 'Paused' : 'Now Playing') : audio.left,
                at !== null && length > 0 ? at / length : null,
                function () { listen(book); },
                function () {
                    choices(book.title, [
                        ['Go to Book', function () { App.closeDialog(); App.open({ kind: 'book', book: book }); }],
                        ['Start Over', function () { App.closeDialog(); listen(book, true); }],
                    ]);
                });
        })));
    }
    var added = Books.added().slice(0, 20);
    if (added.length) {
        scroller.appendChild(shelf('Recently Added', 'row-books-added', added.map(function (book) {
            return bookCard('added-' + book.id, book, book.author, null, function () { App.open({ kind: 'book', book: book }); });
        })));
    }
    if (library.length) {
        scroller.appendChild(h('section.shelf', { attrs: { 'data-line': '' } }, h('h2.shelf-title', { text: 'All Audiobooks' }),
            h('div.grid.book-grid', {}, Books.byTitle().map(function (book) {
                return bookCard('all-' + book.id, book, book.audiobook.progress || book.author, null, function () {
                    App.open({ kind: 'book', book: book });
                });
            }))));
    } else {
        scroller.appendChild(h('p.quiet.empty', { text: 'No audiobooks on ' + Connection.serverName() + ' yet.' }));
    }
    return scroller;
}

/**
 * A book's page: its cover, who wrote and reads it, Listen or Resume and Start Over, its description, its chapters (each
 * plays the book from there) and the rest of what the library knows.
 */
function bookPage(page) {
    // The library is read again once a book stops, so the page shows where the person got to.
    var book = (Books.library || []).filter(function (b) { return b.id === page.book.id; })[0] || page.book;
    var audio = book.audiobook;
    if (!page.asked) {
        page.asked = true;
        Books.loadAbout(book.id);
    }
    var about = Books.about[book.id] || null;
    var playing = Player.bookItem() === audio.item;
    var list = [button('listen', playing ? 'Now Playing' : audio.resumeAt !== null ? 'Resume · ' + audio.left : 'Listen', function () {
        listen(book);
    }, { primary: true, icon: 'play', first: true })];
    if (audio.resumeAt !== null || audio.finished || playing) {
        list.push(button('start-over', 'Start Over', function () { listen(book, true); }, { icon: 'again' }));
    }
    var chapters = about ? about.chapters : [];
    var at = playing ? Player.position() : audio.resumeAt !== null ? audio.resumeAt : -1;
    var current = at >= 0 ? chapterAt({ chapters: chapters }, at) : -1;
    var art = pictureUrl(book.picture);
    // A chapter comes up with room above it, so the first brings its heading.
    return h('div.scroller.title-page.book-page', { attrs: { 'data-scroll': 'y', 'data-key': 'book-scroll-' + book.id, 'data-follow': 'needed',
                                                           'data-margin': '120' } },
        h('div.book-top', {},
            h('div.cover-glow', {}, picture(art)),
            h('div.book-words-row', {},
                h('div.art.book-cover', {}, h('span.fallback', { text: book.title }), picture(art, null, book.title)),
                h('div.book-words', {},
                    book.series ? h('div.eyebrow', { text: book.series + (book.volume ? ' · Book ' + book.volume : '') }) : null,
                    h('div.title-name', { text: book.title }),
                    book.subtitle ? h('div.facts', { text: book.subtitle }) : null,
                    h('div.facts', { text: facts(book.author ? 'By ' + book.author : '', audio.narrators.length ? 'Read by ' + audio.narrators.join(', ') : '') }),
                    h('div.facts', { text: facts(book.year, runtime(Math.floor(audio.duration / 60)), audio.progress) }),
                    about && about.description ? h('p.overview.four-lines', { text: about.description }) : null,
                    buttons.apply(null, ['book-buttons'].concat(list))))),
        chapters.length > 1 ? h('div.chapters', {}, h('h3.list-heading', { text: 'Chapters' }),
            chapters.map(function (chapter, index) {
                var end = index + 1 < chapters.length ? chapters[index + 1].start : audio.duration;
                return focusable(h('div.list-row.compact.chapter-row' + (index === current ? '.chosen' : ''), {},
                    h('span.chapter-number', { text: String(index + 1) }),
                    h('div.list-words', {}, h('div.list-title', { text: chapter.title || 'Chapter ' + (index + 1) })),
                    h('span.trailing', { text: clock(end - chapter.start) })), 'chapter-' + index, function () {
                    listen(book, false, chapter.start);
                });
            })) : null,
        information('book-info', [
            ['Written by', book.author],
            ['Read by', audio.narrators.join(', ')],
            ['Series', book.series + (book.series && book.volume ? ', book ' + book.volume : '')],
            ['Published', (about && about.published) || book.year],
            ['Publisher', about ? about.publisher : ''],
            ['Genres', about ? about.genres.join(', ') : ''],
            ['Length', runtime(Math.floor(audio.duration / 60))],
        ]));
}

// Now Playing

/**
 * The audiobook playing, as the iPhone's Now Playing: its cover, the chapter, the timeline, and under the controls the
 * speed, the sleep timer and the chapters. Left and Right on the timeline go back and on by the person's skips; Back
 * leaves the book playing under the tabs, where Audiobooks' Continue Listening has it first.
 */
var NowPlaying = {
    parts: {},

    build: function () {
        var p = NowPlaying.parts;
        p.glow = h('div.cover-glow');
        p.cover = h('div.art.now-cover');
        p.chapter = h('div.eyebrow.now-chapter');
        p.title = h('div.now-title');
        p.author = h('div.now-author');
        p.played = h('div.timeline-played');
        p.knob = h('div.timeline-knob');
        p.elapsed = h('span.time');
        p.chapterName = h('span.now-chapter-name');
        p.remaining = h('span.time');
        p.timeline = focusable(h('div.timeline.now-timeline', {}, h('div.timeline-track', {}, p.played, p.knob)), 'now-timeline', Player.togglePlay);
        p.timeline._move = function (direction) {
            if (direction === 'left') Player.skipBy(-Preferences.skipBack);
            else if (direction === 'right') Player.skipBy(Preferences.skipForward);
            else return false;
            return true;
        };
        p.status = h('p.quiet.now-status');
        p.previous = focusable(h('button.round', {}, icon('previous')), 'now-previous', Player.previousChapter);
        p.back = focusable(h('button.round.skip', {}, icon('back'), h('span.skip-number')), 'now-back', function () { Player.skipBy(-Preferences.skipBack); });
        p.toggle = focusable(h('button.round.big', {}, icon('pause')), 'now-toggle', Player.togglePlay);
        p.forward = focusable(h('button.round.skip', {}, icon('forward'), h('span.skip-number')), 'now-forward', function () { Player.skipBy(Preferences.skipForward); });
        p.next = focusable(h('button.round', {}, icon('next')), 'now-next', Player.nextChapter);
        p.speed = button('now-speed', '1×', NowPlaying.chooseSpeed);
        p.sleep = button('now-sleep', 'Sleep Timer', NowPlaying.chooseSleep, { icon: 'sleep' });
        p.chapters = button('now-chapters', 'Chapters', NowPlaying.chooseChapter, { icon: 'list' });
        p.el = h('div.now-playing', {},
            p.glow,
            h('div.now-row', {},
                p.cover,
                h('div.now-words', {},
                    p.chapter, p.title, p.author,
                    h('div.now-time', { attrs: { 'data-line': '' } }, p.timeline, h('div.now-times', {}, p.elapsed, p.chapterName, p.remaining)),
                    p.status,
                    h('div.now-controls', { attrs: { 'data-row': '', 'data-key': 'now-controls' } }, p.previous, p.back, p.toggle, p.forward, p.next),
                    h('div.buttons.now-extras', { attrs: { 'data-row': '', 'data-key': 'now-extras' } }, p.speed, p.sleep, p.chapters))));
        return p.el;
    },

    /** Its words and controls as they are now. */
    draw: function () {
        var p = NowPlaying.parts;
        if (!p.el) return;
        var playback = Player.playback;
        var book = Books.withItem(Player.bookItem());
        var cover = Player.picture || (book && book.picture) || (playback && playback.picture);
        var art = pictureUrl(cover);
        if (p.glow._art !== art) {
            p.glow._art = art;
            p.glow.textContent = '';
            add(p.glow, picture(art));
            p.cover.textContent = '';
            add(p.cover, [h('span.fallback', { text: (playback && playback.title) || (book && book.title) || '' }), picture(art)]);
        }
        var chapters = playback ? playback.chapters : [];
        var time = Player.position();
        var length = Math.max(Player.length(), 1);
        var index = chapterAt(playback, time);
        setText(p.chapter, chapters.length > 1 ? 'Chapter ' + (index + 1) + ' of ' + chapters.length : '');
        setText(p.title, (playback && playback.title) || (book && book.title) || '');
        setText(p.author, (playback && playback.subtitle) || (book && book.author) || '');
        var fraction = Math.min(1, Math.max(0, time / length));
        p.played.style.width = (fraction * 100) + '%';
        p.knob.style.left = (fraction * 100) + '%';
        setText(p.elapsed, clock(time));
        setText(p.chapterName, chapters.length ? chapters[index].title : '');
        setText(p.remaining, '-' + clock(Math.max(0, length - time)));
        setText(p.status, Player.starting ? 'Starting…' : '');
        var state = Player.isPaused() ? 'play' : 'pause';
        if (p.toggle._state !== state) {
            p.toggle._state = state;
            p.toggle.textContent = '';
            p.toggle.appendChild(icon(state));
        }
        p.back.lastChild.textContent = String(Preferences.skipBack);
        p.forward.lastChild.textContent = String(Preferences.skipForward);
        p.previous.classList.toggle('disabled', chapters.length < 2);
        p.next.classList.toggle('disabled', index + 1 >= chapters.length);
        p.chapters.classList.toggle('hidden', chapters.length < 2);
        setText(p.speed.lastChild, speedName(Player.speed));
        var sleep = Player.sleep;
        setText(p.sleep.lastChild, sleep === null ? 'Sleep Timer' : sleep === 'chapterEnd' ? 'End of Chapter'
            : Math.max(Math.ceil(Player.sleepLeft / 60), 1) + ' min');
    },

    chooseSpeed: function () {
        pickOne('Speed', Preferences.speeds.map(function (speed) { return [speedName(speed), speed]; }), Player.speed, Player.changeSpeed);
    },

    chooseSleep: function () {
        var options = [['Off', null]].concat([5, 10, 15, 30, 45, 60].map(function (minutes) { return [minutes + ' Minutes', minutes]; }));
        if (Player.playback && Player.playback.chapters.length > 1) options.push(['End of Chapter', 'chapterEnd']);
        pickOne('Sleep Timer', options, Player.sleep, Player.setSleep);
    },

    /** The book's chapters, the one playing chosen; one plays from its start. */
    chooseChapter: function () {
        var playback = Player.playback;
        if (!playback || playback.chapters.length < 2) return;
        var playing = chapterAt(playback, Player.position());
        var length = Math.max(Player.length(), playback.duration);
        pickOne('Chapters', playback.chapters.map(function (chapter, index) {
            return [chapter.title || 'Chapter ' + (index + 1), index, clock(chapterEnd(playback, index, length) - chapter.start)];
        }), playing, function (index) { Player.seekTo(playback.chapters[index].start); });
    },
};

function setText(el, text) {
    if (el.textContent !== text) el.textContent = text;
}

function speedName(speed) {
    return String(speed) + '×';
}

/** A choice of a few, over Now Playing at the side, the current one ticked and highlighted first. */
function pickOne(title, options, current, choose) {
    var rows = options.map(function (option, index) {
        var chosen = option[1] === current;
        var row = focusable(h('div.list-row.compact', {},
            h('div.list-words', {}, h('div.list-title', { text: option[0] })),
            option[2] ? h('span.trailing', { text: option[2] }) : null,
            chosen ? icon('check') : null), 'pick-' + index, function () {
            choose(option[1]);
            App.closeDialog();
            Player.draw();
        });
        if (chosen) row.setAttribute('data-first', '');
        return row;
    });
    App.showDialog(h('div.dialog.side', {}, h('div.panel.tracks', { attrs: { 'data-scroll': 'y', 'data-key': 'pick-' + title, 'data-follow': 'needed' } },
        h('h3', { text: title }), h('div.list', {}, rows))));
}
