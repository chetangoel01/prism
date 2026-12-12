# Working in this repository

This repository is public, and so is everything sent to it: files, commit messages, branch names, pull request titles
and descriptions, and review comments.

- Keep personal values out of all of them: people's names, host and device names, addresses (IP, tailnet, email), home
  folders, and titles from anyone's own library. Tests use the made-up fixtures in `tests/fixture/`.
- Commit with a GitHub noreply address (`git config user.email <id>+<login>@users.noreply.github.com` in the checkout).
- Machine-specific files, such as install scripts, signing values and checks against a live server, go in `local/`,
  which git ignores. `Signing.xcconfig` includes `local/Signing.xcconfig` when it's there.
- `tests/privacy.py` runs on every pull request and every push to main (`.github/workflows/privacy.yml`). It checks the
  commit emails, and checks the files, commit messages and pull request text against a private list kept as the
  `PRIVATE_TERMS` repository secret.
