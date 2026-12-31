/*
 * The remote, as LG asks a TV app to follow it: the five-way keys move a highlight from one thing to the next on the
 * screen, OK presses it (held, it offers more), Back goes back, and the Magic Remote's pointer highlights what it is
 * over, its OK clicking it and its wheel scrolling.
 *
 * What the highlight can land on has the class "f", with el._act for OK and el._hold for OK held. The highlight moves to
 * the nearest thing in the direction pressed, within the topmost layer (a dialog, the player, a page or the tabs), first
 * within its zone ([data-zone]) and only then out of it. A row ([data-row]) moves along in order, and remembers which
 * card had the highlight, so coming back down to it lands there again. Scrollers ([data-scroll="x"|"y"]) follow it.
 */
var Nav = {
    current: null,
    /** The row or zone's key: the key of what last had the highlight in it. */
    memory: {},
    /** The Magic Remote's pointer is showing: OK is its click. */
    pointer: false,
    moved: 0,

    visible: function (el) {
        return el.getClientRects().length > 0 && !el.classList.contains('disabled');
    },

    all: function (root) {
        return Array.prototype.filter.call(root.querySelectorAll('.f'), Nav.visible);
    },

    /** Where the highlight goes in `root` with nothing remembered: the first thing on the screen, top left first. */
    first: function (root) {
        var all = Nav.all(root);
        var shown = all.filter(function (el) {
            var r = el.getBoundingClientRect();
            return r.bottom > 0 && r.top < window.innerHeight && r.right > 0 && r.left < window.innerWidth;
        });
        var preferred = (shown.length ? shown : all).filter(function (el) { return el.hasAttribute('data-first'); })[0];
        return preferred || (shown.length ? shown : all)[0] || null;
    },

    remembered: function (holder) {
        var key = holder && holder.getAttribute('data-key');
        var item = key && Nav.memory[key];
        if (!item) return null;
        var found = holder.querySelector('.f[data-key="' + cssEscape(item) + '"]');
        return found && Nav.visible(found) ? found : null;
    },

    /** The highlight into `root`: what it remembers, else its first thing. */
    enter: function (root) {
        var target = (root._enter && root._enter()) || Nav.remembered(root) || Nav.first(root);
        if (target) Nav.focus(target);
        return target;
    },

    focus: function (el, options) {
        options = options || {};
        if (!el) return;
        if (!options.noScroll) Nav.reveal(el, options.instant);
        if (Nav.current && Nav.current !== el) {
            Nav.current.classList.remove('focused');
            if (Nav.current._blur) Nav.current._blur();
        }
        var changed = Nav.current !== el;
        Nav.current = el;
        el.classList.add('focused');
        var key = el.getAttribute('data-key');
        if (key) {
            for (var node = el.parentElement; node; node = node.parentElement) {
                if (node.hasAttribute && (node.hasAttribute('data-row') || node.hasAttribute('data-zone')) && node.hasAttribute('data-key')) {
                    Nav.memory[node.getAttribute('data-key')] = key;
                }
            }
        }
        if (changed && el._focus) el._focus();
    },

    /** The arrow keys: false when nothing is that way. */
    move: function (direction) {
        var layer = App.layer();
        var current = Nav.current;
        if (!current || !layer.contains(current) || !Nav.visible(current)) return !!Nav.enter(layer);
        // Something that takes the arrows itself: Discover's big pictures, Now Playing's timeline.
        if (current._move && current._move(direction)) return true;
        var row = current.closest('[data-row]');
        if (row && layer.contains(row) && (direction === 'left' || direction === 'right')) {
            var items = Nav.all(row);
            var next = items[items.indexOf(current) + (direction === 'right' ? 1 : -1)];
            if (next) Nav.focus(next);
            return !!next;
        }
        var zone = current.closest('[data-zone]');
        if (!zone || !layer.contains(zone)) zone = layer;
        var target = Nav.nearest(current, Nav.all(zone), direction);
        if (!target && zone !== layer) {
            target = Nav.nearest(current, Nav.all(layer).filter(function (el) { return !zone.contains(el); }), direction);
            var other = target && target.closest('[data-zone]');
            if (other && layer.contains(other)) target = (other._enter && other._enter()) || Nav.remembered(other) || target;
        }
        if (!target) return false;
        var into = target.closest('[data-row]');
        if (into && into !== row) {
            var kept = Nav.remembered(into);
            if (kept && Nav.inSight(kept)) target = kept;
        }
        Nav.focus(target);
        return true;
    },

    inSight: function (el) {
        var r = el.getBoundingClientRect();
        return r.right > 0 && r.left < window.innerWidth;
    },

    /** The nearest of `list` that way from `from`, preferring what lines up with it. */
    nearest: function (from, list, direction) {
        var a = from.getBoundingClientRect();
        var best = null;
        var bestScore = Infinity;
        list.forEach(function (el) {
            if (el === from || el.contains(from) || from.contains(el)) return;
            var b = el.getBoundingClientRect();
            var ahead, across, offset;
            if (direction === 'right' || direction === 'left') {
                var right = direction === 'right';
                if (right ? !(b.left >= a.left + 1 && b.right > a.right) : !(b.right <= a.right - 1 && b.left < a.left)) return;
                ahead = Math.max(0, right ? b.left - a.right : a.left - b.right);
                across = Math.max(0, Math.max(a.top, b.top) - Math.min(a.bottom, b.bottom));
                offset = Math.abs((a.top + a.bottom) / 2 - (b.top + b.bottom) / 2);
            } else {
                var down = direction === 'down';
                if (down ? !(b.top >= a.top + 1 && b.bottom > a.bottom) : !(b.bottom <= a.bottom - 1 && b.top < a.top)) return;
                ahead = Math.max(0, down ? b.top - a.bottom : a.top - b.bottom);
                across = Math.max(0, Math.max(a.left, b.left) - Math.min(a.right, b.right));
                offset = Math.abs((a.left + a.right) / 2 - (b.left + b.right) / 2);
            }
            var score = ahead + across * 3 + offset * 0.1;
            if (score < bestScore) {
                bestScore = score;
                best = el;
            }
        });
        return best;
    },

    /** Each scroller around `el` follows it: a row keeps it clear of the edges; a page brings what's below up. */
    reveal: function (el, instant) {
        for (var node = el.parentElement; node && node !== document.body; node = node.parentElement) {
            var axis = node.getAttribute('data-scroll');
            if (axis === 'x') Nav.scrollAcross(node, el, instant);
            else if (axis === 'y') Nav.scrollDown(node, el, instant);
        }
    },

    scrollTo: function (scroller, where, instant) {
        var options = { behavior: instant ? 'auto' : 'smooth' };
        if ('left' in where) {
            where.left = Math.max(0, Math.min(where.left, scroller.scrollWidth - scroller.clientWidth));
            if (Math.abs(where.left - Nav.target(scroller, 'left')) < 1) return;
            scroller._left = options.left = where.left;
        } else {
            where.top = Math.max(0, Math.min(where.top, scroller.scrollHeight - scroller.clientHeight));
            if (Math.abs(where.top - Nav.target(scroller, 'top')) < 1) return;
            scroller._top = options.top = where.top;
        }
        scroller.scrollTo(options);
    },

    /** Where a scroller is going, if it is on its way there, else where it is. */
    target: function (scroller, side) {
        var going = side === 'left' ? scroller._left : scroller._top;
        var now = side === 'left' ? scroller.scrollLeft : scroller.scrollTop;
        return going === undefined || going === null ? now : going;
    },

    scrollAcross: function (scroller, el, instant) {
        var s = scroller.getBoundingClientRect();
        var r = el.getBoundingClientRect();
        var margin = Number(scroller.getAttribute('data-margin') || 96);
        var left = r.left - s.left + scroller.scrollLeft;
        var at = Nav.target(scroller, 'left');
        if (left - at < margin) Nav.scrollTo(scroller, { left: left - margin }, instant);
        else if (left + r.width - at > s.width - margin) Nav.scrollTo(scroller, { left: left + r.width - s.width + margin }, instant);
    },

    scrollDown: function (scroller, el, instant) {
        if (el.closest('[data-top]') && scroller.contains(el.closest('[data-top]'))) {
            return Nav.scrollTo(scroller, { top: 0 }, instant);
        }
        var s = scroller.getBoundingClientRect();
        var r = el.getBoundingClientRect();
        // The row or line it's in, so a card comes up with its heading.
        var line = el.closest('[data-line]');
        if (line && scroller.contains(line)) r = line.getBoundingClientRect();
        var top = r.top - s.top + scroller.scrollTop;
        var at = Nav.target(scroller, 'top');
        var shownTop = top - at;
        var shownBottom = shownTop + r.height;
        if (scroller.getAttribute('data-follow') === 'needed') {
            // Only as far as needed to show it: a page whose buttons are at its top.
            var margin = Number(scroller.getAttribute('data-margin') || 48);
            if (shownTop < margin) Nav.scrollTo(scroller, { top: top - margin }, instant);
            else if (shownBottom > s.height - margin) Nav.scrollTo(scroller, { top: top + r.height - s.height + margin }, instant);
            return;
        }
        // As Google TV's Home: nothing moves for what is in sight in the top part of the screen; anything else comes
        // up to a third of the way down.
        var pivot = Number(scroller.getAttribute('data-pivot') || 0.3);
        var under = Number(scroller.getAttribute('data-under') || 0);
        if (shownTop >= under && shownBottom <= s.height * 0.85) return;
        Nav.scrollTo(scroller, { top: top - Math.max(under, s.height * pivot) }, instant);
    },
};

