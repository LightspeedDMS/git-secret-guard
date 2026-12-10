# Exemption cookbook: the LLM step

This page shows what to do when the [LLM step](llm-scan.md) blocks a commit on something that is fine to publish, one
situation at a time. The syntax reference for `.sensitive-info-allow` is [llm-allow.md](llm-allow.md). The other cookbooks are
[trufflehog](exemptions-trufflehog.md) and [betterleaks](exemptions-betterleaks.md). A real internal value is never exempted.
Move it to configuration instead.

The names below are placeholders (`example.invalid`, `<node>`). Put your repository's values in their place.

## Which mechanism?

Narrowest first. Pick the first one that fits.

| Mechanism | Example | Scope | Who decides | Applies in |
|---|---|---|---|---|
| Inline marker | `# gsg:sensitive-ok <reason>` | one line | the model judges the reason | this commit |
| Literal | `host-name docs/** cache.example.invalid` | one value on matching paths | the hook, byte for byte | the commit after it is committed |
| Quoted literal | `org-codename docs/** "Project <Name>"` | a value with spaces or `#` | the hook | the commit after it is committed |
| `:paths` literal | `host-name :paths cache.example.invalid` | a value in new file names | the hook | the commit after it is committed |
| `~description` | `host-name docs/runbooks/** ~Example node names` | values the model matches to the description | the model cites, the hook checks | the commit after it is committed |
| `*` for a rule or code | `host-name tests/fixtures/** *` | every value of that rule on matching paths | the hook | the commit after it is committed |
| Parent code | `T1590 docs/network/** *` | every rule under that code | the hook | the commit after it is committed |
| `[organization]` | `public-domain example.invalid` | a public domain, host or mailbox, everywhere | the hook | the commit after it is committed |
| `[settings]` | `envs/**` | settings-only rules on matching paths | the hook | the commit after it is committed |
| `[skip]` | `generated/**` | nothing on matching paths is sent | the hook | the commit after it is committed |
| `.secret-scan-ignore` | `tests/fixtures/**  # reason` | every scanner and the LLM step | the hook | the commit after it is committed |

Prefer content over line numbers: line numbers move. Every form here matches content or paths. None names a line number.
Literal, `*`, `:paths`, `[organization]`, `[settings]` and `[skip]` are decided by the hook alone, so they hold on every run. A
marker or a `~description` is judged by the model each time.

## What you see

```text
git-secret-guard: 1 finding(s) from the LLM check (claude) in lines this commit adds:
  docs/runbook.md:2  host-name (T1592)  hard-coded; move it to configuration
    the name of a specific internal host, server, cluster or database instance
  0 exceptions accepted, 0 findings dropped by allow entries or scope
```

Each row gives the path and line, the rule ID, its code, the scope and a summary line from the shipped catalogue. Never a value.
The rule ID or the code is what an `[allow]` entry names. A new file name is masked as `new file <N>` until it is verified clean.
`exception rejected` at the end of a row means a marker or `~description` claim for it failed.

The scope column tells you what can drop the finding:

