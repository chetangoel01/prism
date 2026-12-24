'use strict';
/*
 * The LG TV app's way to a Prism server on the home network, run in the app's own service (service.js) as the TV's web
 * page can do neither: the door's HTTPS (server/frontdoor.py --lan-port) has the server's own certificate, which no
 * authority signed, and finding a server takes Bonjour. Written for the Node.js of webOS TV 22 (12.21), so nothing newer.
 *
 * request() reaches the door only, never anything else: HTTPS to an address on this network. The TV trusts the
 * certificate it sees the first time it reaches a server and keeps it with its pairing, as ssh keeps a host's key; the
 * app passes it back as `pin`, and a server showing another certificate is told nothing, as the request is made only
 * over a connection whose certificate was checked first. Each request has a connection of its own.
 *
 * discover() asks the network for _prism-tv._tcp, as the Apple TV and Google TV apps do, and gives each server's name and
 * door: its address as it says it (the TXT record's ip), and its port.
 */
var crypto = require('crypto');
var dgram = require('dgram');
var http = require('http');
var net = require('net');
var tls = require('tls');
var url = require('url');

var LARGEST = 32 * 1024 * 1024;     // A reply larger than this isn't the server's.

function failure(code, text) {
    var error = new Error(text);
    error.code = code;
    return error;
}

/** An address on this network, or this TV itself: private IPv4 (10/8, 172.16/12, 192.168/16), link-local, loopback,
 *  and IPv6's local and link-local, but not Tailscale's (as the front door's own check). Never a name, as no authority
 *  vouches for the certificate. */
function isNearby(host) {
    if (net.isIPv4(host)) {
        var parts = host.split('.').map(Number);
        return parts[0] === 10 || parts[0] === 127 || (parts[0] === 172 && parts[1] >= 16 && parts[1] <= 31)
            || (parts[0] === 192 && parts[1] === 168) || (parts[0] === 169 && parts[1] === 254);
    }
    if (net.isIPv6(host)) {
        var lower = host.toLowerCase();
        var mapped = /^::ffff:(\d+\.\d+\.\d+\.\d+)$/.exec(lower);
        if (mapped) return isNearby(mapped[1]);
        if (/^fd7a:115c:a1e0:/.test(lower)) return false;
        return lower === '::1' || /^f[cd][0-9a-f]{2}:/.test(lower) || /^fe[89ab][0-9a-f]:/.test(lower);
    }
    return false;
}

function fingerprint(der) {
    return crypto.createHash('sha256').update(der).digest('hex');
}

/**
 * One request to a server's door: {url, method, body, key, pin, timeout}. Resolves {status, text, pin}, pin being the
 * certificate the server showed; rejects with code 'refused' (not a door on this network), 'notPinned' (another
 * certificate than `pin`) or 'noAnswer'.
 */
