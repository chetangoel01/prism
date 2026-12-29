#!/usr/bin/env python3
"""Search sites through the VPN: server/vpn-proxy.py, and the helper's side of Prowlarr's proxy, changing nothing real:

    tests/site-vpn.py

A network that blocks a site can be got around by sending only that site through the VPN: Prowlarr sends a site through
a proxy when the site has a tag of the proxy's. On a server without Docker the proxy is vpn-proxy.py, beside the
WireGuard tunnel; in Docker, Gluetun's own. This runs both halves on this machine.

The proxy, loaded from this checkout, with the tunnel stood in for: its sockets are plain ones on 127.0.0.1, since a
socket bound to a utun is macOS's (tests/vm.py sites checks that part on a Mac, with a real tunnel), the VPN's DNS is a
made-up server here, and the status file is written by the test. What is checked:
- It listens on 127.0.0.1 only. CONNECT reaches the site and carries bytes both ways; an http:// request goes on with
  its path alone, without the proxy's headers, and with its body. Names are looked up with the VPN's DNS, following a
  CNAME, never with this machine's own resolver.
- It refuses, connecting nowhere: a request a web page could send (no CONNECT, no http:// address), an https:// address
  sent plainly, a name the VPN's DNS doesn't know, an address not on the internet (by name or typed), IPv6.
- While the tunnel is down it answers 503 and connects nowhere: the status saying so, too old, missing or unreadable, or
  the utun gone.

The helper, loaded from this checkout with a temporary state folder, against a made-up Prowlarr on this machine that
keeps what it's sent:
- The server says it can send sites through its VPN only with a proxy set. Check a Site runs Prowlarr's own test of a
  Prowlarr site beside its own checks, says what it said without any address in it, and offers the VPN where the
  network may be what blocks the site or Prowlarr's test fails, but not for Cloudflare's check.
- Use the VPN for This Site: refused, changing nothing, with the VPN down, its proxy not answering, a site that goes
  through another proxy, or one whose test fails through the VPN too. Otherwise the tag and "Prism VPN" are made, the
  site is tested with the tag before it's given it, and it keeps every other setting. Doing it again changes nothing.
  Stop Using the VPN takes the tag off and leaves the proxy. With no site named, the tag and proxy are made for a site
  to add with them.
- The site then shows as going through the VPN, Check a Site says Prowlarr reaches it that way, What's Missing names
  it when the proxy stops answering, and the warm run puts back a proxy deleted or changed in Prowlarr.
- A site is found by the name the apps have for it, made safe as Server Details shows it, for both the check and the
  switch.
- A server without the proxy is told what adds it, and the request's values are checked. A site still on the VPN there
  is named by Check a Site and What's Missing, and Stop Using the VPN still takes it off.

setup.py's Docker checks stop setup before it changes anything when another program holds 127.0.0.1:8888, where
Gluetun's proxy is published, and go ahead when Gluetun holds it.

Each check is printed with PASS or FAIL, and all are saved in results/site-vpn.json; it exits 1 if any fails.
"""
import http.server
import importlib.util
import json
import os
from pathlib import Path
import shutil
import socket
import struct
import sys
import tempfile
import threading
import time
import urllib.parse

ROOT = Path(__file__).resolve().parent.parent
RESULTS = []
CLOSED = 'http://127.0.0.1:9'


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


def load(name, path):
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def serve(handler):
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def free_port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


# The proxy

class DNS:
    """The VPN's DNS, made up: a CNAME then an address, a name nobody has, and one on a private network."""
    def __init__(self, site_address):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(('127.0.0.1', 0))
        self.port, self.asked, self.site_address = self.sock.getsockname()[1], [], site_address
        threading.Thread(target=self.run, daemon=True).start()

    def run(self):
        while True:
            packet, source = self.sock.recvfrom(4096)
            ident = struct.unpack('!H', packet[:2])[0]
            at, labels = 12, []
            while packet[at]:
                labels.append(packet[at + 1:at + 1 + packet[at]].decode())
                at += 1 + packet[at]
            name, question = '.'.join(labels), packet[12:at + 5]
            self.asked.append(name)
            answers, rcode = [], 0
            if name == 'site.example':     # A CNAME whose target is compressed against the question, then its address.
                target = b'\x04edge\xc0\x0c'
                answers.append(b'\xc0\x0c' + struct.pack('!HHIH', 5, 1, 300, len(target)) + target)
                answers.append(b'\xc0\x2a' + struct.pack('!HHIH', 1, 1, 300, 4) + socket.inet_aton(self.site_address))
            elif name == 'private.example':
                answers.append(b'\xc0\x0c' + struct.pack('!HHIH', 1, 1, 300, 4) + socket.inet_aton('10.2.0.9'))
            else:
                rcode = 3
            header = struct.pack('!HHHHHH', ident, 0x8180 | rcode, 1, len(answers), 0, 0)
            self.sock.sendto(header + question + b''.join(answers), source)


