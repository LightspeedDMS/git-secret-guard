# lib/cli: the command line's own text and one command

CLI only. `usage.md` is the help text `cli_usage` in `bin/git-secret-guard` prints. `llm_scan.sh` is the logic of
`git-secret-guard llm-scan enable|disable|timeout|cli`: argument checks, the save through `llm_settings_apply` of
`lib/core/llm-settings.sh` and the messages. Argument parsing of the other commands lives in `bin/git-secret-guard`.

- **May depend on:** `lib/core/` and `usage_error` of `bin/git-secret-guard`. `llm_scan.sh` runs only inside that script.
