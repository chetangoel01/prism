/*
 * What every screen draws with: h() for elements, and the words and pictures the other TV apps show, as their
 * Models.kt and Look.kt have them. Sizes are the Google TV app's, at the 1920 by 1080 an LG TV draws a web app: twice
 * its density-independent pixels (48 dp at the sides is 96 px here).
 */

/** An element: h('div.card.wide', {text, style, attrs, on: {click}}, children...). */
function h(tag, props) {
    var parts = tag.split('.');
    var el = document.createElement(parts[0] || 'div');
    if (parts.length > 1) el.className = parts.slice(1).join(' ');
    props = props || {};
    if (props.text !== undefined && props.text !== null) el.textContent = String(props.text);
    if (props.cls) el.className += (el.className ? ' ' : '') + props.cls;
    if (props.style) Object.keys(props.style).forEach(function (key) { el.style[key] = props.style[key]; });
    if (props.attrs) Object.keys(props.attrs).forEach(function (key) { el.setAttribute(key, props.attrs[key]); });
    if (props.on) Object.keys(props.on).forEach(function (key) { el.addEventListener(key, props.on[key]); });
    for (var i = 2; i < arguments.length; i++) add(el, arguments[i]);
    return el;
}

function add(el, child) {
    if (child === null || child === undefined || child === false) return;
    if (Array.isArray(child)) child.forEach(function (one) { add(el, one); });
    else el.appendChild(typeof child === 'string' ? document.createTextNode(child) : child);
}

/** A picture that fades in once it has loaded, and stays away if it can't. */
function picture(address, cls, alt) {
    if (!address) return null;
    var img = h('img.picture' + (cls ? '.' + cls : ''), { attrs: { src: address, alt: alt || '', decoding: 'async' } });
    img.addEventListener('load', function () { img.classList.add('loaded'); });
    img.addEventListener('error', function () { img.remove(); });
    // Drawn again with a picture already loaded: no fade out and in.
    if (img.complete && img.naturalWidth) img.classList.add('loaded');
    return img;
}

/**
 * "tmdb:/abc.jpg" as an address; "wide:" first for a backdrop's size, and "small:" for a poster on Connect's wall. A
 * book's cover from Open Library or Hardcover comes from their sites, as on the iPhone; Audiobookshelf's own
 * ("library:<id>") from the server, once read (Books.cover).
 */
function pictureUrl(id) {
    if (!id) return null;
    if (id.indexOf('library:') === 0) return Books.cover(id.slice(8));
    var wide = id.indexOf('wide:') === 0;
    var small = id.indexOf('small:') === 0;
    var rest = id.replace(/^wide:/, '').replace(/^small:/, '');
    var colon = rest.indexOf(':');
    if (colon <= 0) return null;
    var name = rest.slice(colon + 1);
    var isPath = /^(\/[A-Za-z0-9_\-]+)+\.(jpg|png)$/.test(name);
    switch (rest.slice(0, colon)) {
        case 'tmdb': return isPath ? 'https://image.tmdb.org/t/p/' + (wide ? 'w1280' : small ? 'w185' : 'w500') + name : null;
        case 'tvdb': return isPath ? 'https://artworks.thetvdb.com' + name : null;
        case 'openlibrary': return /^\d{1,12}$/.test(name) ? 'https://covers.openlibrary.org/b/id/' + name + '-L.jpg?default=false' : null;
        case 'hardcover':
            return /^\/(edition|editions|external_data|book_mappings|books?)\/\d{1,12}\/[\w.%\-]{1,200}\.(jpg|jpeg|png|webp)$/.test(name)
                ? 'https://assets.hardcover.app' + name : null;
        default: return null;
    }
}

/** "2 hr 6 min". */
function runtime(minutes) {
    minutes = Math.floor(minutes || 0);
    if (minutes <= 0) return '';
    if (minutes < 60) return minutes + ' min';
    if (minutes % 60 === 0) return (minutes / 60) + ' hr';
    return Math.floor(minutes / 60) + ' hr ' + (minutes % 60) + ' min';
}

function timeLeft(seconds) {
    return runtime(Math.floor(Math.max(seconds, 60) / 60)) + ' left';
}

/** "2024 · Drama · 2 hr 6 min", leaving out what's empty. */
function facts() {
    return Array.prototype.filter.call(arguments, function (part) { return part; }).join(' · ');
}

/** "27.2 GB". */
function fileSize(bytes) {
    if (bytes >= 1e9) return (bytes / 1e9).toFixed(2) + ' GB';
    if (bytes >= 1e6) return Math.round(bytes / 1e6) + ' MB';
    return Math.floor(bytes / 1000) + ' KB';
}

var LANGUAGES = {
    eng: 'English', fre: 'French', fra: 'French', ger: 'German', deu: 'German', spa: 'Spanish', ita: 'Italian',
    jpn: 'Japanese', kor: 'Korean', chi: 'Chinese', zho: 'Chinese', por: 'Portuguese', rus: 'Russian', hin: 'Hindi',
    ara: 'Arabic', dut: 'Dutch', nld: 'Dutch', swe: 'Swedish', nor: 'Norwegian', dan: 'Danish', fin: 'Finnish',
    pol: 'Polish', tur: 'Turkish', gre: 'Greek', ell: 'Greek', heb: 'Hebrew', tha: 'Thai', vie: 'Vietnamese',
    ind: 'Indonesian', cze: 'Czech', ces: 'Czech', hun: 'Hungarian', ukr: 'Ukrainian', tam: 'Tamil', tel: 'Telugu',
};

/** "eng" as English. */
function languageName(code) {
    code = String(code || '').toLowerCase();
    if (LANGUAGES[code]) return LANGUAGES[code];
    try {
        var names = new Intl.DisplayNames(['en'], { type: 'language' });
        var name = names.of(code);
        if (name && name.toLowerCase() !== code) return name;
    } catch (error) { /* Before Chromium 81. */ }
    return code.toUpperCase();
}

function languageNames(codes) {
    return (codes || []).filter(function (code) { return code && code !== 'und'; }).map(languageName).join(', ');
}

function plural(count, word) {
    return count + ' ' + word + (count === 1 ? '' : 's');
}

/** "1:02:03" or "2:03". */
function clock(seconds) {
    seconds = Math.max(0, Math.floor(seconds || 0));
    var hours = Math.floor(seconds / 3600);
    var minutes = Math.floor(seconds / 60) % 60;
    var rest = seconds % 60;
    var two = function (n) { return (n < 10 ? '0' : '') + n; };
    return hours > 0 ? hours + ':' + two(minutes) + ':' + two(rest) : minutes + ':' + two(rest);
}

/** The prisms, as the app's icon draws them (webos/icon.py), for Connect's heading. */
function mark() {
    return h('img.mark', { attrs: { src: 'mark.png', alt: '' } });
}
