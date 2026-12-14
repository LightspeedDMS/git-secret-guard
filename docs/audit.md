# Scanning a whole repository (`scan`)

`git-secret-guard scan` runs the two scanners of the commit hook, TruffleHog and Betterleaks, over everything a repository already
holds: every commit reachable from any ref, and the staged, unstaged and untracked changes. It answers "did a secret get in before the
hook was installed, or past it?" After the two scanners, an [LLM pass](#the-llm-pass) asks an LLM for sensitive information no pattern
matches (internal host names, people, customers), as the hook's [LLM step](llm-scan.md) does for a commit. The scan changes nothing in
the repository and prints no secret: each value is masked, and no LLM finding shows its value.

```bash
git-secret-guard scan                    # the repository of the current folder
git-secret-guard scan path/to/repo       # another one
git-secret-guard scan --format json      # the versioned JSON document below
git-secret-guard scan --format sarif     # a SARIF 2.1.0 log for code-scanning tools
git-secret-guard scan --dry-run          # what the LLM pass would send, and an estimate of its cost; nothing is sent
git-secret-guard scan --no-llm           # the two scanners only
git-secret-guard scan --fresh            # forget the LLM checkpoint and check every chunk again
```

It needs an install (it reads the scanner and `setsid` paths from the installed `settings`, like the hook), jq and git >= 2.54. It is a CLI
command, not part of a commit: the hook never loads it.

## Exit status

| Status | Meaning |
|---|---|
| 0 | complete, no finding (suppressed entries may exist) |
| 1 | complete, at least one finding |
| 2 | usage error: an unknown option, a `--format` other than `text`, `json` or `sarif`, more than one repository, a path that is not a folder or not in a git repository, `--no-llm` with `--dry-run` or `--fresh` |
| 3 | incomplete: at least one gap (an LLM pass that did not run or did not check every chunk is one) or one engine that did not run or finish, or a step that failed (no install, no jq, no usable `setsid` outside Windows, an old git); findings that were found are still listed |
| 130, 129, 143 | interrupted by Ctrl-C (SIGINT), a hang-up (SIGHUP) or SIGTERM: the scan stops at once, during the history walk or a scanner alike, no further scanner starts, nothing is printed on stdout (no partial report), and the private work dir is removed |

Exit 3 outranks exit 1: a scan with findings and a gap exits 3, and the findings are in the output. The report, text, JSON or SARIF, is
printed only once every step has finished, and the exit status is the same in all three.

