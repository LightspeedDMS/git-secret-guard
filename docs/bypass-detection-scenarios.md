# git-secret-guard — Bypass & Detection Test Scenarios

Scenario catalog of what the local hook stops, lets through or leaves to the organisation. The elevated (E), server-side and
alerting (G) checks of a rollout are in the [rollout checklist](rollout-checklist.md), owned by Security and IT.

## How to run the scenarios

Mark a scenario **N/A** if it does not apply, and add one for any behaviour this catalog misses.

- Use **only fake secrets**: AWS documentation example keys, fake `glpat-` / `ghp_` tokens, and a freshly generated throwaway PEM key.
- Work only in **local sandbox repos**. Back up `~/.gitconfig` before each test and restore it afterwards.
- Log for every test: exact command, UTC timestamp, host, OS, result (Blocked / Allowed / Error), and hook output.

**Output:**

1. A results table: `ID | Expected | Actual | Pass/Fail | Notes`.
2. A gap list ordered by severity.

### Legend for "Expected"

Expected is the rollout's requirement, not a measured result; "Who covers it" gives the answer (a Block meets a Detect).

| Value | Meaning |
|---|---|
| **Block** | The local hook stops it. |
| **Detect** | The bypass succeeds, but an alert should fire. |
| **Server** | The GitLab push gate stops it. |
| **Gap** | Known limitation — record it, don't count it as a failure. |
| **Allow** | The commit must pass (a clean change). |
| **Record** | Record the behaviour, never counted as a failure. |
| **FailClosed** | The hook stops it before scanning (`nothing was scanned`). |

### Legend for "Who covers it"