def echo_server():
    listener = socket.socket()
    listener.bind(('127.0.0.1', 0))
    listener.listen()

    def run():
        while True:
            conn, _ = listener.accept()
            threading.Thread(target=lambda c=conn: [c.sendall(d) for d in iter(lambda: c.recv(4096), b'')], daemon=True).start()
    threading.Thread(target=run, daemon=True).start()
    return listener.getsockname()[1]


def ask(port, text, read=True):
    with socket.create_connection(('127.0.0.1', port), timeout=10) as sock:
        sock.sendall(text)
        if not read:
            return sock.recv(4096)
        data = b''
        while chunk := sock.recv(4096):
            data += chunk
        return data


def proxy_checks(home):
    proxy = load('vpn_proxy_under_test', ROOT / 'server/vpn-proxy.py')
    status = Path(home, 'status.json')
    calls, gone = [], {'yes': False}

    def bound(inside, kind):     # The tunnel's sockets, stood in for: plain ones here.
        calls.append((inside[0], kind))
        if gone['yes']:
            raise OSError('No such interface')
        sock = socket.socket(socket.AF_INET, kind)
        sock.bind(('127.0.0.1', 0))
        return sock
    proxy.bound = bound
    real_allowed = proxy.allowed
    proxy.allowed = lambda address: address == '127.0.0.1' or real_allowed(address)
    dns = DNS('127.0.0.1')
    proxy.DNS_PORT = dns.port

    def write(**changes):
        status.write_text(json.dumps({'updated': time.time(), 'up': True, 'interface': 'utun7', 'address': '10.2.0.2',
                                      'dns': '127.0.0.1', **changes}))
    write()
    resolved = []
    real_getaddrinfo = socket.getaddrinfo

    def getaddrinfo(host, *rest, **more):
        if host not in ('127.0.0.1', 'localhost'):
            resolved.append(host)
        return real_getaddrinfo(host, *rest, **more)
    socket.getaddrinfo = getaddrinfo
    server = proxy.Proxy(0, str(status))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_address[1]
    echo = echo_server()

    check('The proxy listens on 127.0.0.1 only', server.server_address[0] == '127.0.0.1')
    with socket.create_connection(('127.0.0.1', port), timeout=10) as sock:
        sock.sendall(f'CONNECT site.example:{echo} HTTP/1.1\r\nHost: site.example:{echo}\r\n\r\n'.encode())
        reply = sock.recv(4096)
        sock.sendall(b'both ways')
        back = sock.recv(4096)
    check('CONNECT reaches the site and carries bytes both ways',
          reply.startswith(b'HTTP/1.1 200') and back == b'both ways', repr(reply[:40] + back))
    check('…its name looked up with the VPN’s DNS, through the tunnel, following the CNAME',
          'site.example' in dns.asked and ('utun7', socket.SOCK_DGRAM) in calls and ('utun7', socket.SOCK_STREAM) in calls)

    got = {}

    class Site(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            got.update(line=self.requestline, headers={k.lower(): v for k, v in self.headers.items()},
                       body=self.rfile.read(int(self.headers['Content-Length'])))
            self.send_response(200)
            self.send_header('Content-Length', '2')
            self.end_headers()
            self.wfile.write(b'ok')

        def log_message(self, *_):
            pass
    site = serve(Site)
    reply = ask(port, (f'POST http://site.example:{site.server_address[1]}/search?q=x HTTP/1.1\r\n'
                       f'Host: site.example:{site.server_address[1]}\r\nProxy-Connection: keep-alive\r\n'
                       'Proxy-Authorization: Basic eDp5\r\nContent-Length: 5\r\n\r\nhello').encode())
    check('An http:// request goes on with its path alone, its body, and none of the proxy’s headers',
          reply.startswith((b'HTTP/1.0 200', b'HTTP/1.1 200')) and reply.endswith(b'ok'), repr(reply[:60]))
    check('…as the site sees it', got.get('line') == 'POST /search?q=x HTTP/1.1' and got.get('body') == b'hello'
          and 'proxy-connection' not in got.get('headers', {}) and 'proxy-authorization' not in got.get('headers', {})
          and got.get('headers', {}).get('connection') == 'close', str(got))
    site.shutdown()

    def refused(name, request, status_line, says=''):
        before = len(calls)
        reply = ask(port, request).decode('utf-8', 'replace')
        streams = [c for c in calls[before:] if c[1] == socket.SOCK_STREAM]
        check(name, reply.startswith(f'HTTP/1.1 {status_line}') and says in reply and not streams, reply.split('\r\n')[0])
    refused('A request a web page could send is refused, connecting nowhere',
            b'GET / HTTP/1.1\r\nHost: site.example\r\n\r\n', '400', 'CONNECT')
    refused('An https:// address sent plainly is refused', b'GET https://site.example/ HTTP/1.1\r\nHost: x\r\n\r\n', '400')
    refused('A name the VPN’s DNS doesn’t know: 502, and it says so',
            b'CONNECT gone.example:443 HTTP/1.1\r\n\r\n', '502', 'finds no address for gone.example')
    proxy.allowed = real_allowed
    refused('An address that isn’t on the internet, by name, is refused',
            b'CONNECT private.example:443 HTTP/1.1\r\n\r\n', '403')
    refused('…or typed', f'CONNECT 127.0.0.1:{echo} HTTP/1.1\r\n\r\n'.encode(), '403')
    refused('…or on the VPN’s own network', b'CONNECT 10.2.0.1:80 HTTP/1.1\r\n\r\n', '403')
    proxy.allowed = lambda address: address == '127.0.0.1' or real_allowed(address)
    refused('IPv6 is refused: the tunnel is IPv4', b'CONNECT [2001:db8::1]:443 HTTP/1.1\r\n\r\n', '502', 'IPv4')

    def down(name, **changes):
        before = len(calls)
        reply = ask(port, f'CONNECT site.example:{echo} HTTP/1.1\r\n\r\n'.encode()).decode('utf-8', 'replace')
        check(name, reply.startswith('HTTP/1.1 503') and 'VPN is down' in reply and len(calls) == before,
              reply.split('\r\n')[0])
    write(up=False, interface=None)
    down('The tunnel down: 503, and nothing is connected')
    write(updated=time.time() - 60)
    down('A status a minute old counts as down')
    write(interface='en0')
    down('A status naming an interface that isn’t a utun counts as down')
    status.write_text('{not json')
    down('An unreadable status counts as down')
    status.unlink()
    down('No status counts as down')
    write()
    gone['yes'] = True
    proxy.kept.clear()
    before = len(calls)
    reply = ask(port, f'CONNECT site.example:{echo} HTTP/1.1\r\n\r\n'.encode()).decode('utf-8', 'replace')
    check('The utun gone while the status still says up: 503, and nothing leaves another way',
          reply.startswith('HTTP/1.1 503') and all(c[0] == 'utun7' for c in calls[before:]), reply.split('\r\n')[0])
    gone['yes'] = False
    check('Never this machine’s own resolver', not resolved, str(resolved))
    socket.getaddrinfo = real_getaddrinfo
    server.shutdown()
    server.server_close()


# The helper and Prowlarr

class Prowlarr:
    """A made-up Prowlarr: its sites, tags and proxies, the calls it was sent, and a test that passes for a site through
    the Prism VPN proxy while `vpn_works`, or for one that always works."""
    def __init__(self):
        self.sites = [
            {'id': 1, 'name': 'Blocked Site', 'enable': True, 'tags': [], 'implementation': 'Cardigann',
             'fields': [{'name': 'baseUrl', 'value': 'https://blocked.example/'}, {'name': 'apiKey', 'value': '********'}]},
            {'id': 2, 'name': 'Open Site', 'enable': True, 'tags': [], 'fields': [{'name': 'baseUrl', 'value': 'https://open.example/'}]},
            {'id': 3, 'name': 'Proxied Site', 'enable': True, 'tags': [9], 'fields': [{'name': 'baseUrl', 'value': 'https://proxied.example/'}]},
            {'id': 4, 'name': 'Down Site', 'enable': True, 'tags': [], 'fields': [{'name': 'baseUrl', 'value': 'https://down.example/'}]},
            {'id': 5, 'name': 'Piped |  Site', 'enable': True, 'tags': [], 'fields': [{'name': 'baseUrl', 'value': 'https://piped.example/'}]}]
        self.tags = [{'id': 9, 'label': 'their-proxy'}]
        self.proxies = [{'id': 1, 'name': 'Their Proxy', 'implementation': 'Socks5', 'tags': [9], 'fields': []}]
        self.calls, self.vpn_works = [], True

    def schema(self):
        return [{'implementation': 'Http', 'configContract': 'HttpSettings', 'tags': [],
                 'fields': [{'name': 'host', 'value': None}, {'name': 'port', 'value': 8080}, {'name': 'username', 'value': ''},
                            {'name': 'password', 'value': ''}]},
                {'implementation': 'FlareSolverr', 'configContract': 'FlareSolverrSettings', 'tags': [], 'fields': []}]

    def passes(self, site):
        if site['name'] == 'Open Site':
            return True
        if site['name'] == 'Down Site':
            return False
        mine = next((p for p in self.proxies if p['name'] == 'Prism VPN'), None)
        return bool(mine and set(mine['tags']) & set(site.get('tags') or []) and self.vpn_works)

    def handler(self):
        prowlarr = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def reply(self, status, body):
                data = json.dumps(body).encode() if body is not None else b''
                self.send_response(status)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def handle_one(self, method):
                parts = urllib.parse.urlsplit(self.path)
                path = parts.path.removeprefix('/api/v1/')
                body = json.loads(self.rfile.read(int(self.headers.get('Content-Length') or 0)) or b'null')
                prowlarr.calls.append((method, path, parts.query, body))
                if self.headers.get('X-Api-Key') != 'prowlarr-key':
                    return self.reply(401, None)
                lists = {'indexer': prowlarr.sites, 'tag': prowlarr.tags, 'indexerproxy': prowlarr.proxies}
                if method == 'GET':
                    found = {'indexerproxy/schema': prowlarr.schema(), 'indexerstatus': [], 'applications': [],
                             **lists}.get(path)
                    return self.reply(200 if found is not None else 404, json.loads(json.dumps(found)))
                if method == 'POST' and path == 'indexer/test':
                    if prowlarr.passes(body):
                        return self.reply(200, None)
                    return self.reply(400, [{'propertyName': 'BaseUrl', 'isWarning': False, 'errorMessage':
                                             'Unable to connect to indexer, check your DNS settings and ensure IPv6 is '
                                             'working or disabled. https://blocked.example/api?apikey=SECRETKEY'}])
                kind, _, id = path.partition('/')
                listed = lists.get(kind)
                if listed is None:
                    return self.reply(404, None)
                if method == 'POST':
                    body['id'] = max([i['id'] for i in listed] or [0]) + 1
                    listed.append(body)
                    return self.reply(201, body)
                if method == 'PUT':
                    at = next(n for n, i in enumerate(listed) if str(i['id']) == id)
                    listed[at] = body
                    return self.reply(202, body)

            def do_GET(self):
                self.handle_one('GET')

            def do_POST(self):
                self.handle_one('POST')

            def do_PUT(self):
                self.handle_one('PUT')

            def log_message(self, *_):
                pass
        return Handler

    def writes(self, since=0):
        return [c for c in self.calls[since:] if c[0] != 'GET' and c[1] != 'indexer/test']


def blocked_network(h):
    """The network's answers for Check a Site: blocked.example cut off by name, as on the new server."""
    h.looked_up = lambda host: ['203.0.113.7']
    h.looked_up_publicly = lambda host: ['203.0.113.7']
    h.on_the_internet = lambda address: address.startswith('203.')
    h.handshake = lambda address, port, name, checked=True: 'dropped' if name.endswith('blocked.example') else 'ok'
    h.first_page = lambda address, port, host, scheme: (200, {'server': 'nginx'}, '<html>A site</html>')


def helper_checks(home):
    prowlarr = Prowlarr()
    fake = serve(prowlarr.handler())
    listening = socket.socket()
    listening.bind(('127.0.0.1', 0))
    listening.listen()
    proxy_port = listening.getsockname()[1]
    status = Path(home, 'vpn-status.json')

    def tunnel(up):
        status.write_text(json.dumps({'updated': time.time(), 'up': up, 'interface': 'utun7' if up else None,
                                      'address': '10.2.0.2', 'port': 0, 'problem': None}))
    tunnel(True)
    settings = {'media': home, 'services': {},
                **{name: {'url': CLOSED, 'key': 'made-up'} for name in ('jellyfin', 'radarr', 'sonarr', 'seerr')},
                'prowlarr': {'url': f'http://127.0.0.1:{fake.server_address[1]}', 'key': 'prowlarr-key'},
                'vpn': {'kind': 'wireguard', 'status': str(status), 'proxy': {'host': '127.0.0.1', 'port': proxy_port}}}
    Path(home, 'settings.json').write_text(json.dumps(settings))
    os.environ['MEDIA_MANAGER_HOME'] = home
    h = load('helper_under_test', ROOT / 'server/helper.py')
    blocked_network(h)

    def refused(call):
        try:
            call()
        except h.Refused as error:
            return str(error)
        return None

    check('A server with the VPN’s proxy says it can send sites through it', 'siteVPN' in h.server_parts())
    check('No site goes through the VPN yet', not any(row['vpn'] for row in h.indexers()))

    found = h.check_site('', 'Blocked Site')
    test = next((s for s in found['steps'] if s['name'] == 'Prowlarr’s test'), {})
    check('Check a Site runs Prowlarr’s own test of a Prowlarr site beside its own checks',
          found['verdict'] == 'name' and test.get('ok') is False and 'Unable to connect' in test.get('words', ''), str(found))
    check('…and says what Prowlarr said without the address, or its key, in it',
          'http' not in test.get('words', '') and 'SECRETKEY' not in json.dumps(found), test.get('words', ''))
    check('…and offers the VPN for a site this network blocks',
          found['vpn'] == {'can': True, 'on': False, 'offer': True, 'site': 'Blocked Site'}
          and 'use the VPN for this site' in found['words'], str(found['vpn']))
    found = h.check_site('blocked.example', '')
    check('A typed address finds the Prowlarr site it belongs to', found['vpn']['site'] == 'Blocked Site', str(found['vpn']))
    found = h.check_site('', 'Open Site')
    check('A site this network reaches whose test passes: no offer, and it says the test passed',
          found['verdict'] == 'ok' and not found['vpn']['offer'] and 'test of Open Site passes' in found['words'], found['words'])
    found = h.check_site('', 'Down Site')
    check('A site this network reaches whose test fails: offered, with what the test said',
          found['verdict'] == 'ok' and found['vpn']['offer'] and 'fails: Unable to connect' in found['words'], found['words'])
    first_page = h.first_page
    h.first_page = lambda *a: (403, {'server': 'cloudflare', 'cf-mitigated': 'challenge'}, 'Just a moment')
    found = h.check_site('', 'Down Site')
    check('Cloudflare’s check: never offered, as a VPN meets it more often', found['verdict'] == 'cloudflare'
          and not found['vpn']['offer'], str(found['vpn']))
    h.first_page = first_page
    found = h.check_site('not-in-prowlarr.blocked.example', '')
    check('A blocked site not in Prowlarr yet: offered, with the tag to add it with',
          found['vpn']['offer'] and found['vpn']['site'] is None and 'tag prism-vpn' in found['words'], found['words'])

    since = len(prowlarr.calls)
    tunnel(False)
    said = refused(lambda: h.site_vpn('Blocked Site', True))
    check('With the VPN down, Use the VPN is refused, changing nothing',
          said and 'VPN is down' in said and not prowlarr.writes(since), said or '')
    tunnel(True)
    port = h.SITE_PROXY['port']
    h.SITE_PROXY['port'] = free_port()
    said = refused(lambda: h.site_vpn('Blocked Site', True))
    check('With its proxy not answering, refused, changing nothing, naming Repair',
          said and 'Repair' in said and not prowlarr.writes(since), said or '')
    h.SITE_PROXY['port'] = port
    said = refused(lambda: h.site_vpn('No Such Site', True))
    check('A site Prowlarr doesn’t have is refused', said == 'Prowlarr has no site named No Such Site.', said or '')

    since = len(prowlarr.calls)
    done = h.site_vpn('Blocked Site', True)
    tag = next((t['id'] for t in prowlarr.tags if t['label'] == 'prism-vpn'), None)
    mine = next((p for p in prowlarr.proxies if p['name'] == 'Prism VPN'), {})
    fields = {f['name']: f['value'] for f in mine.get('fields', [])}
    check('Use the VPN for This Site: done, and it says so', done['on'] and 'through the VPN' in done['words'], done['words'])
    check('…the prism-vpn tag made', tag is not None)
    check('…and Prowlarr’s Http proxy “Prism VPN” at the VPN’s proxy, with that tag',
          mine.get('implementation') == 'Http' and fields == {'host': '127.0.0.1', 'port': port, 'username': '',
                                                              'password': ''} and mine.get('tags') == [tag], str(mine))
    order = [(c[0], c[1]) for c in prowlarr.calls[since:] if c[0] != 'GET']
    tested = next((c for c in prowlarr.calls[since:] if c[1] == 'indexer/test'), (0, 0, 0, {}))
    check('…the site tested with the tag before it’s given it',
          order.index(('POST', 'indexer/test')) < order.index(('PUT', 'indexer/1')) and tag in tested[3].get('tags', []),
          str(order))
    site = prowlarr.sites[0]
    check('…saved without a second test, keeping every other setting',
          site['tags'] == [tag] and site['fields'][1] == {'name': 'apiKey', 'value': '********'}
          and any(c[1] == 'indexer/1' and 'forceSave=true' in c[2] for c in prowlarr.calls[since:]), str(site))
    check('Only that site goes through the VPN', [r['name'] for r in h.indexers() if r['vpn']] == ['Blocked Site'])
    since = len(prowlarr.calls)
    h.site_vpn('Blocked Site', True)
    check('Doing it again changes nothing', not prowlarr.writes(since), str(prowlarr.writes(since)))

    found = h.check_site('', 'Blocked Site')
    step = next((s for s in found['steps'] if s['name'] == 'Prowlarr’s test, through the VPN'), {})
    check('Check a Site then says Prowlarr reaches the blocked site through the VPN',
          found['verdict'] == 'vpn' and step.get('ok') and found['vpn']['on'] and not found['vpn']['offer']
          and 'through the VPN' in found['words'], found['words'])
    prowlarr.vpn_works = False
    found = h.check_site('', 'Blocked Site')
    check('…and when even that fails, says so', found['verdict'] == 'vpn-failing' and 'even through the VPN' in found['words'],
          found['words'])
    prowlarr.vpn_works = True

    since = len(prowlarr.calls)
    said = refused(lambda: h.site_vpn('Down Site', True))
    check('A site whose test fails through the VPN too stays as it was, with what the test said',
          said and 'stays as it was' in said and 'Unable to connect' in said and 'http' not in said
          and not [c for c in prowlarr.writes(since) if c[1] == 'indexer/4'] and prowlarr.sites[3]['tags'] == [], said or '')
    said = refused(lambda: h.site_vpn('Proxied Site', True))
    check('A site that goes through another proxy is refused: Prowlarr uses only one',
          said and 'Their Proxy' in said and prowlarr.sites[2]['tags'] == [9], said or '')

    lacks = lambda: [row for row in h.missing() if row['id'] == 'site-vpn']
    check('What’s Missing is quiet while the proxy answers', lacks() == [])
    h.SITE_PROXY['port'] = free_port()
    row = (lacks() or [{}])[0]
    check('…and names the site when the proxy stops answering, with Repair',
          row.get('fix') == 'repair' and 'Blocked Site goes through the VPN' in row.get('words', ''), str(row))
    h.SITE_PROXY['port'] = port

    prowlarr.proxies[:] = [p for p in prowlarr.proxies if p['name'] != 'Prism VPN']
    h.mend_site_proxy()
    mine = next((p for p in prowlarr.proxies if p['name'] == 'Prism VPN'), {})
    check('The warm run puts back “Prism VPN” deleted in Prowlarr while a site has its tag', mine.get('tags') == [tag])
    for f in mine['fields']:
        if f['name'] == 'port':
            f['value'] = 1
    h.mend_site_proxy()
    mine = next((p for p in prowlarr.proxies if p['name'] == 'Prism VPN'), {})
    check('…and its port, changed by hand', {f['name']: f['value'] for f in mine['fields']}['port'] == port)

    shown = next(row['name'] for row in h.indexers() if row['name'].startswith('Piped'))
    found = h.check_site('', shown)
    check('A site whose name the apps get made safe is found by that name', found['vpn']['site'] == shown
          and not found['vpn']['on'], f'{shown!r} {found["vpn"]}')
    found = h.check_site('piped.example', '')
    done = h.site_vpn(found['vpn']['site'], True)
    check('…and Use the VPN for This Site works with the name Check a Site gives',
          done['on'] and tag in prowlarr.sites[4]['tags'], str(prowlarr.sites[4]))
    h.site_vpn(shown, False)
    check('…as does Stop Using the VPN', tag not in prowlarr.sites[4]['tags'], str(prowlarr.sites[4]))

    since = len(prowlarr.calls)
    done = h.site_vpn('Blocked Site', False)
    check('Stop Using the VPN takes the tag off, and leaves the proxy',
          not done['on'] and prowlarr.sites[0]['tags'] == [] and any(p['name'] == 'Prism VPN' for p in prowlarr.proxies),
          done['words'])
    check('…and no site goes through the VPN', not any(row['vpn'] for row in h.indexers()))
    done = h.site_vpn('', True)
    check('With no site named, it says to add the site with the tag', 'tag prism-vpn' in done['words'], done['words'])

    raw = lambda fields: json.dumps({'action': 'siteVPN', **fields})
    said = refused(lambda: h.answer(raw({'indexer': 'Blocked Site', 'on': 'yes'})))
    check('A request whose “on” isn’t true or false is refused', said and 'not allowed' in said, said or '')
    said = refused(lambda: h.answer(raw({'indexer': 'x' * 81, 'on': True})))
    check('…and one with too long a name', said and 'not allowed' in said, said or '')

    h.site_vpn('Blocked Site', True)
    h.SITE_PROXY = None
    found = h.check_site('', 'Blocked Site')
    check('A site still on the VPN after the server lost its proxy: Check a Site says so, and keeps Stop',
          found['verdict'] == 'vpn-failing' and found['vpn']['can'] and found['vpn']['on'] and 'no proxy' in found['words'],
          f'{found["vpn"]} {found["words"]}')
    row = next((row for row in h.missing() if row['id'] == 'site-vpn'), {})
    check('…What’s Missing names it, with Repair', row.get('fix') == 'repair' and 'Blocked Site' in row.get('words', ''),
          str(row))
    done = h.site_vpn('Blocked Site', False)
    check('…and Stop Using the VPN still takes it off', not done['on'] and prowlarr.sites[0]['tags'] == [], done['words'])
    check('…after which What’s Missing is quiet', not [row for row in h.missing() if row['id'] == 'site-vpn'])
    said = refused(lambda: h.site_vpn('Blocked Site', True))
    check('A server without the proxy is told Repair adds it', said and 'Repair' in said, said or '')
    found = h.check_site('', 'Blocked Site')
    check('…and Check a Site offers nothing, but says what Repair adds',
          not found['vpn']['can'] and not found['vpn']['offer'] and 'Repair' in found['words'], found['words'])
    check('…and doesn’t say it can send sites through the VPN', 'siteVPN' not in h.server_parts())
    h.SITE_PROXY = {'host': 'gluetun', 'port': 8888}
    check('Where Prowlarr reaches the proxy by a name the helper can’t, its answer isn’t taken as down',
          h.proxy_answers() is None)
    fake.shutdown()
    listening.close()


def setup_checks(home):
    """Linux setup again on a server where another program holds the port Gluetun's proxy is published on."""
    os.environ['HOME'] = home
    setup = load('setup_under_test', ROOT / 'server/setup.py')

    class Stopped(Exception):
        pass

    def stop(words):
        raise Stopped(words)
    holding, published = set(), {'out': ''}
    setup.stop, setup.answering = stop, lambda port: port in holding
    setup.output = lambda *command: ('gluetun\tmedia-server' if command[:2] == ('docker', 'ps')
                                     else published['out'] if command[:2] == ('docker', 'port') else '')
    setup.PROJECT = 'media-server'

    def said():
        try:
            setup.docker_checks(True, setup.ALL_NEEDED)
        except Stopped as words:
            return str(words)
        return None
    check('Setup goes ahead with port 8888 free', said() is None)
    holding.add(8888)
    words = said()
    check('…stops, before changing anything, when another program holds it', words and '8888' in words, words or '')
    published['out'] = '127.0.0.1:8888'
    check('…and goes ahead when it’s Gluetun’s own', said() is None)


def main():
    home = tempfile.mkdtemp(prefix='site-vpn-')
    try:
        proxy_checks(home)
        helper_checks(home)
        setup_checks(home)
    finally:
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/site-vpn.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/site-vpn.json')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
