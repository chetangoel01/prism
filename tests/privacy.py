#!/usr/bin/env python3
"""Keeps personal values out of this public repository. Everything pushed here is public the moment it's pushed, so
the check that counts runs before a push, as git's pre-push hook (.githooks/pre-push); the workflow
(.github/workflows/privacy.yml) checks each pull request and push to main again.

    tests/privacy.py pre-push REMOTE URL   git's pre-push hook: everything below, for each ref being pushed (stdin)
    tests/privacy.py emails BASE HEAD      every commit in BASE..HEAD has noreply author and committer addresses
    tests/privacy.py added BASE HEAD       no line any commit in BASE..HEAD adds holds a private value, even one a
                                           later commit takes out again
    tests/privacy.py text                  the tracked files, the commit messages in RANGE (BASE..HEAD, from the
                                           environment) and a pull request's title and body (PR_TEXT) hold none

The private values, one per line and matched in any case, come from PRIVATE_TERMS in the environment, or from
local/scan.sh --terms in a checkout that has the private local/ folder. The list itself is personal, so it's kept out
of the repository: a repository secret for the workflow. With neither, the hook refuses the push. What this prints
names only a commit, a file and a line, never the value, since the workflow's log is public too. A fork's pull request
gets no secrets: there the text checks say so and pass, and the owner's push to main checks it again.

BASE is all zeros, or empty, for a branch that's new: then the commits are those no remote has yet."""
import os
import re
import subprocess
import sys

NOREPLY = re.compile(r'^([^@\s]+@users\.noreply\.github\.com|noreply@github\.com|noreply@anthropic\.com)$')
# A home folder by name. A VM's admin user and Jellyfin's API paths are allowed: neither is anyone's home folder.
HOME = re.compile(r'/Users/[A-Za-z]')
HOME_ALLOWED = re.compile(r'/Users/(admin|Me|AuthenticateByName|AuthenticateWithQuickConnect)([^A-Za-z0-9_]|$)')
ZERO = re.compile(r'^0*$')


def git(*args):
    return subprocess.run(['git', *args], capture_output=True, text=True, check=True).stdout


def commits(base, head):
    """The commits in base..head, or, for a new branch, those in head that no remote has."""
    if ZERO.match(base or ''):
        return git('rev-list', head, '--not', '--remotes').split()
    return git('rev-list', f'{base}..{head}').split()


def owner():
    """This repository's owner, whose login its own addresses hold: from the workflow, or from origin's address."""
    if os.environ.get('GITHUB_REPOSITORY_OWNER'):
        return os.environ['GITHUB_REPOSITORY_OWNER']
    try:
        url = git('remote', 'get-url', 'origin').strip()
    except subprocess.CalledProcessError:
        return ''
    found = re.search(r'github\.com[:/]([^/]+)/', url)
    return found.group(1) if found else ''


def terms():
    """The private values, lower case; None when there's no list to check against.

    An older local/scan.sh has no --terms: it ignores the flag and prints its own findings, which would match nothing
    and let every value through. So the list counts only when the script knows the flag and says it worked."""
    text = os.environ.get('PRIVATE_TERMS', '')
    if not text.strip() and os.access('local/scan.sh', os.X_OK):
        with open('local/scan.sh', encoding='utf-8', errors='replace') as f:
            knows = '--terms' in f.read()
        if not knows:
            print('local/scan.sh is older than --terms: update the private local/ folder (git pull in its clone).')
            return None
        run = subprocess.run(['local/scan.sh', '--terms'], capture_output=True, text=True)
        if run.returncode != 0:
            print('local/scan.sh --terms failed.')
            return None
        text = run.stdout
    values = [t.strip().lower() for t in text.splitlines() if t.strip()]
    return values or None


def allowed(text, login):
    """The text without this repository's own addresses, which hold its owner's login, in lower case."""
    for host in ('github.com', 'raw.githubusercontent.com', 'githubusercontent.com'):
        text = re.sub(re.escape(f'{host}/{login}/prism'), '', text, flags=re.I)
    return text.lower()


def private(line, values, login):
    """Whether the line holds a private value or a home folder by name."""
    plain = allowed(line, login)
    return any(v in plain for v in values) or bool(HOME.search(line) and not HOME_ALLOWED.search(line))


