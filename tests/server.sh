#!/bin/sh
# Runs the server's suites that need no Mac, as GitHub does on each push that touches the server
# (.github/workflows/server.yml), and exits 1 if any fails. The two longest mostly wait, so they run beside the rest:
# about six minutes in all. The scripts name /opt/homebrew/bin/python3, so a machine without Homebrew needs its own
# python3 linked there, and sshd for tests/frontdoor.py.
cd "$(dirname -- "$0")/.."
said=$(mktemp -d)
run() {
  began=$(date +%s)
  if python3 "tests/$1.py" > "$said/$1" 2>&1; then
    echo "PASS  $1 ($(($(date +%s) - began)) s)  $(tail -n 1 "$said/$1")"
  else
    touch "$said/failed"
    echo "FAIL  $1 ($(($(date +%s) - began)) s)"
    grep -h FAIL "$said/$1"
    tail -n 15 "$said/$1"
  fi
}
run book-discover &
run hardcover &
for suite in ready explore copies quality lesser play-start happened missing check-site site-vpn home-videos new-server kinds watching kept-helper resume away koreader frontdoor; do run "$suite"; done
wait
[ ! -e "$said/failed" ]
