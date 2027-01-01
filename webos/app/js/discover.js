/*
 * Discover and its requests, as the Google TV app has them (DiscoverModels.kt, Discover.kt, Request.kt): what's
 * trending in big pictures, the rows to browse, a title's page to ask for it, a show's seasons, a person's page, and a
 * top list or Explore's titles a page at a time. A TV asks for titles; it never deletes anything.
 */

// The helper's replies, in the iPhone's shapes (Sources/Models.swift): only what the TV shows.

/** A movie or a show as Discover lists it (the helper's search result): Seerr's state for it in `status`. */
function foundOf(o) {
    return {
        id: Number(o.id) || 0, type: String(o.type || ''), title: String(o.title || ''), year: String(o.year || ''),
        summary: String(o.summary || ''), status: Number(o.status) || 0, picture: o.picture || null, date: o.date || null,
        backdrop: o.backdrop || null, rank: o.rank === undefined || o.rank === null ? null : Number(o.rank),
        key: String(o.type) + ':' + String(o.id), isMovie: o.type === 'movie',
    };
}

/** Movies and shows, once each. */
function foundList(array) {
    var seen = {};
    return (array || []).map(foundOf).filter(function (title) {
        if (title.id <= 0 || (title.type !== 'movie' && title.type !== 'tv') || seen[title.key]) return false;
        seen[title.key] = true;
        return true;
    });
}

/** Seerr's state for a title in words: "Requested", "In your library" and so on, or nothing. */
function statusWords(status) {
    switch (status) {
        case 2: case 3: return 'Requested';
        case 4: return 'Partly in your library';
        case 5: return 'In your library';
        case 6: return 'Blocked';
        default: return '';
    }
}

var MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
var FULL_MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October',
                   'November', 'December'];

/** "2026-12-16" as its parts, or nothing. */
function dayOf(date) {
    var match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(date || '');
    return match ? { year: Number(match[1]), month: Number(match[2]) - 1, day: Number(match[3]) } : null;
}

/** "Out Dec 16" or "Premieres Dec 25" for a date still to come; nothing otherwise. */
function comingWords(title) {
    var day = dayOf(title.date);
    if (!day) return '';
    var now = new Date();
    var today = now.getFullYear() * 10000 + now.getMonth() * 100 + now.getDate();
    if (day.year * 10000 + day.month * 100 + day.day <= today) return '';
    var words = MONTHS[day.month] + ' ' + day.day;
    return title.isMovie ? 'Out ' + words : 'Premieres ' + words;
}

function discoveryOf(o) {
    o = o || {};
    var names = {};
    return {
        featured: foundList(o.featured), trending: foundList(o.trending), movies: foundList(o.movies),
        shows: foundList(o.shows), coming: foundList(o.coming),
        because: (o.because || []).map(function (b) { return { name: String(b.name || ''), results: foundList(b.results) }; })
            .filter(function (b) {
                if (!b.results.length || names[b.name]) return false;
                names[b.name] = true;
                return true;
            }),
        charts: (o.charts || []).map(function (c) {
            return { id: String(c.id || ''), name: String(c.name || ''), count: Number(c.count) || 0, pictures: c.pictures || [] };
        }),
        services: (o.services || []).map(function (s) {
            return { id: Number(s.id) || 0, name: String(s.name || ''), picture: s.picture || null };
        }).filter(function (s) { return s.id > 0; }),
    };
}

/** The helper's `about`: a title's ratings, trailer, cast and more like it. */
function aboutOf(o) {
    var ratings = o.ratings || {};
    var tomatoes = ratings.rottenTomatoes || null;
    var number = function (value) { return typeof value === 'number' && isFinite(value) ? value : null; };
    var about = {
        imdb: number(ratings.imdb && ratings.imdb.score), tomatoes: number(tomatoes && tomatoes.critics),
        letterboxd: number(ratings.letterboxd && ratings.letterboxd.score),
        trailer: /^[A-Za-z0-9_-]{6,20}$/.test(o.trailer || '') ? o.trailer : null, backdrop: o.backdrop || null,
        runtime: Number(o.runtime) || 0, genres: o.genres || [], certification: String(o.certification || ''),
        tagline: String(o.tagline || ''), networks: o.networks || [], seasons: number(o.seasons),
        streaming: o.streaming || [],
        cast: (o.cast || []).map(function (p) {
            return { id: Number(p.id) || 0, name: String(p.name || ''), character: String(p.character || ''), picture: p.picture || null };
        }).filter(function (p) { return p.id > 0; }),
        more: foundList(o.more),
    };
    /** "IMDb 8.4 · Rotten Tomatoes 92% · Letterboxd 4.4", leaving out what there is no score for. */
    about.ratings = [about.imdb !== null ? 'IMDb ' + about.imdb.toFixed(1) : '',
                     about.tomatoes !== null ? 'Rotten Tomatoes ' + about.tomatoes + '%' : '',
                     about.letterboxd !== null ? 'Letterboxd ' + about.letterboxd.toFixed(1) : ''].filter(Boolean).join(' · ');
    return about;
}

