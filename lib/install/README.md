# lib/install: install, uninstall and their tools

CLI only. `install.sh` (the install flow and share copy), `install_tools.sh` and `tools.sh` (scanner and jq binaries from
`tools.lock`), `uninstall.sh`, `hookspath.sh` (`core.hooksPath` handling and the hook listing probe), `install_path.sh` (the CLI folder
on `PATH`: the one comparison, install's plan, apply and report, and uninstall's undo), `install_created.sh` (the files and directories
install brings into being: their record in the state and uninstall's removal of the empty ones), `install_cmd.sh` (the
Windows `.cmd` front end text written at install time) and `install_release_key.sh` (#104: reading the release key lines, one or more
(a rotation lists two), the isolated `git verify-tag` arguments `update` uses too, and install's ssh-keygen probe, key precheck,
release-tag check, record and report, every git and ssh-keygen call bounded). `allowed_signers` is data, not code: the project's
public release key or keys, which install records and checks a release tag at HEAD with
([install.md](../../docs/auto-update.md#signed-releases)). `install_release_record.sh` (#128) writes `<state dir>/release`, whether the
installed release was verified, when install or update decides it, and holds its reader and the `release key:` and `installed release` lines
of `status` and `doctor`. `install_llm_notice.sh` holds `install_llm_notice` (the first-use notice of the LLM check, printed while the
settings file records an older revision, nothing written) and `uninstall_llm_files` (removes only the LLM check's settings file and outcome record; a lock folder or temp file is kept, [rarities.md](../../docs/rarities.md) says why). `install_reenable.sh` (#148) holds `install_reenable`, the
last step of a successful install: it turns a machine-wide `llm-scan disable` back on (cooldowns kept) and removes every disabling switch git reads
as false from the global config and the repositories doctor knows (reusing doctor's discovery, findings record and bounded git), writes
`<state dir>/reenabled`, and holds its reader for `status` and `doctor` and `uninstall_reenable_record`
([install.md](../../docs/install.md#what-install-does), Re-enable).

- **May depend on:** `lib/core/` and the other CLI contexts as `bin/git-secret-guard` loads them.
- **Never loaded by the hook.**
