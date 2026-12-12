# Scanning a whole repository (`scan`)

`git-secret-guard scan` runs the two scanners of the commit hook, TruffleHog and Betterleaks, over everything a repository already
holds: every commit reachable from any ref, and the staged, unstaged and untracked changes. It answers "did a secret get in before the
hook was installed, or past it?" It changes nothing in the repository and prints no secret: each value is masked.

```bash
git-secret-guard scan                    # the repository of the current folder
git-secret-guard scan path/to/repo       # another one
git-secret-guard scan --format json      # the versioned JSON document below
```

It needs an install (it reads the scanner paths from the installed `settings`, like the hook), jq and git >= 2.54. It is a CLI
command, not part of a commit: the hook never loads it, and the LLM step of the hook does not run here.

## Exit status

| Status | Meaning |
|---|---|
| 0 | complete, no finding (suppressed entries may exist) |
| 1 | complete, at least one finding |
| 2 | usage error: an unknown option, a `--format` other than `text` or `json`, more than one repository, a path that is not a folder or not in a git repository |
| 3 | incomplete: at least one gap or one engine that did not run or finish, or a step that failed (no install, no jq, an old git); findings that were found are still listed |

Exit 3 outranks exit 1: a scan with findings and a gap exits 3, and the findings are in the output.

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

Every value is shown masked, by one function (`audit_mask` in `lib/audit/mask.sh`), in the text and in the JSON alike:

- A value of 12 characters or more shows its first 4 and last 2 characters, with one `*` per hidden character between them.
- A value under 12 characters is all `*`, one per character.
- Characters are counted as characters, not bytes: a multibyte character is never cut, whatever the locale.
- A newline, tab or other control character in the shown part becomes `?`, so a value is always one line.
- A file name that holds a flagged value is shown with that value masked, also where the same file is named as a `file` finding.

No other byte derived from a value is printed or written to the JSON: no hash, no length beyond the number of `*`, no fingerprint.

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
| `engines[].complete`, `engines[].errors` | `false` with the engine's error lines when it did not run or finish |
| `findings[].scope` | `file`, `message`, `author`, `committer` or `path` |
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

An engine that does not run or does not finish is not a gap: it is listed under `engines` (text: `ENGINE ... did not run or did not
finish`) and the other engine's findings are still reported, with exit 3.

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
  value recovery), `report.sh` (grouping, text, JSON), `mask.sh` (the one mask). Tests: `tests/audit/` ([README](../tests/audit/README.md)).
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
  at the reported columns (1.9.0: 1-based, inclusive, bytes). Values stay in memory; the raw scanner output and `trufflehog.values`
  live only in the private work dir (owner-only, under `HOME` on Windows) that is removed on every exit, Ctrl-C included.
- **Mask:** `audit_mask` runs under `local -x LC_ALL=C` and finds character starts as bytes outside 0x80-0xBF, so the count is the
  same in every locale.
