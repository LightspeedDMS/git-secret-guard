# lib/cli: the command line's own text and one command

`usage.md` is the help text `cli_usage` in `bin/git-secret-guard` prints. `llm_scan.sh` is the logic of
`git-secret-guard llm-scan enable|disable|timeout|cli`: argument checks, the save through `llm_settings_apply` of
`lib/core/llm-settings.sh` and the messages. Argument parsing of the other commands lives in `bin/git-secret-guard`, except `scan`'s
(`audit_scan_run` in `lib/audit/scan.sh`), and `--system`'s: `system_cli.sh` (#87) holds `system_wants` (install, uninstall, status,
doctor or update with an argument `--system`) and `system_main`, the `--system` flag matrix (usage errors first, then the privilege
check: root, or an administrator on Windows, which only the clean start of `bin/git-secret-guard` grants; `status --system` needs
none) and its dispatch: install and uninstall to `lib/install/install_system*.sh`, status and doctor to `lib/inspect/system_*.sh`,
`update --system` (#188) to `lib/autoupdate/sysupdate.sh`.

- **May depend on:** `lib/core/` and `usage_error` of `bin/git-secret-guard`. `llm_scan.sh` runs only inside that script;
  `system_cli.sh` also calls `lib/install/`, `lib/inspect/` and `lib/autoupdate/`.
