# Exemptions

False positives are recorded **in the repository**, so every exemption is versioned, reviewable and shared by everyone
who clones it. The in-repo exemption files are read **from HEAD**, never from the index or the work tree
([Committing an exemption](#committing-an-exemption)). `git-secret-guard scan` applies the same HEAD exemptions to every
commit and to the uncommitted work, and lists what they hide ([audit.md](audit.md#exemptions-and-suppressed-entries)).

Quoted messages leave out their leading `git-secret-guard: `. This page is the syntax reference; what to write in a given
situation is in the cookbooks: [trufflehog](exemptions-trufflehog.md), [betterleaks](exemptions-betterleaks.md),
[the LLM step](exemptions-llm.md).

## Committing an exemption

`.secret-scan-ignore`, `.gitleaks.toml`, `.gitleaksignore` and `.sensitive-info-allow` are read from HEAD. An entry staged in
the same commit as the finding it covers does not apply. Commit the entry by itself first, then the change:

```bash
git add <exemption file>
git commit -m "<message>" <exemption file>   # commits only the exemption file
git commit                                   # the change, still staged, now passes
```

The entry is scanned like any other change, so it must not quote the value it exempts. The first commit of a repository has
no HEAD, so no file exemption applies to it: make the exemption file the first commit, or start with a commit that has no
finding. An amend is the exception ([the `git commit --amend` row](#secret-scan-ignore-skip-paths)). Inline markers
(`trufflehog:ignore`, `betterleaks:allow`, `gsg:sensitive-ok`) are read from the line itself and work in the same commit.

## `.secret-scan-ignore`: skip paths

A file at the repository root, one pattern per line:

```
# comment lines and blank lines are ignored
tests/fixtures/**    # synthetic keys for the parser tests
**/*.pem             # public certificates
vendor               # third-party code
```

| Rule | Detail |
|---|---|
| Line format | `<glob><whitespace>#<reason>`: whitespace before the `#` is required (a `#` touching the glob is part of the glob), after it optional. A blank line or a line starting with `#` is a comment. |
| Reason is mandatory | A pattern line with no reason (no `#`, or nothing after it) **blocks the commit**, and the message names each offending line (`git-secret-guard: .secret-scan-ignore line 3: a reason is required, written as "pattern  # why it is safe to skip"`). A control character or a `..` component in the pattern, an empty pattern and more than 1000 lines are rejected the same way (`line N: the pattern is empty or holds a control character`, `line N: a ".." component cannot match inside the repository`, `.secret-scan-ignore has more than 1000 lines; split the exemptions or use broader patterns`); the reason text is not checked, and the hook never prints it (`scan` lists it with what it hides). Every rejection ends with `.secret-scan-ignore at HEAD is invalid (see above); commit blocked, nothing was scanned.` Leading and trailing white space and a CR at the end of a line are ignored. |
| Globs | git's `glob` pathspecs relative to the repository root. `*` does **not** cross `/`, `**` does: `*.lock` matches top-level lock files only, `**/*.lock` matches them at any depth. A plain name (`vendor`, `docs/`) excludes everything below it, but only at that path. A leading `/` or `./` is dropped. There is no `!` negation (a leading `!` is just part of the name). |
| What happens | Exclusions cover both file contents and staged path names. One reviewed pattern can cover a fixture or generated path and its contents, including when the only change is a rename. The notice `N staged file(s) excluded by .secret-scan-ignore` and the pass-line exemption count cover files with added content lines. See [the scan](scan.md#how-it-works). |
| HEAD only | The file is read from HEAD's tree, never from the index or the work tree; with no HEAD (the first commit) or no entry there are no excludes. It must be a **regular file** (mode 100644 or 100755): a symlink, a directory, or a tree git cannot read blocks the commit (`.secret-scan-ignore at HEAD must be a regular file (a symlink or directory is refused); commit blocked, nothing was scanned.`, `cannot read .secret-scan-ignore at HEAD (git said: ...); commit blocked, nothing was scanned.`). The same rule and messages apply to `.gitleaks.toml` and `.gitleaksignore`. |
| `git commit --amend` | Documented limit: when HEAD is the commit that added the ignore file, `--amend` can add the exempted files to that same commit, because HEAD already holds the exemption; the hook does not tell an amend from a next commit. Review is the control: the commit shows the pattern and the exempted path together (`test_amend_can_fold_an_exemption_and_the_exempted_file_into_one_commit_a_documented_limit`). |
| The ignore file is always scanned | Even a pattern that matches `.secret-scan-ignore` itself (or a catch-all) cannot hide it: git cannot re-include a path once excluded, so the hook extracts the ignore file in a separate pass. The [LLM check](llm-scan.md#what-leaves-your-machine) does not send it then. |
| An invalid file at HEAD blocks every commit | That includes the commit that repairs it, because HEAD is what is read. Repair it with `git commit --no-verify`. |

**Catch-all patterns are allowed but loud.** Three checks, with git's own pathspec matching:

1. **Per pattern**: a pattern with `*`, `?` or `[` that matches every probe path (`**`, `./**`, ...) prints
   `WARNING: .secret-scan-ignore line 1 (pattern '**') exempts the whole repository from scanning`. `*` and `*/**` print
   `... (pattern '*') exempts every top-level file (git's glob '*' does not cross '/'; '**' covers the whole repository) from
   scanning` and `... (pattern '*/**') exempts every file below the top level from scanning`.
2. **All patterns together**: when they leave no tracked file to scan (a list of directories that covers the tree, say),
   `WARNING: the patterns in .secret-scan-ignore together exempt every tracked file; only .secret-scan-ignore itself is
   scanned`. Patterns that exempt *most* of the tree are not warned about.
3. **This commit**: when every staged file with added lines is excluded, `WARNING: every staged file with added lines is
   excluded`, ending with `no other staged content or file name was scanned` or saying which path names are still scanned.
   The commit message and identity are still scanned at `commit-msg`.

The first two warnings print on every commit, even one that has nothing to scan.

If git cannot run these checks the commit is blocked: `cannot build the pattern probe repository`, `cannot evaluate
.secret-scan-ignore line N with git` or `cannot list the tracked files with git`, each followed by `commit blocked,
nothing was scanned.`

## Inline markers: skip one line, per tool

Tested with the real scanners (`tests/scan/test_real.sh`, `tests/audit/test_audit_scan_real.sh`):

| Marker on the same line as the secret | trufflehog | betterleaks | Pattern scan of the line |
|---|---|---|---|
| `trufflehog:ignore` | silent | **still reports** | blocked by betterleaks |
| `gitleaks:allow` or `betterleaks:allow` | **still reports** | silent | blocked by trufflehog |
| both tools' markers, in either order, after any comment prefix (`# trufflehog:ignore gitleaks:allow`) | silent | silent | passes |

The marker must be on the **same line** as the value; a marker on the line above mutes nothing. A secret that only one
of the tools detects needs only that tool's marker.

## LLM exemptions

Use the [`.sensitive-info-allow` walkthrough](llm-allow.md) for LLM findings, LLM-only path skips and settings locations.
It also covers [`gsg:sensitive-ok`](llm-allow.md#inline-markers) claims on individual lines. Recipes by situation:
[the LLM cookbook](exemptions-llm.md).

## Accepting a PII false positive

The PII rules (`pii-us-ssn`, `pii-us-ssn-context`, `pii-credit-card`, `pii-iban`, `pii-phone-context`, see [scan.md](scan.md#pii-rules))
are betterleaks findings, so the same two ways out apply; both are tested with a published test card number in
`tests/scan/test_pii_real.sh`:

- **A path** (a fixture file of test cards): add `<glob>  # <reason>` to `.secret-scan-ignore` and
  [commit that file first](#committing-an-exemption).
- **One line:** put `betterleaks:allow` (or `gitleaks:allow`) on the same line. The PII rules are betterleaks-only, so trufflehog needs no marker.

No test value is allow-listed by default: a published test card number blocks until one of these is in place.

## The repository's own betterleaks configuration

**Which names work.** Only `.gitleaks.toml` and `.gitleaksignore` are read, from HEAD. The names `.betterleaks.toml` and
`.betterleaksignore`, which betterleaks would load from the scan tree by itself, are **neutralised**: `--config` always
names a private file, and a root `.gitleaksignore` or `.betterleaksignore` in the commit is scanned under the name
`<name>.gsg-committed`, so it mutes nothing. Rename them to have them read. A **lone AWS access key ID** is reported by
git-secret-guard's rule `aws-access-key-id` (a key with its secret by betterleaks' `aws-access-token`); every
`<path>:aws-access-token:<line>` fingerprint of HEAD's `.gitleaksignore` also gets a `<path>:aws-access-key-id:<line>`
twin, so either name mutes a lone ID (`test_real_an_aws_access_token_fingerprint_at_head_also_mutes_a_lone_key_id`).

- `.gitleaks.toml` at HEAD that loads is passed to betterleaks with `--config`: its custom rules fire and its allowlists
  apply. One betterleaks refuses is skipped, together with `.gitleaksignore` (see the bullet "A config betterleaks refuses
  is skipped" below).
- `.gitleaksignore` at HEAD is passed with `--gitleaks-ignore-path`, unless the HEAD `.gitleaks.toml` was skipped. A fingerprint `<path>:<rule>:<line>` (for
  example `src/k.txt:generic-api-key:1`) suppresses that rule at that path and line, in this and every later commit; the
  line is the line number in the version being committed, so edits above it shift the fingerprint. One exception: a finding inside a root
  `.gitleaksignore` or `.betterleaksignore` that the commit adds is scanned under the renamed path (see above), so its
  fingerprint is `.gitleaksignore.gsg-committed:<rule>:<line>`, although the finding row prints `.gitleaksignore`.
- Each applied file prints one line, so the exemption is never silent: `using .gitleaks.toml from HEAD (this
  repository's betterleaks rules and allowlists apply)` and `using .gitleaksignore from HEAD (its fingerprints suppress
  betterleaks findings)`. A `.gitleaksignore` of more than 20000 lines is a scanner error (`betterleaks: .gitleaksignore at
  HEAD has more than 20000 lines; nothing was scanned`) and blocks.
- `commit-msg` applies both Betterleaks files to the message and the final staged changes (a HEAD `.gitleaks.toml` betterleaks
  refuses is skipped there too). It announces the files, or the skip warning, after the pass line. `.secret-scan-ignore` applies only to the staged changes. [The commit message](scan.md#the-commit-message).
- A successful final-index scan at `commit-msg` suppresses path-exemption warnings and counts. During a merge, `pre-commit`
  counts only files with lines added relative to every parent. The warning that every staged file was excluded uses the same set.
- The author and committer identities use the shipped credential policy across repositories, independent of these exemptions.
  [The commit identity](scan.md#the-commit-identity).
- **Our 13 own rules are not part of your config and cannot be switched off by it:** `aws-access-key-id` ([why it
  exists](scan.md#limits)) and the 12 [ported password rules](scan.md#credential-rules). Values ending in `EXAMPLE`,
  low-entropy placeholders and the ported rules' placeholders pass. With a `.gitleaks.toml` at HEAD that loads, a second
  betterleaks run uses git-secret-guard's generated config with `--enable-rule` and those 13 rules, reading nothing from the
  repository: an `allowlist`, `disabledRules` or a missing `[extend]` do not hide what they find. A `.gitleaksignore`
  fingerprint or an inline marker does.
- **A HEAD `.gitleaks.toml` must load on its own, which refuses a relative `[extend] path`** (an absolute one is a
  residual, see the end of the next point): betterleaks resolves it against its working directory, the scan tree of added
  lines, so a commit could stage the file a HEAD config extends. Before scanning, the hook runs the real betterleaks with
  the HEAD copy from an **empty working directory**, under the scan timeout. When betterleaks refuses the config (its first
  error line starts with `unable to load config`: a relative path, a `targetRules` rule that does not exist, a syntax
  error, a rule without an `id`), **the config is skipped, never applied** (next bullet). Any other failure (a timeout, an
  exit status other than 0 or 42 without that line) **blocks the commit** with
  `.gitleaks.toml at HEAD does not load on its own (betterleaks said: ...); a base config reached through [extend] path must be inlined; commit blocked, nothing was scanned.`
  (a timeout: `betterleaks did not finish loading .gitleaks.toml at HEAD within <n>s`). Inline the base config into
  `.gitleaks.toml`.
- **A config betterleaks refuses is skipped, and the commit is scanned without it.** A
  `.gitleaks.toml` written for gitleaks often names a rule only gitleaks has (for example an `[[allowlists]]` entry
  whose `targetRules` lists `jfrog-identity-token`, which betterleaks 1.9.0 lacks). The commit prints
  `WARNING: .gitleaks.toml at HEAD does not load on its own and was skipped (betterleaks said: ...; it names a rule this betterleaks does not have): every commit is scanned with betterleaks' built-in rules and the rules of git-secret-guard, without this repository's .gitleaks.toml and .gitleaksignore; upgrading git-secret-guard does not help, fix .gitleaks.toml; git-secret-guard doctor records it as a finding of this repository`
  (in each event that announces the betterleaks files; [doctor](doctor.md) lists the same sentence, without the
  last clause, as a WARNING) and scans:
  - **What runs:** betterleaks with its built-in rules, the shipped rule file and the PII rules, and trufflehog as
    always. Nothing of HEAD's `.gitleaks.toml` (exemptions or its own `[[rules]]`) or `.gitleaksignore` applies, so a
    shape only the repository's rules detect is not caught until the config is fixed. A secret-free commit that fixes
    `.gitleaks.toml` lands. `.secret-scan-ignore` still applies.
  - **The cause** is named from betterleaks' words: `it names a rule this betterleaks does not have` for an unknown
    target rule, `a base config reached through [extend] path must be inlined` for an extended file that cannot be
    opened, otherwise betterleaks' words alone. Remove or rename what the pinned betterleaks does not know.
  **Residual:** an *absolute* path to a file that exists outside the scan tree still loads, because it does not
  depend on the working directory; it is local configuration reviewed at HEAD, so it is accepted
  (`test_real_an_absolute_extend_path_to_an_existing_file_still_loads_a_documented_residual`).
- **A `.gitleaks.toml` that loads without `[extend]` / `useDefault = true` turns betterleaks' built-in rules off** (a
  skipped one turns nothing off): betterleaks then runs only the rules in that file, so a bare GitHub token is no longer
  reported, and a file with no rules detects nothing at all (exit 0). trufflehog is unaffected: the hook never gives it a
  repository configuration. Our 13 own rules still run (see above).
- **The warning is behavioural, not a reading of the TOML.** The pre-flight run also scans a probe file
  (`gsg-probe-builtin-rule`) holding a GitHub token only the built-in `github-pat` rule detects. If betterleaks does not
  report it, the commit prints
  `WARNING: with .gitleaks.toml at HEAD, betterleaks does not detect its own built-in rules (e.g. GitHub tokens): either
  [extend] useDefault = true is missing, or an allowlist or disabledRules turns them off; trufflehog and the AWS access key ID rule of git-secret-guard still run`.
  A global allowlist (`paths = ['''.*''']`) triggers it too, rightly. Limits: a repository rule that matches a GitHub
  token counts as detected; `disabledRules` naming other built-in rules (e.g. `generic-api-key`) turns them off with no
  warning; an allowlist matching the private work directory (normally `~/.tmp/...`) can produce a false warning, never a
  hidden finding.

## Local switches

For a repository you do not control, where an in-repo file is not an option:

- `git config hook.git-secret-guard.enabled false` inside that repository disables only this hook there (the
  repository's own hooks still run). [`doctor`](doctor.md) reports every repository that does this, with
  the config file that holds the key. **It is not a lasting way out**: every install, the automatic update's included,
  removes it again where its time-limited search reaches it, and lists each removal or skip
  ([install.md](install.md#what-install-does)). The same holds for `hook.pre-commit.enabled false`,
  `hook.commit-msg.enabled false` and the LLM opt-out `gsg.llmScan false`, in the repository, its worktree config, the
  global config and any file they include under your home folder or the repository.
- Automation can do the same for one process without touching any file:
  `GIT_CONFIG_PARAMETERS="'hook.git-secret-guard.enabled'='false'"`.
- `git commit --no-verify` skips the scan for one commit.

## Maintainer notes

- **The rows never go through a here-string**. `exempt_warn_rows` writes the parsed rows to `<probe dir>.rows` in the caller's work dir
  and reads the loop from that file: the file holds at most 1,000 lines of any length, and Git for Windows bash never returns on a here-string
  of 65,537 to 65,664 bytes ([platforms.md#maintainer-notes](platforms.md#maintainer-notes);
  `test_an_ignore_file_whose_rows_reach_64_kib_is_applied_without_hanging`).
- **HEAD reads** go through `exempt_head_blob` (`git ls-tree --full-tree HEAD -- <path>`, then `git cat-file blob`); git's
  stderr lands in `EXEMPT_GIT_ERR` and becomes `cannot read X at HEAD (git said: ...)`. `.gitleaks.toml` and `.gitleaksignore` are
  materialised as `repo-gitleaks.toml` and `repo-gitleaksignore`. A root `.gitleaksignore` or `.betterleaksignore` in the scanned tree is
  renamed `<name>.gsg-committed` (`betterleaks_stage_tree`), so a commit cannot mute itself through them. Tests: `tests/scan/test_exemptions.sh`,
  `tests/scan/test_exemptions_real.sh`.
- **Replace refs.** The hook exports `GIT_NO_REPLACE_OBJECTS=1` for every HEAD read and the staged diff: without it,
  `git replace <HEAD commit> <another commit>` makes `git ls-tree HEAD` read another commit's exemption files (a substituted
  catch-all or allowlist let a finding through before the pin).
- **Inherited git settings.** The hook unsets `GIT_LITERAL_PATHSPECS`, `GIT_GLOB_PATHSPECS`, `GIT_NOGLOB_PATHSPECS` and
  `GIT_ICASE_PATHSPECS` before any diff (in literal mode every exclude matches nothing). Diff settings (`diff.*`,
  `GIT_DIFF_OPTS`, `GIT_EXTERNAL_DIFF`) cannot change what is extracted (`tests/scan/test_inherited_config.sh`).
- **Pathspecs** (git 2.56): each pattern becomes `:(exclude,top,glob)<p>`. `top` is required: without it `/x` and `../x`
  abort and `.` excludes everything. `**/` and `[` exclude nothing; malformed globs never fail. `scan_ignore_parse`
  rows are `LINE<TAB>pattern<TAB>as-written`.
- **Excludes cannot be re-included**, so with excludes `exempt_extract_tree` runs two diffs: everything but the ignore
  file with the excludes, then the ignore file alone.
- **Catch-all checks.** `_warn_if_catch_all` has `scan_ignore_probe_init` build a throwaway repository (`git init
  --template=` in the work dir) the first time a pattern holds `*`, `?` or `[`; `scan_ignore_scope` then classifies each
  such pattern with git's own `diff --cached --name-only`; the `git rev-parse
  --local-env-vars` names are unset for it (`GIT_INDEX_FILE` is set during `commit -a`). `_warn_if_union_covers_tree`
  compares `git ls-files -z --cached` counts with and without all excludes (per-pattern probes miss `src/** lib/**`).
  `exempt_warn_rows` is shared with doctor.
- **Pre-flight directories.** `betterleaks_config_preflight` runs the HEAD config with cwd = an empty
  `$work/preflight/empty` (made before the scan tree exists) on the target `$work/preflight/probe`; the timeout is an
  explicit argument, and a missing one, or one outside 1 to 999999, is refused. Colour codes are stripped from the error
  line before its words are taken (1.9.0 colours fatal lines even with `--no-color`); only its message words are shown, never
  its `key=value` fields. `test_real_every_spelling_of_extend_path_is_refused` pins 22 spellings of `[extend] path`.
- **A refused config is skipped by removing its copy (#115).** `betterleaks_config_preflight` returns 3, prints nothing
  and leaves betterleaks' words in `REPLY` only when its first FTL/ERR line starts with `unable to load config`; every
  other failure is still status 1 (block). On 3, `_load_gitleaks_files` prints the WARNING, removes
  `$work/repo-gitleaks.toml` (a failed removal blocks) and returns before `.gitleaksignore` is read, so the scanner
  adapter, which keys on those copies, runs as if HEAD had no betterleaks files. The sentence is
  `betterleaks_config_skipped_text`, shared with doctor's repo check; the hook adds the pointer to doctor. Tests: `tests/scan/test_exemptions_real.sh`
  (real scanners, fixture `tests/fixtures/gitleaks/unknown-target-rule.toml`), the stand-in
  `test_a_head_config_betterleaks_says_it_cannot_load_is_skipped_and_the_commit_is_scanned_without_it`, and
  `test_real_pii_rules_run_when_the_head_config_does_not_load`.
- **Built-in-rules status is decided by behaviour, never by parsing TOML.** A TOML-aware awk and a regex detector were
  tried and were unsound both ways (multi-line strings; case-insensitive, dotted, inline and quoted keys); do not
  reintroduce them (`test_real_every_spelling_that_keeps_the_default_rules_prints_no_warning`,
  `test_real_a_use_default_setting_hidden_in_a_multi_line_string_still_warns`,
  `test_real_an_allowlist_that_covers_everything_also_warns_that_the_built_in_rules_are_off`).
