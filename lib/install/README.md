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
end of install's summary line, before the timer, auto-update, SmartGit and Desktop steps: after a success it turns a machine-wide `llm-scan disable` back on (cooldowns kept) and removes the disabling switches git reads
as false from the global config and the repositories doctor knows, within its time bound and the files it may change (reusing doctor's discovery, findings record and bounded git), writes
`<state dir>/reenabled`, and holds its reader for `status` and `doctor` and `uninstall_reenable_record`
([install.md](../../docs/install.md#what-install-does), Re-enable).

The machine-wide install of #87 (`install --system`, Linux and, since #189, macOS with Homebrew Git, as root; since #190 Windows, whose bodies are in `lib/platform/win_system.sh`): `install_system_paths.sh` (the machine paths and the
non-root test seam, the protected-path check by `ls -ln` with links resolved, the whole source tree check, the trusted folders and
the tool lookup in them, `sys_close_fds` closing every descriptor above 2 before the audit workers and the `nobody` check),
`install_system_start.sh` (`system_start_verify`, run by the clean start of `bin/git-secret-guard`: platform,
environment, bash, source tree, account homes), `install_system_git.sh` (the trusted git >= 2.54, the system config `git var
GIT_CONFIG_SYSTEM` names, its include chain and its managed keys and switches), `install_system.sh` (`system_install_run`: the
checks before any change, the lock, rollback of an unfinished run, publish, execution check, config writes, probe, records, prune),
`install_system_uninstall.sh` (`system_uninstall_run`: the same checks, rollback or finish of an unfinished run, one key removal per
recorded phase, the system config it created only while empty, the generations and private records, the folders while empty),
`install_system_lock.sh` (the machine lock and the state and pending records, and the keys of the `autoupdate`, `update` and
`update-auth` records of #188), `install_system_update.sh` (#188: the let-in of `update --system`'s child install and the lock
handover, `SYS_UPDATE_CHILD`), `install_system_config.sh` (one `git config` write per
managed key with its checks, the preview on a copy, the probe, rollback from the live values), `install_system_gen.sh` (the tools plan,
the generation build, the healthy rerun, the execution check, prune) and `install_system_check.sh` (run inside a generation as an
ordinary account; prints `ok` or the tool that did not run).

- **May depend on:** `lib/core/` and the other CLI contexts as `bin/git-secret-guard` loads them.
- **Never loaded by the hook.**
