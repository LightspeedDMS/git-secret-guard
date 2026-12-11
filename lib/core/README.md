# lib/core: the shared kernel

Used by the hook and the CLI. Holds `common.sh` (constants, `load_settings`, the hook file lists `GSG_HOOK_LIBS` and
`GSG_HOOK_FILES`, the `ui_*` helpers), `proc.sh` (process groups, supervisor), `state.sh` (the state record and the per-run folders that install and doctor run programs from:
`gsg_exec_dir`, `gsg_exec_drop`, `gsg_exec_cleanup`, `gsg_exec_prune`, #101), `message.sh`
(the commit message check), `llm-settings.sh` and `llm-notice.md` (the LLM check's settings).

- **LLM check settings.** `llm-settings.sh` needs `common.sh` and `llm-cli/registry.sh` sourced first (it refuses to load otherwise); `llm-cli/claude.sh`
  is needed for `llm_adapter_display`. It holds the settings file `llm-scan` in the state dir (`llm_settings_read` validates it: rc 0 read or absent, 1 unreadable, 2 malformed; the file is opened once and read as one snapshot, counted in bytes, and a NUL byte or a size of 13,065 bytes or more is malformed; the folder is always `state_dir_path`, never an inherited `GSG_STATE_DIR`;
  `llm_settings_apply OP` (`enable`, `disable`, `reenable` for install: `enabled=1`, cooldowns kept, rc 4 when not off, and the other operations) rewrites it under the `llm-scan.lock` folder, bounded by `GSG_LLM_LOCK_TRIES` and `GSG_LLM_LOCK_POLL`, from a temp file and a rename),
  the cooldown reader `llm_cooldown_get`, the cause texts `llm_cause_text`, the outcome record `llm-scan.last` (`llm_record_write` and `llm_record_read`, nine fixed lines
  holding only epochs, counts and the words of the failure model), the repository opt-out `llm_optout_read` (`git config --local --type=bool gsg.llmScan`), and the
  first-use notice `llm_notice_text` (text in `llm-notice.md`, revision `GSG_LLM_NOTICE_REV`). The CLI (`lib/cli/llm_scan.sh`), status and doctor
  (`lib/inspect/llm_status.sh`) and install (`lib/install/install_llm_notice.sh`) call it.

- **Commit identity.** `git_identity_read` in [common.sh](common.sh) reads each Git author or committer identity into
  `GSG_IDENT_NAME`, `GSG_IDENT_EMAIL`, and `GSG_IDENT_FULL`. The commit-message scanner scans the full identity. The LLM
  answer checker uses the same fields to filter identity findings.
- **LLM CLI lookup.** Source `common.sh`, `llm-cli/registry.sh`, `llm-cli/claude.sh`, and `llm-locate.sh` in that order.
  The first name in `GSG_LLM_CLIS` is the default adapter. In `llm-cli/claude.sh`, `llm_cli_claude_describe` reads the filled platform
  cache and sets `LLM_CLI_DISPLAY`, `LLM_CLI_NAMES`, and `LLM_CLI_KNOWN_DIRS` without I/O. The locator expands the
  `HOME/` and `APPDATA/` directory placeholders.
  Call `llm_locate NAME [EXCLUDED_ROOT...]` with a registered adapter name and the absolute paths of the work tree, Git directory,
  and common directory as applicable. It checks absolute PATH entries before known install directories and takes the first candidate's verdict.
  `REPLY` holds the physical executable path for return code 0, a not-found reason for 1, or a refusal reason for 2.
  Unregistered names and unavailable descriptors are refused before lookup.
  Unix checks the target, its holding directory, and each link's holding directory. Each must be owned by the current user
  or root. World-writable entries are refused. On Linux, a group-writable entry is accepted only if its group is the owner's
  primary group, the explicit member list is empty or names only the owner, and no other account has that primary group.
  The locator uses `/usr/bin/getent -s files` for local lookups and refuses the entry if it cannot verify the group.
  macOS and other Unix platforms refuse group-writable entries.
  Git for Windows compares repository paths in long form without regard to case and skips ownership, mode and ACL checks.
  For each link hop it converts the physical parent directory to long form and appends the entry name before checking the exclusion roots.
  A Windows `.cmd` target must be a regular file. An `.exe` target must also pass the executable check.

- **May depend on:** nothing outside `lib/core/`. A core file never `source`s a file of another context. The one reference
  outward is a run target, not a source: `proc.sh` starts `lib/scan/run-scanner.sh` by path.
- **Hook loading:** `hooks/secret-scan` sources `core/common.sh` first, then each entry of `GSG_HOOK_LIBS` (`core/proc.sh`,
  `core/message.sh`, `core/llm-cli/registry.sh` and `core/llm-settings.sh` among them; `core/llm-notice.md` is in `GSG_HOOK_FILES`). Everything the hook loads sits under `lib/core/` or `lib/scan/`.
- **Enforced by:** `tests/project/test_quality.sh` (`test_lib_core_sources_nothing_outside_lib_core`,
  `test_the_hook_lists_name_only_files_under_lib_core_and_lib_scan`).