/** The helper's `title`: whether it can be asked for now, and each season's. */
function detailsOf(o) {
    var seasons = (o.seasons || []).map(function (s) {
        return { number: Number(s.number) || 0, episodes: Number(s.episodes) || 0, requestable: s.requestable === true };
    });
    return {
        status: o.status === undefined || o.status === null ? null : Number(o.status), canRequest: o.canRequest === true,
        message: String(o.message || ''), seasons: seasons,
        requestable: seasons.filter(function (s) { return s.requestable; }).map(function (s) { return s.number; }),
    };
}

/**
 * The helper's `requests` as the iPhone's Your Requests lists them: a title once, with its requests and the selector's
 * jobs for it; while the selector looks for a missing part, or while a request is open and the title isn't all in.
 * Movies waiting for a 4K copy are left out: the library has them.
 */
function askedFrom(o) {
    var items = [];
    function find(type, tmdb, tvdb, title) {
        return items.filter(function (item) {
            if (item.type !== type) return false;
            if (tmdb || tvdb) return (tmdb && item.tmdbId === tmdb) || (tvdb && item.tvdbId === tvdb);
            return item.title.toLowerCase() === title.toLowerCase();
        })[0];
    }
    (o.requests || []).forEach(function (request) {
        var type = String(request.type || '');
        var tmdb = Number(request.tmdbId) || null;
        var tvdb = Number(request.tvdbId) || null;
        var item = find(type, tmdb, tvdb, String(request.title || ''));
        if (!item) {
            item = { type: type, title: String(request.title || ''), year: String(request.year || ''), picture: request.picture || null,
                     tmdbId: tmdb, tvdbId: tvdb, statuses: [], looking: [] };
            items.push(item);
        }
        var status = String(request.status || '');
        item.statuses.push([status, request.done === true || status === 'In your library']);
    });
    (o.looking || []).forEach(function (job) {
        if (job.upgrade !== false) return;
        var tmdb = Number(job.tmdbId) || null;
        var tvdb = Number(job.tvdbId) || null;
        // A show's row the helper keys by its request ("request:12", one Sonarr wasn't given) still names its TVDB ID.
        var type = String(job.id || '').indexOf('tv:') === 0 || tvdb ? 'tv' : 'movie';
        var title = String(job.title || '');
        if (!tmdb) title = title.replace(/ S\d+E\d+$/, '');
        var item = find(type, tmdb, tvdb, title);
        if (!item) {
            item = { type: type, title: title, year: '', picture: job.picture || null, tmdbId: tmdb, tvdbId: tvdb, statuses: [], looking: [] };
            items.push(item);
        }
        if (!item.picture) item.picture = job.picture || null;
        item.looking.push(String(job.state || ''));
    });
    return items.filter(function (item) {
        return item.looking.length || (item.statuses.some(function (s) { return !s[1]; })
            && !item.statuses.some(function (s) { return s[0] === 'In your library'; }));
    }).map(function (item) {
        var note = item.looking.length ? (item.looking[0] === 'stopped' ? 'Stopped looking' : 'Looking for a copy')
            : (item.statuses[0] || [''])[0];
        return {
            type: item.type, title: item.title, year: item.year, picture: item.picture, tmdbId: item.tmdbId, note: note,
            // As Discover lists it, for its page; none without a TMDB number.
            found: item.tmdbId ? foundOf({ id: item.tmdbId, type: item.type, title: item.title, year: item.year,
                                           status: note === 'Partly in your library' ? 4 : 2, picture: item.picture }) : null,
        };
    });
}

/** TMDB's genres by name, with its number for movies, for shows or both. TMDB's shows join some movie genres in one. */
function genresFrom(o) {
    var joined = { 'Action & Adventure': ['Action', 'Adventure'], 'Sci-Fi & Fantasy': ['Science Fiction', 'Fantasy'], 'War & Politics': ['War'] };
    var movies = {};
    var shows = {};
    (o.movie || []).forEach(function (g) { movies[g.name] = Number(g.id); });
    (o.tv || []).forEach(function (g) {
        var under = (joined[g.name] || []).filter(function (name) { return movies[name] !== undefined; });
        (under.length ? under : [g.name]).forEach(function (name) { if (shows[name] === undefined) shows[name] = Number(g.id); });
    });
    var names = Object.keys(movies).concat(Object.keys(shows).filter(function (name) { return movies[name] === undefined; })).sort();
    return names.map(function (name) {
        return { name: name, movie: movies[name] === undefined ? null : movies[name], tv: shows[name] === undefined ? null : shows[name] };
    });
}

/**
 * Discover, read from the server: its rows, the requests, each title's ratings and request state as they are read,
 * and what this TV asked for since, which the rows mark at once.
 */
