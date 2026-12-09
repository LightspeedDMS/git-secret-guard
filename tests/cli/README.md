# tests/cli: the command line

`test_cli.sh` tests `bin/git-secret-guard` and its help text, the location walk it shares with `hooks/secret-scan` (links, the hop
bound, a drive-letter path with backslashes as `cmd`'s `%~dp0` gives it), and on Windows only the real `bin\git-secret-guard.cmd`
started from `cmd.exe`; `test_cli_interrupt.sh` tests what it says when ctrl-c arrives while it starts; `test_llm_scan_cmd.sh` tests `git-secret-guard llm-scan`
(each subcommand's saved setting, the rejected arguments and the save failures, the main state file left alone).

- **Covers:** `lib/cli/`, `bin/git-secret-guard` and `bin/git-secret-guard.cmd`.
- **Helpers owned:** none. `test_cli.sh` loads `tests/support/lib.sh` and `tests/support/lifecycle.sh`; `test_cli_interrupt.sh` loads only `tests/support/lib.sh`.
- **Runs:** `tests/run.sh tests/cli`.
