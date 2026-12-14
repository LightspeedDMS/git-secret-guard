# shellcheck shell=bash

# ^ invariant the SARIF log is a jq rewrite of report.json => the same masks, catalogue names and suppressed_by entries as --format json
# ^ security the mask = the one field from a value; no fingerprint, hash or length; an llm result names its catalogue rule only
# shellcheck disable=SC2016 # a jq program, every $name is jq's
AUDIT_SARIF_JQ='
def uri: split("/") | map(@uri) | join("/");
def rid: .engine + "/" + .rule;
def title: if .engine == "llm" then "\(.name) (\(.code))" else "\(.engine) \(.rule)" end;
def location:
  (if (.scope == "file" or .scope == "path") and .path != null then
     {physicalLocation: ({artifactLocation: {uri: (.path | uri)}}
       + (if .scope == "file" and (.line | type) == "number" and .line > 0 then {region: {startLine: .line}} else {} end))}
   else {} end)
  + (if .scope == "file" then {} else {logicalLocations: [{name: .scope}]} end);
def result($ids):
  rid as $r
  | {ruleId: $r, ruleIndex: ($ids | index($r)), level: "error",
     message: {text: (if .engine == "llm" then title + "; the LLM pass shows no value" else title + ": value \(.value)" end)},
     locations: [location],
     properties: ({scope, line, first, commits, uncommitted, refs, in_worktree} + (if .engine == "llm" then {code, name} else {} end))};
def justification: .kind + (if .file != null then " " + .file + (if .line != null then ":\(.line)" else "" end) else "" end) + ": " + .reason;
. as $doc
| ([.findings[], .suppressed[]] | map(rid) | unique) as $ids
| {"$schema": "https://json.schemastore.org/sarif-2.1.0.json", version: "2.1.0",
   runs: [{
     tool: {driver: {name: "git-secret-guard", version: $version,
       rules: [$ids[] as $id | first(($doc.findings[], $doc.suppressed[]) | select(rid == $id))
         | {id: rid, name: (if .engine == "llm" then .name else .rule end), shortDescription: {text: title},
            properties: ({engine} + (if .engine == "llm" then {code} else {} end))}]}},
     invocations: [{executionSuccessful: (.status != "incomplete"),
       toolExecutionNotifications: [(.gaps[] | {level: "error", message: {text: "gap \(.kind): \(.text)"}}),
         (.engines[] | .name as $n | .errors[] | {level: "error", message: {text: "engine \($n) did not run or did not finish: \(.)"}})]}],
     results: [(.findings[] | result($ids)),
       (.suppressed[] | result($ids) + {suppressions: [{kind: "external", justification: (.suppressed_by | justification), properties: .suppressed_by}]})],
     properties: {repository, status, coverage}}]}'

# ^ invariant prints one SARIF 2.1.0 log of the scan, indented by jq; rc 1 = the version, the write or jq failed; doc:docs/audit.md#sarif---format-sarif
# ^ coupled bin/git-secret-guard:cli_version prints the name and VERSION; the worker = this CLI => cli_version is defined
# ^ security jq stderr dropped => its error text quoting document bytes never reaches the terminal; audit_scan_body names the failure
audit_report_sarif() {
    local version
    version="$(cli_version)" || return 1
    audit_report_json_write || return 1
    "$JQ_BIN" --arg version "${version#"$GSG_NAME "}" "$AUDIT_SARIF_JQ" "$AUDIT_WORK/report.json" 2>/dev/null || return 1
}
