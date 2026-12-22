# lib/platform: operating system specifics

CLI only. `brew.sh` (the Homebrew bootstrap, bash 3.2 safe, loaded first), `launchd.sh` (macOS agents), `schtasks.sh` and
`winupdate.sh` (Windows scheduled update), `macpath.sh` (the macOS startup-file block that puts the CLI folder on `PATH`, and its undo),
`winpath.sh` (the adapter to the Windows user `Path`: it runs `bin/gsg-path.ps1` in Windows PowerShell 5.1; its `win_powershell` is the one
PowerShell start, with its limit and flags, that `win_system.sh` uses too) and `wsl.sh` (WSL notices and pins).
For the macOS machine-wide install of #189 ([system-install-macos.md](../../docs/system-install-macos.md)): `brew_system.sh` (the
Homebrew owner record and the prefix verdict; bash 3.2 safe, the clean start loads it after `brew.sh`) and `dscl.sh` (the local
accounts as passwd lines for `doctor --system`).
For the Windows one of #190 ([system-install-windows.md](../../docs/system-install-windows.md)): `win_system.sh` (the `win_*` bodies behind
the `sys_*` functions, through `bin/gsg-system.ps1`), `win_accounts.sh` (the accounts and audit workers of `doctor --system`) and
`win_task_worker.sh` (what a one-time task runs, started as a program and never sourced).

- **May depend on:** `lib/core/`, and the other CLI contexts as `bin/git-secret-guard` loads them. `brew.sh` sources nothing.
- **Never loaded by the hook.**
