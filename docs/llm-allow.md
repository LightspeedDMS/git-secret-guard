# Exemptions for the LLM scan

Keep a reviewed `.sensitive-info-allow` at the repository root. The hook uses the copy at HEAD, so commit an exemption
before staging the change that needs it. These entries apply only to the [LLM scan](llm-scan.md).
For what to write in a given situation (JSON and configuration files, fixtures, docs, ownership files, public names),
see the [LLM exemption cookbook](exemptions-llm.md).

## Example `.sensitive-info-allow`

The names below are placeholders. Replace entries with the narrowest scope that fits your repository.

```text
# Additional settings locations. Each entry is a path or glob.
[settings]
workspace-registry/**  # environment values are maintained here
variable-sets/*.tf     # run-platform variable definitions

# Public names that the organization has approved.
[organization]
public-domain public.example.invalid       # placeholder for an approved public DNS domain
public-host service.example.test   # placeholder for one approved public host
public-email team@example.test      # placeholder for one published team address

# Generated paths whose contents and new names do not go to the LLM.
[skip]
generated/**  # reproduced from reviewed sources

[allow]
# Plain literal, then quoted literals with spaces, #, escaped quote and backslash.
net-internal-domain docs/** sample-host.example.invalid  # intentionally documented placeholder
host-config docs/** "sample # \"quoted\" \\ path"   # literal punctuation in a sample
host-config docs/symbols.md "*"                    # a literal asterisk in the reference
# A single code, then a parent code covering its dot-suffixed codes.
T1590.005 modules/legacy/security_groups.tf *       # legacy, migration tracked in <ticket>
T1590 docs/network-fixtures/** *                    # reviewed network fixtures
# A description that the model can cite by line number.
host-name docs/runbooks/** ~Placeholder node names in worked examples  # training material
# A matching name row must contain the full literal.
net-internal-domain :paths docs/runbooks/sample-host.example.invalid/a.md  # sample path in training
```

## Walkthrough

Blank lines and lines starting with `#` are comments. Put each section header on its own line. Every entry needs a
nonempty reason after `#`, with a space or tab before the `#` and a space after it. The file must be a regular file with at most 1,000 lines. The rendered
description header has a 16 KiB limit. An invalid file blocks a commit with eligible changes even if its own
`[skip]` would remove all candidates or the engine is missing. When there is nothing eligible before reading repository
LLM exemptions, the hook leaves the allow file unread.

Globs are unquoted, case-sensitive and relative to the repository root. `*` and `?` match within a path segment.
`**` as a whole segment can cross directories. A final `/**` requires at least one descendant. Use no leading slash,
empty segment, `.` or `..`. Ordinary `[allow]` globs match content rows. The special `:paths` selector in `[allow]`
matches only new-name rows.

- **`[settings]`** extends the built-in settings paths. The defaults are `*.tfvars`, `*.auto.tfvars`, `*.tfvars.json`,
  `values*.yaml`, `values*.yml`, `global.yaml`, `configs/**` and `overlays/*/**` at any depth. Findings whose rules
  permit settings are dropped on matching content paths. Rules marked `never` still apply.
- **`[organization]`** is case-insensitive and applies to domain, host, internal URL and email rules. `public-domain`
  covers the domain and its subdomains, including URL hosts and email domains. `public-host` covers the exact host and
  URLs on that host. `public-email` covers the exact address.
- **`[skip]`** excludes matching paths from the LLM request, including their content and new names. The local scanners
  still check them. The LLM already skips the root allow file and, at any depth, `package-lock.json`, `yarn.lock`,
  `pnpm-lock.yaml`, `go.sum`, `Cargo.lock`, `poetry.lock`, `Gemfile.lock`, `composer.lock`, `*.min.js` and `*.min.css`.
- **`[allow]`** takes a [rule ID or code](../lib/scan/llm-rules.tsv), a path selector, and a value. The bare `*` covers
  all values of matching rules on matching paths. A parent code also covers its dotted children, so `T1590` covers
  `T1590.005`. A shared code covers all catalogue rules with that code.
