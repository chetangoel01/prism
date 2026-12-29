#!/usr/bin/env python3
"""What a server still lacks for requests to find and download anything, checked on server/helper.py with every service
made up, changing nothing real:

    tests/missing.py

Setup ends with what's still yours to do, and after that nothing said it again. `services` now has `missing`: a row for
each thing that stops requests, with the button that puts it right (`fix`). This loads the helper from this checkout
with a temporary state folder (MEDIA_MANAGER_HOME) holding a made-up settings.json, and swaps Prowlarr's, Radarr's,
Sonarr's and the VPN's answers for fakes. Runs anywhere Python 3 does, in a second. Each check is printed with PASS or
FAIL, and all of them are saved in results/missing.json; it exits 1 if any fails.

What is checked:
- Nothing missing on a server with search sites everywhere, a download client and a forwarded port.
- No search site in Prowlarr; one Radarr doesn't have (it turned it down), named; a movie-only site Sonarr was never
  meant to have; a site outside an app's tags; a site Radarr has under another name, by its address.
- A site Radarr turned down because its newest uploads (a search with nothing typed, in Radarr's categories) had no
  movies: left out, as Sync Again can't mend it, unless Radarr then has no site at all; that search asked once a day
  per site, and a site whose search fails or finds some still offers Sync Again.
- Prowlarr not linked to Radarr; Radarr or Sonarr without a download client.
- No VPN: downloads are off, and nothing else about downloads is said. A WireGuard tunnel up without a forwarded port,
  and down (unknown, so nothing said); Gluetun without one.
- A server with a selector: only Prowlarr's own sites count. A part that doesn't answer is left out, not missing.
- Sync Again asks Prowlarr to send its sites, waits for it, and answers with services.
"""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
RESULTS = []
CLOSED = 'http://127.0.0.1:9'
MOVIES, TV = [{'id': 2000, 'subCategories': [{'id': 2040}]}], [{'id': 5000, 'subCategories': [{'id': 5040}]}]


