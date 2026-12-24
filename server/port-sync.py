#!/usr/bin/env python3
"""The Docker install's job beside the VPN. Every 10 seconds it keeps qBittorrent in Gluetun's network, bound to its
tunnel and listening on the port the VPN forwards, and reconnects Gluetun when it has gone without a forwarded port for
a while. It reaches both with docker exec, as the helper does: inside their network, where qBittorrent needs no login.
Its one argument is the state folder, where it notes a reconnect as the helper notes a VPN change, so the apps show
it."""
import fcntl
import json
import os
import subprocess
import sys
import time
from pathlib import Path

STATE = Path(sys.argv[1])
EVERY = 10
# Seconds without a forwarded port before Gluetun reconnects, doubled after each try up to the longest, so a config
# that never forwards one isn't restarted every two minutes forever. A server can refuse port forwarding when another
# gives it.
FIRST, LONGEST = 120, 1800
QBITTORRENT = 'http://127.0.0.1:8080/api/v2/app/'


def log(text):
    print(time.strftime('%Y-%m-%dT%H:%M:%S'), text, flush=True)


def docker(*arguments, timeout=30):
    return subprocess.run(['docker', *arguments], capture_output=True, text=True, timeout=timeout,
                          check=True).stdout.strip()


def network(container):
    return docker('exec', container, 'readlink', '/proc/1/ns/net')


def qbit(method, changes=None):
    sent = ['--data-urlencode', 'json=' + json.dumps(changes)] if changes else []
    return docker('exec', 'qbittorrent', 'curl', '-fsS', '--max-time', '5', *sent, QBITTORRENT + method)


def forwarded_port():
    return json.loads(docker('exec', 'gluetun', 'wget', '-q', '-O-', '-T', '4',
                             'http://127.0.0.1:8000/v1/portforward'))['port']


def note(state, message):
    """As the helper's note_vpn writes it."""
    temporary = STATE / 'vpn-change.port-sync.tmp'
    temporary.write_text(json.dumps({'state': state, 'message': message, 'time': time.time()}))
    os.replace(temporary, STATE / 'vpn-change.json')


dht_off = False     # port-sync turned DHT off and hasn't turned it back on.


def restart_dht():
    """A port changed soon after qBittorrent starts can leave its DHT with no nodes until it restarts. Turning DHT off
    and on again starts it on the new port. Left alone when it's off."""
    global dht_off
    time.sleep(5)
    if not json.loads(qbit('preferences')).get('dht'):
        return
    dht_off = True
    qbit('setPreferences', {'dht': False})
    time.sleep(2)
    dht_on()


def dht_on():
    global dht_off
    qbit('setPreferences', {'dht': True})
    dht_off = False


def keep_port():
    if dht_off:     # A round before couldn't: tried each round until qBittorrent takes it.
        dht_on()
    port = forwarded_port()
    preferences = json.loads(qbit('preferences'))
    wanted = {'current_network_interface': 'tun0', **({'listen_port': port} if port else {})}
    changed = {key: value for key, value in wanted.items() if preferences.get(key) != value}
    if changed:
        qbit('setPreferences', changed)
        log('qBittorrent: ' + ', '.join(f'{key} {value}' for key, value in changed.items()))
        if 'listen_port' in changed:
            restart_dht()


def reconnect(waited):
    """Gluetun again, unless the helper is changing the VPN: it holds this lock for the whole change."""
    with (STATE / 'vpn-change.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return False
        note('running', 'Reconnecting, as the VPN had no forwarded port')
        log(f'No forwarded port for {waited // 60} minutes: restarting Gluetun.')
        docker('restart', 'gluetun', timeout=120)
    return True


def main():
    since, wait, noted = None, FIRST, None
    while True:
        try:
            healthy = docker('inspect', '-f', '{{.State.Health.Status}}', 'gluetun') == 'healthy'
            if healthy and network('gluetun') != network('qbittorrent'):
                # Gluetun restarted alone, and qBittorrent kept its old network, which has only a loopback. Started
                # again, it joins Gluetun's network as it is now; it gets no port before.
                log('qBittorrent is outside Gluetun’s network: restarting it.')
                docker('restart', 'qbittorrent', timeout=120)
            elif healthy:
                keep_port()
                if noted:
                    note('done', 'Reconnected')
                since, wait, noted = None, FIRST, None
            else:
                since = since or time.time()
                if time.time() - since >= wait and reconnect(int(time.time() - since)):
                    since, wait, noted = time.time(), min(wait * 2, LONGEST), 'running'
                elif noted == 'running' and time.time() - since >= FIRST:
                    note('failed', 'The VPN has no forwarded port, so nothing downloads. It reconnects by itself again '
                                   f'within {wait // 60} minutes.')
                    noted = 'failed'
        except (subprocess.SubprocessError, OSError, ValueError, KeyError) as error:
            log(f'{type(error).__name__}: {error}')
        time.sleep(EVERY)


if __name__ == '__main__':
    main()
