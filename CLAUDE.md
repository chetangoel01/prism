# Working in this repository

This repository is public, and so is everything sent to it: files, commit messages, branch names, pull request titles
and descriptions, and review comments.

- Keep personal values out of all of them: people's names, host and device names, addresses (IP, tailnet, email), home
  folders, and titles from anyone's own library. Tests use the made-up fixtures in `tests/fixture/`.
- Commit with a GitHub noreply address (`git config user.email <id>+<login>@users.noreply.github.com` in the checkout).
- Machine-specific files, such as install scripts, signing values and checks against a live server, go in `local/`,
  which git ignores. `Signing.xcconfig` includes `local/Signing.xcconfig` when it's there.
- A push is public the moment it lands, so `.githooks/pre-push` checks it first (`git config core.hooksPath .githooks`;
  a Claude Code session sets it at start). It runs `tests/privacy.py`, which checks the commit emails, every line the
  pushed commits add, the files and the commit messages against a private list: `PRIVATE_TERMS` in the environment, or
  `local/scan.sh --terms`. Without either it refuses the push. The workflow `.github/workflows/privacy.yml` checks each
  pull request and push to main again, with the list kept as the `PRIVATE_TERMS` repository secret.
