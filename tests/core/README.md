# tests/core: the shared kernel

Tests of `lib/core/`: `test_common.sh` (settings, paths, the `ui_*` helpers), `test_llm_locate.sh` (adapter selection, Claude's
platform-specific descriptor, lookup, link resolution, and trust checks including Linux private groups and macOS group-writable refusal),
`test_llm_settings.sh` (the LLM check's settings file: every validation rule, rewrite under the lock, cooldown, cause texts, the outcome record, the repository opt-out and the notice),
`test_platform_fill.sh` (the once-per-process `uname` answers) and
`test_state.sh` (the state file, and the folders install runs programs from, `gsg_exec_*`).

The unknown-gid and another-account primary-group cases need root on Linux to set the fixture's group.

- **Covers:** `lib/core/`.
- **Helpers owned:** none. The tests load only `tests/support/lib.sh`.
- **Runs:** `tests/run.sh tests/core`.
