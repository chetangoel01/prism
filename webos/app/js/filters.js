/*
 * The filters over a list, as the Google TV app's Filters.kt: Movies and TV Shows (the library), Explore's titles by
 * genre or streaming service, the top lists and Bollywood's. Each is a chip that says what it is set to; OK on it opens
 * its choices at the side of the screen, and the list changes under it, with the highlight staying on the chip.
 *
 * A filter is {name, shown, isSet, chosen, options: [[value, words]], choose(value)}; "" is its "Any". One without
 * options is a toggle: OK turns it on or off.
 */

/** The decades to narrow by, newest first, as the phone's Explore has them. */
var DECADES = [2020, 2010, 2000, 1990, 1980, 1970, 1960, 1950, 1940, 1930];

/** The original languages Explore narrows by, as the helper allows them (its LANGUAGES), by TMDB's code. */
var EXPLORE_LANGUAGES = ['en', 'hi', 'ko', 'ja', 'fr', 'es', 'it', 'de', 'zh', 'ta', 'te', 'ml', 'pt', 'sv', 'da', 'tr'];

/** Explore's orders, as the helper takes them, with their names. */
var ORDERS = [['popular', 'Popular'], ['top', 'Top Rated'], ['new', 'Newest']];

/** "1990s", or "Any Decade". */
function decadeName(decade) {
    return decade ? decade + 's' : 'Any Decade';
}

/** "hi" as Hindi. */
function exploreLanguageName(code) {
    return code === 'zh' ? 'Chinese' : languageName(code);
}

function wordsOf(options, value) {
    for (var i = 0; i < options.length; i++) if (options[i][0] === value) return options[i][1];
    return '';
}

/**
 * A list's filters in a row the remote moves along (scrolled sideways when they don't fit), then Clear while any narrows
 * it, then how many there are ("24 movies"). It stays at the top of the list: the highlight on it brings the list back up.
 */
function filterBar(key, filters, clear, count) {
    var chips = filters.map(function (filter) {
        var chip = focusable(h('div.chip.filter' + (filter.isSet ? '.chosen' : ''), {},
            h('span', { text: filter.shown }), filter.options.length ? h('span.drop', { text: '▾' }) : null),
            key + '-' + filter.name, function () {
                if (!filter.options.length) {
                    filter.choose('');
                    App.changed();
                    return;
                }
                pickOne(filter.name, filter.options.map(function (option) { return [option[1], option[0]]; }), filter.chosen,
                    function (value) {
                        if (value !== filter.chosen) filter.choose(value);
                        App.changed();
                    });
            });
        return chip;
    });
    if (clear) {
        chips.push(focusable(h('div.chip.filter.clear', { text: 'Clear' }), key + '-clear', function () {
            clear();
            // Clear goes with what it cleared: the highlight stays on the bar, on its first chip, not up on the tabs.
            Nav.focus(chips[0], { noScroll: true });
            App.changed();
        }));
    }
    return h('div.filter-bar', { attrs: { 'data-top': '', 'data-line': '' } },
        h('div.row', { attrs: { 'data-row': '', 'data-scroll': 'x', 'data-key': key, 'data-margin': '96' } },
            h('div.row-inner.filter-inner', {}, chips, count ? h('span.filter-count', { text: count }) : null)));
}

// Movies and TV Shows

/** How Movies or TV Shows is ordered and narrowed: kept while the app runs, one for each, and forgotten with the server. */
function LibraryChoice() {
    this.order = 'added';     // "added" (newest first), "title" or "year" (newest first)
    this.genre = null;
    this.decade = null;
    this.language = null;     // The language it was made in, as the library names it ("Hindi").
    this.watched = null;      // Movies only: true for those watched, false for the rest, null for all.
}

LibraryChoice.prototype.isNarrowed = function () {
    return this.genre !== null || this.decade !== null || this.language !== null || this.watched !== null;
};

LibraryChoice.prototype.clear = function () {
    this.genre = null;
    this.decade = null;
    this.language = null;
    this.watched = null;
};

LibraryChoice.prototype.reset = function () {
    this.clear();
    this.order = 'added';
};

var LibraryChoices = {
    movies: new LibraryChoice(),
    shows: new LibraryChoice(),

    reset: function () {
        LibraryChoices.movies.reset();
        LibraryChoices.shows.reset();
    },
};

/** A title as it sorts: without a leading "The", "A" or "An", as a library lists them. */
function titleKey(title) {
    return String(title || '').toLowerCase().replace(/^(the|a|an) /, '');
}

