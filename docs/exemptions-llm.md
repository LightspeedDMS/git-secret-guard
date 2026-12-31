# Exemption cookbook: the LLM step

This page shows what to do when the [LLM step](llm-scan.md) blocks a commit on something that is fine to publish, one
situation at a time. The syntax reference for `.sensitive-info-allow` is [llm-allow.md](llm-allow.md). The other cookbooks are
[trufflehog](exemptions-trufflehog.md) and [betterleaks](exemptions-betterleaks.md). A real internal value is never exempted.
Move it to configuration instead.

The names below are placeholders (`example.invalid`, `<node>`). Put your repository's values in their place.

## Which mechanism?

Narrowest first. Pick the first one that fits. Every form but the marker applies from the commit after its exemption file is
[committed](#committing-the-entry-first-and-the-first-commit). None names a line number, so each survives edits.

| Mechanism | Example | Scope | Who decides |
|---|---|---|---|
| Inline marker | `# gsg:sensitive-ok <reason>` | one line, this commit | the model judges the reason |
| Literal | `host-name docs/** cache.example.invalid` | one value on matching paths, whatever rule the model picks | the hook, byte for byte |
| Quoted literal | `org-codename docs/** "Project <Name>"` | a value with spaces or `#` | the hook |
| `:paths` literal | `host-name :paths cache.example.invalid` | a value in new file names | the hook |
| `~description` | `host-name docs/runbooks/** ~Example node names` | values the model matches to the description | the model cites, the hook checks |
| `*` for a rule or code | `host-name tests/fixtures/** *` | every value of that rule on matching paths | the hook |
| Parent code | `T1590 docs/network/** *` | every rule under that code | the hook |
| `[organization]` | `public-domain example.invalid` | a public domain, host or mailbox, everywhere | the hook |
| `[settings]` | `envs/**` | settings-only rules on matching paths | the hook |
| `[skip]` | `generated/**` | nothing on matching paths is sent | the hook |
| `.secret-scan-ignore` | `tests/fixtures/**  # reason` | every scanner and the LLM step | the hook |

## What you see

```text
git-secret-guard: 1 finding(s) from the LLM check (claude) in lines this commit adds:
  docs/runbook.md:2  host-name (T1592)  hard-coded; move it to configuration
    the name of a specific internal host, server, cluster or database instance
  0 exceptions accepted, 0 findings dropped by allow entries or scope
```

The rule ID or the code is what an `[allow]` entry names. The scope column tells you what can drop the finding:

- `hard-coded; move it to configuration` is a **settings-only** rule. In a [settings path](llm-allow.md#walkthrough) the value is
  expected and the finding is dropped.
- `must not be in a repository` is a **never** rule. `[settings]` does not drop it; the other forms of
  [Which mechanism?](#which-mechanism) can.

## Inline marker: good and bad reasons

```python
HOST = "<node>"  # gsg:sensitive-ok made-up host name for this unit test, not a real server
```

The model is told to accept the reason only if it explains why this value is safe here ([marker rules](llm-allow.md#inline-markers)).
Observed with Claude on 2026-12-09:

| Line | Result |
|---|---|
| a test file, reason "made-up host name for this unit test, not a real server" | accepted |
| a walkthrough page, reason "placeholder node name in this walkthrough" | accepted |
| production code, reason "approved" | rejected: too vague |
| production code, reason "fictional node name used only by the unit tests" | rejected: the reason did not fit a line in production code |

A good reason says what the value is and why it is not real or is public. Use a marker for one line. For repeated values, use an
entry that the hook decides.

## Configuration files, including JSON (`config/*.json`, `appsettings.json`, Helm values, `.tfvars`)

Configuration is the right place for environment values. Most network and host rules are settings-only, so the fix is to tell
the hook where the configuration lives:

```text
[settings]
config/services.json   # service endpoint map read at start-up
envs/**                # per-environment settings, owned by the platform team
```

JSON cannot hold a marker, so `[settings]` or an `[allow]` entry is the way for a JSON file. The
[built-in settings paths](llm-allow.md#walkthrough) need no entry.

## JSON that is not configuration (`package.json`, `composer.json`, API samples)

Use an `[allow]` literal scoped to the file. A quoted literal can hold the whole value, so every part of it the model might report
(the name, the address) lies inside it:

```text
[allow]
id-email-personal package.json "<Maintainer Name> <maintainer@example.invalid>"  # published npm author field
```

## Lockfiles, minified and generated files

Common lockfiles and minified files are never sent ([the built-in list](llm-allow.md#walkthrough)). For other generated code:

```text
[skip]
generated/**  # generated from the reviewed OpenAPI spec
```

## CSV, TSV and other data files

No comment syntax. Use `*` entries for the rules that fire, scoped to the data folder:

```text
[allow]
host-name tests/fixtures/** *  # synthetic host names for the parser tests
```

For data that should never leave your machine at all, use `[skip]`.

## Test fixtures and sample data with made-up people

Fake people trip the identity rules (`T1589` and its children) and `pii-linkable`. A parent code covers all identity rules at once:

```text
[allow]
T1589 tests/fixtures/people/** *         # generated people for the import tests
pii-linkable tests/fixtures/people/** *  # generated addresses and birth dates
```

Keep the path to the fixture folder. `T1589 tests/** *` would also pass a real colleague's name or address that a test ties to access or private data.

## Documentation and tutorials

| Situation | Recommended |
|---|---|
| One documented sample host | `host-name docs/** cache.example.invalid  # documented placeholder` (a literal) |
| Many sample names in a runbook | `host-name docs/runbooks/** ~Example database node names in the failover walkthrough  # training material` |
| Network diagrams | `T1590 docs/network/** *  # reviewed network diagrams` (the parent code covers addresses, ranges, VLANs and routes) |
| A page named after a host | `host-name :paths cache.example.invalid  # page named after the documented host` |

In runs of 2026-12-09, names under reserved domains (`example.com`, `.invalid`, `.test`) were not reported, so they are the
safer choice for new docs.

## Vendored code, third-party SDK samples, OpenAPI specs

```text
[skip]
third_party/**       # vendored SDK, upstream release unchanged
api/openapi/**       # upstream specs with sample servers
```

The pattern scanners still check these paths ([trufflehog](exemptions-trufflehog.md#vendored-code-third-party-sdk-samples-openapi-specs)).

## CI/CD and infrastructure

Variable references (`${{ secrets.X }}`, `var.x`, `{{ .Values.x }}`) are not values. A hard-coded account ID, IP address or
host in `main.tf` is a finding by design (`T1590`):

1. Have the repository owners commit a `[settings]` section for the repository's settings locations (a workspace registry,
   variable-set definitions). Include it in templates for new repositories.
2. Put environment values in configuration: a variable without a default set in each environment's `.auto.tfvars`, injected
   variables, a data source, remote state, SSM or Secrets Manager.
3. Move a legacy value when you edit its line; the hook reports only lines a commit adds. If migration must wait, commit a
   path-scoped entry first (`T1590.005 modules/legacy/security_groups.tf *  # legacy, migration tracked in <ticket>`). A
   repository-wide migration can use the [local opt-out](llm-scan.md#notice-and-controls).
4. Supply a person's email, an IAM principal built from one, or a secret reference ID from outside the repository: these are
   reported even in settings files. Team and role mailboxes are settings values, reported when hard-coded in code.

## Ownership and attribution files

| File | What happens | Entry |
|---|---|---|
| `CODEOWNERS` at any path | owners (`@handle`, `@org/team`, an email) only say who reviews the code and are not reported by design; the model is not deterministic, so one may still be | `T1589 **/CODEOWNERS *  # code owners: handles, teams and addresses` |
| `AUTHORS`, `.mailmap`, `CITATION.cff` | names and emails that only say who wrote or maintains the code are not reported by design; the model is not deterministic, so one may still be (`id-email-personal`, `id-person-name`) | `T1589 AUTHORS *  # the list of contributors, published with every release` |
| a manifest author field (`package.json`, `composer.json`) | the same | the quoted literal [above](#json-that-is-not-configuration-packagejson-composerjson-api-samples) |

The `CODEOWNERS` entry also covers names, handles and emails in the comments of every `CODEOWNERS` file, the root one included:
a comment that ties a named person to access then passes unless another rule, such as `host-name`, reports it.

## The organization's public names

```text
[organization]
public-domain example.invalid         # the organization's public domain
public-host status.example.invalid    # the public status page only
public-email help@example.invalid     # the published support mailbox
```

**`public-domain` covers every subdomain**, including an admin or internal host on it. If only some hosts are public, list them
with `public-host` and the mailboxes with `public-email`.

## One value that recurs across many files vs one occurrence

Prefer a literal with the narrowest glob that covers the files, `**` if it recurs everywhere: it allows that value, or a part of
it, and nothing else. A literal drops a finding only when the reported value lies wholly inside it
([the containment test](llm-allow.md#walkthrough)). `host-name ** cache.example.invalid` drops `CACHE = "cache.example.invalid"`,
but not a whole URL the model reports from a `curl http://cache.example.invalid/warm` line as `internal-url`. Add the URL as a
literal of its own (`internal-url ** http://cache.example.invalid/warm  # documented warm-up endpoint`), or put such lines in
configuration.

## A finding inside `.sensitive-info-allow`

The root allow file is never sent to the model, so the LLM step reports nothing in it. The pattern scanners do scan the file: a
credential-shaped value in it blocks like anywhere else.

## Committing the entry first, and the first commit

`.sensitive-info-allow` is read from HEAD: an entry staged with the change it covers does not apply, and a repository with no
commits has none. The sequence is in [Committing an exemption](exemptions.md#committing-an-exemption). A marker needs no such step.

## What not to do

- `git commit --no-verify` for a false positive. Add the entry, so the next commit does not hit the same block.
- `[skip] **`: it turns the step off without saying so (and `*` on `**` a rule). Use the
  [local opt-out](llm-scan.md#notice-and-controls) if that is what you mean.
- `[settings]` for code folders (`src/**`). Settings-only findings in code are the ones the step exists for.
