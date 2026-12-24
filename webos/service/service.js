'use strict';
/*
 * Prism's service on the LG TV (webOS), which the app's page calls on the TV's own bus, as LG's JS services work:
 *
 *   luna://<app id>.service/request   {url, method, body, key, pin, timeout} → {status, text, pin}
 *   luna://<app id>.service/discover  {seconds} → {servers: [{name, address}]}
 *
 * What each does is in door.js. A failure answers returnValue false, with errorCode refused, notPinned or noAnswer.
 */
var Service = require('webos-service');
var door = require('./door.js');
var name = require('./package.json').name;
var service = new Service(name);

// webos-service holds an activity for each call until it's answered, so the service isn't ended while a reply is coming.
function answer(message, work) {
    work().then(function (reply) {
        reply.returnValue = true;
        message.respond(reply);
    }, function (error) {
        message.respond({ returnValue: false, errorCode: error.code || 'noAnswer', errorText: error.message });
    });
}

service.register('request', function (message) {
    answer(message, function () { return door.request(message.payload || {}); });
});

service.register('discover', function (message) {
    answer(message, function () {
        return door.discover((message.payload || {}).seconds).then(function (servers) { return { servers: servers }; });
    });
});
