# Exemption cookbook: betterleaks

This page shows what to do when betterleaks blocks a commit on something that is not a real credential or real personal data,
one situation at a time. The syntax and the loading rules are in [exemptions.md](exemptions.md#the-repositorys-own-betterleaks-configuration).
The other cookbooks are [trufflehog](exemptions-trufflehog.md) and [the LLM step](exemptions-llm.md). A real credential is never
exempted. Remove it from the change and rotate it.

betterleaks exemptions never mute trufflehog. When both scanners report a line, both need an exemption. The PII rules
(`pii-*`) are betterleaks-only.

## Which mechanism?

Narrowest first. Pick the first one that fits.

| Mechanism | Where | Scope | Applies in | Survives edits above the line |
|---|---|---|---|---|
| Inline marker `betterleaks:allow` (or `gitleaks:allow`) | on the line | one line | this commit | yes |
| `.gitleaks.toml` `regexes` on the value (`regexTarget` default) | `[[allowlists]]` | one value, every file | the commit after it is committed | yes |
| `.gitleaks.toml` `regexes` with `regexTarget = "line"` | `[[allowlists]]` | lines that match, every file | the commit after it is committed | yes |
| `.gitleaks.toml` `stopwords` | `[[allowlists]]` | values that hold the word | the commit after it is committed | yes |
| `.gitleaks.toml` `targetRules` with `paths` | `[[allowlists]]` | one rule, matching paths | the commit after it is committed | yes |
| `.gitleaksignore` fingerprint `<path>:<rule>:<line>` | root file | one finding at one line number | the commit after it is committed | **no** |
| `.gitleaks.toml` `paths` (no `targetRules`) | `[[allowlists]]` | every betterleaks rule, matching paths | the commit after it is committed | yes |
| `.secret-scan-ignore` path | root file | every scanner and the LLM step, matching paths | the commit after it is committed | yes |

Prefer content over line numbers: line numbers move. A fingerprint names a line number, so an edit that moves the line and
touches it makes the fingerprint stale (see [Fingerprints](#fingerprints-gitleaksignore)).

## Two rules for every `.gitleaks.toml`

1. **Start it with `[extend]` and `useDefault = true`.** A `.gitleaks.toml` without them turns off betterleaks' built-in rules.
   The hook warns `with .gitleaks.toml at HEAD, betterleaks does not detect its own built-in rules`. All examples below start this way.
2. **Never write the value you allow into the file.** betterleaks skips files named `gitleaks.toml`, but trufflehog does not.
   An allowlist that quotes a full token blocks the commit that adds it (verified). Match a prefix, the variable name or a
   stopword instead.

A committed `.gitleaks.toml` that betterleaks refuses to load is skipped whole, `.gitleaksignore` with it, and every commit
warns ([a config betterleaks refuses](exemptions.md#the-repositorys-own-betterleaks-configuration)). A rule name that only
gitleaks has is the usual cause.

## What you see

```text
git-secret-guard: 1 potential secret(s) in lines this commit adds:
  betterleaks generic-api-key (match)  config/app.json:3
...
  3. A betterleaks finding on a line that cannot hold a marker: add its line to .gitleaksignore at the repository root:
       config/app.json:generic-api-key:3
```

The rule name (`generic-api-key`, `github-pat`, `pii-credit-card`) is what `targetRules` and fingerprints use.

## A file that can hold a comment

Recommended: the marker at the end of the line. It works in the same commit.

```python
api_key = "<fake key>"  # betterleaks:allow
```

If trufflehog reports the line too, write both markers: `# trufflehog:ignore betterleaks:allow`. A marker on the line above
mutes nothing.

## JSON and other files with no comment syntax

`package.json`, `tsconfig.json`, `composer.json` and data files cannot hold a comment. Options, narrowest first:

1. **A placeholder** if nothing needs a realistic value ([trufflehog cookbook](exemptions-trufflehog.md#placeholders-instead-of-exemptions)).
2. **A sibling key on the same line** with the marker, in a one-line object:
   `"config": { "api_key": "<fake key>", "//": "betterleaks:allow" }`. It adds a key to the data
   ([trade-offs](exemptions-trufflehog.md#json-and-other-files-with-no-comment-syntax-packagejson-tsconfigjson-composerjson)).
3. **An allowlist on the line or the value** ([below](#one-value-that-recurs-across-many-files)). It keeps working when the file
   is reformatted.
4. **A fingerprint**: the block prints it ready to copy. Use it only for a file that rarely changes.

## Fingerprints (`.gitleaksignore`)

```text
# reviewed: sample key in the demo config
config/app.json:generic-api-key:3
```

- One line mutes exactly one finding: that path, that rule, that line number. Other findings in the same file still block.
- **Brittle:** the hook scans only added lines. An untouched line that moves does not matter. But when the line is edited and
  lands on another number, the fingerprint no longer matches and the commit blocks again. Verified: one line inserted above it
  plus an edit of the value line, and the finding at line 4 blocked.
- Comment lines (`#`) are allowed. Say why the value is safe.
- More than 20,000 lines is an error that blocks.

Use a fingerprint when nothing else fits and the file is stable. For anything that is edited, prefer a `regexes` entry.

## One value that recurs across many files

Recommended: `regexes` that match the start of the value, not the whole value.

```toml
[extend]
useDefault = true

[[allowlists]]
description = "the demo key of the tutorial"
regexes = ['''^<first characters of the demo key>''']
```

By default a regex is matched against the secret betterleaks found, so every copy of that value passes in every file.
Verified with the same key in a `.py` and a `.yaml` file.

When the value varies but the variable name is fixed, match the line instead:

```toml
[[allowlists]]
description = "demo_api_key is the documented sample"
regexTarget = "line"
regexes = ['''demo_api_key''']
```

Verified: `demo_api_key = "<key>"` passed while `api_key = "<key>"` in the next file still blocked.

Trade-off: an allowlist applies to every path. Keep the regex specific. A short prefix such as `^sk_` would let real keys through.

## Test values marked by a word (`stopwords`)

If your test values all hold a word that real ones never do, use a stopword:

```toml
[[allowlists]]
description = "values holding testvaluefixture are generated test data"
stopwords = ["testvaluefixture"]
```

A finding whose secret contains the word passes. Choose a word unlikely in a real key. A common word lets real keys through.
betterleaks' built-in `generic-api-key` rule already skips values that hold common dictionary words, so a word-like fake
may pass without any entry.

## Test fixtures, recorded HTTP cassettes, snapshots

Recommended: an allowlist scoped to the rule and the folder, so other rules still fire there:

```toml
[[allowlists]]
description = "fixtures hold sample API keys"
targetRules = ["generic-api-key"]
paths = ['''(^|/)tests/fixtures/''']
```

Verified: a generic key under `tests/fixtures/` passed, a GitHub token in the same folder was still reported (by betterleaks'
`github-pat` and by trufflehog), and the same generic key in `src/` blocked.

- `paths` are regular expressions on the path from the repository root (`^tests/fixtures/` works).
- Without `targetRules`, the entry mutes every betterleaks rule on those paths.
- If trufflehog also reports values there, a [`.secret-scan-ignore` path](exemptions-trufflehog.md#test-fixtures-and-sample-data-fake-keys-recorded-http-cassettes-golden-logs-snapshots)
  is the only exemption it honours.

## Test data with personal data shapes (cards, IBANs, SSNs, phone numbers)

The `pii-*` rules fire on checksum-valid card and IBAN numbers and on SSNs or phone numbers next to a keyword
([PII rules](scan.md#pii-rules)). Names and street addresses are not detected by betterleaks; the [LLM step](exemptions-llm.md#test-fixtures-and-sample-data-with-made-up-people)
judges those. North American numbers in the range reserved for fiction, `555-0100` to `555-0199`, pass without an entry:
use them in fixtures and docs.

| Situation | Recommended |
|---|---|
| A CSV or TSV of synthetic rows | `tests/data/*.csv  # synthetic payment rows with published test card numbers` in `.secret-scan-ignore` |
| One test card in code | `card = "<test card>"  # betterleaks:allow` |
| A JSON fixture you cannot mark | the printed fingerprint (`tests/fixtures/payment.json:pii-credit-card:2`), or a path in `.secret-scan-ignore` |

The `pii-*` rules belong to git-secret-guard, not to your config. A `.gitleaks.toml` that loads turns them off
([PII rules](scan.md#pii-rules)), so think twice before adding one only to allow a test card. A `targetRules` that names a
`pii-*` rule makes betterleaks refuse the whole file (verified: `target rule ID 'pii-credit-card' does not exist`). The config
is then skipped, `.gitleaksignore` with it.

## A lone AWS access key ID

The `aws-access-key-id` rule belongs to git-secret-guard and is not part of your config: an allowlist, `disabledRules` or a
missing `[extend]` does not hide it. A fingerprint (`<path>:aws-access-key-id:<line>`, or `aws-access-token`) or an inline marker
does ([details](exemptions.md#the-repositorys-own-betterleaks-configuration)). AWS's documented example ID, ending in
`EXAMPLE`, passes without any entry. Use it in docs and tests.

## Documentation, vendored code, OpenAPI specs, infrastructure

The same choices as for trufflehog apply ([trufflehog cookbook](exemptions-trufflehog.md#documentation-and-tutorials)). Two
differences:

- betterleaks already skips some vendor paths, lockfiles, images and binary documents ([the list](scan.md#limits)).
- A `.gitleaks.toml` `paths` entry for `api/openapi/` mutes betterleaks only. Use `.secret-scan-ignore` when trufflehog
  reports the same files.

## A finding inside the exemption files

- `.gitleaks.toml`: betterleaks skips the name, trufflehog scans it. Never quote a full value (rule 2 above).
- `.gitleaksignore`: fingerprints hold no values. A root `.gitleaksignore` in a commit is scanned under the name
  `.gitleaksignore.gsg-committed`, so a fingerprint for a finding inside it uses that name
  ([details](exemptions.md#the-repositorys-own-betterleaks-configuration)).
- `.secret-scan-ignore`: always scanned. Never quote a value in a reason.

## Committing the exemption first, and the first commit

`.gitleaks.toml` and `.gitleaksignore` are read from HEAD. Staged in the same commit as the finding, they do not apply
(verified). A repository with no commits has no HEAD, so no file exemption applies to the first commit. The two-commit sequence:
[Committing an exemption](exemptions.md#committing-an-exemption). Each commit that uses them prints
`using .gitleaks.toml from HEAD ...` or `using .gitleaksignore from HEAD ...`.

The names `.betterleaks.toml` and `.betterleaksignore` are never read. Rename them to `.gitleaks.toml` and `.gitleaksignore`.

## What not to do

- `git commit --no-verify` for a false positive. Add the entry instead, so the next person does not hit the same block.
- A fingerprint when a marker or a `regexes` entry fits.
- `paths = ['''.*''']` or an allowlist that matches every value. The hook warns, and betterleaks then checks nothing.
- A `.gitleaks.toml` without `[extend] useDefault = true`.
- Quoting the allowed value in `.gitleaks.toml`.
