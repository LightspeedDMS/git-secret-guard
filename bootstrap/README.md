# bootstrap: the one-line installers

The two scripts a person runs before anything is installed. `.github/workflows/release.yml` attaches them, from the tagged commit, to
every `v*` Release as `install.sh` and `install.ps1`, with a `SHA256SUMS` file; the README's one-liners fetch them from
`releases/latest/download/`. What they do for the user: [install.md](../docs/install.md#the-one-line-install).

- `install.sh`: Linux, macOS and WSL (`curl -fsSL <release>/install.sh | bash`).
- `install.ps1`: Windows PowerShell 5.1, the tested version (`irm <release>/install.ps1 | iex`).

**What belongs here:** only these two entry points. Neither the hook nor the CLI loads them, so they are not under `lib/`.

**Rules:**

- **A thin wrapper.** A script clones (or fast-forwards) the repository to the newest release tag and runs `bin/git-secret-guard`
  (`bin\git-secret-guard.cmd`) `install --auto-update`, one plain `install` after a refusal that recorded no flag, then `status` and
  `doctor`. It adds no install logic, never edits git config and passes no flag of its own; any install logic it would need belongs
  in the CLI. The flag of a follow-up command is the one install wrote to `GSG_INSTALL_HINT_FILE` (a file in the script's own temporary
  folder), never one parsed from install's output.
- **The clone must pass auto-update's owner checks:** full, `origin` present, on `main`, clean
  ([auto-update.md](../docs/auto-update.md#what-one-run-does)). The script picks the newest release tag by name; install then
  checks that tag's signature, and later updates take only tags signed by a recorded key
  ([auto-update.md](../docs/auto-update.md#signed-releases)).
- **A cut download runs nothing:** nothing acts before the last line, which calls the one entry function.
- `install.sh` parses and runs under macOS `/bin/bash` 3.2 and uses no GNU-only flag; it follows the repository's bash rules
  (shellcheck, coded comments, `set -u`, checked return values). `install.ps1` never calls `exit` when run through `iex`.
- **Test seams** (environment only, no flags): `GSG_REPO_URL` (an offline origin), `GSG_CLONE_DIR`, `GSG_QUIET`, `GSG_WSL_OSRELEASE`.

**Tests:** `tests/bootstrap/` (`install.ps1` in `test_bootstrap_windows.sh`, which runs on Windows only).
