#!/usr/bin/env python3
"""Connecting, followed on every screen it shows, on one stand-in, into results/onboarding-flows/.

    tests/onboarding-flows.py

Two requests, each seen from both ends, so the numbers in the pictures match. First the iPhone finds the server (Find,
Find as on a phone whose camera reads codes, Enter Address, Scan Code, Connect) and asks to connect; while it waits,
the Mac shows that request in Settings → Devices, in its menu bar item's menu and as a notification, and allows it,
and the iPhone shows Welcome and Home. Then the Mac asks, the iPhone shows its Allow sheet with the Mac's number, and
allows it, and the Mac shows Home. checks.txt says what passed.

Run it on a Mac after ./build.sh and ios/build.sh sim, with the display awake. It uses the iPhone simulator of
tests/phone-screens.py and shuts it down after. The simulator has no camera, so Scan Code shows its bar over an empty
view. The notification is shown only where this Mac already allows the app's notifications (the test never asks), is
silent, and is taken away before the Mac app quits, as it carries the installed app's identity. Nothing real changes:
the stand-in and the Mac's key live in a temporary folder.
"""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parent.parent
MAC = Path(os.environ.get('MEDIA_MANAGER_APP', ROOT / 'build/Prism.app')) / 'Contents/MacOS/MediaManager'
OUT = Path(os.environ.get('MEDIA_MANAGER_SHOTS', ROOT / 'results/onboarding-flows'))
# Everything the stand-in, the front door and the Mac keep goes here: phone-screens.py puts its files in the temporary
# folder, and the Mac keeps its key beside the stand-in's state.
SCRATCH = Path(tempfile.mkdtemp())
os.environ['TMPDIR'] = tempfile.tempdir = str(SCRATCH)
os.environ['MEDIA_MANAGER_STAND_IN_NAME'], os.environ['MEDIA_MANAGER_MAC_NAME'] = 'Studio', 'MacBook Air'
STATE = SCRATCH / 'media-manager-phone-screens.json'
spec = importlib.util.spec_from_file_location('phone_screens', ROOT / 'tests/phone-screens.py')
phone = importlib.util.module_from_spec(spec)
spec.loader.exec_module(phone)
results = []


def check(what, ok, detail=''):
    results.append(('ok     ' if ok else 'FAILED ') + what + (f'  ({detail})' if detail and not ok else ''))
    print(results[-1], flush=True)
    return ok


def until(condition, seconds):
    ends = time.monotonic() + seconds
    while time.monotonic() < ends:
        if value := condition():
            return value
        time.sleep(0.5)
    return condition()


def mac(words, windows=1, connected=True):
    """The Mac app on this stand-in, and its window's number (the second window's, for Settings). Connected, it asks
    the stand-in directly, as screens.py does; not, it has only the front door, as onboarding.py does."""
    environment = {**os.environ, 'MEDIA_MANAGER_SCREEN': 'Home', 'MEDIA_MANAGER_STATE': f'{words} size:1280x800 look:light',
                   'MEDIA_MANAGER_FIXTURE': 'busy', 'MEDIA_MANAGER_FIXTURE_STATE': str(STATE),
                   'MEDIA_MANAGER_SSH': str(ROOT / 'tests/fixture/stand-in.py') if connected else '/usr/bin/false'}
    app = subprocess.Popen([MAC, '-ApplePersistenceIgnoreState', 'YES'], env=environment, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, text=True)
    watchdog = threading.Timer(90, app.kill)     # So a line that never comes can't hold the run.
    watchdog.daemon = True
    watchdog.start()
    window = ''
    for _ in range(windows):
        window = app.stdout.readline().strip()
    return app, window


def line(app, start):
    """The Mac app's next line that starts so (or with any of a tuple), or '' if it quits first."""
    while text := app.stdout.readline():
        if text.startswith(start):
            return text.strip()
    return ''


def shoot_mac(window, name):
    done = subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l', str(window), OUT / f'{name}.png'])
    check(f'Picture {name}.png', done.returncode == 0 and str(window) not in ('', '0'), f'window {window}')


def stop(app):
    app.kill()
    app.wait()


def asking():
    return phone.call('joining')['joining']


