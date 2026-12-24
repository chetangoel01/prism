#!/usr/bin/env python3
"""Downloads that go on from where they were cut off: the front door's /save from server/, on a spare port, run by a
made-up helper (tests/fixture/fake-save.py) in a temporary home folder, so nothing real changes and it runs anywhere
with Python 3. It asks for a download, drops it part way and asks for the rest with Range and If-Range; kills the
spooler and its helper (as a server restart would) and asks again; restarts the front door mid-download; checks a
refusal, DELETE, another title from the same device, a new making that differs, and that a front door killed mid-way
leaves the device inside a chunk, never between two (which Apple's downloads would take as the end of the file).
"""
import base64
import hashlib
import http.client
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
FD = str(ROOT / 'server/frontdoor.py')
FAKE = str(ROOT / 'tests/fixture/fake-save.py')
PORT = int(os.environ.get('RESUME_TEST_PORT', '4393'))
results = []


def expected(size, differ=False):
    """What fake-save.py sends."""
    out, i = bytearray(), 0
    while len(out) < size:
        seed = b'differ' if differ and i >= 3 else b'same'
        out += hashlib.sha256(seed + str(i).encode()).digest() * (1 << 15)
        i += 1
    return bytes(out[:size])


def check(name, ok, detail=''):
    results.append(ok)
    print(('PASS ' if ok else 'FAIL ') + name + (f' ({detail})' if detail else ''), flush=True)


def start_door(home, **env):
    e = dict(os.environ, MEDIA_MANAGER_HOME=home, FAKE_LOG=home + '/fake.log', **env)
    p = subprocess.Popen([sys.executable, FD, '--stand-in', FAKE, '--port', str(PORT)], env=e, stderr=open(home + '/door.log', 'ab'))
    for _ in range(100):
        try:
            c = http.client.HTTPConnection('127.0.0.1', PORT, timeout=2); c.request('GET', '/nothing'); c.getresponse().read(); break
        except OSError: time.sleep(0.05)
    return p

def url(id='603'):
    r = json.dumps({'action': 'download', 'what': 'movie', 'id': id, 'device': 'Test', 'language': '', 'plays': [], 'height': 0})
    return '/save?request=' + base64.urlsafe_b64encode(r.encode()).decode().rstrip('=')

def get(path, upto=None, headers=None, method='GET'):
    """(status, headers, body) reading at most `upto` bytes of the body, then dropping the connection."""
    c = http.client.HTTPConnection('127.0.0.1', PORT, timeout=60)
    c.request(method, path, headers=headers or {})
    r = c.getresponse()
    body = bytearray()
    try:
        while upto is None or len(body) < upto:
            chunk = r.read(65536 if upto is None else min(65536, upto - len(body)))
            if not chunk: break
            body += chunk
    except http.client.IncompleteRead as e:
        body += e.partial
    hs = dict(r.getheaders())
    c.sock.close() if c.sock else None
    c.close()
    return r.status, hs, bytes(body)



def cut_inside_a_chunk(home):
    """The front door killed mid-download: the device's stream ends inside a chunk."""
    door = start_door(home, FAKE_SIZE=str(64 << 20), FAKE_SLOW='0.2')
    request = json.dumps({'action': 'download', 'what': 'movie', 'id': '700', 'device': 'Test', 'language': '', 'plays': [], 'height': 0})
    path = '/save?request=' + base64.urlsafe_b64encode(request.encode()).decode().rstrip('=')
    with socket.create_connection(('127.0.0.1', PORT)) as s:
        s.sendall(f'GET {path} HTTP/1.1\r\nHost: test\r\n\r\n'.encode())
        data = b''
        while len(data) < (3 << 20):
            data += s.recv(1 << 20)
        door.send_signal(signal.SIGKILL)
        door.wait()
        while chunk := s.recv(1 << 20):
            data += chunk
    body = data.split(b'\r\n\r\n', 1)[1]
    at, state = 0, 'between two chunks'
    while True:
        end = body.find(b'\r\n', at)
        if end < 0:
            state = 'inside a chunk header' if at < len(body) else state
            break
        size = int(body[at:end], 16)
        if size == 0:
            state = 'finished'
            break
        at = end + 2
        if at + size > len(body):
            state = 'inside a chunk'
            break
        at += size
        if body[at:at + 2] != b'\r\n':
            state = 'inside a chunk' if at == len(body) else 'not chunked right'
            break
        at += 2
    check('a front door killed mid-way leaves the device inside a chunk', state in ('inside a chunk', 'inside a chunk header'), state)
    for save in Path(home, 'saves').iterdir():     # Its spooler carries on: stopped here.
        Save_stop(save)


def Save_stop(folder):
    try:
        os.killpg(os.getpgid(int((folder / 'spooler.pid').read_text())), signal.SIGKILL)
    except (OSError, ValueError):
        pass