var Discover = {
    rows: null,
    asked: [],
    genres: [],
    failure: null,
    loading: false,
    readingRequests: false,
    abouts: {},
    details: {},
    /** Titles requested from this TV since the rows were read: their new state, by key. */
    requested: {},
    /** The big picture showing at the top, and when it last moved on by itself. */
    featured: 0,
    featuredAt: 0,

    clear: function () {
        Discover.rows = null;
        Discover.asked = [];
        Discover.genres = [];
        Discover.failure = null;
        Discover.abouts = {};
        Discover.details = {};
        Discover.requested = {};
        Discover.featured = 0;
    },

    /** The Discover tab entered: its rows read if they aren't yet (again, after a failure), else Your Requests read
     *  again, as a request may have come from another device since. */
    entered: function () {
        if (Discover.rows) {
            if (!Discover.readingRequests) Discover.loadRequests();
            return;
        }
        if (Discover.loading) return;
        Discover.failure = null;
        Discover.load();
    },

    /** Seerr's state for a title, with what this TV asked for since. */
    status: function (title) {
        if (Discover.requested[title.key] !== undefined) return Discover.requested[title.key];
        var details = Discover.details[title.key];
        return details && details.status !== null ? details.status : title.status;
    },

    /** Everything Discover opens with, in one call (the helper's `screen`): its rows, the requests and the genres, and each
     *  title's request state and the big pictures' ratings, where the server read them ahead. */
    load: function () {
        if (Discover.loading) return Promise.resolve();
        Discover.loading = true;
        var pairing = Connection.pairing;
        return FrontDoor.call('screen', { names: ['discover'], fresh: false }, 60).then(function (reply) {
            if (pairing !== Connection.pairing) return;
            var read = null;
            ((reply && reply.answers) || []).forEach(function (answer) {
                var data = answer.data;
                var fields = answer.fields || {};
                if (!data) return;
                if (answer.action === 'browse') read = discoveryOf(data);
                else if (answer.action === 'requests') Discover.asked = askedFrom(data);
                else if (answer.action === 'genres') Discover.genres = genresFrom(data);
                else if (answer.action === 'about') Discover.abouts[fields.type + ':' + fields.id] = aboutOf(data);
                else if (answer.action === 'title') Discover.details[fields.type + ':' + fields.id] = detailsOf(data);
            });
            if (read) {
                Discover.rows = read;
                Discover.requested = {};
                Discover.failure = null;
            } else if (!Discover.rows) {
                Discover.failure = 'Discover couldn’t be read from ' + Connection.serverName() + '.';
            }
        }, function (error) {
            if (pairing === Connection.pairing && !Discover.rows) Discover.failure = error.message;
        }).then(function () {
            Discover.loading = false;
            App.changed();
            App.openPreview();
        });
    },

    /** TMDB's genres on their own, for a list's Genre filter or Bollywood's, where Discover wasn't read yet. */
    loadGenres: function () {
        if (Discover.genres.length || Discover.readingGenres) return;
        Discover.readingGenres = true;
        var pairing = Connection.pairing;
        FrontDoor.call('genres', {}, 30).then(function (read) {
            if (read && pairing === Connection.pairing && !Discover.genres.length) {
                Discover.genres = genresFrom(read);
                App.changed();
            }
        }, function () {}).then(function () { Discover.readingGenres = false; });
    },

    loadRequests: function () {
        var pairing = Connection.pairing;
        Discover.readingRequests = true;
        return FrontDoor.call('requests', {}, 60).then(function (read) {
            if (read && pairing === Connection.pairing) {
                Discover.asked = askedFrom(read);
                App.changed();
            }
        }, function () {}).then(function () { Discover.readingRequests = false; });
    },

    loadAbout: function (title) {
        if (Discover.abouts[title.key] !== undefined) return Promise.resolve();
        Discover.abouts[title.key] = null;     // Asked once.
        var pairing = Connection.pairing;
        return FrontDoor.call('about', { type: title.type, id: title.id }, 30).then(function (read) {
            if (read && pairing === Connection.pairing) {
                Discover.abouts[title.key] = aboutOf(read);
                App.changed();
            }
        }, function () { delete Discover.abouts[title.key]; });
    },

    /** The title's request state, read again; resolves why not, when it couldn't be. */
    loadDetails: function (title) {
        var pairing = Connection.pairing;
        return FrontDoor.call('title', { type: title.type, id: title.id }, 30).then(function (read) {
            if (read && pairing === Connection.pairing) Discover.details[title.key] = detailsOf(read);
            App.changed();
            return null;
        }, function (error) {
            App.changed();
            return error.message;
        });
    },

    /** Asks for a movie, or a show's seasons; resolves [whether it took, the outcome in Seerr's words]. */
    request: function (title, seasons) {
        var result;
        return FrontDoor.call('request', { type: title.type, id: title.id, seasons: title.isMovie ? null : seasons }, 60)
            .then(function (reply) {
                reply = reply || {};
                var took = ['requested', 'pending', 'duplicate'].indexOf(reply.outcome) >= 0;
                result = [took, [reply.message, reply.detail].filter(Boolean).join(' ')];
            }, function (error) {
                result = [false, error.message];
            })
            .then(function () {
                if (result[0]) Discover.requested[title.key] = 2;
                return Discover.loadDetails(title);
            })
            .then(function () {
                // The server's own state, where it says more than "requested": in the library, partly or wholly, or blocked.
                var details = Discover.details[title.key];
                if (details && !details.canRequest && details.status !== null && details.status > 2) Discover.requested[title.key] = details.status;
                return Discover.loadRequests();
            })
            .then(function () {
                App.changed();
                return result;
            });
    },
};

// Discover's tab

/**
 * Discover, as the iPhone's: what's trending in big pictures at the top, then Your Requests, Trending, Because You
 * Watched, Coming Soon, Popular Movies and Popular Shows, then the top lists, streaming services and genres to browse.
 * A title opens its page, where it is asked for; holding OK on a movie asks for it from the row.
 */
