#!/usr/bin/python3
"""Search sites through the VPN, on a server without Docker: an HTTP proxy on this Mac only, for the Prowlarr sites
the server's own network blocks. A LaunchAgent runs it as the person, on Apple's Python in isolated mode:

    /usr/bin/python3 -I vpn-proxy.py STATUS PORT

STATUS is the status file of the VPN's daemon (server/vpn.py lists its fields), and PORT the one it listens on, at
127.0.0.1 only. Prowlarr sends a site there when the site has the tag of the proxy setup adds (Prism's "Use the VPN for
This Site"); every other site, and everything else on the Mac, stays on the Mac's own connection.

Nothing it sends can leave any other way than the tunnel. Each connection, and each name lookup, is made from a socket
bound to the tunnel's utun by name (IP_BOUND_IF), as qBittorrent's are, and to the tunnel's own address, so a socket
whose utun has gone fails rather than leaving through the Mac's own connection. Names are looked up with the VPN's own
DNS, through the tunnel, never the Mac's: a network that blocks a site by name usually does it in its DNS. While the
daemon doesn't say the tunnel is up, in a status under 30 seconds old, it answers 503 and connects nowhere. It takes only
CONNECT, or a request for an http:// address, as a proxy is sent, and only to addresses on the internet, so a web page
the server's browser shows can't use it, and nothing on the VPN's own network can be reached through it. It knows the
tunnel only from the status file, which anyone can read, and needs no password: it runs as the person, and installs
with setup's other services. Written for Python 3.9, Apple's.
"""
import ipaddress
import json
from pathlib import Path
import random
import re
import select
import socket
import socketserver
import struct
import sys
import threading
import time
import urllib.parse

IP_BOUND_IF = 25     # From macOS's <netinet/in.h>; Python doesn't name it.
DNS_PORT = 53
FRESH = 30     # Seconds a status counts for: the daemon writes one every 5.
MOST = 64     # Connections at once; Prowlarr makes a few.
HEAD = 16384     # The longest request head taken.
WAIT = 10     # Seconds to connect, and for the request's head.
IDLE = 300     # Seconds a relayed connection may be silent each way.
LONGEST_KEPT = 300     # Seconds a name's addresses are kept, at most.
A_HOST = re.compile(r'(?=.{1,253}$)([A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}')
# Hop-by-hop headers, and the proxy's own: the site gets none of them.
DROPPED = {b'proxy-connection', b'proxy-authorization', b'connection', b'keep-alive', b'te', b'trailer', b'upgrade'}


class Refusal(Exception):
    def __init__(self, status, words):
        super().__init__(words)
        self.status, self.words = status, words


def log(text):
    print(time.strftime('%Y-%m-%d %H:%M:%S'), text, file=sys.stderr, flush=True)


def tunnel(path):
    """The tunnel as its daemon last said, while that says it's up and is fresh: its utun, address and DNS. Its DNS is
    the one in the VPN's config, or with none named there, the provider's gateway, the first address of the tunnel's
    /24, as Proton's is."""
    try:
        status = json.loads(Path(path).read_text())
        up = status.get('up') is True and time.time() - float(status.get('updated') or 0) < FRESH
        utun, address = str(status.get('interface') or ''), str(status.get('address') or '')
        ipaddress.IPv4Address(address)
    except (OSError, ValueError, TypeError, AttributeError):
        return None
    if not (up and utun.startswith('utun')):
        return None
    dns = str(status.get('dns') or '')
    try:
        ipaddress.IPv4Address(dns)
    except ValueError:
        dns = address.rsplit('.', 1)[0] + '.1'
    return utun, address, dns


def bound(inside, kind):
    """A socket that can only leave through the tunnel: bound to its utun by name, and to its address. Raises when the
    utun or the address has gone."""
    utun, address, _ = inside
    sock = socket.socket(socket.AF_INET, kind)
    try:
        sock.setsockopt(socket.IPPROTO_IP, IP_BOUND_IF, socket.if_nametoindex(utun))
        sock.bind((address, 0))
    except OSError:
        sock.close()
        raise
    return sock


# Name lookups, with the VPN's DNS through the tunnel

kept, keeping = {}, threading.Lock()