home = tempfile.mkdtemp(prefix='resume-test-')
size = 8 << 20
door = start_door(home, FAKE_SIZE=str(size), FAKE_SLOW='0.1')
try:
    want = expected(size)
    s, h, b = get(url(), upto=3 << 20)
    check('first ask: 200 with an ETag and Accept-Ranges', s == 200 and h.get('ETag', '').startswith('"') and h.get('Accept-Ranges') == 'bytes', f'{s} {h.get("ETag")}')
    check('first bytes are the file', b == want[:len(b)], f'{len(b)} bytes')
    tag = h['ETag']
    time.sleep(0.5)
    s2, h2, b2 = get(url(), headers={'Range': f'bytes={len(b)}-', 'If-Range': tag})
    check('asked again from where it stopped: 206 from there', s2 == 206 and h2.get('Content-Range', '').startswith(f'bytes {len(b)}-'), f'{s2} {h2.get("Content-Range")}')
    check('the rest joins up into the whole file', b + b2 == want, f'{len(b) + len(b2)} of {size}')
    logs = Path(home, 'fake.log').read_text().split()
    check('the helper ran once for both', logs.count('start') == 1, str(logs.count('start')))
    s3, h3, b3 = get(url(), headers={'Range': 'bytes=100-', 'If-Range': '"other"'})
    check('another tag gets the whole file (200)', s3 == 200 and b3 == want, f'{s3} {len(b3)}')
    s4, h4, b4 = get(url(), headers={'Range': f'bytes={size - 10}-', 'If-Range': tag})
    check('a whole one answers with its length', s4 == 206 and h4.get('Content-Length') == '10' and b4 == want[-10:], f'{s4} {h4.get("Content-Length")} {h4.get("Content-Range")}')
    # 662: a Mac that has every byte but missed the last chunk asks from the end, and is done with nothing more sent.
    s5, h5, b5 = get(url(), headers={'Range': f'bytes={size}-', 'If-Range': tag})
    check('asked from exactly its end: 206 and no bytes, not the whole file again', s5 == 206 and h5.get('Content-Length') == '0' and b5 == b'', f'{s5} {h5.get("Content-Length")} {len(b5)} bytes')
    # Spooler killed part way: started again, checked against what's kept, goes on.
    s, h, b = get(url('604'), upto=1 << 20)
    tag = h['ETag']
    name = next(p for p in Path(home, 'saves').iterdir() if json.loads((p / 'request.json').read_text())['request'].find('604') > 0)
    check('another title from the same device: the first one goes', len(list(Path(home, 'saves').iterdir())) == 1)
    pid = int((name / 'spooler.pid').read_text())
    time.sleep(0.6)
    os.killpg(os.getpgid(pid), signal.SIGKILL)     # the spooler and its helper, as a restart of the server would
    time.sleep(0.3)
    kept = (name / 'file').stat().st_size
    s, h, b2 = get(url('604'), headers={'Range': f'bytes={len(b)}-', 'If-Range': tag})
    check('after its maker died, asked again: 206, same tag', s == 206 and h.get('ETag') == tag, f'{s} kept {kept}')
    check('...and whole once made again', b + b2 == want, f'{len(b) + len(b2)}')
    check('...made twice in all', Path(home, 'fake.log').read_text().count('start') == 3)
    # The front door restarted while a device read: the maker carries on.
    s, h, b = get(url('605'), upto=1 << 20)
    tag = h['ETag']
    door.terminate(); door.wait()
    door = start_door(home, FAKE_SIZE=str(size), FAKE_SLOW='0.1')
    s, h, b2 = get(url('605'), headers={'Range': f'bytes={len(b)}-', 'If-Range': tag})
    check('front door restarted: 206 and whole', s == 206 and b + b2 == want, f'{s} {len(b) + len(b2)}')
    check('...its maker carried on (made once)', Path(home, 'fake.log').read_text().count('start') == 4)
    # DELETE removes it.
    s, h, b = get(url('605'), method='DELETE')
    check('DELETE: gone', s == 200 and not any(Path(home, 'saves').iterdir()), f'{s} {b[:60]}')
    # Refused: 409 with the reply, and nothing kept.
    s, h, b = get(url('refuse'))
    check('a refusal is a 409 with its message, nothing kept', s == 409 and b'No such title' in b and not any(Path(home, 'saves').iterdir()), f'{s} {b[:80]}')
    # Made again and different: a new tag, device starts again.
    door.terminate(); door.wait()
    door = start_door(home, FAKE_SIZE=str(size), FAKE_SLOW='0.1')
    s, h, b = get(url('606'), upto=4 << 20)
    tag = h['ETag']
    name = next(Path(home, 'saves').iterdir())
    pid = int((name / 'spooler.pid').read_text())
    os.killpg(os.getpgid(pid), signal.SIGKILL)
    door.terminate(); door.wait()
    door = start_door(home, FAKE_SIZE=str(size), FAKE_SLOW='0.02', FAKE_DIFFER='1')
    s, h, b2 = get(url('606'), headers={'Range': f'bytes={len(b)}-', 'If-Range': tag})
    check('made again differently: the device is cut off (no last chunk) or starts again', (s == 200 and b2 == expected(size, True)) or (s == 206 and b + b2 != want and len(b + b2) < size), f'{s} {len(b2)}')
    s, h, b3 = get(url('606'), headers={'Range': f'bytes={len(b)}-', 'If-Range': tag})
    check('...asked again with the old tag: 200 with the new file', s == 200 and b3 == expected(size, True) and h['ETag'] != tag, f'{s} {len(b3)}')
finally:
    door.terminate(); door.wait()
    time.sleep(0.3)
    for save in Path(home, 'saves').iterdir() if Path(home, 'saves').is_dir() else []:
        Save_stop(save)
    cut_inside_a_chunk(home)
    shutil.rmtree(home, ignore_errors=True)
print(f'{sum(results)}/{len(results)} passed')
sys.exit(0 if all(results) else 1)