function discoverView() {
    var rows = Discover.rows;
    if (!rows && !Discover.loading && !Discover.failure) Discover.load();
    // The switch is there before Discover's own rows: Bollywood doesn't wait on them, and the library's Hindi titles
    // show even where Seerr doesn't answer.
    if (Bollywood.on) return bollywoodView();
    var scroller = discoverScroller();
    if (rows && rows.featured.length) scroller.appendChild(featuredView(rows.featured, Discover, 'Trending'));
    else scroller.classList.add('no-hero');
    scroller.appendChild(bollywoodSwitch());
    if (!rows) {
        scroller.appendChild(h('p.quiet.empty', { text: Discover.failure || 'Loading…' }));
        return scroller;
    }
    var asked = Discover.asked.filter(function (item) { return item.found; });
    if (asked.length) {
        scroller.appendChild(shelf('Your Requests', 'row-asked', asked.map(function (item) {
            return posterCard('asked-' + item.found.key, item, item.note, function () { App.open({ kind: 'title', title: item.found }); });
        })));
    }
    addTitles(scroller, 'Trending', 'row-trending', rows.trending);
    rows.because.forEach(function (because, index) {
        addTitles(scroller, 'Because You Watched ' + because.name, 'row-because-' + index, because.results);
    });
    if (rows.coming.length) {
        scroller.appendChild(shelf('Coming Soon', 'row-coming', rows.coming.map(function (title) {
            return wideCard('coming-' + title.key, title.backdrop ? 'wide:' + title.backdrop : title.picture, title.title,
                comingWords(title) || title.year, null, function () { App.open({ kind: 'title', title: title }); }, quickRequest(title));
        })));
    }
    addTitles(scroller, 'Popular Movies', 'row-movies', rows.movies);
    addTitles(scroller, 'Popular Shows', 'row-shows', rows.shows);
    if (rows.charts.length) {
        scroller.appendChild(shelf('Top Lists', 'row-charts', rows.charts.map(function (chart) {
            return listCard('chart-' + chart.id, chart.pictures, chart.name, plural(chart.count, 'movie'), function () {
                App.open({ kind: 'list', name: chart.name, chart: chart.id });
            });
        })));
    }
    if (rows.services.length) {
        scroller.appendChild(shelf('Streaming Services', 'row-services', rows.services.map(function (service) {
            return serviceCard('service-' + service.id, service, function () {
                App.open({ kind: 'list', name: 'On ' + service.name, service: service });
            });
        })));
    }
    // Every movie or show, to narrow with the list's filters, then each genre's.
    scroller.appendChild(shelf('Browse', 'row-genres', [
        genreCard('genre-all-movies', 'All Movies', function () { App.open({ kind: 'list', name: 'Movies' }); }),
        genreCard('genre-all-shows', 'All Shows', function () { App.open({ kind: 'list', name: 'Shows', start: { type: 'tv' } }); }),
    ].concat(Discover.genres.map(function (genre) {
        return genreCard('genre-' + genre.name, genre.name, function () { App.open({ kind: 'list', name: genre.name, genre: genre }); });
    }))));
    return scroller;
}

/** Discover's scroller, Bollywood's too: one place kept for both. */
function discoverScroller() {
    return h('div.scroller.discover', { attrs: { 'data-scroll': 'y', 'data-key': 'discover-scroll', 'data-under': '160' } });
}

/** A streaming service's own mark, with its name. */
function serviceCard(key, service, act) {
    return focusable(h('div.card.service-card', {},
        h('div.art.service', {}, h('span.fallback', { text: service.name }), picture(pictureUrl(service.picture), null, service.name)),
        h('div.card-title', { text: service.name })), key, act);
}

/** A genre's name on a tile of its own colour. */
function genreCard(key, name, act) {
    return focusable(h('div.card.genre-card', { style: { background: genreColor(name) } }, h('span', { text: name })), key, act);
}

/** A row of Discover titles under its name, left out when Seerr gave none. */
function addTitles(scroller, name, key, titles) {
    if (!titles.length) return;
    scroller.appendChild(shelf(name, key, titles.map(function (title) { return foundCard(key, title); })));
}

/** A title's poster with its year, or what Seerr says of it: "Requested", "In your library". Held, a movie nobody asked
 *  for is asked for. */
function foundCard(prefix, title, subtitle) {
    var words = subtitle || statusWords(Discover.status(title)) || comingWords(title) || facts(title.year, title.isMovie ? 'Movie' : 'Show');
    return posterCard(prefix + '-' + title.key, title, words, function () { App.open({ kind: 'title', title: title }); }, quickRequest(title));
}

/** OK held on a title: Request, for a movie nobody asked for (a show's seasons are chosen on its page), and Details. */
function quickRequest(title) {
    if ([0, 1].indexOf(Discover.status(title)) < 0) return null;
    return function () {
        choices(title.title, [
            title.isMovie
                ? ['Request', function () {
                    return Discover.request(title, null).then(function (result) {
                        return result[0] ? null : result[1] || Connection.serverName() + ' couldn’t ask for it.';
                    });
                }]
                : ['Choose Seasons…', function () { App.closeDialog(); App.open({ kind: 'title', title: title, askSeasons: true }); }],
            ['Details', function () { App.closeDialog(); App.open({ kind: 'title', title: title }); }],
        ]);
    };
}

