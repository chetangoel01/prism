#!/usr/bin/env python3
"""Stands in for Tailscale's CLI in tests: `status --json` prints FAKE_TAILSCALE_STATUS, as Tailscale prints its own
(each peer's tailnet addresses, and CurAddr: where its packets come from straight, or "" when relayed); `ping ... <address>`
prints that address's pong from FAKE_TAILSCALE_PINGS ({address: "via <endpoint>" or "via DERP(nyc)"}), as Tailscale's."""
import json
import os
import sys

if sys.argv[1:] == ['status', '--json']:
    print(os.environ.get('FAKE_TAILSCALE_STATUS', '{}'))
elif sys.argv[1:2] == ['ping']:
    via = json.loads(os.environ.get('FAKE_TAILSCALE_PINGS', '{}')).get(sys.argv[-1])
    if not via:
        print(f'ping "{sys.argv[-1]}" timed out')
        sys.exit(1)
    print(f'pong from device ({sys.argv[-1]}) {via} in 12ms')
else:
    sys.exit(1)
