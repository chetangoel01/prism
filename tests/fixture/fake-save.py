#!/usr/bin/env python3
"""A stand-in helper for tests/resume.py: a download's reply line, then FAKE_SIZE bytes, the same each time, FAKE_SLOW
seconds a megabyte. FAKE_DIFFER=1 makes the bytes after 3 MB differ, as another making of a file might. id "refuse" is
refused. Each start is a line in FAKE_LOG."""
import json, os, sys, time, hashlib, signal
signal.signal(signal.SIGTERM, lambda *_: os._exit(1))
req = json.loads(sys.stdin.buffer.read() or b'{}')
if req.get('action') == 'ping':
    print(json.dumps({'ok': True, 'data': {}})); sys.exit()
if req.get('id') == 'refuse':
    print(json.dumps({'ok': False, 'message': 'No such title.'})); sys.exit()
size = int(os.environ.get('FAKE_SIZE', 8 << 20)); slow = float(os.environ.get('FAKE_SLOW', '0.05'))
with open(os.environ.get('FAKE_LOG', '/tmp/fake-log'), 'a') as log:
    log.write(f'start {os.getpid()}\n')
print(json.dumps({'ok': True, 'data': {'what': 'movie', 'id': str(req.get('id')), 'size': size}}), flush=True)
out = sys.stdout.buffer
def block(i):
    seed = b'differ' if os.environ.get('FAKE_DIFFER') and i >= 3 else b'same'
    return hashlib.sha256(seed + str(i).encode()).digest() * (1 << 15)   # 1 MB
sent = 0; i = 0
while sent < size:
    b = block(i)[:size - sent]
    out.write(b); out.flush(); sent += len(b); i += 1
    time.sleep(slow)
