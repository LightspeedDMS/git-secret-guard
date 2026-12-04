# tests/bootstrap: the one-line installers

Tests of `bootstrap/install.sh` and `bootstrap/install.ps1`, the scripts a release attaches for `curl -fsSL <release>/install.sh | bash`
and `irm <release>/install.ps1 | iex`. Both run offline against a local bare origin with annotated tags (`GSG_REPO_URL`) and a
recording stand-in CLI committed in that origin (`bootstrap.sh`), which follows a plan file and can write a flag to
`GSG_INSTALL_HINT_FILE` as install does.

- `test_bootstrap.sh` (`install.sh`; skips on Windows): the clone it leaves (full, on `main`, at the newest valid tag, the exact
  `VERSION` rule of auto-update), the `install --auto-update` then plain `install` fallback, no plain retry after a refusal that
  recorded a flag, exit 3, the printed follow-up command with the recorded flag (also at a terminal), `status` and `doctor`, a clone
  one release behind, a foreign folder or clone, removal of a clone the run started (after a failure and on a signal), a cut
  download, a piped run, the progress lines at a terminal (util-linux `script`, skipped without it) and the bash 3.2 rules.
- `test_bootstrap_real.sh` (skips on Windows): the script once against the real CLI of this tree, with the lifecycle stand-ins of
  `tests/support/lifecycle.sh`, then `update`, and checks the record is no skip.
- `test_bootstrap_windows.sh` (`install.ps1`; Windows only, skipped elsewhere): the script in the Windows PowerShell of System32
  through the stand-in `bin\git-secret-guard.cmd`, as a file (`-File`, its exit code) and as `Get-Content -Raw | Invoke-Expression`
  (the session survives, `$LASTEXITCODE` holds the result, `GSG_INSTALL_HINT_FILE` is not left behind), for the plans 0; 1 then 0;
  1 twice; 1 with a recorded flag; 3. It runs in the `windows-suite` CI job.

- **Covers:** `bootstrap/`.
- **Helpers owned:** `bootstrap.sh` (the stand-in origin, its plan and log, the clone assertions). The tests load
  `tests/support/lib.sh`; `test_bootstrap_real.sh` also loads `tests/support/lifecycle.sh`.
- **Runs:** `tests/run.sh tests/bootstrap` (Windows: `tests\run.cmd tests\bootstrap`).
