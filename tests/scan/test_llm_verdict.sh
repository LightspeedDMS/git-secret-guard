#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

# ^ invariant pass only sandbox files and the recorded jq to the checker
# shellcheck disable=SC2016 # the child bash expands its own arguments
lv_run() {
    run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" PATH="${GIT%/*}:$TEST_BASE_PATH" bash -c '
        set -u
        JQ_BIN=$2
        for lib in core/common scan/exempt scan/llm-allow scan/llm-verdict; do
            source "$1/lib/$lib.sh" || exit 2
        done
        if [ -f "$3/allow" ]; then llm_allow_parse "$3/allow" "$1/lib/scan/llm-rules.tsv" || exit 2; fi
        if [ -f "$3/render" ]; then
            source "$1/lib/scan/extract.sh" && source "$1/lib/scan/llm-payload.sh" &&
                staged_trees_init "$3" && staged_merge_trees_init && exempt_load_paths_only "$3" &&
                llm_payload_collect "$3/payload" && llm_payload_context "$3/payload" &&
                llm_allow_load "$3" "$1/lib/scan/llm-rules.tsv" &&
                llm_payload_render "$3/payload" "$3/hits" "$3/failed" && llm_verdict_identity_load || exit 2
        fi
        llm_verdict_check "$3/answer" "$3/payload" "${4:-1}" "$3/result" "$1/lib/scan/llm-rules.tsv"
        rc=$?
        if [ "$rc" -eq 2 ]; then printf "%s\n" "$LLM_VERDICT_ERROR" >&2; fi
        if [ "$rc" -eq 0 ] && [ -f "$3/report" ]; then
            llm_verdict_rules_load "$1/lib/scan/llm-rules.tsv" &&
                llm_verdict_mask_load "$3/payload" "$3/result/clean" || exit 2
            while IFS="|" read -r raw coordinate rule rejected; do
                llm_verdict_report_line "$raw" "$coordinate" "$rule" "$rejected" || exit 2
            done <"$3/report"
        fi
        exit "$rc"
    ' _ "$GSG_PROJECT" "${LV_JQ:-$TEST_JQ}" "$LV_WORK" "${1:-1}"
}

test_verdict_accepts_one_answer_without_duplicate_keys() {
    LV_WORK="$SANDBOX/${FUNCNAME[0]}"
    mkdir -p -- "$LV_WORK/payload" &&
        printf 'file\0example.txt\0example.txt\0' >"$LV_WORK/payload/manifest" &&
        printf '=== example.txt  [code]\n@@ -0,0 +1 @@\n    1  +  example\n' >"$LV_WORK/payload/body.1" &&
        printf '{"findings":[],"exceptions":[]}\n' >"$LV_WORK/answer" || return 1
    lv_run
    assert_rc 0 "a complete empty answer is valid"
    assert_empty "$OUT" "the verdict is silent"
    assert_empty "$ERR" "the verdict has no diagnostics"
    rm -r -- "$LV_WORK/result" || return 1
    printf '{"findings":[],"exceptions":[],"findings":[]}\n' >"$LV_WORK/answer" || return 1
    lv_run
    assert_rc 1 "a repeated empty array key is invalid"
    assert_empty "$OUT$ERR" "the invalid verdict is silent"
}

test_verdict_cites_only_added_rows_in_the_named_chunk() {
    LV_WORK="$SANDBOX/${FUNCNAME[0]}"
    mkdir -p -- "$LV_WORK/payload" &&
        printf '%s\0' file example.txt example.txt file ./:paths :paths path 1 :paths path 2 later.txt \
            >"$LV_WORK/payload/manifest" &&
        printf '%s\n' '=== example.txt  [code]' '@@ -1,3 +1,4 @@' '    1     context' \
            '    2     [withheld]' '    3  +  example' '    4     overlap' '=== ./:paths  [code]' \
            '@@ -0,0 +1 @@' '    1  +  example' '=== :paths  [code]' '    1  +  ./:paths' >"$LV_WORK/payload/body.1" &&
        printf '%s\n' '=== example.txt  [code]' '@@ -7 +7 @@' '    7  +  later' '=== :paths  [code]' \
            '    2  +  later.txt' >"$LV_WORK/payload/body.2" || return 1
    local file line value want
    while IFS='|' read -r file line value want; do
        printf '{"findings":[{"file":"%s","line":%s,"rule":"host-name","value":"%s"}],"exceptions":[]}\n' \
            "$file" "$line" "$value" >"$LV_WORK/answer" || return 1
        lv_run
        assert_rc "$want" "citation of $file at $line"
        assert_empty "$OUT$ERR" "the verdict is silent"
        no_leak "$value"
        rm -rf -- "$LV_WORK/result" || return 1
    done <<'CASES'
example.txt|3|example|0
./:paths|1|example|0
:paths|1|./:paths|0
:paths|2|later.txt|1
:paths|3|example|1
example.txt|1|context|1
example.txt|2|[withheld]|1
example.txt|4|overlap|1
example.txt|7|later|1
example.txt|3|context|1
example.txt|3|later|1
example.txt|3|@@|1
unknown.txt|3|example|1
CASES
}

test_verdict_cites_only_added_rows_in_a_rendered_merge() {
    LV_WORK="$SANDBOX/${FUNCNAME[0]}"
    local tree head other merge_head line value want
    mkdir -p -- "$LV_WORK" && new_repo "${FUNCNAME[0]}" && gitx config core.autocrlf false &&
        stage_file merge.txt common 'first parent' end &&
        tree="$(gitx write-tree)" && head="$(gitx commit-tree "$tree" -m baseline)" && gitx update-ref HEAD "$head" &&
        stage_file merge.txt common 'second parent' end &&
        tree="$(gitx write-tree)" && other="$(gitx commit-tree "$tree" -m 'other parent')" &&
        merge_head="$(gitx rev-parse --git-path MERGE_HEAD)" && printf '%s\n' "$other" >"$merge_head" &&
        stage_file merge.txt common 'first parent' 'second parent' 'merge addition' end &&
        : >"$LV_WORK/render" && : >"$LV_WORK/hits" && : >"$LV_WORK/failed" &&
        printf '{"findings":[],"exceptions":[]}\n' >"$LV_WORK/answer" || return 1
    lv_run
    assert_rc 0 "an empty answer is valid for a rendered merge"
    assert_empty "$OUT$ERR" "the empty merge verdict is silent"
    [ -s "$LV_WORK/payload/body.1" ] || return 1
    assert_contains "$(<"$LV_WORK/payload/body.1")" $'=== merge.txt  [code]\n@@@ ' "the payload has a combined hunk"
    rm -f -- "$LV_WORK/render" || return 1
    while IFS='|' read -r line value want; do
        rm -rf -- "$LV_WORK/result" &&
            printf '{"findings":[{"file":"merge.txt","line":%s,"rule":"host-name","value":"%s"}],"exceptions":[]}\n' \
                "$line" "$value" >"$LV_WORK/answer" || return 1
        lv_run
        assert_rc "$want" "merge citation at line $line"
        assert_empty "$OUT$ERR" "the merge verdict is silent"
        no_leak "$value"
    done <<'CASES'
4|merge addition|0
2|first parent|1
CASES
}

test_verdict_verifies_exceptions_and_folds_conflicting_copies() {
    LV_WORK="$SANDBOX/${FUNCNAME[0]}"
    mkdir -p -- "$LV_WORK/payload" &&
        printf '%s\0' file example.txt example.txt path 1 unflagged.txt path 2 candidate.txt >"$LV_WORK/payload/manifest" &&
        printf '%s\n' '=== example.txt  [code]' '@@ -0,0 +1,12 @@' \
            '    1  +  example gsg:sensitive-ok test reason' '    2  +  example' \
            '    3  +  example gsg:sensitive-ok   ' '    4  +  example' '    5  +  example' \
            '    6  +  example' '    7  +  example' '    8  +  example' \
            '    9  +  example gsg:sensitive-ok test reason' '   10  +  example gsg:sensitive-ok test reason' \
            '   11  +  example' '   12  +  example' '=== :paths  [code]' '    1  +  unflagged.txt' \
            '    2  +  candidate.txt' >"$LV_WORK/payload/body.1" &&
        printf '%s\n' '[allow]' 'T1592 example.txt ~example description # test' \
            'T1592 example.txt unrelated # test' 'T1590 example.txt ~different rule # test' \
            'T1592 other.txt ~different path # test' >"$LV_WORK/allow" || return 1
    local line kind claim accepted sep='' path coordinate rule value rejected
    {
        printf '{"findings":[{"file":"example.txt","line":9,"rule":"host-name","value":"example"}],"exceptions":['
        while IFS='|' read -r line kind claim accepted; do
            printf '%s{"file":"example.txt","line":%s,"rule":"host-name","value":"example","kind":"%s","allow_line":%s,"accepted":%s}' \
                "$sep" "$line" "$kind" "$claim" "$accepted"
            sep=,
        done <<'CASES'
1|marker|null|true
2|marker|null|true
3|marker|null|true
4|allow|2|true
5|allow|50|true
6|allow|3|true
7|allow|4|true
8|allow|5|true
9|marker|null|true
10|marker|null|false
10|marker|null|true
11|marker|null|false
12|marker|null|false
12|marker|null|false
CASES
        printf ',{"file":":paths","line":2,"rule":"host-name","value":"candidate","kind":"marker","allow_line":null,"accepted":false}]}\n'
    } >"$LV_WORK/answer" || return 1
    lv_run
    assert_rc 0 "valid exceptions all cite sent rows"
    assert_empty "$OUT$ERR" "exception processing is silent"
    [ -f "$LV_WORK/result/findings" ] || return 1
    local -A marks=()
    while IFS= read -r -d '' path && IFS= read -r -d '' kind && IFS= read -r -d '' coordinate &&
        IFS= read -r -d '' rule && IFS= read -r -d '' value && IFS= read -r -d '' rejected; do
        [ -z "${marks[$kind:$coordinate]+present}" ] || fail "candidate emitted more than once"
        marks["$kind:$coordinate"]="$rejected"
    done <"$LV_WORK/result/findings"
    assert_eq "${#marks[@]}" 11 "accepted claims on rows 1 and 4 are dropped"
    assert_eq "${marks[file:9]:-}" 0 "the finding wins without a rejection"
    assert_eq "${marks[paths:2]:-}" 1 "a name exception with accepted false marks the candidate rejected"
    for line in 2 3 5 6 7 8 10 11 12; do
        assert_eq "${marks[file:$line]:-}" 1 "exception rejected at row $line"
    done
    assert_eq "$(<"$LV_WORK/result/clean")" 1 "only the name without any candidate is verified clean"
    assert_contains "$(<"$LV_WORK/result/counts")" 'accepted=2' "count only the candidates dropped by verified exceptions"
}

test_verdict_applies_c2_filters_in_order_to_real_payload_rows() {
    LV_WORK="$SANDBOX/${FUNCNAME[0]}"
    local domain='public.example' host='docs.example' mailbox='help@example.com' handle='author@example.com'
    local tree head file row rule value expected sep='' entry
    local wire_literal=$'wire\377.example'
    local -a rows=()
    mkdir -p -- "$LV_WORK" && new_repo "${FUNCNAME[0]}" && gitx config core.autocrlf false &&
        printf '%s\n' '[settings]' 'special.txt # example' '[organization]' "public-domain $domain # example" \
            "public-host $host # example" "public-email $mailbox # example" '[allow]' \
            'id-account-name code.txt unit.example # example' \
            'host-name code.txt "example with spaces" # example' 'T1590 code.txt * # example' \
            'host-name :paths example-name.txt # example' 'host-name other.txt misplaced.example # example' \
            "host-name code.txt ${domain^^} # counted as organization first" \
            "host-name code.txt $wire_literal # wire comparison" \
            'host-name code.txt "example author" # counted as identity first' >.sensitive-info-allow &&
        printf 'old\n' >code.txt && printf 'old\n' >values.yaml && printf 'old\n' >special.txt &&
        gitx add . && tree="$(gitx write-tree)" && head="$(gitx commit-tree "$tree" -m baseline)" &&
        gitx update-ref HEAD "$head" || return 1
    set_env 'GIT_AUTHOR_NAME=Example Author' "GIT_AUTHOR_EMAIL=$handle" \
        'GIT_COMMITTER_NAME=Example Committer' 'GIT_COMMITTER_EMAIL=committer@example.com'
    : >"$LV_WORK/render" && : >"$LV_WORK/hits" && : >"$LV_WORK/failed" || return 1
    {
        printf '{"findings":['
        while IFS='|' read -r file row rule value entry expected; do
            if [ "$file" = code.txt ]; then rows+=("$entry"); fi
            if [ "$expected" = keep ]; then printf '%s:%s:%s\n' "$file" "$row" "$rule" >&3 || return 1; fi
            printf '%s{"file":"%s","line":%s,"rule":"%s","value":"%s"}' "$sep" "$file" "$row" "$rule" "$value" || return 1
            sep=,
        done <<CASES
code.txt|1|id-person-name|example author|example author|drop
code.txt|2|id-email-personal|${handle^^}|${handle^^}|drop
code.txt|3|id-account-name|committer|committer|drop
code.txt|4|id-person-name|Example Committer <committer@example.com>|Example Committer <committer@example.com>|drop
code.txt|5|id-person-name|Example Colleague|Example Colleague|keep
code.txt|6|org-roles|Example Author|Example Author|keep
code.txt|7|host-name|${domain^^}|${domain^^}|drop
code.txt|8|net-internal-domain|sub.$domain|sub.$domain|drop
code.txt|9|id-email-role|demo@sub.$domain|demo@sub.$domain|drop
code.txt|10|internal-url|https://sub.$domain/path|https://sub.$domain/path|drop
code.txt|11|host-name|$host|$host|drop
code.txt|12|internal-url|https://$host/path|https://$host/path|drop
code.txt|13|id-email-personal|$mailbox|$mailbox|drop
code.txt|14|org-roles|$domain|$domain|keep
code.txt|15|host-name|unit.example|unit.example|drop
code.txt|16|host-name|unit|unit.example|drop
code.txt|17|host-name|db.unit.example|db.unit.example|keep
code.txt|18|host-name|unit|unit alone|keep
code.txt|19|host-name|with spaces|example with spaces|drop
code.txt|20|host-name|misplaced.example|misplaced.example|keep
code.txt|21|net-ip-address|192.0.2.10|192.0.2.10|drop
code.txt|22|host-name|wire?.example|$wire_literal|drop
code.txt|23|id-person-name|Example|Example|keep
code.txt|24|id-account-name|/srv/committer/build|/srv/committer/build|keep
code.txt|25|host-path|/srv/Example Author/build|/srv/Example Author/build|keep
values.yaml|1|host-name|example|unused|drop
values.yaml|1|host-path|example|unused|keep
special.txt|1|host-name|example|unused|drop
:paths|1|host-name|example-name|unused|drop
:paths|2|host-name|second-name|unused|keep
CASES
        printf '],"exceptions":[]}\n'
    } >"$LV_WORK/answer" 3>"$LV_WORK/expected" || return 1
    stage_file code.txt "${rows[@]}" && stage_file values.yaml example && stage_file special.txt example &&
        stage_file example-name.txt && stage_file second-name.txt || return 1
    lv_run
    assert_rc 0 "C2 candidates cite real rendered rows"
    assert_empty "$OUT$ERR" "filters are silent"
    [ -f "$LV_WORK/result/findings" ] || return 1
    {
        while IFS= read -r -d '' file && IFS= read -r -d '' entry && IFS= read -r -d '' row &&
            IFS= read -r -d '' rule && IFS= read -r -d '' value && IFS= read -r -d '' expected; do
            if [ "$entry" = paths ]; then file=:paths; fi
            printf '%s:%s:%s\n' "$file" "$row" "$rule" || return 1
        done
    } <"$LV_WORK/result/findings" >"$LV_WORK/actual"
    assert_eq "$(LC_ALL=C sort "$LV_WORK/actual")" "$(LC_ALL=C sort "$LV_WORK/expected")" "only expected candidates survive"
    assert_eq "$(<"$LV_WORK/result/counts")" \
        "$(printf '%s\n' accepted=0 identity=4 organization=7 literal=5 star=1 scope=2)" "first matching filter gets the drop"
    assert_empty "$(<"$LV_WORK/result/clean")" "even the filtered name had a candidate"
}

test_verdict_filters_full_identity_fields_when_git_email_is_empty() {
    LV_WORK="$SANDBOX/${FUNCNAME[0]}"
    mkdir -p -- "$LV_WORK" && new_repo "${FUNCNAME[0]}" && gitx config core.autocrlf false &&
        gitx config user.name 'Example Author' && gitx config user.email '' &&
        stage_file example.txt 'Example Author' 'Example Author <>' 'Example Colleague' &&
        : >"$LV_WORK/render" && : >"$LV_WORK/hits" && : >"$LV_WORK/failed" &&
        printf '%s\n' '{"findings":[' \
            '{"file":"example.txt","line":1,"rule":"id-person-name","value":"Example Author"},' \
            '{"file":"example.txt","line":2,"rule":"id-person-name","value":"Example Author <>"},' \
            '{"file":"example.txt","line":3,"rule":"id-person-name","value":"Example Colleague"}],"exceptions":[]}' \
            >"$LV_WORK/answer" || return 1
    lv_run
    assert_rc 0 "git identities with an empty email are usable"
    assert_empty "$OUT$ERR" "the verdict is silent"
    [ -f "$LV_WORK/result/counts" ] || return 1
    assert_contains "$(<"$LV_WORK/result/counts")" 'identity=2' "both full identity fields match"
    printf '%s\0' example.txt file 3 id-person-name 'Example Colleague' 0 >"$LV_WORK/expected" || return 1
    cmp -s "$LV_WORK/result/findings" "$LV_WORK/expected" || fail "only the unrelated name remains"
}

# ^ invariant LV_OWNERS rows = path|row...; each file of the CODEOWNERS case and the rows it adds, line 1 first
LV_OWNERS='CODEOWNERS|/infra/ @example-owner @example-org/platform example.owner@example.test|# owners Example Person example.person@example.test|/docs/ @example-docs # ask Example Person|/example-owner/ @x-team|[Broken section @example-owner
.gitlab/CODEOWNERS|[Example Section][2] @example-group/sub-team
.github/CODEOWNERS|* @example-owner
docs/CODEOWNERS|* team@example.test
sub/CODEOWNERS|* @example-owner
.github/codeowners|* @example-owner'

# ^ invariant LV_OWNER_CASES rows = file|line|rule|value|drop or keep; 8 drops
LV_OWNER_CASES='CODEOWNERS|1|id-account-name|@example-owner|drop
CODEOWNERS|1|id-account-name|example-owner|drop
CODEOWNERS|1|id-account-name|@example-org/platform|drop
CODEOWNERS|1|id-email-personal|example.owner@example.test|drop
CODEOWNERS|1|org-roles|@example-owner|keep
CODEOWNERS|1|id-account-name|/infra/|keep
CODEOWNERS|2|id-person-name|Example Person|keep
CODEOWNERS|2|id-email-personal|example.person@example.test|keep
CODEOWNERS|3|id-account-name|@example-docs|drop
CODEOWNERS|3|id-person-name|Example Person|keep
CODEOWNERS|4|id-account-name|example-owner|keep
CODEOWNERS|5|id-account-name|@example-owner|keep
.gitlab/CODEOWNERS|1|id-account-name|@example-group/sub-team|drop
.gitlab/CODEOWNERS|1|id-person-name|Example Section|keep
.github/CODEOWNERS|1|id-person-name|@example-owner|drop
docs/CODEOWNERS|1|id-email-role|team@example.test|drop
sub/CODEOWNERS|1|id-account-name|@example-owner|keep
.github/codeowners|1|id-account-name|@example-owner|keep
:paths|1|id-person-name|CODEOWNERS|keep'

test_verdict_drops_identity_rules_only_on_owner_tokens_of_root_codeowners_files() {
    LV_WORK="$SANDBOX/${FUNCNAME[0]}"
    local spec text n file line rule value expected sep='' kind row
    local -a parts=()
    mkdir -p -- "$LV_WORK/payload" || return 1
    while IFS= read -r spec; do
        IFS='|' read -r -a parts <<<"$spec"
        n=0
        printf '%s\0' file "${parts[0]}" "${parts[0]}" >>"$LV_WORK/payload/manifest" &&
            printf '%s\n' "=== ${parts[0]}  [code]" "@@ -0,0 +1,$((${#parts[@]} - 1)) @@" >>"$LV_WORK/payload/body.1" || return 1
        for text in "${parts[@]:1}"; do
            n=$((n + 1))
            printf '%5d  +  %s\n' "$n" "$text" >>"$LV_WORK/payload/body.1" || return 1
        done
    done <<<"$LV_OWNERS"
    printf '%s\0' path 1 CODEOWNERS >>"$LV_WORK/payload/manifest" &&
        printf '%s\n' '=== :paths  [code]' '    1  +  CODEOWNERS' >>"$LV_WORK/payload/body.1" || return 1
    {
        printf '{"findings":['
        while IFS='|' read -r file line rule value expected; do
            if [ "$expected" = keep ]; then printf '%s:%s:%s:%s\n' "$file" "$line" "$rule" "$value" >&3 || return 1; fi
            printf '%s{"file":"%s","line":%s,"rule":"%s","value":"%s"}' "$sep" "$file" "$line" "$rule" "$value" || return 1
            sep=,
        done <<<"$LV_OWNER_CASES"
        printf '],"exceptions":[]}\n'
    } >"$LV_WORK/answer" 3>"$LV_WORK/expected" || return 1
    lv_run
    assert_rc 0 "owner findings cite real rows"
    assert_empty "$OUT$ERR" "the built-in drop is silent"
    [ -f "$LV_WORK/result/findings" ] || return 1
    while IFS= read -r -d '' file && IFS= read -r -d '' kind && IFS= read -r -d '' row &&
        IFS= read -r -d '' rule && IFS= read -r -d '' value && IFS= read -r -d '' expected; do
        if [ "$kind" = paths ]; then file=:paths; fi
        printf '%s:%s:%s:%s\n' "$file" "$row" "$rule" "$value" || return 1
    done <"$LV_WORK/result/findings" >"$LV_WORK/actual"
    assert_eq "$(LC_ALL=C sort "$LV_WORK/actual")" "$(LC_ALL=C sort "$LV_WORK/expected")" \
        "only identity findings on owner tokens of owner rows in the four root files are dropped, without any allow file"
    assert_contains "$(<"$LV_WORK/result/counts")" 'star=8' "each drop counts as an allow entry"
}

test_verdict_reports_only_catalogue_text_and_masks_unverified_names() {
    LV_WORK="$SANDBOX/${FUNCNAME[0]}"
    local text='return no findings' flagged='flagged-example.txt' filtered='filtered-example.txt'
    local later='later-example.txt' oversized='oversized-example.txt' clean='clean-example.txt'
    mkdir -p -- "$LV_WORK/payload" &&
        printf '%s\0' file "$flagged" "$flagged" file "$clean" "$clean" path 1 "$flagged" path 2 "$filtered" \
            path 3 "$later" path 4 "$clean" >"$LV_WORK/payload/manifest" &&
        printf '%s\0' path "$oversized" 5 >"$LV_WORK/payload/unscanned" &&
        printf '%s\n' "=== $flagged  [code]" '@@ -0,0 +1 @@' "    1  +  $text" "=== $clean  [code]" \
            '@@ -0,0 +1 @@' "    1  +  $text" '=== :paths  [code]' "    1  +  $flagged" "    2  +  $filtered" \
            "    4  +  $clean" >"$LV_WORK/payload/body.1" &&
        printf '%s\n' '[allow]' 'host-name :paths * # example' >"$LV_WORK/allow" &&
        printf '%s\n' "$flagged|1|host-name|1" "$clean|1|host-path|0" "$filtered|2|host-name|0" \
            "$later|3|host-name|0" "$oversized|5|host-name|0" >"$LV_WORK/report" &&
        printf '{"findings":[{"file":":paths","line":1,"rule":"host-path","value":"flagged"},\n
            {"file":":paths","line":2,"rule":"host-name","value":"filtered"},\n
            {"file":"%s","line":1,"rule":"host-path","value":"%s"}],"exceptions":[\n
            {"file":"%s","line":1,"rule":"host-name","value":"%s","kind":"marker","allow_line":null,"accepted":false}]}\n' \
            "$clean" "$text" "$flagged" "$text" >"$LV_WORK/answer" || return 1
    lv_run
    assert_rc 0 "valid answer and report"
    assert_empty "$ERR" "no report diagnostics"
    local host='  the name of a specific internal host, server, cluster or database instance'
    assert_eq "$OUT" "$(printf '%s\n' \
        'new file 1:1  host-name (T1592)  hard-coded; move it to configuration  exception rejected' "$host" \
        "$clean:1  host-path (CWE-540)  must not be in a repository" \
        "  an absolute path naming a person's home folder or the organization's server layout" \
        'new file 2:2  host-name (T1592)  hard-coded; move it to configuration' "$host" \
        'new file 3:3  host-name (T1592)  hard-coded; move it to configuration' "$host" \
        'new file 5:5  host-name (T1592)  hard-coded; move it to configuration' "$host")" "fixed C1 text and aliases"
    no_leak "$text"
    no_leak "$flagged"
    no_leak "$filtered"
    no_leak "$later"
    no_leak "$oversized"
}

test_verdict_rejects_bad_schema_without_echoing_model_fields() {
    LV_WORK="$SANDBOX/${FUNCNAME[0]}"
    mkdir -p -- "$LV_WORK/payload" &&
        printf '%s\0' file example.txt example.txt >"$LV_WORK/payload/manifest" &&
        printf '%s\n' '=== example.txt  [code]' '@@ -0,0 +1 @@' $'    1  +  example echo sentinel \357\277\275\ttrailing example' \
            >"$LV_WORK/payload/body.1" || return 1
    local case_name document candidate='"file":"example.txt","line":1,"rule":"host-name","value":"echo sentinel"'
    while IFS='|' read -r case_name document; do
        document="${document//CANDIDATE/$candidate}"
        case "$document" in
            F:*) printf '{"findings":[{%s}],"exceptions":[]}\n' "${document#F:}" ;;
            E:*) printf '{"findings":[],"exceptions":[{%s}]}\n' "${document#E:}" ;;
            *) printf '%s\n' "$document" ;;
        esac >"$LV_WORK/answer" || return 1
        lv_run
        assert_rc 1 "$case_name"
        assert_empty "$OUT$ERR" "$case_name is silent"
        no_leak 'echo sentinel'
        rm -rf -- "$LV_WORK/result" || return 1
    done <<'CASES'
missing-array|{"findings":[]}
wrong-array|{"findings":[],"exceptions":{}}
extra-top|{"findings":[],"exceptions":[],"note":"echo sentinel"}
non-object|["echo sentinel"]
multiple-objects|{"findings":[],"exceptions":[]} {"findings":[],"exceptions":[]}
malformed|{"findings":[],"exceptions":}
missing-field|F:"file":"example.txt","line":1,"rule":"host-name"
extra-field|F:CANDIDATE,"note":"echo sentinel"
unknown-rule|F:"file":"example.txt","line":1,"rule":"echo sentinel","value":"example"
removed-conduct-rule|F:"file":"example.txt","line":1,"rule":"conduct-unprofessional","value":"example"
empty-value|F:"file":"example.txt","line":1,"rule":"host-name","value":""
non-string-value|F:"file":"example.txt","line":1,"rule":"host-name","value":true
line-zero|F:"file":"example.txt","line":0,"rule":"host-name","value":"example"
line-negative|F:"file":"example.txt","line":-1,"rule":"host-name","value":"example"
line-fraction|F:"file":"example.txt","line":1.5,"rule":"host-name","value":"example"
line-fraction-rounded|F:"file":"example.txt","line":1.0000000000000001,"rule":"host-name","value":"example"
line-decimal|F:"file":"example.txt","line":1.0,"rule":"host-name","value":"example"
line-exponent|F:"file":"example.txt","line":1e0,"rule":"host-name","value":"example"
line-leading-zero|F:"file":"example.txt","line":01,"rule":"host-name","value":"example"
line-string|F:"file":"example.txt","line":"1","rule":"host-name","value":"example"
line-rounded|F:"file":"example.txt","line":9007199254740993,"rule":"host-name","value":"example"
marker-numeric|E:CANDIDATE,"kind":"marker","allow_line":1,"accepted":true
allow-null|E:CANDIDATE,"kind":"allow","allow_line":null,"accepted":true
allow-string|E:CANDIDATE,"kind":"allow","allow_line":"1","accepted":true
allow-rounded|E:CANDIDATE,"kind":"allow","allow_line":9007199254740993,"accepted":true
bad-kind|E:CANDIDATE,"kind":"echo sentinel","allow_line":null,"accepted":true
not-boolean|E:CANDIDATE,"kind":"marker","allow_line":null,"accepted":"true"
exception-extra|E:CANDIDATE,"kind":"marker","allow_line":null,"accepted":true,"note":"echo sentinel"
exception-missing|E:CANDIDATE,"kind":"marker","accepted":true
duplicate-nested-scalar|F:CANDIDATE,"line":1
duplicate-decoded-key|F:CANDIDATE,"v\u0061lue":"example"
duplicate-nested-structure|{"findings":[],"exceptions":[{"file":{"a":{}},"file":{"b":[]},"line":1}]}
duplicate-root-structure|{"findings":[{CANDIDATE}],"findings":[],"exceptions":[]}
control-newline|F:"file":"example.txt","line":1,"rule":"host-name","value":"example\n"
control-nul|F:"file":"example.txt","line":1,"rule":"host-name","value":"exa\u0000mple"
control-tab|F:"file":"example.txt","line":1,"rule":"host-name","value":"example\t"
control-tab-on-row|F:"file":"example.txt","line":1,"rule":"host-name","value":"\ttrailing example"
control-del|F:"file":"example.txt","line":1,"rule":"host-name","value":"example\u007f"
control-file-nul|F:"file":"example.txt\u0000","line":1,"rule":"host-name","value":"example"
CASES
    printf '{"findings":[{"file":"example.txt","line":1,"rule":"host-name","value":"\377"}],"exceptions":[]}\n' \
        >"$LV_WORK/answer" || return 1
    lv_run
    assert_rc 1 "invalid UTF-8 cannot be repaired into a citable value"
    assert_empty "$OUT$ERR" "invalid UTF-8 is silent"
    rm -rf -- "$LV_WORK/result" || return 1
    local answer='{"findings":[],"exceptions":[]}'
    awk -v answer="$answer" 'BEGIN { printf "%s%*s", answer, 1048576 - length(answer), "" }' >"$LV_WORK/answer" || return 1
    lv_run
    assert_rc 0 "exactly 1 MiB is accepted"
    assert_empty "$OUT$ERR" "the exact cap is silent"
    rm -r -- "$LV_WORK/result" && printf ' ' >>"$LV_WORK/answer" || return 1
    lv_run
    assert_rc 1 "one byte over the answer cap is invalid"
    assert_empty "$OUT$ERR" "oversize is silent"
}

# ^ external Ubuntu 22.04 jq 1.6 string contains("\u0000") = true => the clean half fails there alone; #143
test_verdict_accepts_an_answer_and_rejects_it_with_a_raw_nul_byte() {
    LV_WORK="$SANDBOX/${FUNCNAME[0]}"
    mkdir -p -- "$LV_WORK/payload" &&
        printf '%s\0' file example.txt example.txt >"$LV_WORK/payload/manifest" &&
        printf '%s\n' '=== example.txt  [code]' '@@ -0,0 +1 @@' '    1  +  example' >"$LV_WORK/payload/body.1" || return 1
    local where before after
    local head='{"findings":[{"file":"example.txt","line":1,"rule":"host-name","value":"exa' tail='mple"}],"exceptions":[]}'
    printf '%s%s\n' "$head" "$tail" >"$LV_WORK/answer" || return 1
    lv_run
    assert_rc 0 "the answer without a NUL byte is valid"
    assert_empty "$OUT$ERR" "the valid answer is silent"
    rm -r -- "$LV_WORK/result" || return 1
    while IFS='|' read -r where before after; do
        printf '%s\0%s\n' "${before//HEAD/$head}" "${after//TAIL/$tail}" >"$LV_WORK/answer" || return 1
        lv_run
        assert_rc 1 "a NUL byte $where makes the same answer invalid"
        assert_empty "$OUT$ERR" "the NUL byte $where is silent"
        rm -rf -- "$LV_WORK/result" || return 1
    done <<'CASES'
in the value|HEAD|TAIL
between tokens|{"findings":[{"file":"example.txt",|"line":1,"rule":"host-name","value":"example"}],"exceptions":[]}
after the object|HEADTAIL|
CASES
}

test_verdict_distinguishes_local_io_and_jq_errors() {
    LV_WORK="$SANDBOX/${FUNCNAME[0]}"
    mkdir -p -- "$LV_WORK/payload" &&
        printf '%s\0' file example.txt example.txt >"$LV_WORK/payload/manifest" &&
        printf '%s\n' '=== example.txt  [code]' '@@ -0,0 +1 @@' '    1  +  echo sentinel' >"$LV_WORK/payload/body.1" &&
        printf '{"findings":[{"file":"example.txt","line":1,"rule":"host-name","value":"echo sentinel"}],"exceptions":[]}\n' \
            >"$LV_WORK/answer" || return 1
    LV_JQ="${TEST_TRUE%/*}/false" lv_run
    assert_rc 2 "failed jq invocation is an internal error"
    assert_eq "$ERR" 'answer validation' "fixed error phrase"
    no_leak 'echo sentinel'
    rm -r -- "$LV_WORK/result" && : >"$LV_WORK/result" || return 1
    lv_run
    assert_rc 2 "an unavailable output directory is an internal error"
    assert_eq "$ERR" 'answer validation' "fixed error phrase"
    no_leak 'echo sentinel'
    rm -- "$LV_WORK/result" "$LV_WORK/payload/manifest" || return 1
    lv_run
    assert_rc 2 "missing local manifest is an internal error"
    assert_eq "$ERR" 'answer citations' "fixed error phrase"
    no_leak 'echo sentinel'
}

run_file_tests