var GENRE_COLORS = ['#3D2A5C', '#1F4A4F', '#5A3324', '#2A3D66', '#4F4420', '#283F2E'];

function genreColor(name) {
    var hash = 0;
    for (var i = 0; i < name.length; i++) hash = (hash * 31 + name.charCodeAt(i)) | 0;
    return GENRE_COLORS[Math.abs(hash) % GENRE_COLORS.length];
}

/** A top list: its first posters side by side, its name and how many it has. */
function listCard(key, pictures, name, subtitle, act) {
    return focusable(h('div.card.wide-card', {},
        h('div.art.wide.list-art', {}, pictures.slice(0, 3).map(function (id) {
            return h('div.list-poster', {}, picture(pictureUrl(id)));
        })),
        h('div.card-title', { text: name }),
        h('div.card-subtitle', { text: subtitle })), key, act);
}

/**
 * What's trending (or Bollywood's most popular), large, one after another, under `label`: its picture, name, ratings and
 * Details. Left and right on Details move between them; they move on by themselves every 8 seconds while the highlight is
 * elsewhere, as Google TV's do. `state` keeps which shows (Discover, or Bollywood).
 */
function featuredView(featured, state, label) {
    var index = Math.min(state.featured, featured.length - 1);
    var title = featured[index];
    var about = Discover.abouts[title.key];
    Discover.loadAbout(title);
    function move(by) {
        state.featured = (index + by + featured.length) % featured.length;
        state.featuredAt = Date.now();
        App.changed();
    }
    var details = button('featured-details', 'Details', function () { App.open({ kind: 'title', title: title }); });
    // Left and right change the slide rather than leaving it.
    details._move = function (direction) {
        if (direction !== 'left' && direction !== 'right') return false;
        move(direction === 'left' ? -1 : 1);
        return true;
    };
    var dots = featured.length > 1 ? h('div.dots', {}, featured.map(function (one, at) { return h('span' + (at === index ? '.on' : '')); })) : null;
    return h('div.hero.featured', { attrs: { 'data-top': '' } },
        backdrop(title.backdrop || (about && about.backdrop)),
        h('div.hero-words', {},
            h('div.eyebrow', { text: label }),
            h('div.title-name', { text: title.title }),
            h('div.facts', { text: facts(title.year, title.isMovie ? 'Movie' : 'Show',
                                         about ? about.genres.slice(0, 2).join(', ') : '', statusWords(Discover.status(title))) }),
            about && about.ratings ? h('div.facts.ratings', { text: about.ratings }) : null,
            h('p.overview.two-lines', { text: title.summary }),
            buttons('featured-buttons', details)),
        dots);
}

/** Trending, or what's most popular in Bollywood, move on by themselves while the highlight is elsewhere. */
setInterval(function () {
    if (App.view !== 'tabs' || App.pages.length || Player.onScreen() || document.hidden) return;
    if (Tabs.names[Tabs.selected][0] !== 'discover') return;
    var state = Bollywood.on ? Bollywood : Discover;
    var featured = Bollywood.on ? Bollywood.featuredList() : Discover.rows && Discover.rows.featured;
    if (!featured || featured.length < 2) return;
    if (Nav.current && Nav.current.getAttribute('data-key') === 'featured-details') return;
    if (Date.now() - state.featuredAt < 8000) return;
    state.featured = (state.featured + 1) % featured.length;
    state.featuredAt = Date.now();
    App.changed();
}, 1000);

// A title's page

/**
 * A title from Discover: its picture, facts and ratings, and Request, or where it stands: Requested, In Your Library
 * (with Play or Episodes). A show's seasons are chosen in a list over the page. Its trailer opens in YouTube; then its
 * cast, more like it, and its details.
 */
