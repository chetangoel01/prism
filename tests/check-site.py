#!/usr/bin/env python3
"""Check a Site: why Prowlarr can't reach a search site, checked on server/helper.py, changing nothing real:

    tests/check-site.py

Prowlarr's own test calls every failure a DNS or SSL problem. On a new server the network dropped any connection that
named the site, while the same address answered under another name. `checkSite` reaches for the site step by step
from the server and says what it found. This loads the helper from this checkout with a temporary state folder
(MEDIA_MANAGER_HOME) holding a made-up settings.json. The verdicts are checked with the network's answers made up; the
TLS step for real, against a server on this machine that drops a connection naming one site, as such a network does
(it needs openssl for a certificate). Each check is printed with PASS or FAIL, and all of them are saved in
results/check-site.json; it exits 1 if any fails.

What is checked:
- Addresses: as typed, with a path or port, or a Prowlarr site by name; anything that isn't a site by its name refused.
- DNS that hides a site (no address, or one that isn't on the internet, never connected to) while public DNS has it;
  a name nobody has.
- A connection cut off when it names the site and not under another name (blocked by name); cut off under both, or
  never answered (down); a certificate that isn't the site's.
- Cloudflare's browser check, with and without a Byparr on the server; a site that answers; one with a server error.
- The TLS step for real: the site's own certificate, one that isn't, a connection dropped for one name only, and
  nothing listening.
"""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading

ROOT = Path(__file__).resolve().parent.parent
RESULTS = []
CLOSED = 'http://127.0.0.1:9'


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


def load(home):
    settings = {'media': home, 'services': {},
                **{name: {'url': CLOSED, 'key': 'made-up'} for name in ('jellyfin', 'radarr', 'sonarr', 'prowlarr', 'seerr')}}
    Path(home, 'settings.json').write_text(json.dumps(settings))
    os.environ['MEDIA_MANAGER_HOME'] = home
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('helper_under_test', ROOT / 'server/helper.py')
    helper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helper)
    return helper


def main():
    home = tempfile.mkdtemp(prefix='check-site-')
    try:
        h = load(home)
        real = {name: getattr(h, name) for name in ('handshake', 'reaches', 'first_page', 'looked_up', 'looked_up_publicly')}
        verdicts(h)
        for name, function in real.items():
            setattr(h, name, function)
        for_real(h, home)
    finally:
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/check-site.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/check-site.json')
    sys.exit(1 if failed else 0)


class Network:
    """The answers a network gives, by step."""
    def __init__(self):
        self.own, self.public = ['203.0.113.7'], ['203.0.113.7']
        self.shakes = {'made-up-site.example': 'ok', 'example.com': 'ok'}
        self.page = (200, {'server': 'nginx'}, '<html>Made-up site</html>')
        self.connected = []
        self.plain = 'ok'     # A plain connection, for an http site.

    def install(self, h):
        h.looked_up = lambda host: self.own
        h.looked_up_publicly = lambda host: self.public
        h.on_the_internet = lambda address: address.startswith('203.')

        def handshake(address, port, name, checked=True):
            self.connected.append(address)
            return self.shakes[name]
        h.handshake = handshake

        def reaches(address, port):
            self.connected.append(address)
            return self.plain
        h.reaches = reaches

        def first_page(address, port, host, scheme):
            self.connected.append(address)
            if isinstance(self.page, Exception):
                raise self.page
            return self.page
        h.first_page = first_page