/** The titles as `choice` has them: narrowed, then in its order. */
function chooseTitles(choice, titles) {
    var kept = titles.filter(function (item) {
        return (choice.genre === null || item.genres.indexOf(choice.genre) >= 0)
            && (choice.decade === null || (item.year >= choice.decade && item.year <= choice.decade + 9))
            && (choice.language === null || item.language === choice.language)
            && (choice.watched === null || (item.kind === 'movie' && !!(item.viewing && item.viewing.played) === choice.watched));
    });
    if (choice.order === 'title') {
        return kept.sort(function (a, b) {
            var x = titleKey(a.title);
            var y = titleKey(b.title);
            return x < y ? -1 : x > y ? 1 : 0;
        });
    }
    if (choice.order === 'year') return kept.sort(function (a, b) { return (b.year - a.year) || (b.added - a.added); });
    return kept.sort(function (a, b) { return b.added - a.added; });
}

var LIBRARY_ORDERS = [['added', 'Recently Added'], ['title', 'Title'], ['year', 'Release Year']];

/** The chips for Movies (`movies`) or TV Shows: their choices come from what the library has. */
function libraryFilters(choice, titles, movies) {
    var genres = {};
    var decades = {};
    var languages = {};
    titles.forEach(function (item) {
        item.genres.forEach(function (genre) { genres[genre] = true; });
        if (item.year > 0) decades[Math.floor(item.year / 10) * 10] = true;
        if (item.language) languages[item.language] = (languages[item.language] || 0) + 1;
    });
    var languageList = Object.keys(languages).sort(function (a, b) { return (languages[b] - languages[a]) || (a < b ? -1 : 1); });
    var filters = [
        { name: 'Sort By', shown: wordsOf(LIBRARY_ORDERS, choice.order), isSet: false, chosen: choice.order, options: LIBRARY_ORDERS,
          choose: function (value) { choice.order = value; } },
        { name: 'Genre', shown: choice.genre || 'Any Genre', isSet: choice.genre !== null, chosen: choice.genre || '',
          options: [['', 'Any Genre']].concat(Object.keys(genres).sort().map(function (genre) { return [genre, genre]; })),
          choose: function (value) { choice.genre = value || null; } },
        { name: 'Decade', shown: decadeName(choice.decade), isSet: choice.decade !== null, chosen: choice.decade ? String(choice.decade) : '',
          options: [['', 'Any Decade']].concat(Object.keys(decades).map(Number).sort(function (a, b) { return b - a; }).map(function (decade) {
              return [String(decade), decadeName(decade)];
          })),
          choose: function (value) { choice.decade = value ? Number(value) : null; } },
    ];
    // Only where the server says which language each was made in (an older one doesn't), and they differ.
    if (languageList.length >= 2 || choice.language !== null) {
        filters.push({ name: 'Language', shown: choice.language || 'Any Language', isSet: choice.language !== null,
                       chosen: choice.language || '',
                       options: [['', 'Any Language']].concat(languageList.map(function (language) { return [language, language]; })),
                       choose: function (value) { choice.language = value || null; } });
    }
    if (movies) {
        var watched = [['', 'Watched or Not'], ['false', 'Unwatched'], ['true', 'Watched']];
        filters.push({ name: 'Watched', shown: wordsOf(watched, choice.watched === null ? '' : String(choice.watched)),
                       isSet: choice.watched !== null, chosen: choice.watched === null ? '' : String(choice.watched), options: watched,
                       choose: function (value) { choice.watched = value === '' ? null : value === 'true'; } });
    }
    return filters;
}

// Explore's titles and the top lists

/** Explore's titles: movies or shows in one order, narrowed by any of genre, decade, lowest score, streaming service and
 *  original language, as the phone's Explore. */
function exploreChoice(fields) {
    fields = fields || {};
    return {
        type: fields.type || 'movie', sort: fields.sort || 'popular', genre: fields.genre || null, decade: fields.decade || null,
        rating: fields.rating || null, service: fields.service || null, language: fields.language || null,
    };
}

function genreId(choice) {
    return choice.genre ? (choice.type === 'movie' ? choice.genre.movie : choice.genre.tv) : null;
}

function sameChoice(a, b) {
    return a.type === b.type && a.sort === b.sort && (a.genre && a.genre.name) === (b.genre && b.genre.name)
        && a.decade === b.decade && a.rating === b.rating && (a.service && a.service.id) === (b.service && b.service.id)
        && a.language === b.language;
}