- `hard-coded; move it to configuration` is a **settings-only** rule. In a [settings path](llm-allow.md#walkthrough) the value is
  expected and the finding is dropped.
- `must not be in a repository` is a **never** rule. `[settings]` does not drop it. Only an `[allow]` entry, a marker or a skip does.

**The rule field of a literal does not narrow it.** A literal drops every finding whose value lies inside it on the matching
paths, whatever rule the model chose. Verified: a literal written for `net-internal-domain` dropped the same host reported as
`host-name`. So you do not have to guess the rule the model will pick for a literal. For `*` and `~` entries the rule or code does
matter.

## Inline marker: good and bad reasons

```python
HOST = "<node>"  # gsg:sensitive-ok made-up host name for this unit test, not a real server
```

The marker works in the same commit. The model reads the reason and accepts it only if it explains why this value is safe here.
Verified on Claude:

| Line | Result |
|---|---|
| a test file, reason "made-up host name for this unit test, not a real server" | accepted |
| a walkthrough page, reason "placeholder node name in this walkthrough" | accepted |
| production code, reason "approved" | rejected: too vague |
| production code, reason "fictional node name used only by the unit tests" | rejected: the reason did not fit a line in production code |
| `# gsg:sensitive-ok` with no reason, or the marker on the line above | no effect |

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

Verified: an internal URL in `config/services.json` and an IP address in `envs/prod/network.hcl` were blocked, then dropped
after this entry. JSON cannot hold a marker, so `[settings]` or an `[allow]` entry is the way for a JSON file.

The built-in settings paths need no entry: `*.tfvars`, `*.auto.tfvars`, `*.tfvars.json`, `values*.yaml`, `values*.yml`,
`global.yaml`, `configs/**` and `overlays/*/**` ([walkthrough](llm-allow.md#walkthrough)). Never rules still apply in settings
files: a person's email, an account name or a secret's storage location stay findings there.

## JSON that is not configuration (`package.json`, `composer.json`, API samples)

Use an `[allow]` literal scoped to the file. A quoted literal can hold the whole value, so every part of it the model might report
(the name, the address) lies inside it:

```text
[allow]
id-email-personal package.json "<Maintainer Name> <maintainer@example.invalid>"  # published npm author field
```

## Lockfiles, minified and generated files

Never sent: the root allow file and, at any depth, `package-lock.json`, `yarn.lock`, `pnpm-lock.yaml`, `go.sum`,
`Cargo.lock`, `poetry.lock`, `Gemfile.lock`, `composer.lock`, `*.min.js` and `*.min.css`. For other generated code:

```text
[skip]
generated/**  # generated from the reviewed OpenAPI spec
```

Verified: an internal URL in `generated/client_config.py` blocked, then passed after the entry. `[skip]` sends nothing from those
paths, neither content nor new names. The pattern scanners still check them.

## CSV, TSV and other data files

No comment syntax. Use `*` entries for the rules that fire, scoped to the data folder:

```text
[allow]
host-name tests/fixtures/** *  # synthetic host names for the parser tests
```

Verified: two host names in `tests/fixtures/hosts.txt` blocked, then passed. For data that should never leave your machine at
all, use `[skip]`.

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

Verified: each of these blocked without its entry and passed with it. Names under reserved domains (`example.com`, `.invalid`,
`.test`) were not reported in these runs, so they are the safer choice for new docs.

## Vendored code, third-party SDK samples, OpenAPI specs

```text
[skip]
third_party/**       # vendored SDK, upstream release unchanged
api/openapi/**       # upstream specs with sample servers
```

`[skip]` applies to the LLM step only. The pattern scanners still check these paths ([trufflehog](exemptions-trufflehog.md#vendored-code-third-party-sdk-samples-openapi-specs)).

## CI/CD and infrastructure

- Variable references (`${{ secrets.X }}`, `var.x`, `{{ .Values.x }}`) are not values.
- A hard-coded account ID, IP address or host in `main.tf` is a finding by design. Move it to a variable set in `.auto.tfvars` or
  a data source ([infrastructure repositories](llm-allow.md#working-with-infrastructure-repositories)).
- A workspace registry or variable-set folder that is your configuration: add it to `[settings]`.

## Ownership and attribution files

| File | What happens | Entry |
|---|---|---|
| `CODEOWNERS` at any path | owners (`@handle`, `@org/team`, an email) only say who reviews the code and are not reported by design; the model is not deterministic, so one may still be | `T1589 **/CODEOWNERS *  # code owners: handles, teams and addresses` |
| `AUTHORS`, `.mailmap`, `CITATION.cff` | names and emails that only say who wrote or maintains the code are not reported by design; the model is not deterministic, so one may still be (`id-email-personal`, `id-person-name`) | `T1589 AUTHORS *  # the list of contributors, published with every release` |
| a manifest author field (`package.json`, `composer.json`) | the same | the quoted literal [above](#json-that-is-not-configuration-packagejson-composerjson-api-samples) |

The `CODEOWNERS` entry also covers names, handles and emails in the comments of every `CODEOWNERS` file, the root one included:
a comment that ties a named person to access then passes unless another rule, such as `host-name`, reports it.

Verified: without entries, `CODEOWNERS` files at the root, under `.gitlab/` and in a subfolder passed on every run, with no
finding from the model; a comment in one that tied a person to access was still reported. With the earlier prompt and
without entries, the model reported the emails in `AUTHORS` and `package.json` on one run and not on another; with the
entries, both runs passed. The entries remain cheap insurance.

## The organization's public names

```text
[organization]
public-domain example.invalid         # the organization's public domain
public-host status.example.invalid    # the public status page only
public-email help@example.invalid     # the published support mailbox
```

Verified: a role mailbox and an admin URL on a domain blocked, then passed after `public-domain`. Note what that means:
**`public-domain` covers every subdomain**, including an admin or internal host on it. If only some hosts are public, list them
with `public-host` and the mailboxes with `public-email`.

## One value that recurs across many files vs one occurrence

| Situation | Entry |
|---|---|
| One line | the inline marker |
| One value in one folder | a literal with that folder's glob |
| One value everywhere | a literal with `**`: `host-name ** cache.example.invalid  # documented cache host` |
| Many values of one kind in one folder | `*` for the rule on that folder |

Prefer the literal: it allows that value and nothing else. `*` on `**` allows every value of the rule in the repository. Do not.

A literal drops a finding only when the reported value lies wholly inside it ([the containment test](llm-allow.md#walkthrough)).
Verified: the host literal above dropped `CACHE = "cache.example.invalid"`, but a `curl http://cache.example.invalid/warm` line was
still reported as `internal-url`, because the model reported the whole URL. Add the URL as a literal of its own
(`internal-url ** http://cache.example.invalid/warm  # documented warm-up endpoint`), or put such lines in configuration.

## A finding inside `.sensitive-info-allow`

The root allow file is never sent to the model, so it cannot block the LLM step. Literals, `[organization]` values and reasons are
used locally. Only `~description` entries are sent, as a header. The pattern scanners do scan the file. A credential-shaped value
in it blocks like anywhere else.

## Committing the entry first, and the first commit

`.sensitive-info-allow` is read from HEAD. An entry staged with the change it covers does not apply (verified), and a repository
with no commits has none. The sequence is in [Committing an exemption](exemptions.md#committing-an-exemption). The allow file commits
on its own, because it is never sent. A marker needs no such step.

## An older allow file with `conduct-unprofessional`

The `conduct-unprofessional` rule is retired. An entry that names it is still accepted, so an older file stays valid, but it
allows nothing, for that rule or any other. Remove it when you next edit the file (verified: a file holding one committed and the
next commit was checked normally).

## What not to do

- `git commit --no-verify` for a false positive. Add the entry, so the next commit does not hit the same block.
- `[skip] **`, or `*` on `**`. That turns the step off without saying so. Use the [local opt-out](llm-scan.md#notice-and-controls)
  if that is what you mean.
- `[settings]` for code folders (`src/**`). Settings-only findings in code are the ones the step exists for.
- A vague marker reason (`approved`, `ok`). It is rejected, and it tells the next reader nothing.
- Values from a real system "temporarily" allowed. Move them to configuration.