function request(options) {
    return new Promise(function (resolve, reject) {
        var address = url.parse(String(options.url || ''));
        var host = String(address.hostname || '').replace(/^\[|\]$/g, '');
        var port = Number(address.port || 443);
        var method = String(options.method || 'GET').toUpperCase();
        if (address.protocol !== 'https:' || !isNearby(host) || !(port > 0 && port < 65536)
            || ['GET', 'POST', 'DELETE'].indexOf(method) < 0 || !/^\/[\x21-\x7e]*$/.test(address.path || '/')) {
            return reject(failure('refused', 'That isn’t a server on this network.'));
        }
        // The TV's key goes only to the certificate its pairing kept, and only as a key looks.
        var key = options.key ? String(options.key) : null;
        if (key && (!options.pin || !/^[A-Za-z0-9._~+\/=-]{1,512}$/.test(key))) {
            return reject(failure('refused', 'Not the server this TV connected to.'));
        }
        var seconds = Math.min(Math.max(Number(options.timeout) || 20, 1), 120);
        var finished = false;
        var socket = null;
        var timer = setTimeout(function () {
            finish(reject, failure('noAnswer', 'No answer in time.'));
        }, seconds * 1000);

        function finish(how, value) {
            if (finished) return;
            finished = true;
            clearTimeout(timer);
            if (socket) {
                if (how === reject) socket.destroy();
                else socket.end();
            }
            how(value);
        }

        socket = tls.connect({ host: host, port: port, rejectUnauthorized: false, ALPNProtocols: ['http/1.1'] }, function () {
            try {
                send();
            } catch (error) {     // Node refuses a header or a path it can't send: an answer, not the service's end.
                finish(reject, failure('noAnswer', error.message));
            }
        });
        socket.on('error', function (error) { finish(reject, failure('noAnswer', error.message)); });

        function send() {
            var certificate = socket.getPeerCertificate();
            if (!certificate || !certificate.raw) return finish(reject, failure('noAnswer', 'No certificate.'));
            var seen = fingerprint(certificate.raw);
            if (options.pin && options.pin !== seen) {
                return finish(reject, failure('notPinned', 'Not the server this TV connected to.'));
            }
            var body = options.body === undefined || options.body === null ? null : Buffer.from(String(options.body), 'utf8');
            var headers = { 'Host': address.host, 'Accept': 'application/json', 'Connection': 'close' };
            if (body !== null || method === 'POST') {
                body = body || Buffer.from('{}');
                headers['Content-Type'] = 'application/json';
                headers['Content-Length'] = String(body.length);
            }
            if (key) headers.Authorization = 'Bearer ' + key;
            // No agent: the request goes over this connection, whose certificate was just checked, and no other.
            var asked = http.request({
                method: method, path: address.path || '/', headers: headers,
                createConnection: function () { return socket; },
            }, function (reply) {
                var parts = [];
                var size = 0;
                reply.on('data', function (part) {
                    size += part.length;
                    if (size > LARGEST) return finish(reject, failure('noAnswer', 'Too large a reply.'));
                    parts.push(part);
                });
                reply.on('end', function () {
                    finish(resolve, { status: reply.statusCode, text: Buffer.concat(parts).toString('utf8'), pin: seen });
                });
                reply.on('error', function (error) { finish(reject, failure('noAnswer', error.message)); });
            });
            asked.on('error', function (error) { finish(reject, failure('noAnswer', error.message)); });
            asked.end(body || undefined);
        }
    });
}

// Bonjour, as mDNS's "legacy unicast" (RFC 6762, 6.7): a question from a port of this service's own to the network's
// mDNS address, which each responder answers straight back to that port.
var SERVICE = '_prism-tv._tcp.local';
var TYPES = { A: 1, PTR: 12, TXT: 16, AAAA: 28, SRV: 33 };

function encodeName(name) {
    var parts = name.split('.').filter(Boolean).map(function (label) {
        var bytes = Buffer.from(label, 'utf8');
        return Buffer.concat([Buffer.from([Math.min(bytes.length, 63)]), bytes.slice(0, 63)]);
    });
    return Buffer.concat(parts.concat([Buffer.from([0])]));
}

/** A question for each [name, type]. */
function question(asked) {
    var header = Buffer.alloc(12);
    header.writeUInt16BE(asked.length, 4);
    var questions = asked.map(function (one) {
        var tail = Buffer.alloc(4);
        tail.writeUInt16BE(one[1], 0);
        tail.writeUInt16BE(1, 2);     // IN
        return Buffer.concat([encodeName(one[0]), tail]);
    });
    return Buffer.concat([header].concat(questions));
}

/** The name at `offset`, following compression, and where the bytes after it start. */
function readName(message, offset) {
    var labels = [];
    var end = -1;
    for (var jumps = 0; jumps < 32; jumps++) {
        if (offset >= message.length) throw new Error('short');
        var length = message[offset];
        if (length === 0) {
            if (end < 0) end = offset + 1;
            return { name: labels.join('.'), next: end };
        }
        if ((length & 0xc0) === 0xc0) {
            if (end < 0) end = offset + 2;
            offset = ((length & 0x3f) << 8) | message[offset + 1];
            continue;
        }
        labels.push(message.toString('utf8', offset + 1, offset + 1 + length));
        offset += 1 + length;
    }
    throw new Error('loop');
}