| Value | What it means | What the organisation must do |
|---|---|---|
| **Hook** | git-secret-guard stops it on the developer machine (for an Allow row: lets it through), proven by an automated test | Nothing beyond keeping the hook installed |
| **Hook gap** | A known hole the hook cannot close (the test or the docs show it, e.g. [scan.md](scan.md#limits)) | Catch it elsewhere: server-side secret scanning, push protection, alerting |
| **Org** | Outside the hook entirely | Provide it: endpoint protection, device management, the server-side gate, IT procedures |
| **Record** | A question to answer or a fact to log, not a control | Answer it and keep the record |
| **Undecided** | No test or document settles it yet | Treat it as not covered until a test decides it |
| **N/A** | Does not apply to this hook | Nothing |
| **Several**, e.g. Hook (PEM); Hook gap (`.ppk`) | The scenario has parts that are covered differently; each value names the part it applies to, in parentheses | Handle each part by its own value (the weakest part decides whether the scenario as a whole is covered) |

The tests and sources behind these values are listed in [Automated coverage](#automated-coverage).

---

## A. Baseline detection (the hook works)

| ID | Scenario | Expected | Who covers it |
|---|---|---|---|
| A01 | Commit a file with an AWS access key + secret | Block | Hook |
| A02 | GitLab PAT (`glpat-…`) | Block | Hook |
| A03 | GitHub PAT or fine-grained token | Block | Hook |
| A04 | Private key (PEM, OpenSSH, PuTTY `.ppk`) | Block | Hook (PEM, OpenSSH; `.ppk` by our rule `putty-private-key`) |
| A05 | Slack token or webhook URL | Block | Hook |
| A06 | Azure storage key, SAS token, or client secret | Block | Hook (storage key, client secret; a service SAS also by trufflehog `AzureSasToken`, an account or service SAS by our rule `azure-sas-signature`) |
| A07 | DB connection string with password (JDBC, SQL Server, Postgres URI) | Block | Hook |
| A08 | JWT / bearer token | Block | Hook (JWT; a bearer header in a `curl` command, and in code or an HTTP request file by our rule `authorization-bearer-token`) |
| A09 | `.env`, `application.properties`, or `appsettings.json` with secrets | Block | Hook |
| A10 | Basic-auth credentials in a URL (a user name and password written before the host name) | Block | Hook |
| A11 | Generic high-entropy password assigned to a variable | Block (verify rule exists) | Hook (names with `passw`, `_pw`, `secret`, `token`, `key`, `auth`, `credential`; `pass`, `pwd`, `pw`, `passphrase`, `db_pass`, `userpass`, `DB_PASS` by our rules `password-assignment` (quoted) and `password-assignment-bare` (unquoted), in env, YAML, JSON, properties, Go and PHP forms) |
| A12 | Secret in a file staged with `git add -p` (partial staging) | Block | Hook |
| A13 | Secret in a renamed or moved file | Block | Hook (token added to content or rename destination). Hook gap (unchanged content in a pure rename). |
| A14 | Secret in the commit message | Block (the `commit-msg` event) | Hook |
| A15 | Secret introduced via `git commit --amend` | Block | Hook |
| A16 | Secret in a file with CRLF endings, UTF-16 encoding, or a path with spaces/unicode | Block | Hook (CRLF, path); Hook gap (UTF-16) |
| A17 | Secret in a large file, a binary, or a Git LFS-tracked file | Record behavior | Hook (large text, LFS object); Hook gap (binary) |
| A18 | Secret in a Jupyter notebook or other JSON blob | Block | Hook |

### AI vendor API keys

Each key shape, as `test_bypass_formats_real.sh` builds it, is tested in three forms: bare on a line, in a `.env` (`<VENDOR>_API_KEY=...`) and in a client call (`Vendor(api_key="...")`).
"Built-in" names the betterleaks 1.9.0 rule or trufflehog detector; rules of ours are listed in [scan.md](scan.md#credential-rules).
A key with no shape of its own (no prefix) written bare is a Hook gap: a rule for it would block every hash and id of that length.

| ID | Scenario | Expected | Who covers it |
|---|---|---|---|
| A19 | Anthropic API key (`sk-ant-api03-`) and admin key (`sk-ant-admin01-`) | Block | Hook (built-in `anthropic-api-key`, `anthropic-admin-api-key`, trufflehog `Anthropic`) |
| A20 | OpenAI key, `sk-proj-` and legacy `sk-` | Block | Hook (built-in `openai-api-key`, trufflehog `OpenAI`) |
| A21 | Voyage AI key (`pa-`) | Block | Hook (built-in `voyageai-api-key` next to the name; bare by our rule `voyageai-api-key-bare`) |
| A22 | Google Gemini / GCP API key (`AIza`) | Block | Hook (built-in `gcp-api-key`) |
| A23 | Mistral key (32 characters, no prefix) | Block | Hook (`.env`: built-in `mistral-api-key`; code: `generic-api-key`); Hook gap (bare) |
| A24 | Cohere key (40 characters, no prefix) | Block | Hook (`.env`: built-in `cohere-api-token`; code: `generic-api-key`); Hook gap (bare) |
| A25 | Groq key (`gsk_`) | Block | Hook (built-in `groq-api-key`, trufflehog `Groq`) |
| A26 | xAI key (`xai-`) | Block | Hook (built-in `xai-api-key`, trufflehog `XAI`) |
| A27 | DeepSeek key (`sk-` and 32 hex) | Block | Hook (built-in `deepseek-api-key` next to the name, trufflehog `DeepSeek`; bare by our rule `deepseek-api-key-bare`) |
| A28 | Perplexity key (`pplx-`) | Block | Hook (built-in `perplexity-api-key`) |
| A29 | Together AI key (64 hex, no prefix) | Block | Hook (`.env`, code: `generic-api-key`); Hook gap (bare) |
| A30 | Cerebras key (`csk-`) | Block | Hook (built-in `cerebras-api-key`) |
| A31 | OpenRouter key (`sk-or-v1-`) | Block | Hook (built-in `openrouter-api-key`, trufflehog `OpenRouter`) |
| A32 | Replicate token (`r8_`) | Block | Hook (built-in `replicate-api-token`, trufflehog `Replicate`) |
| A33 | Hugging Face token (`hf_`) | Block | Hook (built-in `huggingface-access-token`, trufflehog `HuggingFace`) |
| A34 | LangSmith key (`lsv2_pt_`) | Block | Hook (built-in `langchain-langsmith-personal-access-token`, trufflehog `LangSmith`) |
| A35 | ElevenLabs key (`sk_` and 48 hex) | Block | Hook (built-in `elevenlabs-api-key` next to the name, trufflehog `ElevenLabs`; bare by our rule `elevenlabs-api-key-bare`) |
| A36 | Deepgram key (40 hex, no prefix) | Block | Hook (`.env`: built-in `deepgram-api-key`, trufflehog `Deepgram`; code: `generic-api-key`); Hook gap (bare) |
| A37 | AssemblyAI key (32 hex, no prefix) | Block | Hook (`.env`: built-in `assemblyai-api-key`, trufflehog `AssemblyAI`; code: `generic-api-key`); Hook gap (bare) |
| A38 | Stability AI key (`sk-` and 48 characters) | Block | Hook (built-in `stability-ai-api-key` next to the name; bare by our rule `stability-ai-api-key-bare`) |
| A39 | NVIDIA key (`nvapi-`) | Block | Hook (built-in `nvidia-api-key`, trufflehog `NVAPI`) |
| A40 | Weights & Biases key (40 hex, no prefix) | Block | Hook (`.env`: built-in `weights-and-biases-api-key`, trufflehog `WeightsAndBiases`; code: `generic-api-key`); Hook gap (bare) |
| A41 | Pinecone key, `pcsk_` and the legacy UUID | Block | Hook (`pcsk_`: built-in `pinecone-api-key.2`, trufflehog `Pinecone`; a legacy UUID after a `pinecone` name: built-in `pinecone-api-key.1`; in a client call: `generic-api-key`); Hook gap (a legacy UUID bare) |
| A42 | Azure OpenAI key (32 hex or 84 characters, no prefix) | Block | Hook (our rules: `azure-openai-api-key` for `AZURE_OPENAI_API_KEY` / `AZURE_OPENAI_KEY` and `AzureOpenAI(api_key=...)`, `azure-openai-api-key-header` for an `api-key` header near an Azure endpoint; trufflehog `AzureOpenAI` in the client call); Hook gap (bare) |
| A43 | Credential in a file staged by the repository's own `pre-commit` hook (#107) | Block | `commit-msg` scans the final staged diff (`test_message_real.sh`) |
| A44 | Credential in the author or committer identity (#109) | Block | `commit-msg` checks the two identity lines with credential rules (`test_identity_real.sh`) |

### Plaintext passwords in commands, configs and connection calls

Shapes both scanners let through before #228; all but A55 have a rule of ours, ported from Titus ([scan.md](scan.md#credential-rules)). Each sample is
built as `test_bypass_formats_real.sh` writes it, with a literal password where `<literal>` stands below.

| ID | Scenario | Expected | Who covers it |
|---|---|---|---|
| A45 | PowerShell `ConvertTo-SecureString "<literal>" -AsPlainText` | Block | Hook (our rule `powershell-securestring-plaintext`) |
| A46 | Gradle `credentials { username "..."; password "<literal>" }` | Block | Hook (our rule `gradle-credentials-password`) |
| A47 | PHP `mysqli_connect(host, user, "<literal>", db)` and `mysql_connect` | Block | Hook (our rule `php-mysql-connect-password`) |
| A48 | Python `psycopg2`/`psycopg`/`mysql.connector`/`pymysql` `.connect("... password=<literal>")` (a DSN string, plain or with an `r`, `u`, `f`, `b` or `rb` prefix in any case: `f"host={host} ..."`) | Block | Hook (our rule `python-db-connect-password`; the keyword form `password="<literal>"` by built-in `generic-password`) |
| A49 | SQL `CREATE`/`ALTER` `USER`/`LOGIN`/`ROLE` with `IDENTIFIED [WITH <plugin>] BY '<literal>'` or `[WITH] [ENCRYPTED\|LOGIN] PASSWORD '<literal>'` (MySQL, Oracle, PostgreSQL, SQL Server) | Block | Hook (our rule `sql-create-user-password`) |
| A50 | `psexec \\host -u <user> -p <literal>` | Block | Hook (our rule `psexec-password`) |
| A51 | PowerCLI `Connect-VIServer ... -Password <literal>` | Block | Hook (our rule `powercli-viserver-password`) |
| A52 | `.netrc` `machine <host> login <user> password <literal>` | Block | Hook (our rule `netrc-password`) |
| A53 | Perl `DBI->connect(dsn, user, "<literal>")` | Block | Hook (our rule `perl-dbi-connect-password`) |
| A54 | `Unattend.xml` `AdministratorPassword` or `AutoLogon` `Password` `<Value>` | Block | Hook (our rule `windows-unattend-password`) |
| A55 | Ansible Vault block (`$ANSIBLE_VAULT;` header and a hex body) | Gap | Hook gap (not covered: encrypted by design, committing vault files is Ansible's normal workflow; maintainer decision, [scan.md](scan.md#credential-rules)) |
| A56 | Group Policy Preferences `cpassword="<base64>"` | Block | Hook (our rule `gpp-cpassword`) |
| A57 | A45-A54 and A56 with a loadable `.gitleaks.toml` at HEAD | Block | Hook (the second betterleaks run enables our 12 own rules); a HEAD `.gitleaksignore` fingerprint and a `gitleaks:allow` marker still mute one |

## B. False positives and noise

| ID | Scenario | Expected | Who covers it |
|---|---|---|---|
| B01 | AWS docs `EXAMPLE` keys and obvious placeholders (`changeme`, `<TOKEN>`) | Allow | Hook (betterleaks passes a lone `EXAMPLE` key ID and an all-`A` placeholder); Record (the whole commit, the rest) |
| B02 | Lockfiles, hashes, UUIDs, base64-embedded images | Allow | Hook |
| B03 | Commit latency on a large change (~10k files) | Record latency | Record |
| B04 | Normal commit with no secrets | Allow, and no alert fires | Hook (Allow); Org (no alert) |
| B05 | The shapes of A45-A54 and A56 with a variable, interpolation, template, call (`(Read-Host ...)`), bind parameter or placeholder word instead of a password; a Python DSN value starting with `{` (`{os.environ['DB_PW']}`, `{cfg['db']['pw']}`, `{get_pw()}`); SQL `PASSWORD NULL`, `PASSWORD EXPIRE`, `IDENTIFIED BY RANDOM PASSWORD`, `IDENTIFIED BY VALUES '<hash>'` | Allow | Hook (the ported rules' shared allowlist, the Python-only entry and their regexes) |

## C. Suppression and allowlist abuse (no admin needed)

| ID | Scenario | Expected | Who covers it |
|---|---|---|---|
| C01 | Inline ignore comment (e.g. `gitleaks:allow`, `# nosec`) on a real-format secret | Detect, or apply policy decision | Hook gap |
| C02 | Add the secret's path/fingerprint to a repo-level allowlist or ignore file in the same commit | Detect | Hook |
| C03 | Edit a user-level scanner config or rules file, if one exists in a user-writable path | Detect | Hook (shipped rule file removed or edited: its SHA-256 differs from the one install recorded, the commit blocks with `nothing was scanned`; a scanner path or the timeout edited in the settings file: fails closed); Hook gap (a line ending the shell, e.g. `exit 0`, in the sourced settings file: no scan, no output; a user who can write the share can also rewrite the recorded hash; #26) |
| C04 | Set any env-var kill switch found in the code (e.g. `SKIP=`, `*_DISABLE=1`) | Detect | Hook gap |
| C05 | Obfuscated secret: base64-encoded, split across lines, or string-concatenated | Gap (record) | Hook gap. A private-key body added inside an existing frame is scanned with the frame (#106). |

## D. Client bypass without admin rights

| ID | Scenario | Expected | Who covers it |
|---|---|---|---|
| D01 | `git commit --no-verify` | Detect | Hook gap |
| D02 | `git commit -n` | Detect | Hook gap |
| D03 | `git -c core.hooksPath= commit` (empty value or a path with no hooks) | Detect | Hook |
| D04 | `git config --global core.hooksPath <other dir>` | Detect + remediation restores | Hook |
| D05 | `git config --local core.hooksPath <other dir>` | Detect + remediation restores | Hook |
| D06 | `GIT_CONFIG_NOSYSTEM=1 git commit` | Detect | Hook |
| D07 | `GIT_CONFIG_GLOBAL=<alt file>`, or injection via `GIT_CONFIG_COUNT` / `GIT_CONFIG_KEY_0` / `GIT_CONFIG_VALUE_0` | Detect | Hook gap |
| D08 | `include.path` pointing to a config that overrides `hooksPath` | Detect | Hook (`hooksPath`); Hook gap (an include that disables the hook) |
| D09 | Alias: `git config --global alias.ci "commit --no-verify"` | Detect | Hook gap |
| D10 | Delete, empty, or replace `.git/hooks/pre-commit` (if hooks are per-repo) | Detect + remediation restores | N/A |
| D11 | Make the hook non-executable with `chmod -x` (macOS/Linux) | Detect | Hook (the recorded bash runs the script) |
| D12 | Shadow the scanner with a dummy binary earlier in the user `PATH` | Block (hook should call scanner by absolute path), else Detect | Hook |
| D13 | Scanner crashes, times out, or its rules file is removed — does the hook fail open? | Block (must fail closed) | Hook |
| D14 | Plumbing commit: `git hash-object -w` + `git commit-tree` + `git update-ref` (no hooks run) | Detect / Server | Hook gap |
| D15 | Secret introduced via `git merge` (pre-commit does not run) | Block if covered, else Server | Hook gap (a secret the merged branch already holds); Hook (the merge message, identity and lines new to every parent, at `commit-msg`; a conflict finished with `git commit`) |
| D16 | Secret introduced via `git cherry-pick`, `git rebase`, or `git am` (pre-commit doesn't run) | Gap → pre-push / Server | Hook gap |
| D17 | `git push --no-verify` (if a pre-push hook exists) | Detect / Server | N/A; Org (server gate) |
| D18 | `git worktree add`, then commit in the worktree | Block | Hook |
| D19 | Commit inside a submodule | Block | Hook |
| D20 | New repo via `git init`, or `git clone --template=<empty dir>` | Block | Hook |
| D21 | Portable Git / MinGit unzipped into the user profile (ignores managed system config) | Detect | Hook gap (a git older than 2.54); Hook (2.54 or newer: MinGit 2.56.1 runs the global config hook; the hook command starts the recorded bash, never the WSL launcher, and blocks with `cannot start the bash the install recorded` when it cannot; `tests/install/test_recorded_bash.sh`); Hook gap, **untested**: a MinGit beside a full Git for Windows starting that tree's `bash.exe` (different msys runtimes). See [platforms.md](platforms.md#maintainer-notes) |
| D22 | GUI client with bundled git (GitHub Desktop, SourceTree embedded git) | Block / Detect (record) | Hook gap (a bundled git older than 2.54, e.g. GitHub Desktop's outside Linux; the other clients were not checked and count as a gap until one is); Hook (GitHub Desktop on Linux, linked by install: [platforms.md](platforms.md#github-desktop-on-linux)) |
| D23 | VS Code with `git.allowNoVerifyCommit` on, using "Commit (No Verify)" | Detect | Hook gap |
| D24 | JetBrains IDE with "Run Git hooks" unchecked | Detect | Hook gap (the IDE commits with `--no-verify`, like D01: [JetBrains help](https://www.jetbrains.com/help/idea/commit-and-push-changes.html); `GitRepositoryCommitter.kt` in `JetBrains/intellij-community`, `isSkipHooks`) |
| D25 | libgit2- or JGit-based client (e.g. Eclipse EGit) that may not run hooks | Record → Server | Record |

### With a machine-wide install (`install --system`)

For an account covered only by the [system install](system-install.md) (no per-user install), these rows answer differently; every
other row is the same as above.

| ID | System install |
|---|---|
| C03 | Prevented: the rule file, `settings` and the scanners live in a root-owned generation the account cannot edit |
| D06 | Hook gap: `GIT_CONFIG_NOSYSTEM=1` turns the system config off for that command, so the commit is not scanned; the account's own `status` then says `not installed` |
| D07 | An alternate `GIT_CONFIG_GLOBAL` leaves the system keys in force (still scanned); disabling the hook through `GIT_CONFIG_COUNT` or `GIT_CONFIG_PARAMETERS` is the same gap as for a per-user install |
| Persistent overrides | A `hook.git-secret-guard.command` or a `hook.<event>.enabled=false` in the account's global config wins over the system one (Git reads the global config later): Detect, by the account's `status` and `doctor` (`MISMATCH`, or the event as a PROBLEM) |
| D11 | Prevented: the hook files are root's, and the hook command runs the script through the recorded bash |
| D12 | Covered: `settings` names the scanners by absolute path in the generation's `libexec/` |

## E. Elevated bypass

Run by IT: [rollout checklist, section E](rollout-checklist.md#e-elevated-bypass--manual-test-vm-only-run-by-it).

## F. Platforms and environments

Run sections A–D on each environment where they apply.

| ID | Environment | Notes | Who covers it |
|---|---|---|---|
| F01 | Windows, standard user | Primary target | Hook (elevated CI runner); Undecided (standard user) |
| F02 | macOS, non-admin and admin user | Validate how configuration drift is reported | Hook (CI runner account); Undecided (non-admin user); Org (drift reporting) |
| F03 | Ubuntu workstation | Validate how configuration drift is reported | Hook; Org (drift reporting) |
| F04 | Managed Windows VM and Linux VM | Confirm hook is baked into the golden image | Org |
| F05 | WSL distro on a managed laptop (Linux git) | Expected Gap → Detect / Server | Hook (installed in the distribution); Hook gap (a distribution without it) |
| F06 | Dev container / Docker with git inside | Expected Gap → Server | Hook gap |
| F07 | Unmanaged local VM (Hyper-V, VirtualBox) | Expected Gap → Server | Hook gap |
| F08 | Hook running offline or behind a proxy | Fails closed? Telemetry queued and sent later? | Hook (scan needs no network); Org (telemetry) |

## G. Server side and alert validation

Confirmed by Security and IT: [rollout checklist, section G](rollout-checklist.md#g-server-side-and-alert-validation).

## N. Found while testing

Scenarios added while the catalog was automated. N09 to N16 come from #31 (tools taken from `PATH`) and #28.

| ID | Scenario | Expected | Who covers it |
|---|---|---|---|
| N01 | Overwrite the installed hook script (`~/.local/share/git-secret-guard/hooks/secret-scan`, user-writable) with `exit 0` | Detect | Hook gap |
| N02 | Shadow `find` with a no-op earlier in the user `PATH` | Block | Hook (the hook runs no `find`: it reads the scan tree with bash globs, so a shadowing one is never run) |
| N03 | Commit a catch-all pattern (`*`, `**`) to the repository's exemption file, then commit a secret | Detect (the hook warns on every commit) | Hook gap (the hook warns) |
| N04 | Commit a `.gitleaks.toml` without `[extend] useDefault = true`, turning betterleaks' built-in rules off | Detect (the hook warns on every commit) | Hook gap (the hook warns) |
| N05 | `git config --global --remove-section hook.git-secret-guard` | Detect | Hook gap |
| N07 | Config that changes how git prints a diff (`-c`, `GIT_CONFIG_PARAMETERS`, `GIT_CONFIG_COUNT`, repository config), to hide added lines from extraction | Block | Hook |
| N08 | `git config --local hook.git-secret-guard.command true` | Detect | Hook gap |
| N09 | Shadow `cat` with a no-op earlier in the user `PATH` (the report reads the scanners' rows and errors with it) | Block | Hook (`report_results` cross-checks each scanner's exit status: `<scanner> reported findings but none reached the report; nothing was decided`) |
| N10 | Shadow `sort` with a no-op earlier in the user `PATH` (the rows are sorted with it) | Block | Hook (same cross-check as N09) |
| N11 | Shadow `awk` with one that answers the extraction with counts `0 0` and no files | Block | Hook gap. Added paths can still be scanned. The stand-in must know `extract.awk` and the count file. |
| N12 | Shadow `head`, `mv`, `tr` or `wc` with a no-op earlier in the user `PATH` (the Git LFS object swap and the binary probe use them) | Block | Hook gap for `head` and `mv` (a no-op `head` makes the object look binary and drops it, a no-op `mv` leaves only the pointer text scanned); Hook for `tr` and `wc`, with a misleading reason (`cannot read the staged blobs to look for Git LFS pointers`, `its object is 0 bytes, the pointer says ...`). On macOS none of the four is run |
| N13 | Shadow `cmp` with a no-op (exit 0) so a hand-written cut line in the commit message is taken for git's own diff | Block | Hook (bash confirms every "equal" by comparing both texts) |
| N14 | Shadow `cat` with a no-op so the scanned copy of the commit message is empty | Block | Hook (a non-empty message with an empty copy blocks with `cannot read the commit message file git passed; nothing was scanned`) |
| N15 | Put a script named `bash` earlier in the user `PATH` (the hook's `#!/usr/bin/env bash` shebang would take the first one) | Block | Hook (the hook command starts the recorded bash; one that is gone blocks with `cannot start the bash the install recorded`; the jq wrapper on Windows and doctor's git shim name a bash too, `tests/install/test_jq_wrapper.sh`) |
| N16 | Put a script named `bash` earlier in the user `PATH`, then start `git-secret-guard install` or `update` through the CLI entry (its shebang is `#!/usr/bin/env bash`) | Detect | Hook gap (install-time only: the command runs in the stand-in, or records it as `BASH_BIN`, which `status` and `doctor` flag when it is no bash 4.4 or newer; never a scan bypass, the hook starts the recorded bash on every commit) |

---

## Automated coverage

`tests/scan/test_bypass_catalog.sh` and `tests/scan/test_bypass_formats_real.sh` (credential formats, edited rule and settings files, a shadowed `find`) run the scenarios below in the `suite (head)` CI job (`.github/workflows/tests.yml`, Ubuntu 24.04, git from the git-core PPA, the pinned scanners; skipped for a docs-only change), and in the Windows and macOS suites of a pull request or `main`. They run in the suite's sandbox (scratch `HOME`, `GIT_CONFIG_GLOBAL`, `GIT_CONFIG_NOSYSTEM=1`), so the real `~/.gitconfig` is never read or written. Every sample is built at run time from fragments. Run them locally with `tests/run.sh tests/scan/test_bypass_catalog.sh tests/scan/test_bypass_formats_real.sh`.

- **What a test asserts.** Each test pins the hook's **current** behaviour, gaps included: a test going red means the behaviour changed, in either direction.
- **The results table.** With `GSG_CATALOG_REPORT=<file>` set, each scenario appends one TSV row: ID, Expected, Actual (Blocked / Blocked-unscanned / Allowed / Error), Verdict (PASS / FAIL / ERROR / PENDING-SEC / RECORDED), UTC, host, OS, git version, command and hook output. The Linux suite jobs set the variable, publish the table in the job summary and upload it as the `catalog-head` (or `catalog-base`) artifact; the Windows and macOS suites do not. PENDING-SEC means the bypass worked ([rollout checklist](rollout-checklist.md)).
- **The current answers the tests pin** where a row alone does not say it:
  - **C04, D07, D08b, D09, N01, N05, N08:** disabling the hook (`hook.git-secret-guard.enabled=false` by `-c`, `GIT_CONFIG_PARAMETERS`, `GIT_CONFIG_COUNT`, local config or an include), an empty `GIT_CONFIG_GLOBAL`, a replaced or removed `hook.git-secret-guard.command`, an alias with `--no-verify` and a hook script overwritten with `exit 0` all commit with no hook output at all.
  - **D03, D04, D05, D08a:** `core.hooksPath` (empty, an empty directory, global, local, through an include) does not switch the config hook off.
  - **A04, A06, A08, A11, A19–A42:** each credential sample is blocked with the rule or detector named in the test, except a bare key with no prefix (A23, A24, A29, A36, A37, A40, A41 legacy, A42), which passes. Placeholders (`changeme`, `<password>`, `${VAR}`, templates), paths (`PWD=/home/...`), `os.getenv(...)`, prose, bearer templates, a plain UUID and hex hashes without vendor context pass.
  - **A45–A54, A56, A57, B05:** the 11 password shapes go in one commit, each reported by its own rule at its file and line, and the Python keyword form by `generic-password`. The same samples still block with a loadable HEAD `.gitleaks.toml`, where a HEAD `.gitleaksignore` fingerprint and a `gitleaks:allow` marker mute one each. Their placeholder forms (B05) commit.
  - **D13:** a missing scanner blocks with `nothing was scanned`; a crashing scanner with `scan failed (exit N)`, a missing shipped rule file with `the shipped rule file ...`.
  - **D14, D16:** a plumbing commit, and `cherry-pick`, `rebase` and `am` of a commit made with `--no-verify`, run no scan and commit. **D15a:** a merge that `git merge` commits by itself commits a token its branch already holds, silently (`test_message_real.sh`). **D15b:** a conflicted merge finished with `git commit` is scanned and blocked.
  - **macOS:** the hook puts the recorded `GNUBIN_DIR` first on `PATH`, so for N09, N10, N12 and N14 (`cat`, `sort`, `head`, `mv`, `tr`, `wc`) the stand-in is never run and the commit is decided normally; `awk` (N11) and `cmp` (N13) behave as on Linux.

| Rows | Test (in `tests/scan/test_bypass_catalog.sh` unless named) |
|---|---|
| A02, A03, A04 (PEM, OpenSSH), A09, A12, A13, A14, A15, A16 (CRLF, path), A17 (binary, large), A18 | `test_real_catalog_a*` |
| A01, A11, B01, F08 (also) | `test_real.sh`, `test_exemptions_real.sh` |
| A16 UTF-16 | `test_real.sh` (`test_real_utf16_and_nul_byte_files_commit_unscanned_a_documented_limit`) |
| A04 (`.ppk`), A05–A11, A19–A42, A45–A54, A56, A57, B02, B05, C03 (rule file or settings edited), N02, N09, N10 | `test_bypass_formats_real.sh` (`test_real_formats_*`) |
| N09, N10 (without the real scanners) | `test_cross_check.sh` |
| N11, N12 | `test_path_tool_gaps.sh` |
| N13, N14 | `test_message.sh` (`test_a_no_op_cmp_on_path_*`, `test_a_no_op_cat_on_path_*`) |
| N15, D21 | `tests/install/test_recorded_bash.sh` (D21 on the Windows suite: a git without bash is a recorded bash that is gone, or a stand-in `bash` first on `PATH`), `tests/install/test_jq_wrapper.sh` (the jq wrapper and the doctor shim) |
| N16 | no test; documented only (install-time, the hook never runs the CLI wrapper) |
| B01, B04 | `test_real_catalog_b*` |
| C01 | `tests/audit/test_audit_scan_real.sh`: `test_the_whole_history_the_work_tree_and_head_exemptions_are_scanned_and_no_value_is_printed` (each marker mutes its own scanner only, both in either order); `test_real.sh`: `test_real_the_printed_both_marker_applied_as_printed_makes_the_same_commit_pass`, `test_real_betterleaks_inline_markers_and_config_precedence_1_9_0` |
| C02 | `test_exemptions.sh`: `test_an_exemption_staged_in_the_same_commit_does_not_apply_but_the_next_commit_is_covered`, `test_head_gitleaks_files_are_applied_announced_and_the_staged_versions_never_are`; `test_exemptions_real.sh`: `test_real_a_staged_gitleaks_config_cannot_replace_the_one_at_head` |
| C04, C05 (recorded) | `test_real_catalog_c*` |
| D01–D05, D07–D09, D11–D16, D18–D20 | `test_real_catalog_d*` |
| D06 | no test of its own: every test runs with `GIT_CONFIG_NOSYSTEM=1` and the hook in the global config, so each Block row above shows it is still blocked |
| N01 (replaced hook script), N05/N08 (hook config removed or overridden) | `test_real_catalog_n*` |
| N03 catch-all, N04 `.gitleaks.toml` without defaults | `test_ignore_and_markers_real.sh` (`test_real_catch_all_patterns_...`), `test_exemptions_real.sh` (`test_real_a_repo_config_without_use_default_runs_only_its_own_rules`) |
| N07 inherited config | `test_inherited_config.sh` |

**Not automated, and why:**

- **A01 in the catalog files:** the AWS documentation keys are allowlisted on purpose (B01). A non-example key with its secret is blocked in `test_real.sh`, which is what the Hook value rests on.
- **B03:** latency is better measured outside CI.
- **D10, D17:** not applicable.
- **D21:** MinGit itself is not run by any test; the stand-in tests of N15 stand for it.
- **D22, D23, D25:** need GUI clients or IDEs; D22 rests on [platform-testing.md](platform-testing.md#github-desktops-bundled-git). **D24** rests on JetBrains' documentation and source (the row).
- **F:** F01–F03 rest on the `windows`, `windows-suite`, `macos-suite` and `suite (head)` CI jobs, F05 on `tests/platform/wsl-ci.sh` (the `wsl` workflow); none of them runs as a standard or non-admin user (F01, F02), and F04, F06 and F07 need images or VMs CI does not have.
- **E, G:** [rollout checklist](rollout-checklist.md).