`--dry-run` prints the [estimate](#dry-run) and exits 0, or exits 3 with the reason on stderr when the LLM pass is switched off, HEAD's
`.sensitive-info-allow` is invalid, the checkpoint cannot be read or the adapter's estimate basis cannot be read.

## What is scanned

| Scope | What | Label of its first sighting |
|---|---|---|
| `file` | the lines each commit adds, the way the hook sees a commit: against the first parent; a merge against every parent, only the lines new to all of them; a Git LFS pointer is replaced by its local object | `first`, or `boundary` for the oldest commit of a shallow clone |
| `message` | each commit message | `first` / `boundary` |
| `author`, `committer` | each commit's name and email (`Name <email>`) | `first` / `boundary` |
| `path` | the names of the files each commit adds | `first` / `boundary` |
| `file` | the staged changes (index against HEAD) | `staged` |
| `file` | the unstaged and untracked changes (work tree against the index) | `work tree` |

- **Every ref:** `git rev-list --all`, so branches, tags, remote-tracking refs, notes and the stash. Commits only a reflog still
  holds are not scanned.
- **Ignored files** (`.gitignore`) are not part of the work-tree scan; git does not add them either.
- **A bare repository** has no work tree: the coverage says `none`, which is not a gap.
- **A repository without commits** is scanned through its staged and work-tree changes only.
- **Submodules** are not entered: scan each one on its own.
- **Read only.** New objects (the trees of the staged and work-tree snapshots) go into a private object folder, the index is read
  through private copies and `GIT_OPTIONAL_LOCKS=0` is set: no ref, index, config or object of the repository is written.
- **The real history, offline.** Replace refs (`git replace`) are ignored (`GIT_NO_REPLACE_OBJECTS=1`), so a replaced commit is
  scanned as it was written; nothing is fetched (`GIT_NO_LAZY_FETCH=1`), so a partial clone's missing blob is an `extraction` gap.

## The output

The text form lists each finding once, with where it was first seen and where else it is:

```text
git-secret-guard scan: /home/you/repo (42 commits, 1 roots, work tree scanned)

FINDING  trufflehog Github  file config/app.env:3  value ghp_**********************************J6
  first: first 3f2a9c...; commits: 2; refs: refs/heads/main refs/heads/release; in work tree: yes

suppressed by the repository's exemptions: 4 (--format json lists each with the entry that hid it)
GAP  shallow: history before the boundary of this shallow clone (boundary commits: ...)
1 finding(s), 4 suppressed; the scan is incomplete (exit 3)
```

One finding is one value seen by one engine and rule at one place (scope and path); the commits that add it again are counted in
`commits`, and `in work tree` says whether that file in the work tree still holds the value (`-` for a message, a name or an
identity, and in a bare repository).

## The value mask

Every value is shown masked, by one function (`audit_mask` in `lib/audit/mask.sh`), in the text, the JSON and the SARIF alike:

- A value of 12 characters or more shows its first 4 and last 2 characters, with one `*` per hidden character between them.
- A value under 12 characters is all `*`, one per character.
- Characters are counted as characters, not bytes: a multibyte character is never cut, whatever the locale.
- A newline, tab or other control character in the shown part becomes `?`, so a value is always one line.
- A file name that holds a flagged value is shown with that value masked, also where the same file is named as a `file` finding.

No other byte derived from a value is printed or written to the JSON or the SARIF: no hash, no length beyond the number of `*`, no
fingerprint.

## JSON (`--format json`)

One document on stdout, indented by jq. Version 1:

```json
{
  "schema": "git-secret-guard-scan",
  "version": 1,
  "repository": "/home/you/repo",
  "status": "findings",
  "coverage": { "commits": 42, "roots": 1, "work_tree": "scanned" },
  "engines": [ { "name": "trufflehog", "complete": true, "errors": [] },
               { "name": "betterleaks", "complete": true, "errors": [] } ],
  "findings": [ {
    "engine": "trufflehog", "rule": "Github", "scope": "file", "path": "config/app.env", "line": 3,
    "value": "ghp_**********************************J6",
    "first": { "label": "first", "commit": "3f2a9c..." },
    "commits": ["3f2a9c...", "9b01d4..."], "uncommitted": ["work tree"],
    "refs": ["refs/heads/main", "refs/heads/release"], "in_worktree": true
  } ],
  "suppressed": [],
  "gaps": []
}
```

| Field | Meaning |
|---|---|
| `status` | `clean` (exit 0), `findings` (exit 1) or `incomplete` (exit 3) |
| `coverage.commits`, `coverage.roots` | the commits read and how many of them have no parent (a shallow boundary is not counted as a root) |
| `coverage.work_tree` | `scanned`, or `none` in a bare repository |
| `engines[].complete`, `engines[].errors` | `false` with the engine's error lines when it did not run or finish; the `llm` entry (present when the LLM pass ran) is `false` when any `llm` gap exists |
| `findings[].engine` | `trufflehog`, `betterleaks` or `llm` |
| `findings[].scope` | `file`, `message`, `author`, `committer` or `path` |
| `findings[].code`, `findings[].name` | `llm` only: the rule's catalogue code and name ([llm-scan.md](llm-scan.md)); `value` is always `null` for `llm`, the model's text is never printed |
| `findings[].path` | the file (`file`) or the new file name (`path`), flagged values masked; `null` for the other scopes |
| `findings[].line` | the line in the added lines, the message, or the list of new names; `null` for an identity |
| `findings[].value` | the masked value, never the value itself: its first 4 and last 2 characters with one `*` per hidden character, all `*` under 12 characters, control characters as `?` ([the mask](#the-value-mask)) |
| `findings[].first` | `label` = `first`, `boundary`, `staged` or `work tree`; `commit` = its id, `null` for `staged` and `work tree` |
| `findings[].commits` | every commit that adds the value at that place, oldest first |
| `findings[].uncommitted` | `staged` and `work tree` where the value is also added there |
| `findings[].refs` | the refs that contain at least one of those commits |
| `findings[].in_worktree` | `true` or `false` for a `file` finding, `null` otherwise and in a bare repository |
| `suppressed[]` | the same fields plus `suppressed_by` (below) |
| `gaps[].kind`, `gaps[].text` | what was not scanned (below) |

A later version may add fields; a field changes meaning or goes away only with a new `version`.

## SARIF (`--format sarif`)

One [SARIF 2.1.0](https://docs.oasis-open.org/sarif/sarif/v2.1.0/sarif-v2.1.0.html) log on stdout with one run, for code-scanning
tools (GitHub code scanning's `upload-sarif`, GitLab, Azure DevOps). jq builds it from the JSON document above, so it holds the same
findings, masks and suppressed entries and nothing more. Nothing is uploaded.

| SARIF | From the JSON document |
|---|---|
| `tool.driver.name`, `version` | `git-secret-guard` and the installed version |
| `tool.driver.rules[]` | one per engine and rule with a result: `id` = `<engine>/<rule>` (`trufflehog/Github`, `betterleaks/github-pat`, `llm/host-name`); `name` = the rule, or for `llm` the catalogue name, with `properties.code` the catalogue code ([llm-scan.md](llm-scan.md)) |
| `results[]` | one per `findings[]` entry, then one per `suppressed[]` entry; `ruleId`, `ruleIndex`, `level` `error` |
| `results[].message.text` | `<engine> <rule>: value <masked value>`; for `llm` `<name> (<code>); the LLM pass shows no value` |
| `results[].locations[0]` | `file`: `physicalLocation` with the path (relative to the repository root, each segment URI-encoded, flagged values masked) and `region.startLine`; `path`: the new file name and a `logicalLocations` entry `path`; `message`, `author`, `committer`: only a `logicalLocations` entry with that name |
| `results[].properties` | `scope`, `line`, `first`, `commits`, `uncommitted`, `refs`, `in_worktree` as in the JSON; `code` and `name` for `llm` |
| `results[].suppressions[]` | suppressed entries only: `kind` `external`, `justification` = `<kind> <file>:<line>: <reason>` of `suppressed_by` (file and line when known), and `suppressed_by` itself as `properties` |
| `invocations[0].executionSuccessful` | `false` when the scan is incomplete (exit 3), `true` otherwise |
| `invocations[0].toolExecutionNotifications[]` | `level` `error`, one per gap (`gap <kind>: <text>`) and one per error line of an engine that did not run or finish (`engine <name> did not run or did not finish: <line>`) |
| `properties` of the run | `repository`, `status` and `coverage` |

No `fingerprints` or `partialFingerprints` are written: a fingerprint would be derived from the value. A code-scanning tool then
matches a result across runs by its rule and location. An upload to GitHub code scanning is a check a maintainer may run by hand; the
tests check every field the SARIF 2.1.0 schema requires with jq.

## Exemptions and suppressed entries

The exemptions at HEAD apply, as in the hook ([exemptions.md](exemptions.md)): `.secret-scan-ignore`, the inline markers
`trufflehog:ignore`, `gitleaks:allow` and `betterleaks:allow`, and Betterleaks' `.gitleaks.toml` and `.gitleaksignore`. They apply to
every commit and to the uncommitted changes. What they hide is not a finding and does not change the exit status, but it is listed
under `suppressed` (the text form gives the count) with the entry that hid it:

| `suppressed_by.kind` | `file`, `line` | `reason` |
|---|---|---|
| `ignore-file` | `.secret-scan-ignore` and the line of the pattern | the reason after `#` on that line |
| `marker` | the file (or `message`, `author`...) and the line holding the marker | `inline trufflehog:ignore`, `inline gitleaks:allow`... |
| `gitleaksignore` | `.gitleaksignore` and the line of the fingerprint | `fingerprint in .gitleaksignore` |
| `allowlist` | `.gitleaks.toml`, no line | `allowlist in .gitleaks.toml` |
| `other` | none | seen only without the exemptions, no single entry found |
| `sensitive-info-allow` | `.sensitive-info-allow` and the line of the entry (`llm` only) | the reason after `#` on that line, or `accepted allow description` |
| `marker` (`llm`) | the file and line holding `gsg:sensitive-ok` | `inline gsg:sensitive-ok` |
| `identity` (`llm`) | none | `the commit's own author or committer` |
| `settings-location` (`llm`) | none | a configuration location of the built-in list, where the rule allows the value |

A `.secret-scan-ignore` the hook would refuse (a pattern without a reason, a bad line) is a gap of kind `exemptions` that names the
line, and the scan goes on without any path exemption (exit 3). A HEAD `.gitleaks.toml` Betterleaks refuses to load is skipped whole,
with its `.gitleaksignore`, and the hook's skip sentence is printed on stderr: as in the hook this hides nothing, so it is not a gap.
Betterleaks files that cannot be applied for another reason (a load that times out, for example) are a gap of kind `exemptions`, and
the scan runs without them.

## Gaps

A gap is something the scan could not cover; any gap makes the exit status 3.

| Kind | When |
|---|---|
| `shallow` | a shallow clone: the history before its boundary commits is not there (`git fetch --unshallow` brings it) |
| `grafts` | `.git/info/grafts` replaces the parents of some commits, so the history read is not the real one |
| `lfs` | a Git LFS pointer whose object is not in the local LFS storage, or one stored through an LFS extension; named by path and commit. Nothing is fetched |
| `extraction` | the added lines or the new names of one commit or of the uncommitted changes could not be read; a partial clone (`--filter=blob:none`) gives one for each commit whose blobs are not local, and nothing is fetched |
| `uncommitted` | the staged or work-tree snapshot could not be made (an index with unmerged entries, for example) |
| `exemptions` | HEAD's `.secret-scan-ignore` or Betterleaks files could not be read or applied |
| `refs` | the refs holding a commit could not be listed |
| `llm` | the LLM pass did not run (switched off, first run with its notice, no CLI, a scanner that did not finish so the rows it passed are not known, an invalid HEAD `.sensitive-info-allow`, an unusable checkpoint), or a commit or one chunk of it was not checked; each names its cause ([the LLM pass](#the-llm-pass)) |

An engine that does not run or does not finish is not a gap: it is listed under `engines` (text: `ENGINE ... did not run or did not
finish`) and the other engine's findings are still reported, with exit 3.

## The LLM pass

After TruffleHog and Betterleaks, the scan sends each unit (a commit, the staged changes, the work tree) to the LLM the hook uses,
through the same adapter, prompt, catalogue and answer checks ([llm-scan.md](llm-scan.md)), with HEAD's `.sensitive-info-allow`
([llm-allow.md](llm-allow.md)). Its findings join the same report under the engine `llm`: the rule and its catalogue code, never the
value. What HEAD's `.sensitive-info-allow`, a `gsg:sensitive-ok` marker or the commit's own identity accepts is listed under
`suppressed` with the entry that accepted it. The scan applies the same precision as a commit: nothing is stricter.

### What is sent

The first run prints the full list (the notice, `lib/audit/llm-notice.md`). In short:

- the rows each unit adds, up to 3 unchanged context rows around each change, and the names of the files it adds;
- the message of each commit, whole, trailers included (`Signed-off-by:`, `Co-authored-by:` and the like name people and their
  emails), as a section `=== :message <commit>` of the same request (the hook never sends one: a commit's message is checked by the
  hook's own payload);
- the paths of changed files that already exist, and the descriptions and globs of HEAD's `.sensitive-info-allow`.

Only what both scanners passed is sent. A row, a message line or a file name a scanner flags, also one an exemption at HEAD hides, goes
as `[withheld]` or is left out. Every secret part a scanner reports is withheld, not only the value its report shows: Betterleaks'
match is cut from the file at the span it reports, and TruffleHog's `Raw`, `RawV2` and `SecretParts` are all kept (`RawV2` also cut at
`:` and similar separators). Any row, context row or message line holding one of these parts, in any unit, is withheld. A part
TruffleHog reports outside `Raw` (an AWS key's secret on the line after its key ID), a `Raw` over several lines, or a finding
TruffleHog decoded (base64 and the like: its `Raw` is not the file's text) has no exact row, so the file's whole section in that
unit is withheld (the whole message for a message finding). A file whose name holds a flagged value
is not sent at all, since its section header would name it. Paths HEAD's `.secret-scan-ignore` excludes are not sent, nor removed rows
or the author and committer recorded in a commit's header (a name or email inside the message or a row is sent). A large unit is cut into
chunks; each chunk is one call.

### The first run and the switches

The first scan that would send anything prints the notice on stderr, sends nothing and reports a gap (exit 3); the next scan sends. Its
record is `<state dir>/scan/notice`, its own (the hook's notice record is not read), so answering the hook's notice does not answer
this one. The switches of the hook apply: `git-secret-guard llm-scan disable` and `git config --local gsg.llmScan false` turn the
pass off, which is a gap (exit 3): the scan says the repository was not fully checked. `--no-llm` runs the two scanners only and is
no gap. An invalid HEAD `.sensitive-info-allow` is a gap naming its line, and nothing is sent.

### Dry run

`--dry-run` runs the two scanners, builds every chunk, and sends nothing. It does not print the scanners' report:

```text
git-secret-guard scan: dry run, nothing was sent
LLM pass: 120 chunks, 40 already checked, 80 to send in 80 calls
estimate: about 1400000 input and 8000 output tokens, at most $2.88 at list price, about 4 minutes at 4 calls at a time
```

Already checked chunks come from the checkpoint (below); `--dry-run --fresh` counts every chunk and leaves the checkpoint as it is.
The estimate uses fixed numbers of the adapter, measured on a real CLI ([llm-cli-adapters.md](llm-cli-adapters.md#the-estimate)):
input tokens = passes x (prompt tokens + chunk bytes / bytes per token), at list price with no cache discount, so its input side is an
upper bound; its output side assumes chunks without findings ([the estimate](llm-cli-adapters.md#the-estimate)).
It exits 3 when the pass is switched off or the estimate basis cannot be read.

### Checkpoint and resume

Each chunk's answer is saved as it arrives in `<state dir>/scan/<sha256 of the repository's common dir>/chunks.jsonl` (owner-only,
one line per chunk). A chunk's key is the SHA-256 of the adapter, its model arguments, the digest of the prompt, catalogue and schema,
HEAD's allow descriptions and the chunk's bytes, so the next scan sends only chunks it has not seen with that setup: after a stop, a
quota or a Ctrl-C, run the scan again and it resumes. The first line of a key wins. The report reads one copy of the checkpoint
made after the last call; a chunk counted as checked whose line is gone by then (an uninstall or a `--fresh` scan of the same
repository meanwhile) is a gap, `its saved answer is no longer in the checkpoint`. A saved line that cannot be merged into the report
(an edited checkpoint) is a gap of its unit only, `its saved answers could not be merged`; every other unit's findings are still
reported. A saved answer is filtered again with today's
HEAD `.sensitive-info-allow` when the report is made. `--fresh` removes the checkpoint before the run. `git-secret-guard uninstall`
removes `<state dir>/scan/` (a link in its place is left, with a note). The saved answers hold the values the model cited; they are
never printed.

### When a chunk fails

The pass never stops at the first finding or failure: every chunk is processed and the report lists every finding and every gap.

- A chunk whose answer breaks its contract (`invalid-answer`), gives no trustworthy verdict (`hook-error`), times out, or cannot start
  is a gap of kind `llm` for that unit, `(chunk n of m)` when it has several, and the other chunks go on.
- Only a quota, a rate limit, a provider outage or a network failure stops the pass: no further chunk starts, the chunks already
  running finish and are saved, and each chunk not sent is a gap `not sent: the LLM pass stopped after <cause>`.
- The report is always printed whole; findings with a gap exit 3. A rerun resumes from the checkpoint.

Ctrl-C (or HUP, TERM) during the pass ends it as during the scanners: exit 130 (129, 143), nothing on stdout, every running CLI call
ended, no further call; the chunks saved before stay in the checkpoint.

## Limits

- **The Betterleaks value is its match:** the text its rule matched, which can include the key name around the secret, so the same
  secret can show a different masked value under each engine.
- **Precision as in the hook:** the same rules and exemptions; nothing here is stricter than a commit.
- **Time:** every commit and every changed file is extracted and both scanners run over the whole set; a large history takes
  minutes. TruffleHog runs once over everything. Betterleaks runs four times (the files and messages, and the identities, each with
  and without the exemptions), except when HEAD has a `.gitleaks.toml` or `.gitleaksignore`: then the run with the exemptions is
  repeated once per version layer, so that HEAD's path rules and fingerprints see every version at the path it was committed under.
  There are as many layers as the most-changed file has versions with added lines: a file changed in 2,000 commits means about
  2,000 Betterleaks runs of a fraction of a second each.
- Rare oddities: [rarities.md](rarities.md).

## Maintainer notes

- **Code:** `lib/audit/` ([README](../lib/audit/README.md)): `scan.sh` (command and order of steps), `walk.sh` (commits and the two
  uncommitted snapshots into one scan tree), `policy.sh` (HEAD exemptions and the two variants), `engines.sh` (the adapter runs and
  value recovery), `report.sh` (grouping, text, JSON), `sarif.sh` (the SARIF log: one jq program over the JSON document that
  `audit_report_json_write` leaves in the work dir, never a second copy of the grouping or the mask), `mask.sh` (the one mask). Tests: `tests/audit/` ([README](../tests/audit/README.md)).
  `bin/git-secret-guard` loads only `scan.sh` at start; `audit_scan_load` loads `extract.sh`, both adapters and the other files when
  `scan` runs, and names a missing or unreadable one (exit 3), so a damaged share never stops `status` or `doctor` from reporting it.
- **The hook's code, unchanged:** extraction (`extract.sh`: `staged_diff`, `extract_added_lines`, `extract_lfs_objects`), the HEAD
  readers of `exempt.sh` and both adapters (`scan_trufflehog`, `scan_betterleaks`) run as they are; the hook does not load
  `lib/audit/`. One unit per commit, `staged` and `work tree`: unit `k` writes `base/scan/u<k>/<path>` (added line N at line N),
  `m<k>` (message), `p<k>` (new names) and `base/identity/scan/i<k>` (author line 1, committer line 2). Each unit's tree is judged
  by the hook's `scan_tree_verdict` (counts above zero and no file = an `extraction` gap) and listed with bash globs, never `find`
  (#25: a no-op `find` first on `PATH` would list nothing).
- **Two variants:** `with/` is the scan tree after the HEAD exemptions (excluded paths removed, Betterleaks run per layer with HEAD's
  files); `without/` is the same tree with every inline marker blanked to spaces (columns and line numbers kept). A value found only
  without is suppressed; the entry that hid it is looked up afterwards (`_audit_suppressed_by`).
- **Values:** TruffleHog's `Raw` from its JSON results; Betterleaks runs with `--redact`, so its value is cut from the scanned file
  at the reported columns (1.9.0: 1-based, inclusive, bytes, a CR counted as a byte of its line; `audit_cut_value` in
  `engines.sh`). A match that opens with the newline of the line before (our `*-bare` rules start `(?:^|[^a-z0-9_.])`) is reported
  by 1.9.0 with `StartLine` = that previous line, `StartColumn` = its length + 1 and an `EndColumn` one byte short (#179, probed
  with LF and CRLF, on one or more lines): the cut starts at column 1 of the next line, ends one byte later, and the finding is
  reported on the line the value is on. A position past the end of its line is an engine error, never a guessed value. Values stay
  in memory; the raw scanner output and `trufflehog.values` live only in the private work dir (owner-only, under `HOME` on Windows)
  that is removed on every exit, Ctrl-C included.
- **Supervisor and worker (#179):** `audit_scan_run` makes the work dir, then `audit_scan_supervise` runs the CLI again as the
  worker (`scan` with the same arguments and `GSG_AUDIT_WORK` naming the work dir, read once and unset) through the hook's
  `proc_supervise` (`lib/core/proc.sh`): the worker is a unit of its own (`setsid` group; on Windows the stop is TERM, then
  `taskkill` of its descendants, as in the hook), the supervisor only polls with a foreground `sleep`, and HUP, INT or TERM stops
  the unit and exits 129, 130 or 143. The worker traps TERM/INT/HUP (`worker_signal_traps`, shared with the hook), so the Windows
  TERM stays pending until taskkill has ended its descendants. The worker accepts `GSG_AUDIT_WORK` only when it names a
  `gsg-scan.XXXXXX` folder directly under the scan's base (`TMPDIR`, `HOME/.tmp` on Windows) that is not a link, is owned by the
  user, is mode 0700 (not checked on Windows), and holds nothing but `report`. Anything else exits 3 with nothing scanned, so a
  marker set by hand never writes the extracted lines into a folder of the user's. Before, the steps ran in a subshell of the CLI: a scanner that handles SIGINT and exits
  normally (TruffleHog does) let it go on to Betterleaks and the report, and on Windows bash runs a trap only after its native
  child returns. The worker's stdout goes to `report` in the work dir; the supervisor prints it only when the worker ended with
  0 to 3, so an interrupted scan prints nothing. The supervisor runs in a subshell, so its traps never replace the caller's, which
  remove the work dir. A TERM sent to the CLI's own pid alone (not its group) is acted on only once that subshell returns.
- **Mask:** `audit_mask` runs under `local -x LC_ALL=C` and finds character starts as bytes outside 0x80-0xBF, so the count is the
  same in every locale.
- **LLM pass (#137):** `audit_llm_run` (`lib/audit/llm.sh`) runs in the worker's `audit_scan_body` after both scanners, only once
  their verdicts are known and free of engine errors, so its notice goes to stderr and its estimate into the worker's report file.
  `llm.sh` holds the switches, the notice, the build (`_audit_llm_build`: one payload per unit through the hook's `llm-payload`, cut
  into chunks), the estimate, the merge of saved answers through the hook's `llm-verdict` and `llm-allow` (`_audit_llm_merge`) and
  the gaps (`_audit_llm_gaps`); the merge reads one snapshot of the checkpoint, takes each key's first line from `audit_llm_ckpt_keys`
(a line with no record too) and gives a checked chunk with no line a cause; `llm_payload.sh` decides what is withheld (`_audit_llm_withhold_rows`, `_audit_llm_withhold_names`,
  the `:message` section); `llm_dispatch.sh` holds the signature, the chunk key, the checkpoint (appended under a lock, links refused)
  and `audit_llm_dispatch` (4 calls at a time, each with the hook's per-call deadline). `lib/scan/llm-*` is reused unchanged but for
  the prompt's `:message` note: its digest is pinned in `llm_scan_assets_ok` and `test_llm_catalogue.sh`, and the hook's payload is
  byte-identical (it never writes a `:message` section, so `GSG_LLM_NOTICE_REV` stays). Every failure is a cause in
  `AUDIT_LLM_CAUSE` (`audit_llm_cause unit text [chunk]`, the first cause wins), never an early end: `_audit_llm_job_done` sets
  `AUDIT_LLM_STOP` only for `quota`, `rate-limit`, `provider-down` and `network`; the dispatch loop then starts nothing new, waits for
  the running jobs and gives each unsent job a cause; `audit_llm_run` returns 0, or 3 only for a dry run. The dispatch's HUP/INT/TERM
  traps ignore further signals, end every running CLI group and exit 129/130/143. Tests: `tests/audit/test_audit_llm.sh` with the
  stand-in CLI (`switch_on`/`switch_mode` play another mode for one call, [tests/scan/README.md](../tests/scan/README.md)).
