#!/usr/bin/env node
'use strict';
/*
 * The LG TV app in a browser, for trying it and for its pictures: serves webos/app on this computer only, with the
 * app's service (webos/service/door.js) behind /luna/request and /luna/discover in place of the TV's bus.
 *
 *     node webos/serve.js [port]       then open http://127.0.0.1:4196/index.html?state=tab:movies
 *
 * Only this computer can reach it, and only the app's own page can call the service: a request names this address as
 * its Host and carries X-Prism-Dev, which another site's page can't send without asking first (and isn't answered).
 */
var http = require('http');
var fs = require('fs');
var path = require('path');
var door = require('./service/door.js');

var PORT = Number(process.argv[2] || process.env.PRISM_WEBOS_PORT || 4196);
var APP = path.join(__dirname, 'app');
var TYPES = {
    '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8',
    '.png': 'image/png', '.json': 'application/json', '.svg': 'image/svg+xml',
};

function send(response, status, type, body) {
    response.writeHead(status, { 'Content-Type': type, 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
    response.end(body);
}

function service(method, payload) {
    if (method === 'request') return door.request(payload);
    if (method === 'discover') return door.discover(payload.seconds).then(function (servers) { return { servers: servers }; });
    return Promise.reject(Object.assign(new Error('No such method.'), { code: 'refused' }));
}

var server = http.createServer(function (request, response) {
    var host = String(request.headers.host || '');
    if (host !== '127.0.0.1:' + PORT && host !== 'localhost:' + PORT) return send(response, 421, 'text/plain', 'Not this address.');
    var url = new URL(request.url, 'http://' + host);
    var luna = /^\/luna\/(request|discover)$/.exec(url.pathname);
    if (luna) {
        if (request.method !== 'POST' || request.headers['x-prism-dev'] !== '1') return send(response, 403, 'text/plain', 'No.');
        var chunks = [];
        var size = 0;
        request.on('data', function (chunk) {
            size += chunk.length;
            if (size > 1 << 20) request.destroy();
            else chunks.push(chunk);
        });
        request.on('end', function () {
            var payload;
            try { payload = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}'); } catch (error) { payload = {}; }
            if (!payload || typeof payload !== 'object') payload = {};
            service(luna[1], payload).then(function (reply) {
                reply.returnValue = true;
                send(response, 200, 'application/json', JSON.stringify(reply));
            }, function (error) {
                send(response, 200, 'application/json', JSON.stringify({
                    returnValue: false, errorCode: error.code || 'noAnswer', errorText: error.message,
                }));
            });
        });
        return;
    }
    if (request.method !== 'GET' && request.method !== 'HEAD') return send(response, 405, 'text/plain', 'No.');
    var file;
    try {
        file = path.normalize(path.join(APP, decodeURIComponent(url.pathname === '/' ? '/index.html' : url.pathname)));
    } catch (error) {
        return send(response, 404, 'text/plain', 'Not here.');
    }
    if (file.indexOf(APP + path.sep) !== 0 || file.indexOf('\0') >= 0) return send(response, 404, 'text/plain', 'Not here.');
    try {
        fs.readFile(file, function (error, body) {
            if (error) return send(response, 404, 'text/plain', 'Not here.');
            send(response, 200, TYPES[path.extname(file)] || 'application/octet-stream', body);
        });
    } catch (error) {
        send(response, 404, 'text/plain', 'Not here.');
    }
});

server.listen(PORT, '127.0.0.1', function () {
    console.log('Prism for LG TV: http://127.0.0.1:' + PORT + '/index.html');
});
