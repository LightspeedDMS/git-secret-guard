#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

check_llm_rule_table() {
    local prompt="$1" rules="$2"
    tail -n 1 -- "$rules" | IFS= read -r _ || { fail "rule table must end in a newline"; return 1; }
    LC_ALL=C awk -F '\t' '
        /\r/ { exit 1 }
        NR == 1 { if ($0 != "rule_id\tcode\tname\tscope\tsummary") exit 1; next }
        NF != 5 || $1 !~ /^[a-z]+(-[a-z]+)+$/ || seen[$1]++ || $3 == "" { exit 1 }
        $2 !~ /^(T[0-9][0-9][0-9][0-9]|T[0-9][0-9][0-9][0-9]\.[0-9][0-9][0-9]|CWE-[0-9]+)$/ { exit 1 }
        $4 != "settings-only" && $4 != "never" { exit 1 }
        length($5) > 90 || $5 !~ /^[!-~]([ -~]*[!-~])?$/ { exit 1 }
        END { if (NR != 24) exit 1 }
    ' "$rules" || { fail "expected the C1 TSV header and 23 distinct, well-formed rule rows, each with a short summary"; return 1; }

    LC_ALL=C awk -F ' [|] ' 'BEGIN { OFS = "\t" }
        /^## / && NF == 3 {
            code = $2; sub(/ .*/, "", code)
            name = $2; sub(/^[^ ]+ /, "", name)
            print substr($1, 4), code, name, $3
        }
    ' "$prompt" >prompt-rules.tsv || return 1
    tail -n +2 -- "$rules" | cut -f 1-4 >catalogue-rules.tsv || return 1
    cmp -s -- prompt-rules.tsv catalogue-rules.tsv || { fail "C1 rows differ from the pinned prompt headings"; return 1; }
    cut -f 1 catalogue-rules.tsv >catalogue-ids.txt
}