function titlePage(page) {
    var title = page.title;
    if (!page.asked) {
        page.asked = true;
        Discover.loadAbout(title);
        Discover.loadDetails(title).then(function (unread) {
            page.unread = unread;
            var details = Discover.details[title.key];
            if (page.askSeasons && !title.isMovie && details && details.canRequest && App.pages.indexOf(page) >= 0) seasonsDialog(page);
            App.changed();
        });
    }
    var about = Discover.abouts[title.key] || null;
    var details = Discover.details[title.key] || null;
    var movie = title.isMovie ? Store.movie(title.id) : null;
    var show = title.isMovie ? null : Store.show(title.id);
    var status = Discover.status(title);
    var canAsk = details ? details.canRequest : (status === 0 || status === 1);
    var state = canAsk ? null : statusWords(status) || null;
    var looking = Discover.asked.filter(function (item) { return item.type === title.type && item.tmdbId === title.id; })[0];
    var line = page.unread || page.said || (looking && state && looking.note !== state ? looking.note : null)
        || (details && !canAsk && !state && details.message ? details.message : null);

    var list = [];
    if (movie && movie.canPlay) {
        list.push(button('play', movie.viewing && movie.viewing.resumeAt !== null ? 'Resume' : 'Play', function () {
            Player.play('movie', String(movie.tmdbId));
        }, { primary: true, icon: 'play' }));
    }
    if (show) {
        list.push(button('episodes', 'Episodes', function () { App.open({ kind: 'show', show: show }); }, { primary: true, icon: 'play' }));
    }
    if (page.unread) {
        list.push(button('try-again', 'Try Again', function () {
            Discover.loadDetails(title).then(function (unread) { page.unread = unread; App.changed(); });
        }, { icon: 'again' }));
    } else if (state) {
        list.push(button('state', state.replace(/in your library/i, 'in Your Library').replace(/^In your/, 'In Your'), null, { icon: 'check', cls: 'dim' }));
    } else if (canAsk) {
        var words = page.sending ? 'Requesting…' : title.isMovie ? 'Request'
            : status === 4 || show ? 'Request More Seasons' : 'Request';
        list.push(button('request', words, function () {
            if (page.sending) return;
            if (title.isMovie) return ask(page, null);
            if (Discover.details[title.key]) return seasonsDialog(page);
            Discover.loadDetails(title).then(function (unread) {
                page.unread = unread;
                if (!unread) seasonsDialog(page);
                App.changed();
            });
        }, { primary: !movie && !show, icon: 'plus', cls: page.sending ? 'dim' : null }));
    }
    if (about && about.trailer) {
        list.push(button('trailer', 'Trailer', function () {
            openTrailer(about.trailer).catch(function () {
                page.said = 'This TV has no app to play the trailer in.';
                App.changed();
            });
        }, { icon: 'play' }));
    }
    if (list.length) list[0].setAttribute('data-first', '');

    var cast = about ? about.cast : [];
    var scroller = h('div.scroller.title-page', { attrs: { 'data-scroll': 'y', 'data-key': 'title-scroll-' + title.key, 'data-follow': 'needed' } },
        h('div.title-top', {},
            backdrop(title.backdrop || (about && about.backdrop)),
            h('div.title-words', {},
                titleMark(movie ? Store.logos[movie.tmdbId] : null, title.title),
                h('div.facts', { text: facts(title.year, about ? about.certification : '', runtime(about ? about.runtime : 0),
                    about ? about.genres.slice(0, 3).join(', ') : '',
                    !title.isMovie && about && about.seasons ? plural(about.seasons, 'season') : '') }),
                about && about.ratings ? h('div.facts.ratings', { text: about.ratings }) : null,
                h('p.overview.four-lines', { text: title.summary || (about ? about.tagline : '') }),
                line ? h('p.page-line', { text: line }) : null,
                list.length ? buttons.apply(null, ['title-buttons'].concat(list)) : null)),
        cast.length ? shelf('Cast', 'row-cast', cast.map(function (person) {
            return personCard('cast-' + person.id, person.picture, person.name, person.character, function () {
                App.open({ kind: 'person', id: person.id, name: person.name });
            });
        })) : null,
        about && about.more.length ? shelf('More Like This', 'row-more', about.more.map(function (more) { return foundCard('more', more); })) : null,
        information('title-info', [
            [title.isMovie ? 'Released' : 'First aired', longDay(title.date) || title.year],
            ['Runtime', runtime(about ? about.runtime : 0)],
            ['Rated', about ? about.certification : ''],
            ['Genres', about ? about.genres.join(', ') : ''],
            ['Network', about ? about.networks.join(', ') : ''],
            ['Seasons', !title.isMovie && about && about.seasons ? String(about.seasons) : ''],
            ['Streaming on', about ? about.streaming.join(', ') : ''],
        ]));
    if (movie) Store.loadLogo(movie.tmdbId);
    return scroller;
}

/** "Dec 16, 2026", or nothing. */
function longDay(date) {
    var day = dayOf(date);
    return day ? MONTHS[day.month] + ' ' + day.day + ', ' + day.year : '';
}

/** Asks for the title, then says what Seerr said; the highlight goes to the page's first button if Request went. */
function ask(page, seasons) {
    page.sending = true;
    page.said = null;
    App.changed();
    Discover.request(page.title, seasons).then(function (result) {
        page.sending = false;
        page.said = result[1] || (result[0] ? 'Requested.' : Connection.serverName() + ' couldn’t ask for it.');
        App.changed();
    });
}

/** A trailer in the TV's YouTube app, as the TV's own apps open them; Back comes back here. */
function openTrailer(id) {
    return Bridge.luna('luna://com.webos.applicationManager/launch', {
        id: 'youtube.leanback.v4', params: { contentTarget: 'https://www.youtube.com/tv?v=' + id },
    }, 10);
}

/** What a show's Request says: "Request Season 2", "Request All 4 Seasons", "Request 3 Seasons", or "Pick Seasons". */
function seasonsName(ticked, all) {
    if (!ticked.length) return 'Pick Seasons';
    if (ticked.length === 1) return 'Request ' + (ticked[0] === 0 ? 'Specials' : 'Season ' + ticked[0]);
    if (ticked.length === all.length) return 'Request All ' + ticked.length + ' Seasons';
    return 'Request ' + ticked.length + ' Seasons';
}

/**
 * A show's seasons to ask for, ticked as Settings' "Seasons to Request" has it on the other devices; those already in
 * the library or asked for are shown, ticked, but can't be changed.
 */
