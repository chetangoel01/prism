#!/usr/bin/env python3
"""A folder served over HTTP, as the stand-in's media servers send their files: with byte ranges (Range: bytes=a-b),
as Audiobookshelf and Jellyfin answer them. A player seeks within a file it plays as it is, such as a TV's audiobook,
by asking for the part from there; Python's own http.server sends the whole file instead, so a TV skipping on in a book
started it over, and Apple TV's player won't play a file whose server can't send part of it.

    tests/fixture/files.py PORT FOLDER     on 127.0.0.1, until stopped
"""
import functools
import http.server
import os
import re
import sys


class Files(http.server.SimpleHTTPRequestHandler):
    def send_head(self):
        self.part = None
        found = re.fullmatch(r'bytes=(\d{1,15})-(\d{0,15})', self.headers.get('Range', '').strip())
        path = self.translate_path(self.path)
        if not found or not os.path.isfile(path):
            return super().send_head()
        size = os.path.getsize(path)
        start = int(found[1])
        end = min(int(found[2]) if found[2] else size - 1, size - 1)
        if start >= size or end < start:
            self.send_response(416)
            self.send_header('Content-Range', f'bytes */{size}')
            self.send_header('Content-Length', '0')
            self.end_headers()
            return None
        file = open(path, 'rb')
        file.seek(start)
        self.part = end - start + 1
        self.send_response(206)
        self.send_header('Content-Type', self.guess_type(path))
        self.send_header('Content-Range', f'bytes {start}-{end}/{size}')
        self.send_header('Content-Length', str(self.part))
        self.end_headers()
        return file

    def end_headers(self):
        self.send_header('Accept-Ranges', 'bytes')
        super().end_headers()

    def copyfile(self, source, outputfile):
        left = getattr(self, 'part', None)
        if left is None:
            return super().copyfile(source, outputfile)
        while left > 0:
            chunk = source.read(min(left, 1 << 16))
            if not chunk:
                break
            outputfile.write(chunk)
            left -= len(chunk)

    def log_message(self, format, *args):
        pass


if __name__ == '__main__':
    port, folder = int(sys.argv[1]), sys.argv[2]
    http.server.ThreadingHTTPServer(('127.0.0.1', port), functools.partial(Files, directory=folder)).serve_forever()