/** Every record in a reply: {name, type, data}, data as each type has it. */
function records(message) {
    var found = [];
    var count = message.readUInt16BE(4);
    var total = count + message.readUInt16BE(6) + message.readUInt16BE(8) + message.readUInt16BE(10);
    var offset = 12;
    for (var i = 0; i < count; i++) offset = readName(message, offset).next + 4;
    for (var j = 0; j < total - count; j++) {
        var head = readName(message, offset);
        offset = head.next;
        var type = message.readUInt16BE(offset);
        var length = message.readUInt16BE(offset + 8);
        var start = offset + 10;
        if (start + length > message.length) break;
        var record = { name: head.name.toLowerCase(), type: type };
        if (type === TYPES.PTR) {
            record.data = readName(message, start).name;
        } else if (type === TYPES.SRV) {
            record.data = { port: message.readUInt16BE(start + 4), target: readName(message, start + 6).name.toLowerCase() };
        } else if (type === TYPES.TXT) {
            var text = {};
            for (var at = start; at < start + length;) {
                var size = message[at];
                var entry = message.toString('utf8', at + 1, at + 1 + size);
                var equals = entry.indexOf('=');
                if (equals > 0) text[entry.slice(0, equals).toLowerCase()] = entry.slice(equals + 1);
                at += 1 + size;
            }
            record.data = text;
        } else if (type === TYPES.A && length === 4) {
            record.data = Array.prototype.join.call(message.slice(start, start + 4), '.');
        }
        found.push(record);
        offset = start + length;
    }
    return found;
}

/** The instance's own name, as people read it: "Media Server" from "Media Server._prism-tv._tcp.local". */
function shownName(instance) {
    var suffix = '.' + SERVICE.toLowerCase();
    return instance.toLowerCase().slice(-suffix.length) === suffix ? instance.slice(0, -suffix.length) : instance;
}

/** The servers that answer within `seconds`: [{name, address}], address being the door's, https://ip:port. */
function discover(seconds) {
    return new Promise(function (resolve) {
        var wait = Math.min(Math.max(Number(seconds) || 2, 0.5), 10) * 1000;
        var instances = {};     // Lower-case instance name: {name, port, target, ip}; at most MOST of them.
        var MOST = 32;
        var hosts = {};
        var socket = dgram.createSocket('udp4');
        var closed = false;

        function close() {
            if (closed) return;
            closed = true;
            try { socket.close(); } catch (error) { /* Already closed. */ }
            var servers = [];
            Object.keys(instances).forEach(function (key) {
                var found = instances[key];
                var ip = found.ip && net.isIP(found.ip) ? found.ip : hosts[found.target];
                if (!found.port || !ip || !isNearby(ip)) return;
                servers.push({ name: shownName(found.name),
                               address: 'https://' + (net.isIPv6(ip) ? '[' + ip + ']' : ip) + ':' + found.port });
            });
            servers.sort(function (a, b) { return a.name.localeCompare(b.name); });
            resolve(servers);
        }

        function ask(asked) {
            if (closed) return;
            socket.send(question(asked), 5353, '224.0.0.251', function () { /* A network without multicast: nothing found. */ });
        }

        socket.on('error', close);
        socket.on('message', function (message) {
            var all;
            try { all = records(message); } catch (error) { return; }
            var unknown = [];
            all.forEach(function (record) {
                if (record.type === TYPES.PTR && record.name === SERVICE.toLowerCase() && record.data) {
                    var key = record.data.toLowerCase();
                    if (!instances[key] && Object.keys(instances).length < MOST) {
                        instances[key] = { name: record.data };
                        unknown.push(record.data);
                    }
                }
            });
            all.forEach(function (record) {
                var instance = instances[record.name];
                if (instance && record.type === TYPES.SRV) {
                    instance.port = record.data.port;
                    instance.target = record.data.target;
                } else if (instance && record.type === TYPES.TXT && record.data.ip) {
                    instance.ip = record.data.ip;
                } else if (record.type === TYPES.A) {
                    hosts[record.name] = record.data;
                }
            });
            // A responder that sent only the name is asked for the rest, once.
            var more = [];
            unknown.forEach(function (name) {
                var instance = instances[name.toLowerCase()];
                if (instance.asked) return;
                instance.asked = true;
                if (!instance.port) more.push([name, TYPES.SRV]);
                if (!instance.ip) more.push([name, TYPES.TXT]);
            });
            if (more.length) ask(more);
        });
        socket.bind(0, function () {
            ask([[SERVICE, TYPES.PTR]]);
            setTimeout(function () { ask([[SERVICE, TYPES.PTR]]); }, 400);
        });
        setTimeout(close, wait);
    });
}

module.exports = { request: request, discover: discover, isNearby: isNearby };
