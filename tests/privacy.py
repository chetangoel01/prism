#!/usr/bin/env python3
"""Keeps personal values out of this public repository: run by .github/workflows/privacy.yml on every pull request and
push to main, and by hand.

    tests/privacy.py emails BASE HEAD    every commit in BASE..HEAD is authored and committed with a noreply address
    tests/privacy.py text                the tracked files, the commit messages in BASE..HEAD (RANGE in the environment),
                                         and the pull request's title and body (PR_TEXT) hold no private value

The private values come from PRIVATE_TERMS in the environment, one per line, matched as fixed strings in any case. They
are a repository secret, because the list itself is personal. What this prints names only a file and line, or a
commit, never the value found, since the workflow's log is public. A fork's pull request gets no secrets: there the text
check says so and passes, and the owner's push to main checks it again."""
import os
import re
import subprocess
import sys

NOREPLY = re.compile(r'(^\d+\+[^@]+@users\.noreply\.github\.com$)|(^[^@]+@users\.noreply\.github\.com$)'
                     r'|(^noreply@github\.com$)|(^noreply@anthropic\.com$)')
# A home folder by name. A VM's admin user and Jellyfin's API paths are allowed: neither is anyone's home folder.
HOME = re.compile(r'/Users/[A-Za-z]')
HOME_ALLOWED = re.compile(r'/Users/(admin|Me|AuthenticateByName|AuthenticateWithQuickConnect)([^A-Za-z0-9_]|$)')


def git(*args):
    return subprocess.run(['git', *args], capture_output=True, text=True, check=True).stdout


def commits(base, head):
    """The commits in base..head; all of head's when base is missing or all zeros (a new branch)."""
    if not base or set(base) == {'0'}:
        return git('rev-list', head).split()
    return git('rev-list', f'{base}..{head}').split()


def emails(base, head):
    bad = 0
    for sha in commits(base, head):
        author, committer = git('show', '-s', '--format=%ae%n%ce', sha).split('\n')[:2]
        for role, address in (('author', author), ('committer', committer)):
            if not NOREPLY.search(address):
                print(f'{sha[:12]}: its {role} email isn\'t a noreply address. Commit with your GitHub noreply address.')
                bad = 1
    if not bad:
        print('Every commit has noreply addresses.')
    return bad


def allowed(line, owner):
    """The line without this repository's own addresses, which hold its owner's login."""
    for host in ('github.com', 'raw.githubusercontent.com', 'githubusercontent.com'):
        line = re.sub(re.escape(f'{host}/{owner}/prism'), '', line, flags=re.I)
    return line.lower()


def pr_text(text, owner):
    """A pull request's title and description without what the tools that open them add: an attribution comment,
    which holds the owner's login, and a "Requested by" line. The owner's login is public anywhere here."""
    text = re.sub(r'<!--.*?-->', '', text, flags=re.S)
    text = re.sub(r'^\s*_?Requested by \*\*[^*\n]+\*\*.*$', '', text, flags=re.M)
    if owner:
        text = re.sub(re.escape(owner), '', text, flags=re.I)
    return allowed(text, owner)


def text():
    terms = [t.strip().lower() for t in os.environ.get('PRIVATE_TERMS', '').splitlines() if t.strip()]
    if not terms:
        if os.environ.get('FORK') == 'true':
            print('A fork\'s pull request gets no secrets, so the private values can\'t be checked here. '
                  'The push to main checks them.')
            return 0
        print('PRIVATE_TERMS is empty: set it as a repository secret, one value per line.')
        return 1
    owner = os.environ.get('GITHUB_REPOSITORY_OWNER', '')
    found = 0
    files = [f for f in git('ls-files', '-z').split('\0') if f and not f.startswith('local/')]
    for name in files:
        try:
            with open(name, encoding='utf-8') as f:
                lines = f.read().splitlines()
        except (UnicodeDecodeError, IsADirectoryError, FileNotFoundError):
            continue     # Pictures and other binary files, and links.
        for number, line in enumerate(lines, 1):
            plain = allowed(line, owner)
            if any(t in plain for t in terms) or (HOME.search(line) and not HOME_ALLOWED.search(line)):
                print(f'{name}:{number}: a private value')
                found = 1
    span = os.environ.get('RANGE', '').split('..')
    if len(span) == 2 and span[1]:
        for sha in commits(*span):
            if any(t in allowed(git('show', '-s', '--format=%B', sha), owner) for t in terms):
                print(f'{sha[:12]}: a private value in its commit message')
                found = 1
    if any(t in pr_text(os.environ.get('PR_TEXT', ''), owner) for t in terms):
        print('The pull request\'s title or description: a private value')
        found = 1
    if not found:
        print('No private values.')
    return found


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else ''
    if mode == 'emails' and len(sys.argv) == 4:
        sys.exit(emails(sys.argv[2], sys.argv[3]))
    if mode == 'text':
        sys.exit(text())
    print(__doc__)
    sys.exit(2)
