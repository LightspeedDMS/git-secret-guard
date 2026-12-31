# lib/install: install, uninstall and their tools

CLI only. What each file holds (the behaviour: [install.md](../../docs/install.md), the machine-wide install:
[system-install.md](../../docs/system-install.md)):

- `install.sh`: the install flow and the share copy.
- `install_tools.sh`, `tools.sh`: the scanner and jq binaries from `tools.lock`.
- `uninstall.sh`: uninstall.
- `hookspath.sh`: `core.hooksPath` handling and the hook listing probe `status` and `doctor` share.
- `install_path.sh`: the CLI folder on `PATH` (install's plan, apply and report, uninstall's undo).
- `install_created.sh`: the files and directories install brings into being, their record and uninstall's removal of the empty ones.
- `install_cmd.sh`: the Windows `.cmd` front end written at install time.
- `install_release_key.sh` (#104): the release key lines, the isolated `git verify-tag` arguments `update` uses too, and install's
  ssh-keygen probe, key precheck, tag check, record and report ([signed releases](../../docs/auto-update.md#signed-releases)).
- `allowed_signers`: data, not code: the project's public release key or keys.
- `install_release_record.sh` (#128): `<state dir>/release`, its reader and the `release key:` and `installed release` lines.
- `install_llm_notice.sh`: the LLM check's first-use notice and `uninstall_llm_files`.
- `install_reenable.sh` (#148): the re-enable pass at the end of install, `<state dir>/reenabled` and its reader
  ([install.md](../../docs/install.md#what-install-does), Re-enable).

The machine-wide install (`install --system`; #87 Linux, #189 macOS, #190 Windows with its bodies in `lib/platform/win_system.sh`):

- `install_system_paths.sh`: the machine paths, the non-root test seam, the protected-path and source tree checks, the trusted folders,
  `sys_close_fds`.
- `install_system_start.sh`: `system_start_verify`, run by the clean start of `bin/git-secret-guard`.
- `install_system_git.sh`: the trusted git >= 2.54 and the system config with its includes, managed keys and switches.
- `install_system.sh`: `system_install_run`.
- `install_system_uninstall.sh`: `system_uninstall_run`.
- `install_system_lock.sh`: the machine lock, the state and pending records and the keys of the #188 records.
- `install_system_update.sh` (#188): the let-in of `update --system`'s child install, `SYS_UPDATE_CHILD`.
- `install_system_config.sh`: one `git config` write per managed key, the preview, the probe, rollback.
- `install_system_gen.sh`: the tools plan, the generation build, the healthy rerun, the execution check, prune.
- `install_system_check.sh`: run inside a generation as an ordinary account; prints `ok` or the tool that did not run.

- **May depend on:** `lib/core/` and the other CLI contexts as `bin/git-secret-guard` loads them.
- **Never loaded by the hook.**