def pr_text(text, login):
    """A pull request's title and description, or a commit message, without what tools add: an attribution comment,
    which holds the owner's login, and a "Requested by" line. The owner's login is public anywhere here, as in
    "Merge pull request #1 from <login>/branch"."""
    text = re.sub(r'<!--.*?-->', '', text, flags=re.S)
    text = re.sub(r'^\s*_?Requested by \*\*[^*\n]+\*\*.*$', '', text, flags=re.M)
    if login:
        text = re.sub(re.escape(login), '', text, flags=re.I)
    return allowed(text, login)


def emails(base, head):
    bad = 0
    for sha in commits(base, head):
        author, committer = git('show', '-s', '--format=%ae%n%ce', sha).split('\n')[:2]
        for role, address in (('author', author), ('committer', committer)):
            if not NOREPLY.match(address):
                print(f'{sha[:12]}: its {role} email isn\'t a noreply address. Commit with your GitHub noreply address.')
                bad = 1
    return bad


def added(base, head, values, login):
    """Each line the commits add, as git log -p shows it."""
    bad, seen = 0, set()
    for sha in commits(base, head):
        name, header = None, False
        for line in git('show', '--format=', '--no-color', '--unified=0', sha).split('\n'):
            if line.startswith('diff --git '):
                name, header = line.split(' b/', 1)[-1], True
            elif header and line.startswith('+++ '):
                # Only a file's header names it: an added line "++ x" shows as "+++ x" below its "@@".
                name = line[6:] if line.startswith('+++ b/') else name
            elif line.startswith('@@'):
                header = False
            elif not header and line.startswith('+') and name and (sha, name) not in seen \
                    and private(line[1:], values, login):
                print(f'{sha[:12]} {name}: a private value in a line it adds')
                seen.add((sha, name))
                bad = 1
    return bad


def text(values, login):
    bad = 0
    files = [f for f in git('ls-files', '-z').split('\0') if f and not f.startswith('local/')]
    for name in files:
        try:
            with open(name, encoding='utf-8') as f:
                lines = f.read().splitlines()
        except (UnicodeDecodeError, IsADirectoryError, FileNotFoundError):
            continue     # Pictures and other binary files, and links.
        for number, line in enumerate(lines, 1):
            if private(line, values, login):
                print(f'{name}:{number}: a private value')
                bad = 1
    span = os.environ.get('RANGE', '').split('..')
    if len(span) == 2 and span[1]:
        for sha in commits(*span):
            if any(v in pr_text(git('show', '-s', '--format=%B', sha), login) for v in values):
                print(f'{sha[:12]}: a private value in its commit message')
                bad = 1
    if any(v in pr_text(os.environ.get('PR_TEXT', ''), login) for v in values):
        print('The pull request\'s title or description: a private value')
        bad = 1
    return bad


def no_terms():
    if os.environ.get('FORK') == 'true':
        print('A fork\'s pull request gets no secrets, so the private values can\'t be checked here. '
              'The push to main checks them.')
        return 0
    print('There\'s no list of private values to check against: set PRIVATE_TERMS, one value per line, '
          'or add the private local/ folder.')
    return 1


def pre_push():
    """git's pre-push hook. stdin has a line for each ref: local ref, local sha, remote ref, remote sha."""
    values, login = terms(), owner()
    if values is None:
        print('Push refused.', end=' ')
        return no_terms() or 1
    bad = 0
    for line in sys.stdin.read().splitlines():
        parts = line.split()
        if len(parts) != 4 or ZERO.match(parts[1]):
            continue     # A deleted ref sends nothing.
        local, remote = parts[1], parts[3]
        bad |= emails(remote, local) | added(remote, local, values, login)
        os.environ['RANGE'] = f'{remote}..{local}'
        bad |= text(values, login)
    if bad:
        print('Push refused: take those out first. Nothing was sent.')
    return bad


if __name__ == '__main__':
    mode, args = (sys.argv[1] if len(sys.argv) > 1 else ''), sys.argv[2:]
    if mode == 'pre-push':
        sys.exit(pre_push())
    if mode == 'emails' and len(args) == 2:
        bad = emails(*args)
        print('Every commit has noreply addresses.' if not bad else '')
        sys.exit(bad)
    if mode in ('added', 'text'):
        values = terms()
        if values is None:
            sys.exit(no_terms())
        bad = added(*args, values, owner()) if mode == 'added' and len(args) == 2 else text(values, owner())
        print('No private values.' if not bad else '')
        sys.exit(bad)
    print(__doc__)
    sys.exit(2)