def check(name, ok, detail=''):
    RESULTS.append({'check': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS ' if ok else 'FAIL ') + name + (f'  ({detail})' if detail else ''), flush=True)


def load(home):
    settings = {'media': home, 'services': {},
                **{name: {'url': CLOSED, 'key': 'made-up'} for name in ('jellyfin', 'radarr', 'sonarr', 'prowlarr', 'seerr')},
                'vpn': {'kind': 'wireguard', 'status': str(Path(home, 'vpn.json'))}}
    Path(home, 'settings.json').write_text(json.dumps(settings))
    os.environ['MEDIA_MANAGER_HOME'] = home
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('helper_under_test', ROOT / 'server/helper.py')
    helper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helper)
    return helper


def site(id, name, categories, **more):
    return {'id': id, 'name': name, 'enable': True, 'capabilities': {'categories': categories}, 'tags': [], **more}


def sent(id, name):
    """A site as Prowlarr puts it in Radarr or Sonarr."""
    return {'id': 100 + id, 'name': f'{name} (Prowlarr)',
            'fields': [{'name': 'baseUrl', 'value': f'http://127.0.0.1:9696/{id}/'}, {'name': 'apiKey', 'value': 'x'}]}


def link(name, categories, **more):
    return {'implementation': name, 'syncLevel': 'fullSync', 'tags': [],
            'fields': [{'name': 'syncCategories', 'value': categories}], **more}


class Fake:
    """Prowlarr's, Radarr's and Sonarr's answers, by path."""
    def __init__(self):
        self.sites = [site(1, 'Movie Site', MOVIES), site(2, 'Every Site', MOVIES + TV), site(3, 'Show Site', TV)]
        self.links = [link('Radarr', [2000, 2040]), link('Sonarr', [5000, 5040])]
        self.has = {'radarr': [sent(1, 'Movie Site'), sent(2, 'Every Site')],
                    'sonarr': [sent(2, 'Every Site'), sent(3, 'Show Site')]}
        self.clients = {'radarr': [{'enable': True}], 'sonarr': [{'enable': True}]}
        self.down = set()

    def prowlarr(self, path):
        if 'prowlarr' in self.down:
            raise OSError('not answering')
        return {'indexer': self.sites, 'applications': self.links}[path]

    def arr(self, app, path, timeout=5):
        if app in self.down:
            raise OSError('not answering')
        return {'indexer': self.has[app], 'downloadclient': self.clients[app]}[path]


def missing(h, fake):
    h.prowlarr, h.arr = fake.prowlarr, fake.arr
    return {row['id']: row for row in h.missing()}


def main():
    home = tempfile.mkdtemp(prefix='missing-')
    try:
        run(load(home), home)
    finally:
        shutil.rmtree(home, ignore_errors=True)
    failed = [r for r in RESULTS if not r['ok']]
    (ROOT / 'results').mkdir(exist_ok=True)
    (ROOT / 'results/missing.json').write_text(json.dumps(RESULTS, indent=1))
    print(f'\n{len(RESULTS) - len(failed)} passed, {len(failed)} failed. Saved in results/missing.json')
    sys.exit(1 if failed else 0)


def run(h, home):
    status = Path(home, 'vpn.json')

    def tunnel(up=True, port=51234):
        status.write_text(json.dumps({'updated': __import__('time').time(), 'up': up, 'interface': 'utun9', 'port': port}))
    tunnel()
    fake = Fake()
    rows = missing(h, fake)
    check('Nothing missing on a server that has it all', rows == {}, str(rows))

    fake.has['radarr'] = [sent(2, 'Every Site')]
    rows = missing(h, fake)
    row = rows.get('sync-radarr') or {}
    check('A site Radarr doesn’t have is named, with Sync Again', row.get('fix') == 'sync' and row.get('names') == ['Movie Site']
          and (row.get('name'), row.get('state')) == ('Search Sites', 'Missing from Radarr')
          and row.get('words') == 'Radarr doesn’t have Movie Site from Prowlarr, so it never searches there. Usually Radarr '
          'turned it down because it couldn’t reach it.', str(row))
    check('…and only Radarr’s row', list(rows) == ['sync-radarr'], str(list(rows)))
    fake.has['radarr'] = []
    row = missing(h, fake).get('sync-radarr') or {}
    check('Two sites are counted', row.get('names') == ['Every Site', 'Movie Site']
          and row.get('words', '').startswith('Radarr doesn’t have 2 sites from Prowlarr, so it never searches them.'), str(row))
    fake.has['radarr'] = [{'id': 7, 'name': 'Renamed', 'fields': [{'name': 'baseUrl', 'value': 'http://prowlarr:9696/1'}]},
                          sent(2, 'Every Site')]
    check('A site renamed in Radarr counts by its address', missing(h, fake) == {})
    fake.has['radarr'] = [sent(1, 'Movie Site'), sent(2, 'Every Site')]

    # Turned down for having nothing Radarr takes: its newest uploads, through Prowlarr.
    searched, newest = [], {}

    def uploads(site, wanted):
        searched.append((site, wanted))
        if newest.get(site) is None:
            raise OSError('timed out')
        return newest[site]
    h.newest_uploads = uploads
    tried = Path(home, 'sites-tried.json')
    fake.has['radarr'] = [sent(2, 'Every Site')]
    newest[1] = []
    check('A site Radarr turned down for having no movies is left out', missing(h, fake) == {}, str(searched))
    check('…found by a search with nothing typed, in Radarr’s categories the site has', searched == [(1, [2000, 2040])],
          str(searched))
    missing(h, fake)
    check('…asked once a day, not on every read', len(searched) == 1, str(searched))
    tried.unlink()
    newest[1] = [{'title': 'Made-Up Movie'}]
    row = missing(h, fake).get('sync-radarr') or {}
    check('A site with movies Radarr still lacks offers Sync Again', row.get('names') == ['Movie Site'], str(row))
    tried.unlink()
    newest[1] = None
    row = missing(h, fake).get('sync-radarr') or {}
    check('A site whose search fails offers Sync Again, and is asked again next time',
          row.get('names') == ['Movie Site'] and not json.loads(tried.read_text()), str(row))
    tried.unlink()
    fake.has['radarr'], newest[1], newest[2] = [], [], []
    rows = missing(h, fake)
    row = rows.get('empty-radarr') or {}
    check('Radarr left with no site at all: says why, with Open Prowlarr', list(rows) == ['empty-radarr']
          and row.get('fix') == 'prowlarr' and row.get('names') == ['Every Site', 'Movie Site']
          and (row.get('name'), row.get('state')) == ('Search Sites', 'None in Radarr')
          and row.get('words') == 'Radarr turned down 2 sites from Prowlarr: it tries a site’s newest uploads first, and '
          'found no movies there. Add a site with movies in Prowlarr.', str(rows))
    tried.unlink()
    newest[2] = None
    rows = missing(h, fake)
    check('…but with one it could still take, only Sync Again for that one', list(rows) == ['sync-radarr']
          and rows['sync-radarr'].get('names') == ['Every Site'], str(rows))
    tried.unlink()
    fake.has['radarr'] = [sent(1, 'Movie Site'), sent(2, 'Every Site')]

    fake.has['sonarr'] = [sent(2, 'Every Site')]
    fake.sites[2]['tags'] = [4]
    fake.links[1]['tags'] = [5]
    check('A site without a tag Sonarr has isn’t Sonarr’s', missing(h, fake) == {})
    fake.links[1]['tags'] = [4]
    check('…and with one it is', 'sync-sonarr' in missing(h, fake))
    fake.links[1]['tags'], fake.sites[2]['tags'] = [], []
    fake.sites[2]['enable'] = False
    check('A site switched off in Prowlarr isn’t missing anywhere', missing(h, fake) == {})
    fake.sites[2]['enable'] = True
    fake.links[1]['syncLevel'] = 'disabled'
    row = missing(h, fake).get('link-sonarr') or {}
    check('Prowlarr not linked to Sonarr: Repair links them', row.get('fix') == 'repair'
          and row.get('words') == 'Prowlarr isn’t linked to Sonarr, so no search site reaches it. Repair links them.', str(row))
    fake.links[1]['syncLevel'] = 'fullSync'
    fake.has['sonarr'] = [sent(2, 'Every Site'), sent(3, 'Show Site')]

    sites = fake.sites
    fake.sites = [dict(s, enable=False) for s in sites]
    rows = missing(h, fake)
    check('No search site in Prowlarr: Open Prowlarr', list(rows) == ['indexer'] and rows['indexer']['fix'] == 'prowlarr', str(rows))
    fake.sites = sites
    fake.down = {'prowlarr'}
    check('Prowlarr not answering is left out', missing(h, fake) == {})
    fake.down = {'radarr'}
    fake.has['sonarr'] = []
    check('Radarr not answering is left out, and Sonarr still read', list(missing(h, fake)) == ['sync-sonarr'])
    fake.has['sonarr'] = [sent(2, 'Every Site'), sent(3, 'Show Site')]
    fake.down = set()

    fake.clients['sonarr'] = [{'enable': False}]
    row = missing(h, fake).get('client-sonarr') or {}
    check('Sonarr without a download client: Repair puts qBittorrent back', row.get('fix') == 'repair'
          and row.get('words') == 'Sonarr has no download client, so it can’t download what it finds. Repair puts qBittorrent back.',
          str(row))
    fake.clients['sonarr'] = [{'enable': True}]

    tunnel(port=0)
    row = missing(h, fake).get('forwarding') or {}
    check('A tunnel up without a forwarded port: Choose VPN File', row.get('fix') == 'vpn'
          and 'port forwarding (NAT-PMP) on' in row.get('words', ''), str(row))
    tunnel(up=False, port=0)
    check('A tunnel down can’t say, so says nothing', missing(h, fake) == {})
    status.write_text('{"updated": 1, "up": true, "port": 0}')
    check('…nor one whose daemon stopped writing', missing(h, fake) == {})
    tunnel()

    vpn = h.VPN
    h.VPN = {'kind': 'gluetun'}
    h.forwarded_port = lambda: 0
    check('Gluetun without a forwarded port', 'forwarding' in missing(h, fake))

    def no_answer():
        raise OSError('gluetun')
    h.forwarded_port = no_answer
    check('…and Gluetun not answering is left out', missing(h, fake) == {})
    h.VPN = None
    fake.clients['radarr'] = []
    rows = missing(h, fake)
    check('No VPN: downloads are off, and nothing more about downloads', list(rows) == ['vpn'] and rows['vpn']['fix'] == 'vpn'
          and rows['vpn']['words'].startswith('Downloads are off: this server has no VPN.'), str(rows))
    h.VPN = vpn
    fake.clients['radarr'] = [{'enable': True}]

    # Radarr and Sonarr hanging: each read waits out its timeout, but all at once, so Server Details still answers.
    arr = fake.arr

    def hangs(app, path, timeout=5):
        time.sleep(0.4)
        return arr(app, path, timeout)
    fake.arr = hangs
    began = time.monotonic()
    missing(h, fake)
    took = time.monotonic() - began
    check('Every read goes at once: four slow reads take one read’s time', took < 0.9, f'{took:.2f} s')
    fake.arr = arr

    h.SELECTOR = {'status': '/nonexistent', 'agent': 'made.up'}
    fake.has = {'radarr': [], 'sonarr': []}
    fake.clients = {'radarr': [], 'sonarr': []}
    check('A server with a selector: Radarr and Sonarr have no sites or client by design', missing(h, fake) == {})
    fake.sites = []
    check('…but Prowlarr without sites is still missing one', list(missing(h, fake)) == ['indexer'])
    h.SELECTOR = None

    # Sync Again.
    import io
    asked = []

    class Answer(io.BytesIO):
        def __enter__(self):
            return self

        def __exit__(self, *_):
            return False

    def urlopen(request, timeout=0):
        asked.append((request.full_url, request.get_method(), json.loads(request.data)))
        return Answer(b'{"id": 77, "status": "queued"}')
    states = iter(['started', 'completed'])
    h.urllib.request.urlopen = urlopen
    h.prowlarr = lambda path: {'status': next(states)} if path == 'command/77' else 1 / 0
    h.time.sleep = lambda seconds: None
    h.services = lambda: {'services': 'read again'}
    answer = h.sync_sites()
    check('Sync Again asks Prowlarr for its sync, and answers with services once it’s done',
          asked == [(f'{CLOSED}/api/v1/command', 'POST', {'name': 'ApplicationIndexerSync'})]
          and answer == {'services': 'read again'} and next(states, 'used') == 'used', str(asked))

    def refused(request, timeout=0):
        raise OSError('refused')
    h.urllib.request.urlopen = refused
    try:
        h.sync_sites()
        check('Prowlarr not answering Sync Again is refused', False)
    except h.Refused as error:
        check('Prowlarr not answering Sync Again is refused', str(error) == 'Prowlarr isn’t answering. Nothing was changed.')
    check('Sync Again is an action anyone can ask for', 'syncSites' in h.ACTIONS and h.ACTIONS['syncSites'][1] == {})


if __name__ == '__main__':
    main()