function seasonsDialog(page) {
    var title = page.title;
    var details = Discover.details[title.key];
    if (!details) return;
    var requestable = details.requestable;
    var ticked = Preferences.startingSeasons(requestable);
    var shown = details.seasons.slice().sort(function (a, b) { return (a.number === 0 ? 1e9 : a.number) - (b.number === 0 ? 1e9 : b.number); });
    var all = details.seasons.map(function (s) { return s.number; });
    function toggle(on) { return h('div.toggle' + (on ? '.on' : ''), {}, h('div.knob')); }
    function draw() {
        var rows = [];
        if (requestable.length > 1) {
            var everything = ticked.length === requestable.length;
            rows.push(focusable(h('div.list-row.compact', {}, h('div.list-words', {}, h('div.list-title', { text: 'All Seasons' })),
                toggle(everything)), 'season-all', function () {
                ticked = everything ? [] : requestable.slice();
                App.changed();
            }));
        }
        shown.forEach(function (season) {
            var name = season.number === 0 ? 'Specials' : 'Season ' + season.number;
            var episodes = season.episodes > 0 ? plural(season.episodes, 'episode') : '';
            var on = ticked.indexOf(season.number) >= 0 || !season.requestable;
            var row = focusable(h('div.list-row.compact' + (season.requestable ? '' : '.fixed'), {},
                h('div.list-words', {}, h('div.list-title', { text: name }),
                    h('div.list-line', { text: season.requestable ? episodes : facts(episodes, 'Asked for or in your library') })),
                toggle(on)), 'season-' + season.number, function () {
                if (!season.requestable) return;
                var at = ticked.indexOf(season.number);
                if (at >= 0) ticked.splice(at, 1);
                else ticked.push(season.number);
                App.changed();
            });
            rows.push(row);
        });
        // The highlight starts on the first row that can change.
        var first = rows.filter(function (row) { return !row.classList.contains('fixed'); })[0] || rows[0];
        if (first) first.setAttribute('data-first', '');
        var sorted = ticked.slice().sort(function (a, b) { return a - b; });
        return h('div.dialog', {}, h('div.panel.seasons', {},
            h('h3', { text: title.title }),
            h('p.quiet.panel-line', { text: 'Choose the seasons to ask for.' }),
            h('div.season-list', { attrs: { 'data-scroll': 'y', 'data-key': 'season-list', 'data-follow': 'needed', 'data-margin': '24' } }, rows),
            buttons('season-buttons',
                button('season-send', seasonsName(sorted, all), function () {
                    if (!sorted.length) return;
                    App.closeDialog();
                    ask(page, sorted);
                }, { primary: true, cls: sorted.length ? null : 'dim' }),
                button('season-cancel', 'Cancel', function () { App.closeDialog(); }))));
    }
    App.showDialog(draw(), draw);
}

// People

/** A person's picture, name and part, round. */
function personCard(key, pictureId, name, part, act) {
    var initials = name.split(' ').slice(0, 2).map(function (word) { return word.charAt(0); }).join('');
    return focusable(h('div.card.person-card', {},
        h('div.art.round-art', {}, h('span.fallback.initials', { text: initials }), picture(pictureUrl(pictureId), null, name)),
        h('div.card-title', { text: name }),
        part ? h('div.card-subtitle', { text: part }) : null), key, act);
}

/** Someone from a title's cast or a search: who they are, then what they were in and what they directed. */
function personPage(page) {
    if (!page.asked) {
        page.asked = true;
        var pairing = Connection.pairing;
        FrontDoor.call('person', { id: page.id }, 30).then(function (o) {
            if (!o || pairing !== Connection.pairing) return;
            page.person = {
                name: String(o.name || ''), department: String(o.department || ''), born: String(o.born || ''),
                place: String(o.place || ''), biography: String(o.biography || ''), picture: o.picture || null,
                cast: foundList(o.cast), directing: foundList(o.directing),
            };
            App.changed();
        }, function (error) {
            page.failure = error.message;
            App.changed();
        });
    }
    var person = page.person;
    if (!person) return h('div.scroller', {}, waitingView(page.failure));
    var day = dayOf(person.born);
    var directs = person.department === 'Directing' && person.directing.length;
    var first = directs ? person.directing : person.cast;
    var second = directs ? person.cast : person.directing;
    return h('div.scroller.person-page', { attrs: { 'data-scroll': 'y', 'data-key': 'person-scroll-' + page.id, 'data-follow': 'needed' } },
        h('div.person-top', { attrs: { 'data-top': '' } },
            h('div.art.poster', {}, picture(pictureUrl(person.picture), null, person.name)),
            h('div.person-words', {},
                h('h2', { text: person.name || page.name }),
                h('div.facts', { text: facts(person.department, day ? 'Born ' + FULL_MONTHS[day.month] + ' ' + day.day + ', ' + day.year : '', person.place) }),
                focusable(h('p.biography', { text: person.biography || 'No biography yet.' }), 'biography'))),
        first.length ? shelf(directs ? 'Directed' : 'Known For', 'row-known', first.map(function (t) { return foundCard('known', t); })) : null,
        second.length ? shelf(directs ? 'Acting' : 'Directed', 'row-other', second.map(function (t) { return foundCard('other', t); })) : null);
}

