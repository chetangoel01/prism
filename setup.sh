#!/bin/sh
# Sets up a Media Manager server on this Mac, or on Linux in Docker, in one line:
#
#     curl -fsSL https://raw.githubusercontent.com/chetangoel01/prism/main/setup.sh | sh
#
# or, from a copy of the repository, `sh setup.sh`. This part only checks the computer, installs Homebrew's Python on a
# Mac (the one the helper runs on) and finds server/; server/setup.py does the rest. On Linux, Python 3.10, Docker
# Engine and Tailscale are the person's to install, as their install differs on each distribution, as Homebrew is on a
# Mac; compose comes with the server's image. Piped, this script's stdin is the script itself,
# so setup.py reads the answers from the terminal, and server/ comes from the repository's archive, or from the one
# MEDIA_MANAGER_ARCHIVE names (a fork's, or the VM test's). Safe to run again.
set -eu
ARCHIVE=${MEDIA_MANAGER_ARCHIVE:-https://github.com/chetangoel01/prism/archive/refs/heads/main.tar.gz}
BREW=/opt/homebrew/bin/brew

stop() { printf '%s\n' "$*" >&2; exit 1; }

case "$(uname -s)" in
  Darwin)
    [ "$(uname -m)" = arm64 ] || stop "Media Manager's server needs a Mac with Apple silicon."
    version=$(sw_vers -productVersion)
    [ "${version%%.*}" -ge 15 ] || stop "This Mac has macOS $version. Media Manager's server needs macOS 15 or later."
    [ -x "$BREW" ] || stop 'Media Manager needs Homebrew. Install it with this line, then run setup again:
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
    PYTHON=/opt/homebrew/bin/python3
    [ -x "$PYTHON" ] || "$BREW" install --quiet python ;;
  Linux)
    case "$(uname -m)" in
      x86_64 | aarch64) ;;
      *) stop "Media Manager's server needs a 64-bit Intel, AMD or ARM computer." ;;
    esac
    PYTHON=$(command -v python3) && "$PYTHON" -c 'import sys; sys.exit(sys.version_info < (3, 10))' ||
      stop "Media Manager needs Python 3.10 or later. Install it from your distribution's packages, then run setup again."
    command -v docker >/dev/null ||
      stop "Media Manager needs Docker Engine. Docker's steps for each distribution are at
https://docs.docker.com/engine/install/ Then run setup again."
    docker buildx version >/dev/null 2>&1 ||
      printf '%s\n' "Docker's buildx isn't installed, so setup builds with Docker's older builder. Install buildx (docker-buildx-plugin from Docker, docker-buildx on Ubuntu) to keep setup working once Docker removes that builder."
    docker info >/dev/null 2>&1 ||
      stop "Docker isn't answering you. If it's running, add yourself to the docker group with \`sudo usermod -aG docker $(id -un)\`, log out and in again, then run setup again."
    command -v tailscale >/dev/null || stop 'Media Manager needs Tailscale. Install it with this line, then run setup again:
curl -fsSL https://tailscale.com/install.sh | sh' ;;
  *) stop "Media Manager's server runs on a Mac with Apple silicon, or on Linux in Docker." ;;
esac

case $0 in     # Piped, $0 is the shell's own name.
  *setup.sh) source=$(cd "$(dirname -- "$0")" && pwd) ;;
  *) source= ;;
esac
if [ -z "$source" ]; then
  source=$(mktemp -d)
  trap 'rm -rf "$source"' EXIT
  curl -fsSL "$ARCHIVE" | tar -xz -C "$source" --strip-components 1 ||
    stop "Setup couldn't download Media Manager from $ARCHIVE. Check the Mac is online, then run setup again."
fi
"$PYTHON" "$source/server/setup.py" < /dev/tty