def verdicts(h):
    site = 'made-up-site.example'
    check('An address as typed', h.site_address('Made-Up-Site.example', '') == (site, 443, 'https'))
    check('…with a scheme, path and port', h.site_address(f'http://{site}:8080/search?q=x', '') == (site, 8080, 'http'))
    for bad in ('', 'not a site', 'ftp://made-up-site.example', 'https://127.0.0.1', 'localhost', 'https://x/'):
        check(f'Refused: {bad!r}', h.site_address(bad, '') is None)
    h.prowlarr = lambda path: [{'name': 'Made-Up Site', 'fields': [{'name': 'baseUrl', 'value': f'https://{site}/'}]},
                               {'name': 'Listed Site', 'indexerUrls': ['https://listed.example/'], 'fields': []}]
    check('A Prowlarr site by name, at its own address', h.site_address('', 'Made-Up Site') == (site, 443, 'https'))
    check('…or the first one it lists', h.site_address('', 'Listed Site') == ('listed.example', 443, 'https'))
    try:
        h.site_address('', 'No Such Site')
        check('A Prowlarr site that isn’t there is refused', False)
    except h.Refused as error:
        check('A Prowlarr site that isn’t there is refused', str(error) == 'Prowlarr has no site named No Such Site.')
    try:
        h.check_site('not a site', '')
        check('check_site refuses what isn’t an address', False)
    except h.Refused as error:
        check('check_site refuses what isn’t an address', 'isn’t a site’s address' in str(error))

    def no_prowlarr(path):
        raise OSError('Prowlarr isn’t answering')
    h.prowlarr = no_prowlarr     # The checks below are of the network alone; Prowlarr's own test is in tests/site-vpn.py.

    def ask(network):
        network.install(h)
        return h.check_site(site, '')
    network = Network()
    answer = ask(network)
    check('A site that answers', answer['verdict'] == 'ok' and [s['ok'] for s in answer['steps']] == [True, True, True]
          and answer['host'] == site, str(answer))

    network = Network()
    network.own = []
    answer = ask(network)
    check('No address here, one in public DNS: blocked by DNS', answer['verdict'] == 'dns' and 'public one, such as 1.1.1.1'
          in answer['words'] and network.connected == [], str(answer))
    network = Network()
    network.own = ['0.0.0.0']
    answer = ask(network)
    check('An address that isn’t on the internet: blocked by DNS, never connected to', answer['verdict'] == 'dns'
          and network.connected == [] and '0.0.0.0' in answer['steps'][0]['words'], str(answer))
    network.public = []
    network.own = []
    check('Nobody has the name', ask(network)['verdict'] == 'missing')

    network = Network()
    network.shakes[site] = 'dropped'
    answer = ask(network)
    check('Cut off when it names the site, not under another: blocked by name', answer['verdict'] == 'name'
          and 'router or internet provider' in answer['words']
          and [s['name'] for s in answer['steps']] == ['Name lookup', 'Secure connection', 'Same address, another name'],
          str(answer))
    network.shakes['example.com'] = 'dropped'
    check('Cut off under any name: down', ask(network)['verdict'] == 'down')
    network.shakes[site] = 'timeout'
    check('Nothing answers: down', ask(network)['verdict'] == 'down')
    network.shakes[site] = 'certificate'
    check('A certificate that isn’t the site’s', ask(network)['verdict'] == 'certificate')

    network = Network()
    network.page = (403, {'server': 'cloudflare', 'cf-mitigated': 'challenge'}, '<title>Just a moment...</title>')
    h.SERVICES = {}
    answer = ask(network)
    check('Cloudflare’s browser check, on a server without a bypass', answer['verdict'] == 'cloudflare'
          and answer['words'].endswith('which this server doesn’t have. Choose another site.'), str(answer))
    h.SERVICES = {'byparr': 'byparr'}
    check('…and with Byparr', ask(network)['words'].endswith('such as this server’s Byparr, set as a proxy in Prowlarr '
                                                             'for this site.'))
    network.page = (503, {'server': 'cloudflare'}, '<div id="challenge-platform"></div>')
    check('…known by its page without the header too', ask(network)['verdict'] == 'cloudflare')
    network.page = (502, {'server': 'nginx'}, 'Bad gateway')
    check('A server error of its own: down', ask(network)['verdict'] == 'down')
    network.page = OSError('reset')
    check('Stops answering before a page: down', ask(network)['verdict'] == 'down')
    network = Network()
    network.page = (200, {}, 'plain')
    network.shakes = {}
    network.install(h)
    answer = h.check_site(f'http://{site}', '')
    check('A plain http site skips the secure step', answer['verdict'] == 'ok' and len(answer['steps']) == 2, str(answer))
    network.plain = 'refused'
    answer = h.check_site(f'http://{site}:8080', '')
    check('…and one that turns the connection away is down, not “stopped answering”', answer['verdict'] == 'down'
          and answer['steps'][-1] == {'name': 'Connection', 'ok': False, 'words': 'The address turns the connection away.'},
          str(answer))

    network = Network()
    network.own, network.public = [], None
    answer = ask(network)
    check('Public DNS that can’t be asked doesn’t make a hidden site “not found”', answer['verdict'] == 'dns'
          and 'isn’t found anywhere' not in answer['words'] and answer['steps'][-1]['name'] == 'Public DNS'
          and not answer['steps'][-1]['ok'] and not network.connected, str(answer))


def for_real(h, home):
    """A TLS server on this machine that drops the connection naming one site, as a network that filters by name does."""
    key, cert = Path(home, 'key.pem'), Path(home, 'cert.pem')
    made = subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-subj', '/CN=made-up-site.example',
                           '-keyout', str(key), '-out', str(cert), '-days', '1'], capture_output=True)
    if made.returncode:
        check('openssl makes a certificate for the TLS checks', False, made.stderr.decode()[-200:])
        return
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)

    def named(sock, name, _):
        if name == 'blocked.example':
            sock.close()     # Dropped, as soon as the name is seen.
            return ssl.ALERT_DESCRIPTION_INTERNAL_ERROR
    context.sni_callback = named
    listener = socket.create_server(('127.0.0.1', 0))
    port = listener.getsockname()[1]

    def serve():
        while True:
            try:
                conn, _ = listener.accept()
            except OSError:
                return
            try:
                with context.wrap_socket(conn, server_side=True) as tls:
                    tls.recv(1)
            except (OSError, ssl.SSLError):
                pass
    threading.Thread(target=serve, daemon=True).start()
    check('A certificate that isn’t the site’s, for real', h.handshake('127.0.0.1', port, 'made-up-site.example') == 'certificate')
    check('Another name answers when not checked, for real', h.handshake('127.0.0.1', port, 'example.com', checked=False) == 'ok')
    check('Dropped for one name, for real', h.handshake('127.0.0.1', port, 'blocked.example') == 'dropped')
    # A free port, closed again: macOS lets a connection to a port bound but not listening time out, not refuse it.
    unused = socket.socket()
    unused.bind(('127.0.0.1', 0))
    free = unused.getsockname()[1]
    unused.close()
    check('Nothing listening, for real', h.handshake('127.0.0.1', free, 'made-up-site.example') == 'refused')
    check('A plain connection, for real', h.reaches('127.0.0.1', port) == 'ok')
    check('…and none, for real', h.reaches('127.0.0.1', free) == 'refused')
    listener.close()


if __name__ == '__main__':
    main()