def phone_asks(udid):
    """The iPhone from no key to waiting for Allow; returns its request."""
    for name, words, wait in (('find', '', 7), ('find-scanner', 'scan:1', 7), ('enter-address', 'find:address', 7),
                              ('scan-code', 'scan:1 find:scan', 7), ('connect', f'connect:{phone.SERVER}', 12),
                              ('waiting', f'connect:{phone.SERVER} join:1', 12)):
        phone.photograph(udid, OUT / f'iphone-{name}.png', 'light', words, wait)
    waiting = asking()
    check('The iPhone asks to connect, once', len(waiting) == 1 and waiting[0]['kind'] == 'iphone', waiting)
    return waiting[0] if waiting else None


def mac_sees(request):
    """The Mac shows the iPhone's request in Settings → Devices, its menu and a notification."""
    app, window = mac('window:settings settings:devices', windows=2)
    try:
        time.sleep(8)
        shoot_mac(window, 'mac-devices-asking')
    finally:
        stop(app)
    app, window = mac('menu:open')
    try:
        menu = line(app, 'menu ')
        check(f'The menu holds “{request["name"]}” and its number, {request["number"]}',
              request['name'] in menu and request['number'] in menu, menu[:300])
        shoot_mac((line(app, 'menu-window').split() or [''])[-1], 'mac-menu-request')
    finally:
        stop(app)
    app, window = mac('notify:1')
    try:
        said = line(app, ('notification not allowed', 'banner-window'))
        if said.startswith('notification not allowed'):
            check('The notification can’t be shown: this Mac doesn’t allow the app’s notifications', True)
        else:
            shoot_mac((said.split() or [''])[-1], 'mac-notification')
            check('The notification is taken away before the Mac app quits', line(app, 'notification ') == 'notification removed')
    finally:
        stop(app)


def mac_asks(udid):
    """The Mac asks; the iPhone shows its Allow sheet and allows it; the Mac shows Home."""
    app, window = mac(f'connect:{phone.SERVER}', connected=False)
    try:
        time.sleep(10)
        shoot_mac(window, 'mac-connect')
    finally:
        stop(app)
    app, window = mac(f'connect:{phone.SERVER} join:1', connected=False)
    try:
        request = until(lambda: next((r for r in asking() if r['kind'] == 'mac'), None), 20)
        if not check('The Mac asks to connect', bool(request)):
            return
        time.sleep(3)
        shoot_mac(window, 'mac-connect-waiting')
        # The iPhone finds a request with its 15-second check.
        phone.photograph(udid, OUT / 'iphone-allow-sheet.png', 'light', 'tab:home', 20)
        phone.call('allow', id=request['id'])     # As the sheet's Allow does.
        pairing = SCRATCH / 'media-manager-pairing.json'
        check('Allowed, the Mac gets its own key', bool(until(lambda: pairing.exists(), 25)))
        time.sleep(8)
        shoot_mac(window, 'mac-connected')
    finally:
        stop(app)


def main():
    if not MAC.exists() or not phone.APP.exists():
        sys.exit('Build first: ./build.sh and ios/build.sh sim')
    shutil.rmtree(OUT, ignore_errors=True)
    OUT.mkdir(parents=True)
    subprocess.run(['/usr/bin/caffeinate', '-u', '-t', '2'])
    servers = phone.front_door()
    udid = phone.simulator(phone.DEVICES['iphone'])
    try:
        phone.simctl('uninstall', udid, phone.BUNDLE, check=False)
        phone.simctl('install', udid, str(phone.APP))
        phone.simctl('keychain', udid, 'reset')
        request = phone_asks(udid)
        if request:
            mac_sees(request)
            phone.call('allow', id=request['id'])     # As the Mac's Allow does.
            time.sleep(5)
            phone.simctl('io', udid, 'screenshot', '--type=png', str(OUT / 'iphone-welcome.png'))
            phone.shrink(OUT / 'iphone-welcome.png')
            phone.photograph(udid, OUT / 'iphone-home.png', 'light', 'tab:home', 7)
            mac_asks(udid)
    finally:
        phone.simctl('shutdown', udid, check=False)
        for server in servers:
            server.terminate()
        shutil.rmtree(SCRATCH, ignore_errors=True)
    (OUT / 'checks.txt').write_text('\n'.join(results) + '\n')
    sys.exit(0 if all(line.startswith('ok') for line in results) else 1)


if __name__ == '__main__':
    main()
