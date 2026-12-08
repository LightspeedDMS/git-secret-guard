# lib/core: the shared kernel

Used by the hook and the CLI. Holds `common.sh` (constants, `load_settings`, the hook file lists `GSG_HOOK_LIBS` and
`GSG_HOOK_FILES`, the `ui_*` helpers), `proc.sh` (process groups, supervisor), `state.sh` (the state record and the per-run folders that install and doctor run programs from:
`gsg_exec_dir`, `gsg_exec_drop`, `gsg_exec_cleanup`, `gsg_exec_prune`, #101), `message.sh`
(the commit message check).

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
- **Hook loading:** `hooks/secret-scan` sources `core/common.sh` first, then each entry of `GSG_HOOK_LIBS` (`core/proc.sh` and
  `core/message.sh` among them). Everything the hook loads sits under `lib/core/` or `lib/scan/`.
- **Enforced by:** `tests/project/test_quality.sh` (`test_lib_core_sources_nothing_outside_lib_core`,
  `test_the_hook_lists_name_only_files_under_lib_core_and_lib_scan`).