def name_of(reply, at):
    """A name in a DNS reply from offset at, following compression, and the offset after it."""
    labels, after, jumps = [], None, 0
    while True:
        length = reply[at]
        if length & 0xC0 == 0xC0:
            if jumps > 20:
                raise ValueError('a loop')
            after = after or at + 2
            at, jumps = ((length & 0x3F) << 8) | reply[at + 1], jumps + 1
        elif length:
            labels.append(reply[at + 1:at + 1 + length].decode('ascii', 'replace'))
            at += 1 + length
        else:
            return '.'.join(labels).lower(), after or at + 1


def addresses(reply, ident):
    """The IPv4 addresses in a reply's answers, the shortest time to keep them, and whether the name doesn't exist."""
    got, flags, questions, answers = struct.unpack('!HHHH', reply[:8])
    if got != ident or not flags & 0x8000:
        raise ValueError('not the answer')
    if flags & 0xF == 3:
        return [], 60, True
    at = 12
    for _ in range(questions):
        at = name_of(reply, at)[1] + 4
    found, ttl = [], LONGEST_KEPT
    for _ in range(answers):     # A CNAME's chain comes with its last name's addresses.
        at = name_of(reply, at)[1]
        kind, _, seconds, length = struct.unpack('!HHIH', reply[at:at + 10])
        at += 10
        if kind == 1 and length == 4:
            found.append(socket.inet_ntoa(reply[at:at + 4]))
            ttl = min(ttl, seconds)
        at += length
    return found, max(ttl, 30), False


def look_up(host, inside):
    """A name's IPv4 addresses, asked of the VPN's DNS over UDP from a socket bound to the tunnel."""
    with keeping:
        hit = kept.get(host)
        if hit and hit[1] > time.time():
            return hit[0]
    ident = random.getrandbits(16)
    question = b''.join(bytes([len(label)]) + label.encode('ascii') for label in host.split('.')) + b'\0'
    packet = struct.pack('!HHHHHH', ident, 0x0100, 1, 0, 0, 0) + question + struct.pack('!HH', 1, 1)
    try:
        with bound(inside, socket.SOCK_DGRAM) as udp:
            for wait in (1, 2, 3):
                udp.sendto(packet, (inside[2], DNS_PORT))
                udp.settimeout(wait)
                try:
                    while True:
                        reply, source = udp.recvfrom(4096)
                        if source[0] == inside[2]:
                            try:
                                found, ttl, missing = addresses(reply, ident)
                                break
                            except (ValueError, IndexError, struct.error):
                                continue
                    break
                except socket.timeout:
                    continue
            else:
                raise Refusal(504, 'The VPN’s DNS didn’t answer.')
    except OSError:
        raise Refusal(503, 'The VPN is down, so nothing goes through it.') from None
    if missing or not found:
        raise Refusal(502, f'The VPN’s DNS finds no address for {host}.')
    with keeping:
        if len(kept) > 500:
            kept.clear()
        kept[host] = (found, time.time() + ttl)
    return found


def allowed(address):
    """Only addresses on the internet: nothing on the VPN's own network, or this Mac's."""
    return ipaddress.ip_address(address).is_global


def connect(host, port, status):
    """A connection to the site through the tunnel, or a Refusal that says why not."""
    inside = tunnel(status)
    if not inside:
        raise Refusal(503, 'The VPN is down, so nothing goes through it.')
    try:
        literal = ipaddress.ip_address(host.strip('[]'))
    except ValueError:
        literal = None
    if literal is not None:
        if literal.version != 4:
            raise Refusal(502, 'The VPN carries IPv4 only.')
        found = [str(literal)]
    elif A_HOST.fullmatch(host):
        found = look_up(host.lower().rstrip('.'), inside)
    else:
        raise Refusal(400, 'That isn’t a site’s address.')
    found = [a for a in found if allowed(a)]
    if not found:
        raise Refusal(403, 'Only addresses on the internet go through the VPN.')
    for address in found[:3]:
        try:
            sock = bound(inside, socket.SOCK_STREAM)
        except OSError:
            raise Refusal(503, 'The VPN is down, so nothing goes through it.') from None
        sock.settimeout(WAIT)
        try:
            sock.connect((address, port))
            return sock
        except OSError:
            sock.close()
    raise Refusal(502, f'{host} doesn’t answer through the VPN.')