/** A key as data-key's selector reads it. */
function cssEscape(text) {
    return window.CSS && CSS.escape ? CSS.escape(text) : String(text).replace(/["\\]/g, '\\$&');
}

/** Makes `el` something the highlight can land on: `act` for OK, `hold` for OK held (more choices). */
function focusable(el, key, act, hold) {
    el.classList.add('f');
    el.setAttribute('data-key', key);
    el._act = act || null;
    el._hold = hold || null;
    return el;
}

/** The keys, as an LG remote sends them (and a keyboard, for the simulator and a browser). */
var KEYS = {
    37: 'left', 38: 'up', 39: 'right', 40: 'down', 13: 'ok', 461: 'back', 27: 'back', 8: 'back',
    415: 'play', 19: 'pause', 413: 'stop', 412: 'rewind', 417: 'forward', 179: 'playPause', 32: 'playPause',
};

var Keys = {
    holding: null,
    holdTimer: null,
    HOLD: 600,
    /** When OK went down and when the last click came, and the OK waiting to see whether one comes: with the pointer
     *  showing, the remote's OK is a click as well. */
    okAt: 0,
    clicked: 0,
    okTimer: null,

    start: function () {
        document.addEventListener('keydown', Keys.down, true);
        document.addEventListener('keyup', Keys.up, true);
        // The Magic Remote: its pointer shows and hides by itself (cursorStateChange), and while it shows, what it is
        // over has the highlight and its OK is a click.
        document.addEventListener('cursorStateChange', function (event) {
            Nav.pointer = !!(event.detail && event.detail.visibility);
        });
        // While the TV's keyboard shows it takes the arrows and Back itself; its Back puts it away and tells the page.
        // Typing ends there, so the arrows move the highlight again.
        window.addEventListener('keyboardStateChange', function (event) {
            if (event.detail && event.detail.visibility) return;
            var input = document.activeElement;
            if (input && input.tagName === 'INPUT') input.blur();
        });
        document.addEventListener('mousemove', function (event) {
            if (event.movementX || event.movementY) Nav.moved = Date.now();
        }, true);
        // Where a scroller was sent is forgotten once it is there, or when the Magic Remote's wheel moves it: a redraw
        // then keeps it where it is, not where the highlight last sent it.
        document.addEventListener('scroll', function (event) {
            var scroller = event.target;
            if (!scroller || scroller.nodeType !== 1) return;
            if (scroller._top !== undefined && Math.abs(scroller.scrollTop - scroller._top) < 1) scroller._top = undefined;
            if (scroller._left !== undefined && Math.abs(scroller.scrollLeft - scroller._left) < 1) scroller._left = undefined;
        }, true);
        document.addEventListener('wheel', function (event) {
            for (var node = event.target; node && node.nodeType === 1; node = node.parentElement) {
                var axis = node.getAttribute('data-scroll');
                if (axis === 'y' && event.deltaY) node._top = undefined;
                if (axis === 'x' && event.deltaX) node._left = undefined;
            }
        }, { capture: true, passive: true });
        document.addEventListener('mouseover', function (event) {
            if (Date.now() - Nav.moved > 400) return;     // A page scrolled under a pointer that stayed still.
            var el = event.target.closest && event.target.closest('.f');
            if (el && App.layer().contains(el) && Nav.visible(el)) Nav.focus(el, { noScroll: true });
        });
        document.addEventListener('click', function (event) {
            Keys.clicked = Date.now();
            Keys.holding = null;
            clearTimeout(Keys.holdTimer);
            clearTimeout(Keys.okTimer);
            var el = event.target.closest && event.target.closest('.f');
            if (!el || !App.layer().contains(el)) return;
            event.preventDefault();
            Nav.focus(el, { noScroll: true });
            Keys.press(el);
        });
    },

    press: function (el) {
        if (el && el._act && !el.classList.contains('disabled')) el._act(el);
    },

    down: function (event) {
        var key = KEYS[event.keyCode];
        var typing = document.activeElement && document.activeElement.tagName === 'INPUT';
        if (typing) {
            if (key === 'ok') {
                event.preventDefault();
                var input = document.activeElement;
                input.blur();
                if (input._go) input._go();
                return;
            }
            if (key === 'back' && event.keyCode !== 8) {
                event.preventDefault();
                document.activeElement.blur();
                return;
            }
            if (key === 'up' || key === 'down') {
                document.activeElement.blur();
            } else {
                return;     // Typing, and the caret.
            }
        }
        if (!key) return;
        event.preventDefault();
        if (Player.isOpen() && !App.dialog && Player.key(key, event)) return;
        if (key === 'ok') {
            if (event.repeat) return;
            var el = Nav.current;
            // With the pointer showing, OK is a click where it points, which presses what's there (the click handler
            // above), and the key presses nothing more. A keyboard's Return (the simulator's) brings no click: then the
            // key presses what has the highlight, once it's up and no click came.
            if (Nav.pointer && Date.now() - Keys.clicked < 300) return;
            if (!el || !App.layer().contains(el)) return Nav.pointer ? null : Nav.enter(App.layer());
            Keys.okAt = Date.now();
            clearTimeout(Keys.okTimer);
            clearTimeout(Keys.holdTimer);
            if (el._hold) {
                Keys.holding = el;
                Keys.holdTimer = setTimeout(function () {
                    if (Keys.holding === el) {
                        Keys.holding = null;
                        el._hold(el);
                    }
                }, Keys.HOLD);
            } else if (Nav.pointer) {
                Keys.holding = el;
            } else {
                Keys.press(el);
            }
            return;
        }
        if (key === 'back') return App.back();
        if (key === 'left' || key === 'right' || key === 'up' || key === 'down') Nav.move(key);
    },

    up: function (event) {
        // Left and Right let go, after the player's timeline moved while they were held.
        if (Player.isOpen() && !App.dialog) Player.keyUp(KEYS[event.keyCode]);
        if (KEYS[event.keyCode] !== 'ok' || !Keys.holding) return;
        var el = Keys.holding;
        Keys.holding = null;
        clearTimeout(Keys.holdTimer);
        if (!Nav.pointer) return Keys.press(el);
        var at = Keys.okAt;
        Keys.okTimer = setTimeout(function () {
            if (Keys.clicked >= at) return;
            // The same thing, though a redraw (Downloads' every three seconds) may have put a new one in its place.
            var now = Nav.current;
            var key = el.getAttribute('data-key');
            if (now && (now === el || (key && now.getAttribute('data-key') === key)) && App.layer().contains(now)) Keys.press(now);
        }, 250);
    },
};