- The retired rule `conduct-unprofessional` is still accepted as a rule field, so an older allow file stays valid. Its
  entries allow nothing, for that rule or any other, and can be removed.
- **Built-in owner exemption:** in `CODEOWNERS`, `.github/CODEOWNERS`, `.gitlab/CODEOWNERS` and `docs/CODEOWNERS`
  (exact paths, case-sensitive), an account, email or person-name finding is dropped when its value is an owner on an
  owner row: `@handle`, `@org/team` or an email address after the path pattern, or a GitLab section's default owners.
  The hook checks the row it sent. Findings in comments, path patterns, section names or malformed rows still apply.
- Plain and double-quoted literals compare bytes and case as written. Quoting supports spaces and `#`, with `\"` and
  `\\` as the two escapes. A quoted `"*"` matches a literal asterisk. A literal uses the path selector and the
  containment test below. Its rule field is validated against the catalogue but does not narrow the match.
- A `~` description is sent with its rule, path selector and line number. The model must accept the candidate and cite
  that description's line. The hook verifies the cited entry's type, rule and path before accepting the drop. A failed
  claim is treated as a finding with `exception rejected`, subject to the ordinary finding filters.

For a literal to drop a candidate, the full literal must appear in the cited row and the reported value must be wholly
inside that literal. The hook checks the row as sent. With the example above:

| Cited row or name | Reported value | Result |
|---|---|---|
| `Use sample-host.example.invalid` in `docs/guide.md` | `sample-host.example.invalid` | Dropped by the full literal |
| `Use sample-host.example.invalid.suffix` in `docs/guide.md` | `sample-host.example.invalid.suffix` | Reported because the value extends past the allowed literal |
| `Use example.invalid` in `docs/guide.md` | `example.invalid` | Reported because the full literal is absent |
| `docs/runbooks/sample-host.example.invalid/a.md` as a new name | `sample-host.example.invalid` | Dropped by the `:paths` literal |

Organization matches can drop before literal matching. Git author and committer identity matches are also filtered
locally for identity rules.

## Inline markers

Use `gsg:sensitive-ok <reason>` on the same added line as the value. The model assesses the reason and the hook checks that
an accepted claim cites a sent row with a marker and a reason. A finding for the same candidate takes precedence.
This marker is separate from the [pattern scanners' inline markers](exemptions.md#inline-markers-skip-one-line-per-tool).

| Example | Expected handling |
|---|---|
| `host = <node>  # gsg:sensitive-ok Sample node name for this walkthrough` | An accurate reason can be accepted for a reported sample node |
| `host = <node>  # gsg:sensitive-ok approved` | A vague reason is rejected |
| `host = <node>  # gsg:sensitive-ok` | No reason, so the marker has no effect |
| `# gsg:sensitive-ok Sample node name` on the line above the value | No marker on the cited row, so the marker has no effect |

## Working with infrastructure repositories

1. Have the repository owners review and commit a `[settings]` section for repository-specific settings locations such as
   a workspace registry or variable-set definitions. That section holds paths only. Include it in templates for new repositories.
2. Put new environment-specific values in configuration. A hard-coded cloud account identifier in `main.tf` is a
   `T1590` finding. Declare a variable without a default and set it in each environment's `.auto.tfvars`, build the
   identifier from injected variables, or read it from a data source, remote state, SSM or Secrets Manager.
3. Move a legacy value when editing the line that contains it. If migration must wait, review and commit a
   path-scoped exception first, such as the `T1590.005` entry above. Untouched legacy lines cannot produce findings.
   A repository-wide migration can use the [local opt-out](llm-scan.md#notice-and-controls).
4. Supply a person's email, any IAM principal built from one, or a literal secret reference ID from outside the
   repository, such as Secrets Manager, SSM or a variable set in the run platform. These can be reported even in
   settings files. Team and role mailboxes are settings values and can be reported when hard-coded in code.