check_llm_output_schema() {
    # shellcheck disable=SC2016 # Dollar-prefixed variables belong to jq.
    "$TEST_JQ" -es --rawfile ids catalogue-ids.txt '
        def schema_nodes:
            ., (.properties[]?, .items?, .anyOf[]? | select(. != null) | schema_nodes);

        def check_keywords:
            ["type", "properties", "required", "additionalProperties", "items", "enum", "minLength", "minimum", "anyOf"] as $known
            | (keys_unsorted - $known) as $unknown
            | if $unknown != [] then error("Unsupported schema keyword: \($unknown | join(", "))") else true end;

        def matches_type($expected):
            if $expected == "integer" then type == "number" and . == floor
            else type == $expected end;

        def conforms($schema):
            . as $instance
            | (($schema.type // []) | arrays // [.]) as $types
            | ($schema.type == null or any($types[]; . as $type | $instance | matches_type($type)))
            and ($schema.enum == null or ($schema.enum | index($instance) != null))
            and ($schema.minLength == null or (type == "string" and length >= $schema.minLength))
            and ($schema.minimum == null or (type == "number" and . >= $schema.minimum))
            and ($schema.required == null or all($schema.required[]; . as $key | $instance | has($key)))
            and ($schema.additionalProperties != false or (keys_unsorted - ($schema.properties | keys_unsorted) == []))
            and all(($schema.properties // {}) | keys_unsorted[]; . as $key |
                $instance | (has($key) | not) or (.[$key] | conforms($schema.properties[$key])))
            and ($schema.items == null or all(.[]; conforms($schema.items)))
            and ($schema.anyOf == null or any($schema.anyOf[]; . as $branch | $instance | conforms($branch)));

        (if length != 1 then error("Expected one JSON schema document") else .[0] end) as $schema
        | if all($schema | schema_nodes; check_keywords) then . else error("Unsupported schema") end
        | ($ids | split("\n") | map(select(length > 0))) as $rules
        | if [$schema | schema_nodes | .properties.rule.enum? | select(. != null)] == [$rules, $rules, $rules]
          then . else error("Schema rule enums must match the C1 rule IDs in order") end
        | {findings: [], exceptions: []} as $empty
        | {file: "a.txt", line: 1, rule: $rules[0], value: "example.test"} as $finding
        | ($finding + {kind: "marker", allow_line: null, accepted: true}) as $marker
        | ($finding + {kind: "allow", allow_line: 2, accepted: false}) as $allow
        | [
              {label: "empty arrays", answer: $empty},
              {label: "finding", answer: ($empty | .findings = [$finding])},
              {label: "marker", answer: ($empty | .exceptions = [$marker])},
              {label: "allow", answer: ($empty | .exceptions = [$allow])}
          ] as $good
        | [
              {label: "missing findings", answer: ($empty | del(.findings))},
              {label: "missing exceptions", answer: ($empty | del(.exceptions))},
              {label: "extra top-level field", answer: ($empty + {extra: true})},
              {label: "findings is an object", answer: ($empty | .findings = {})},
              {label: "exceptions is an object", answer: ($empty | .exceptions = {})},
              (
                  ["findings", "exceptions"][] as $array
                  | (if $array == "findings" then $finding else ($marker, $allow) end) as $row
                  | [
                      (
                          {extra: true}, {file: 1}, {rule: "unknown"}, {rule: "T1590.002"},
                          {value: ""}, {value: 1}, {line: 0}, {line: -1}, {line: "1"}, {line: 1.5},
                          (if $array == "exceptions" then
                              {kind: "other"}, {accepted: "true"},
                              (if $row.kind == "marker" then {allow_line: 1} else {allow_line: null}, {allow_line: 1.5} end)
                           else empty end)
                      ) | {label: "\($array) with edit \(.)", row: ($row + .)}
                  ] + [
                      ($row | keys_unsorted[]) as $field
                      | {label: "\($array) missing \($field)", row: ($row | del(.[$field]))}
                  ]
                  | .[] as $case | {label: $case.label, answer: ($empty | .[$array] = [$case.row])}
              )
          ] as $bad
        | all(($good[] + {valid: true}), ($bad[] + {valid: false}); . as $case |
            ($case.answer | conforms($schema)) == $case.valid
            or error("C4 schema has an incorrect verdict for \($case.label)"))
    ' <"$1" >/dev/null
}

test_the_llm_catalogue_matches_c1_and_c4() {
    local assets="$GSG_PROJECT/lib/scan" prompt hash
    prompt="$assets/llm-prompt.md"
    assert_file "$prompt" "benchmark prompt" || return 1
    hash="$(sha256sum <"$prompt")" || return 1
    # ^ invariant prompt bytes = #157 danger-model prompt plus #137's :message note (not benchmarked); any other change reruns the #132 C5 benchmark
    assert_eq "${hash%% *}" bd6306d2198948c89268578b26127053325a37b480f32af363f6d0b42e9e610b "benchmark prompt SHA-256" || return 1
    check_llm_rule_table "$prompt" "$assets/llm-rules.tsv" || return 1
    check_llm_output_schema "$assets/llm-schema.json"
}

test_a_retired_rule_in_the_allow_file_is_a_no_op() {
    printf '%s\n' '[allow]' 'conduct-unprofessional ** * # tone' 'conduct-unprofessional docs/** sample # tone' \
        'conduct-unprofessional docs/** ~old tone rule # tone' 'host-name docs/** sample # live' >"$SANDBOX/allow" || return 1
    # shellcheck disable=SC2016 # the child bash expands its own arguments
    run_cap env -i "${GSG_ENV[@]}" bash -c 'set -u
        for lib in core/common scan/exempt scan/llm-allow; do source "$1/lib/$lib.sh" || exit 9; done
        llm_allow_parse "$2" "$1/lib/scan/llm-rules.tsv" || exit
        printf "%s|%s\n" "${#LLM_ALLOW_A_FIELD[@]}" "${LLM_ALLOW_A_FIELD[*]}"
        llm_allow_descriptions_header' _ "$GSG_PROJECT" "$SANDBOX/allow" </dev/null
    assert_rc 0 "a retired rule leaves the file valid"
    assert_empty "$ERR" "and says nothing"
    assert_eq "$OUT" '1|host-name' "only the live entry is kept; no retired entry, no description header"
}

run_file_tests