/** The same choice for movies or shows; a genre only the other has is dropped. */
function choiceOf(choice, type) {
    var changed = exploreChoice(choice);
    changed.type = type;
    if (genreId(changed) === null) changed.genre = null;
    return changed;
}

function exploreFields(choice, page) {
    return { type: choice.type, sort: choice.sort, page: page, genre: genreId(choice), decade: choice.decade,
             rating: choice.rating, service: choice.service ? choice.service.id : null, language: choice.language };
}

/** Explore's filters, as the phone's: what the page was opened for (Bollywood's language, a service) has no chip. */
function exploreFilters(page, services) {
    var choice = page.choice;
    function change(fields) {
        var next = exploreChoice(choice);
        Object.keys(fields).forEach(function (key) { next[key] = fields[key]; });
        listChoose(page, next);
    }
    var both = !page.bollywood && (!page.genre || (page.genre.movie !== null && page.genre.tv !== null));
    var genres = Discover.genres.filter(function (genre) { return choice.type === 'movie' ? genre.movie !== null : genre.tv !== null; });
    var filters = [];
    if (both) {
        filters.push({ name: 'Movies or Shows', shown: choice.type === 'movie' ? 'Movies' : 'Shows', isSet: false, chosen: choice.type,
                       options: [['movie', 'Movies'], ['tv', 'Shows']], choose: function (value) { listChoose(page, choiceOf(choice, value)); } });
    }
    filters.push({ name: 'Sort By', shown: wordsOf(ORDERS, choice.sort), isSet: false, chosen: choice.sort, options: ORDERS,
                   choose: function (value) { change({ sort: value }); } });
    if (genres.length || choice.genre) {
        filters.push({ name: 'Genre', shown: choice.genre ? choice.genre.name : 'Any Genre', isSet: !!choice.genre,
                       chosen: choice.genre ? choice.genre.name : '',
                       options: [['', 'Any Genre']].concat(genres.map(function (genre) { return [genre.name, genre.name]; })),
                       choose: function (value) {
                           change({ genre: genres.filter(function (genre) { return genre.name === value; })[0] || null });
                       } });
    }
    filters.push({ name: 'Decade', shown: decadeName(choice.decade), isSet: !!choice.decade, chosen: choice.decade ? String(choice.decade) : '',
                   options: [['', 'Any Decade']].concat(DECADES.map(function (decade) { return [String(decade), decadeName(decade)]; })),
                   choose: function (value) { change({ decade: value ? Number(value) : null }); } });
    filters.push({ name: 'Rating', shown: choice.rating ? choice.rating + ' and Up' : 'Any Rating', isSet: !!choice.rating,
                   chosen: choice.rating ? String(choice.rating) : '',
                   options: [['', 'Any Rating'], ['8', '8 and Up'], ['7', '7 and Up'], ['6', '6 and Up']],
                   choose: function (value) { change({ rating: value ? Number(value) : null }); } });
    if (!page.service && services.length) {
        filters.push({ name: 'Streaming On', shown: choice.service ? choice.service.name : 'Any Service', isSet: !!choice.service,
                       chosen: choice.service ? String(choice.service.id) : '',
                       options: [['', 'Any Service']].concat(services.map(function (service) { return [String(service.id), service.name]; })),
                       choose: function (value) {
                           change({ service: services.filter(function (service) { return String(service.id) === value; })[0] || null });
                       } });
    }
    if (!page.bollywood) {
        filters.push({ name: 'Language', shown: choice.language ? exploreLanguageName(choice.language) : 'Any Language',
                       isSet: !!choice.language, chosen: choice.language || '',
                       options: [['', 'Any Language']].concat(EXPLORE_LANGUAGES.map(function (code) { return [code, exploreLanguageName(code)]; })),
                       choose: function (value) { change({ language: value || null }); } });
    }
    return filters;
}

/** A top list's filters: hiding what the library has, and a decade, both read from the list itself. */
function chartFilters(page) {
    return [
        { name: 'Hide', shown: 'Hide What You Have', isSet: !!page.hideOwned, chosen: '', options: [],
          choose: function () { page.hideOwned = !page.hideOwned; } },
        { name: 'Decade', shown: decadeName(page.chartDecade), isSet: !!page.chartDecade,
          chosen: page.chartDecade ? String(page.chartDecade) : '',
          options: [['', 'Any Decade']].concat(DECADES.map(function (decade) { return [String(decade), decadeName(decade)]; })),
          choose: function (value) { page.chartDecade = value ? Number(value) : null; } },
    ];
}