// A top list, or Explore's titles

/**
 * A top list, in its order, or Explore's movies or shows (by genre, by streaming service, Bollywood's or all of them), a
 * page at a time as the highlight nears the end, under filters. Explore's are the phone's: Movies or Shows where both can
 * be listed, the order, genre, decade, lowest score, streaming service and language; what the page was opened for stays
 * (Bollywood's language, a service's service). A top list's are its decade, and hiding what the library has.
 */
function listPage(page) {
    if (!page.choice) page.choice = page.start ? exploreChoice(page.start) : listBase(page);
    if (!page.chart && !Discover.genres.length) Discover.loadGenres();
    if (!page.services) page.services = (Discover.rows && Discover.rows.services) || [];
    if (!page.titles) {
        page.titles = [];
        page.read = 0;
        page.pages = 1;
        listMore(page);
    }
    var choice = page.choice;
    var titles = page.titles || [];
    var shown = !page.chart ? titles : titles.filter(function (title) {
        var year = Number(title.year) || 0;
        return (!page.hideOwned || [4, 5].indexOf(Discover.status(title)) < 0)
            && (!page.chartDecade || (year >= page.chartDecade && year <= page.chartDecade + 9));
    });
    // Where Clear goes back to: what the page is for, in the order and for the kind chosen since.
    var cleared = listBase(page);
    cleared.type = choice.type;
    cleared.sort = choice.sort;
    if (genreId(cleared) === null) cleared.genre = null;
    var narrowed = page.chart ? !!(page.hideOwned || page.chartDecade) : !sameChoice(choice, cleared);
    var clear = !narrowed ? null : page.chart ? function () { page.hideOwned = false; page.chartDecade = null; }
        : function () { listChoose(page, cleared); };
    var cards = shown.map(function (title, index) {
        var card = foundCard('list', title, title.rank !== null ? facts('#' + title.rank, title.year) : null);
        // Near the end, the next page is read; after one that didn't come, not again for a few seconds.
        card._focus = function () {
            if (index >= shown.length - 12 && !(page.failedAt && Date.now() - page.failedAt < 10000)) listMore(page);
        };
        return card;
    });
    // The heading follows the genre chosen.
    var heading = page.chart || page.service ? page.name
        : page.bollywood ? (choice.genre ? 'Bollywood · ' + choice.genre.name : choice.type === 'movie' ? 'Bollywood Movies' : 'Bollywood Shows')
        : choice.genre ? choice.genre.name : choice.type === 'movie' ? 'All Movies' : 'All Shows';
    var nothing = page.failure || (page.read === 0 ? 'Loading…' : narrowed ? 'Nothing matches these filters.' : 'Nothing here yet.');
    return h('div.list-view', {},
        h('div.list-header', {}, h('h2', { text: heading })),
        h('div.scroller.grid-page.list-grid', { attrs: { 'data-scroll': 'y', 'data-key': 'list-scroll-' + page.name + '-' + (page.version || 0) } },
            filterBar('list-filters', page.chart ? chartFilters(page) : exploreFilters(page, page.services), clear,
                      page.chart && narrowed && page.read > 0 ? shown.length + ' of ' + titles.length : null),
            shown.length ? h('div.grid', {}, cards) : h('p.quiet.nothing', { text: nothing }),
            shown.length && page.failure ? h('p.warning.page-warning', { text: page.failure }) : null));
}

/** What a list page is for, which its Clear goes back to: a genre's titles, for movies where the genre has them; a
 *  service's; Bollywood's; or every movie. */
function listBase(page) {
    return exploreChoice({ type: page.genre && page.genre.movie === null ? 'tv' : 'movie', genre: page.genre || null,
                           service: page.service || null, language: page.bollywood ? BOLLYWOOD : null });
}

/** Another choice: the list starts again from its first page, at its top; a read still on its way is for the old one. */
function listChoose(page, choice) {
    page.choice = choice;
    page.titles = null;
    page.reading = false;
    page.failure = null;
    page.version = (page.version || 0) + 1;
}

function listMore(page) {
    if (page.reading || page.read >= page.pages) return;
    page.reading = true;
    var list = page.titles;
    var number = page.read + 1;
    var call = page.chart ? FrontDoor.call('chart', { list: page.chart }, 60)
        : FrontDoor.call('explore', exploreFields(page.choice, number), 60);
    call.then(function (reply) {
        if (page.titles !== list) return;     // Another choice since.
        page.reading = false;
        var seen = {};
        page.titles.forEach(function (t) { seen[t.key] = true; });
        foundList(reply && reply.results).forEach(function (t) { if (!seen[t.key]) page.titles.push(t); });
        page.pages = page.chart ? 1 : Math.min(Number(reply && reply.pages) || 1, 20);
        page.read = number;
        page.failure = null;
        page.failedAt = 0;
        if (!page.services.length && reply && reply.services) {
            page.services = reply.services.filter(function (o) { return o && Number(o.id) > 0; }).map(function (o) {
                return { id: Number(o.id), name: String(o.name || ''), picture: o.picture || null };
            });
        }
        App.changed();
    }, function (error) {
        if (page.titles !== list) return;
        page.reading = false;
        page.failure = error.message;
        page.failedAt = Date.now();
        App.changed();
    });
}