def relay(one, other):
    """Bytes both ways until both ends have finished, or neither says anything for IDLE seconds."""
    for sock in (one, other):
        sock.settimeout(None)
    peers, open_ = {one: other, other: one}, {one, other}
    while open_:
        ready, _, _ = select.select(list(open_), [], [], IDLE)
        if not ready:
            return
        for sock in ready:
            try:
                data = sock.recv(65536)
            except OSError:
                return
            if not data:
                open_.discard(sock)
                try:
                    peers[sock].shutdown(socket.SHUT_WR)
                except OSError:
                    return
                continue
            try:
                peers[sock].sendall(data)
            except OSError:
                return


def head_of(client):
    """The request's head, and anything sent after it."""
    data = b''
    while b'\r\n\r\n' not in data:
        if len(data) > HEAD:
            raise Refusal(431, 'The request’s head is too long.')
        more = client.recv(4096)
        if not more:
            return None, b''
        data += more
    head, _, rest = data.partition(b'\r\n\r\n')
    return head, rest


def target(text, default):
    """A host and port from "host:port" or "[v6]:port"."""
    parts = urllib.parse.urlsplit('//' + text)
    try:
        port = parts.port or default
    except ValueError:
        raise Refusal(400, 'That port isn’t a number.') from None
    if not parts.hostname or not 0 < port < 65536:
        raise Refusal(400, 'That isn’t a site’s address.')
    return parts.hostname, port


class Proxy(socketserver.ThreadingTCPServer):
    daemon_threads = allow_reuse_address = True
    request_queue_size = 64

    def __init__(self, port, status):
        self.status, self.room = status, threading.BoundedSemaphore(MOST)
        super().__init__(('127.0.0.1', port), Handler)


class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        client = self.request
        if not self.server.room.acquire(blocking=False):
            return self.answer(503, 'Too many connections at once.')
        upstream = None
        try:
            client.settimeout(WAIT)
            head, rest = head_of(client)
            if head is None:
                return
            line, *headers = head.split(b'\r\n')
            try:
                method, wanted, version = line.decode('ascii').split(' ')
            except (UnicodeDecodeError, ValueError):
                raise Refusal(400, 'That isn’t a request.') from None
            if method == 'CONNECT':
                upstream = connect(*target(wanted, 443), self.server.status)
                client.sendall(b'HTTP/1.1 200 Connection established\r\n\r\n')
            elif wanted.lower().startswith('http://'):
                parts = urllib.parse.urlsplit(wanted)
                host, port = target(parts.netloc.rpartition('@')[2], 80)
                upstream = connect(host, port, self.server.status)
                path = urllib.parse.urlunsplit(('', '', parts.path or '/', parts.query, ''))
                kept_headers = [h for h in headers if h.split(b':', 1)[0].strip().lower() not in DROPPED]
                rest = b'\r\n'.join([f'{method} {path} {version}'.encode('ascii'), *kept_headers,
                                     b'Connection: close', b'', b'']) + rest
            else:
                raise Refusal(400, 'This proxy takes CONNECT, or a request for an http:// address.')
            if rest:
                upstream.sendall(rest)
            relay(client, upstream)
        except Refusal as refusal:
            self.answer(refusal.status, refusal.words)
        except OSError:
            pass
        finally:
            if upstream:
                upstream.close()
            self.server.room.release()

    def answer(self, status, words):
        body = (words + '\n').encode()
        reasons = {400: 'Bad Request', 403: 'Forbidden', 431: 'Request Header Fields Too Large', 502: 'Bad Gateway',
                   503: 'Service Unavailable', 504: 'Gateway Timeout'}
        try:
            self.request.sendall(f'HTTP/1.1 {status} {reasons.get(status, "Error")}\r\nContent-Type: text/plain; '
                                 f'charset=utf-8\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n'.encode()
                                 + body)
        except OSError:
            pass


def main():
    status, port = sys.argv[1], int(sys.argv[2])
    with Proxy(port, status) as proxy:
        log(f'Listening on 127.0.0.1:{port}.')
        proxy.serve_forever()


if __name__ == '__main__':
    main()
