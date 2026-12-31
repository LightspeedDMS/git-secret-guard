# git-secret-guard

[![tests](https://github.com/LightspeedDMS/git-secret-guard/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/LightspeedDMS/git-secret-guard/actions/workflows/tests.yml?query=branch%3Amain)

A global git hook that scans staged changes, added file paths, commit messages, and author and committer identities
for secrets. Findings from either scanner block the commit.
[TruffleHog](https://github.com/trufflesecurity/trufflehog) · [Betterleaks](https://github.com/betterleaks/betterleaks) · [Scan coverage and limits](docs/scan.md#limits).

- **Global and additive.** It is a git config-based hook (git 2.54+), so it covers every repository of your user, including ones cloned
  later, unless one switches it off (`doctor` lists those), alongside the hooks a repository brings (husky, the pre-commit
  framework, `.git/hooks`).
- **Pattern scans fail closed.** A missing scanner, broken scanner settings or a scanner error blocks the commit.
- **LLM check, on by default.** Eligible staged changes go to the provider of the local CLI (`claude`): [docs/llm-scan.md](docs/llm-scan.md).
- **Whole-repository scan.** `git-secret-guard scan` runs both scanners and the LLM check over every commit on every branch,
  the commit messages, the identities and the uncommitted work, and prints one report: [docs/audit.md](docs/audit.md).
- **Never prints a secret.** Commit findings name the scanner, rule, file and line, never the value; `scan` masks it.
- **Pinned, verified tools.** The scanners are downloaded at the versions in `tools.lock` and checked by SHA-256.
- **Coverage report.** `doctor` finds the repositories and git installs on the machine that are not protected, and why.

## Requirements

| Platform | You need | `install` handles |
|---|---|---|
| Linux x86_64 / arm64 | bash 4.4+, `jq` 1.6 or newer, `setsid`, `timeout`, `awk`, `curl`, `tar` | an old or missing git on RHEL, Rocky, AlmaLinux, Fedora, Ubuntu and Debian, if you agree |
| macOS arm64 | Homebrew | bash 4.4+, `coreutils`, `util-linux`, `jq` and git, with Homebrew |
| macOS x86_64 (Intel) | Homebrew, set up by hand | the same as arm64 (tested on macOS 12.7.6): [Homebrew on an Intel Mac](docs/platforms.md#homebrew-on-an-intel-mac) |
| Windows x86_64 | [Git for Windows](https://git-scm.com/download/win) | `jq`, and an upgrade of Git for Windows if you agree |
| WSL | as Linux | as Linux; WSL and Windows are separate git setups |

**git 2.54 or newer must be first on `PATH`**: older git ignores config hooks without a word. Tested versions, the git
upgrade per platform and the known platform limits: [docs/platforms.md](docs/platforms.md).

## Quick start

```bash
# Linux, macOS, WSL
curl -fsSL https://github.com/LightspeedDMS/git-secret-guard/releases/latest/download/install.sh | bash
```

```powershell
# Windows PowerShell
irm https://github.com/LightspeedDMS/git-secret-guard/releases/latest/download/install.ps1 | iex
```

It clones the newest release to `~/.local/src/git-secret-guard`, installs it with auto-update (one plain install if that does not
finish; sets up SmartGit and GitHub Desktop when present), then runs `status` and `doctor`; run it again to upgrade. To check the
script against `SHA256SUMS` before running it, and for steps, exit codes and settings: [the one-line install](docs/install.md#the-one-line-install).
**Or by hand:**

```bash
git clone https://github.com/LightspeedDMS/git-secret-guard.git
cd git-secret-guard
bin/git-secret-guard install --auto-update   # Windows PowerShell or cmd: bin\git-secret-guard.cmd install --auto-update
```

`install` places the pinned scanners and the `git-secret-guard` command in `~/.local/bin` and adds the hook to your global git
config; it refuses to replace a global `core.hooksPath` unless you pass `--replace-hooks-path`. `PATH` setup, every flag and step: [docs/install.md](docs/install.md).

**`--auto-update` is the recommended install** (Linux, macOS and Windows): an hourly job of your own user fetches this clone,
fast-forwards it to the newest tag `vX.Y.Z` on `main` signed by a recorded release key and installs that, so keep the clone
where it is. Where that job cannot run, use plain `install`: [how](docs/auto-update.md#auto-update---auto-update-and-update).

## Usage

```bash
git commit ...                      # scanned automatically
git-secret-guard status             # what is installed and what git resolves; exit 1 on any MISMATCH or MISSING
git-secret-guard doctor             # which repositories and gits on this machine are not protected, and why
git-secret-guard scan [<repo>]      # check a repository's whole history and uncommitted work (text, JSON or SARIF)
git-secret-guard llm-scan disable   # turn off the LLM check (enable, disable, timeout, cli)
git-secret-guard uninstall          # undo what install changed; the scanners stay unless --remove-tools
git-secret-guard help               # every command and flag, llm-scan's too
```

A clean commit prints one pass line, so a scan that ran can be told from a hook that never ran:

```
git-secret-guard: scanned 2 files, 3 added lines (betterleaks 1.9.0; trufflehog 3.99.2 at commit-msg): no findings, 2s
```

A blocked commit lists each finding without its value. While `doctor` has a coverage problem on record, each commit also
ends with a reminder such as `1 coverage problem still open`; it never changes the commit's outcome. Output, settings and internals: [docs/scan.md](docs/scan.md); the coverage report: [docs/doctor.md](docs/doctor.md).

**Before you publish a repository, run `git-secret-guard scan`**: the hook guards new commits, but a secret that got in earlier
is still in the history. `scan` changes nothing in the repository, lists a step that fails as a gap and goes on, exits 0 clean, 1 findings,
3 incomplete, and `--dry-run` first shows what its LLM check would send and cost: [docs/audit.md](docs/audit.md).

## False positives

| To skip | Do this |
|---|---|
| Paths | Add `<glob>  # <reason>` lines to `.secret-scan-ignore` at the repository root |
| One line | Put `trufflehog:ignore gitleaks:allow` on it (each marker mutes only its own tool) |
| betterleaks rules or findings | Commit a `.gitleaks.toml` or `.gitleaksignore` |
| LLM check findings or paths | Commit a `.sensitive-info-allow` ([docs/llm-allow.md](docs/llm-allow.md)) |
| One commit | `git commit --no-verify` |

Exemptions are read from the last commit (HEAD), so a commit cannot exempt itself: commit them first. Details: [docs/exemptions.md](docs/exemptions.md); recipes per scanner: [trufflehog](docs/exemptions-trufflehog.md), [betterleaks](docs/exemptions-betterleaks.md), [LLM check](docs/exemptions-llm.md).

## Limits

- A git older than 2.54 ignores config hooks: check the git your IDE or GUI client bundles
  ([SmartGit](docs/smartgit.md), [GitHub Desktop on Linux](docs/install.md#github-desktop-on-linux---dont-link-desktop-git-and-unlink-desktop-git));
  `install` sets up both by itself.
- Merge scans check added lines relative to every parent. Reverts, cherry-picks, `git am`, `rebase -i` picks, squashes and fixups,
  tags and notes fall outside these checks. [Coverage by Git command](docs/scan.md#the-commit-message).
- Binary files, including UTF-16 text, are not scanned.
- The pattern scanners run without credential verification and block PII too (US SSN, credit cards, IBAN, phone numbers), with limits;
  a HEAD `.gitleaks.toml` that loads turns them off ([PII rules](docs/scan.md#pii-rules), [accepting a PII false positive](docs/exemptions.md#accepting-a-pii-false-positive)).
- Each commit waits for both scans, the LLM step up to its timeout: [time per commit](docs/llm-scan.md#limits-and-commit-outcomes).
- The full list: [docs/scan.md#limits](docs/scan.md#limits).

## Documentation

| Doc | Covers |
|---|---|
| [docs/architecture.md](docs/architecture.md) | how the parts fit together: the commit path, the CLI, `lib/`, the trust model, the platforms |
| [docs/install.md](docs/install.md) | install, upgrade, uninstall, `status`, the `core.hooksPath` takeover, GitHub Desktop on Linux; auto-update and signed releases: [docs/auto-update.md](docs/auto-update.md); rare cases: [docs/rarities.md](docs/rarities.md); the machine-wide install for every account (`--system`, as root or administrator): [docs/system-install.md](docs/system-install.md) (macOS with Homebrew Git: [docs/system-install-macos.md](docs/system-install-macos.md); Windows: [docs/system-install-windows.md](docs/system-install-windows.md)) |
| [docs/scan.md](docs/scan.md) | how a scan runs, its output, the settings file, signals, Git LFS, the scan's limits; scanning a whole repository's history and work tree with `git-secret-guard scan`: [docs/audit.md](docs/audit.md) |
| [docs/llm-scan.md](docs/llm-scan.md) | what the LLM check sends, controls, warnings and outcomes; the Claude Code fact check: [docs/llm-claude-code.md](docs/llm-claude-code.md) |
| [docs/exemptions.md](docs/exemptions.md) | `.secret-scan-ignore`, inline markers, betterleaks config, local switches, and the per-scanner exemption recipes |
| [docs/doctor.md](docs/doctor.md) | the coverage report, its checks and exit status, the weekly timer |
| [docs/platforms.md](docs/platforms.md) | supported platforms and the git upgrade on Linux, macOS, Windows and WSL |
| [docs/smartgit.md](docs/smartgit.md) | using SmartGit with a git 2.54+ instead of its bundled git, and installing Git LFS |
| [docs/platform-testing.md](docs/platform-testing.md) | how each platform is tested: containers, VMs, CI on real platforms, recorded results |
| [docs/bypass-detection-scenarios.md](docs/bypass-detection-scenarios.md) | the bypass and detection scenario catalog and what the hook answers; the checks left to Security and IT: [docs/rollout-checklist.md](docs/rollout-checklist.md) |
| [CONTRIBUTING.md](CONTRIBUTING.md) | development setup, running the tests, rules for changes, signing off commits ([DCO.txt](DCO.txt)); maintainers and the release key: [docs/maintainers.md](docs/maintainers.md) |
| [SECURITY.md](SECURITY.md) | how to report a vulnerability privately |
| [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) | how people working on the project treat each other, and how to report a problem privately |
| [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES) | the third-party components `install` downloads |

## License and maintainers

Licensed under the terms in [LICENSE](LICENSE). Maintained by [jsbattig](https://github.com/jsbattig) (Lightspeed DMS) and
[juanpio](https://github.com/juanpio). Report vulnerabilities as described in [SECURITY.md](SECURITY.md), not in a public issue. Release tags are signed with one of the maintainers' SSH release keys, `SHA256:DKB1cIwLk+isQU9zjk+Xu4vCaAgwljl91HCYw5oK7m4` or `SHA256:PQtGs8JfuDxv6jAI2uGF2JjAfgSbNaF4Mudl6epufJc` ([verifying a release](docs/auto-update.md#signed-releases)).
