#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

# ^ invariant args = optional case name, default the calling test; sandbox repo and snapshot work dir for each payload case
lp_repo() {
    local name="${1:-${FUNCNAME[1]}}"
    LP_WORK="$SANDBOX/work/$name"
    mkdir -p -- "$LP_WORK" &&
        new_repo "$name" &&
        gitx config core.autocrlf false && : >"$LP_WORK/hits" && : >"$LP_WORK/failed"
}

# ^ invariant args = none; records the staged baseline in the sandbox without running hooks
lp_head() {
    local tree head
    tree="$(gitx write-tree)" &&
        head="$(gitx commit-tree "$tree" -m baseline)" &&
        gitx update-ref HEAD "$head"
}

# ^ invariant args = optional staged tree ID; runs the C3 phases with the selected snapshot and private context results
# shellcheck disable=SC2016 # the child bash expands its own arguments
lp_run() {
    run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" PATH="${GIT%/*}:$TEST_BASE_PATH" timeout 30 bash -c '
        set -u
        export GIT_NO_REPLACE_OBJECTS=1
        for lib in core/common scan/extract scan/exempt scan/llm-allow scan/llm-payload; do
            source "$1/lib/$lib.sh" || exit
        done
        staged_trees_init "$2" && staged_merge_trees_init && exempt_load_paths_only "$2" || exit
        if [ -n "$3" ]; then GSG_STAGED_TREE="$3"; fi
        llm_payload_collect "$2/payload" || exit
        printf "%s\n" "$LLM_PAYLOAD_CANDIDATES" || exit
        llm_payload_context "$2/payload" &&
            llm_allow_load "$2" "$1/lib/scan/llm-rules.tsv" &&
            llm_payload_render "$2/payload" "$2/hits" "$2/failed"
    ' _ "$GSG_PROJECT" "$LP_WORK" "${1:-}"
}

test_payload_uses_staged_lines_and_only_three_context_rows_on_each_side() {
    lp_repo || return 1
    printf 'one\ntwo\nthree\nfour\nfive\nremoved example\nseven\neight\nnine\nten\n' > example.txt || return 1
    gitx add example.txt && lp_head || return 1
    printf 'one\ntwo\nthree\nfour\nfive\nadded example\nseven\neight\nnine\nten\n' > example.txt || return 1
    gitx add example.txt && printf 'worktree only\n' > example.txt || return 1
    lp_run
    assert_rc 0 "payload built"
    assert_eq "$OUT" 1 "one candidate before HEAD allow lookup"
    local want actual
    want='=== example.txt  [code]
@@ -3,7 +3,7 @@
    3     three
    4     four
    5     five
    6  +  added example
    7     seven
    8     eight
    9     nine'
    actual="$(<"$LP_WORK/payload/body.1")"
    assert_eq "$actual" "$want" "wire rows, context, removals and staged snapshot"
    actual="$(<"$LP_WORK/payload/context/example.txt")"
    assert_eq "$actual" $'\n\nthree\nfour\nfive\nadded example\nseven\neight\nnine' "real line positions in context scan"
}

test_payload_withholds_context_hits_and_failed_files_but_keeps_additions() {
    lp_repo || return 1
    local path body
    for path in hit.txt failed.txt unknown.txt no-line.txt; do printf 'before\nold\nafter\n' >"$path" || return 1; done
    gitx add . && lp_head || return 1
    for path in hit.txt failed.txt unknown.txt no-line.txt; do printf 'before\nnew\nafter\n' >"$path" || return 1; done
    gitx add . || return 1
    printf '%s\0' hit.txt 1 hit.txt 2 unknown.txt 999 >"$LP_WORK/hits" &&
        printf '%s\0' failed.txt no-line.txt >"$LP_WORK/failed" || return 1
    lp_run
    assert_rc 0 "context results were applied"
    body="$(<"$LP_WORK/payload/body.1")"
    assert_contains "$body" $'=== hit.txt  [code]\n@@ -1,3 +1,3 @@\n    1     [withheld]\n    2  +  new\n    3     after' "single hit"
    for path in failed.txt unknown.txt no-line.txt; do
        assert_contains "$body" "=== $path  [code]"$'\n@@ -1,3 +1,3 @@\n    1     [withheld]\n    2  +  new\n    3     [withheld]' "whole-file withholding"
    done
    assert_eq "$(<"$LP_WORK/payload/context/hit.txt")" $'before\nnew\nafter' "scanner sees whole raw hunk"
}

test_payload_refuses_invalid_context_hits_before_writing_blocks() {
    lp_repo || return 1
    mkdir docs && printf 'flagged-context-example\nold\n' >docs/b.md &&
        gitx add . && lp_head &&
        printf 'flagged-context-example\nnew\n' >docs/b.md && gitx add . || return 1
    local work="$LP_WORK" case_name
    for case_name in unknown-path empty-line zero-line negative-line malformed-line incomplete-pair; do
        LP_WORK="$work/$case_name"
        mkdir -- "$LP_WORK" && : >"$LP_WORK/failed" || return 1
        case "$case_name" in
            unknown-path) printf '%s\0' Docs/b.md 1 ;;
            empty-line) printf '%s\0' docs/b.md '' ;;
            zero-line) printf '%s\0' docs/b.md 0 ;;
            negative-line) printf '%s\0' docs/b.md -1 ;;
            malformed-line) printf '%s\0' docs/b.md $'1\t2' ;;
            incomplete-pair) printf '%s\0' docs/b.md ;;
        esac >"$LP_WORK/hits" || return 1
        lp_run
        assert_rc 1 "$case_name disqualifies the render"
        assert_eq "$ERR" 'git-secret-guard: internal error: LLM payload rendering failed' "$case_name has one sanitized error"
        no_leak 'flagged-context-example'
        assert_no_file "$LP_WORK/payload/chunk-count" "$case_name publishes no chunks"
        if compgen -G "$LP_WORK/payload/block.*" >/dev/null; then fail "$case_name wrote a block"; fi
    done
}

test_payload_skips_rows_and_names_before_and_after_head_allow_lookup() {
    lp_repo || return 1
    local body path
    printf '%s\n' 'ignore.txt # exempt example' >.secret-scan-ignore &&
        printf '%s\n' '[skip]' 'skip.txt # example skip' '[settings]' 'special.txt # example settings' \
            '[allow]' 'T1592 docs/** ~lab hostnames of the tutorial # example' >.sensitive-info-allow || return 1
    printf 'binary\000baseline\n' >old.bin || return 1
    gitx add . && lp_head && gitx mv old.bin renamed.bin || return 1
    printf '[skip]\ncode.txt # staged rule must have no effect\n' >.sensitive-info-allow || return 1
    printf 'binary\000example\n' >binary.bin || return 1
    printf 'version %s\noid sha256:%064d\nsize 5\n' 'https://git-lfs.github.com/spec/v1' 1 >pointer.txt || return 1
    for path in package-lock.json skip.txt ignore.txt special.txt values.yaml code.txt; do
        printf 'contents of %s\n' "$path" >"$path" || return 1
    done
    : >empty.txt
    gitx add . || return 1
    lp_run
    assert_rc 0 "HEAD policies were applied"
    assert_eq "$OUT" 9 "HEAD skip is evaluated after counting both records for skip.txt"
    body="$(<"$LP_WORK/payload/body.1")"
    for path in package-lock.json skip.txt ignore.txt old.bin renamed.bin binary.bin pointer.txt .sensitive-info-allow; do
        assert_not_contains "$body" "$path" "excluded file has neither rows nor name"
        if [ "$path" != skip.txt ]; then
            [ ! -e "$LP_WORK/payload/context/$path" ] || fail "excluded context file exists"
        fi
    done
    [ -f "$LP_WORK/payload/context/skip.txt" ] || fail "offline scope was prepared before HEAD allow lookup"
    assert_contains "$body" '=== special.txt  [settings]' "HEAD settings"
    assert_contains "$body" '=== values.yaml  [settings]' "built-in settings"
    assert_contains "$body" '=== code.txt  [code]' "staged allow file does not apply"
    assert_contains "$body" $'=== :paths  [code]\n    1  +  code.txt\n    2  +  empty.txt\n    3  +  special.txt\n    4  +  values.yaml' "new names use consecutive indices"
    assert_contains "$(<"$LP_WORK/payload/block.1")" $'\nallow-descriptions:\nline 6: T1592 docs/** ~lab hostnames of the tutorial\n' "HEAD description is first"
}

test_payload_quotes_colon_and_odd_paths_and_round_trips_the_manifest() {
    lp_repo || return 1
    local odd=$'odd%09\t\n\177\377.txt' quoted='"odd%09\t\n\177\377.txt"' utf8=$'s\303\251.txt'
    local blob tree body kind written raw entries=0
    blob="$(printf '%s\r\n' $'demo\t\001\300\257\355\240\200\364\220\200\200\377\303\251' | gitx hash-object -w --stdin)" || return 1
    tree="$(printf '100644 blob %s\t%s\0' "$blob" ':paths' "$blob" ':sample' "$blob" "$odd" "$blob" "$utf8" | gitx mktree -z)" || return 1
    lp_run "$tree"
    assert_rc 0 "odd tree paths and byte sequences are representable"
    body="$(<"$LP_WORK/payload/body.1")"
    assert_contains "$body" '=== ./:paths  [code]' "real :paths header"
    assert_contains "$body" '=== ./:sample  [code]' "all leading colon paths are distinct"
    assert_contains "$body" "=== $quoted  [code]" "Git-style quoting"
    assert_contains "$body" "=== $utf8  [code]" "valid UTF-8 name stays raw"
    assert_contains "$body" $'    1  +  demo\t???????????\303\251?' "controls, overlong, surrogate, out-of-range, bad byte, CR"
    assert_contains "$body" $'=== :paths  [code]\n    1  +  ./:paths\n    2  +  ./:sample' "new name rows"
    while IFS= read -r -d '' kind && IFS= read -r -d '' written && IFS= read -r -d '' raw; do
        entries=$((entries + 1))
        case "$kind:$written" in
            file:./:paths | path:1) [ "$raw" = ':paths' ] || fail "manifest colon path mismatch" ;;
            file:./:sample | path:2) [ "$raw" = ':sample' ] || fail "manifest second colon path mismatch" ;;
            "file:$quoted" | path:3) [ "$raw" = "$odd" ] || fail "manifest did not preserve path bytes" ;;
            "file:$utf8" | path:4) [ "$raw" = "$utf8" ] || fail "manifest did not preserve UTF-8" ;;
            *) fail "unexpected manifest key" ;;
        esac
    done <"$LP_WORK/payload/manifest"
    assert_eq "$entries" 8 "four exact path mappings, four exact index mappings"
    assert_not_contains "$(<"$LP_WORK/payload/block.1")" 'allow-descriptions:' "no descriptions means no header"
}

test_payload_uses_rename_destinations_and_keeps_pure_rename_names() {
    lp_repo || return 1
    awk 'BEGIN { for (i = 1; i <= 24; i++) print "baseline line " i }' >old.txt || return 1
    printf 'pure rename\n' >old-pure.txt || return 1
    gitx add . && lp_head && gitx mv old.txt renamed.txt && gitx mv old-pure.txt renamed-pure.txt || return 1
    awk 'NR == 12 { print "changed example"; next } { print }' renamed.txt >change &&
        mv -- change renamed.txt && gitx add renamed.txt || return 1
    lp_run
    assert_rc 0 "rename patch built"
    assert_eq "$OUT" 3 "one addition and two destination names"
    local body
    body="$(<"$LP_WORK/payload/body.1")"
    assert_contains "$body" $'=== renamed.txt  [code]\n@@ -9,7 +9,7 @@' "destination owns the hunk"
    assert_contains "$body" '   12  +  changed example' "edited row"
    assert_not_contains "$body" 'baseline line 12' "removed row"
    assert_not_contains "$body" 'old' "no source names"
    assert_not_contains "$body" '=== renamed-pure.txt' "pure rename has no content hunk"
    assert_contains "$body" $'=== :paths  [code]\n    1  +  renamed-pure.txt\n    2  +  renamed.txt' "both new names"
}

test_payload_merge_uses_only_all_parent_additions_with_no_context_or_overlap() {
    lp_repo || return 1
    local tree other merge_head body
    printf 'common\nfirst parent\nend\n' >merge.txt && gitx add . && lp_head || return 1
    printf 'common\nsecond parent\nend\n' >merge.txt &&
        printf 'in second parent\n' >prior.txt && gitx add . || return 1
    tree="$(gitx write-tree)" && other="$(gitx commit-tree "$tree" -m 'other parent')" &&
        merge_head="$(gitx rev-parse --git-path MERGE_HEAD)" && printf '%s\n' "$other" >"$merge_head" || return 1
    awk 'BEGIN {
        print "common\nfirst parent\nsecond parent"
        for (i = 1; i <= 2001; i++) print "merge line " i
        print "end"
    }' >merge.txt && printf 'from merge\n' >z-fresh.txt && gitx add . || return 1
    lp_run
    assert_rc 0 "combined snapshot"
    assert_eq "$OUT" 2003 "2001 common additions, one fresh line and one fresh name"
    body="$(<"$LP_WORK/payload/body.1")"
    assert_contains "$body" '    4  +  merge line 1' "combined staged line number"
    assert_contains "$body" ' 2003  +  merge line 2000' "merge chunk ends after addition 2000"
    assert_not_contains "$body" 'first parent' "inherited line from first parent"
    assert_not_contains "$body" 'second parent' "inherited line from other parent"
    body="$(<"$LP_WORK/payload/body.2")"
    assert_contains "$body" $'=== merge.txt  [code]\n@@@ ' "continuation repeats combined headers"
    assert_contains "$body" $' @@@\n 2004  +  merge line 2001' "no merge overlap"
    assert_contains "$body" $'=== :paths  [code]\n    1  +  z-fresh.txt' "new against every parent"
    assert_not_contains "$body" 'prior.txt' "inherited filename"
    [ ! -e "$LP_WORK/payload/context/merge.txt" ] || fail "merge created a context file"
}

# ^ invariant args = HEAD pattern for the ignore file (empty = none), merge (yes|no), case name; stages one added row in HEAD's .secret-scan-ignore
lp_ignore_case() {
    local pattern="$1" merge="$2" label="${1:-none}/$2" tree other merge_head body
    lp_repo "ignore-${3}-$2" || return 1
    printf '%s\n' 'ignore.txt # exempt example' >.secret-scan-ignore || return 1
    if [ -n "$pattern" ]; then printf '%s\n' "$pattern # example self exemption" >>.secret-scan-ignore || return 1; fi
    printf 'kept\n' >code.txt && gitx add . && lp_head || return 1
    if [ "$merge" = yes ]; then
        printf 'from other parent\n' >other.txt && gitx add . || return 1
        tree="$(gitx write-tree)" && other="$(gitx commit-tree "$tree" -m 'other parent')" &&
            merge_head="$(gitx rev-parse --git-path MERGE_HEAD)" && printf '%s\n' "$other" >"$merge_head" || return 1
    fi
    printf '%s\n' 'added-ignore-row-example # example' >>.secret-scan-ignore &&
        printf 'kept\nadded code row\n' >code.txt && gitx add . || return 1
    lp_run
    assert_rc 0 "$label payload built"
    body="$(<"$LP_WORK/payload/body.1")"
    assert_contains "$body" '=== code.txt  [code]' "$label other files are still sent"
    if [ -n "$pattern" ]; then
        assert_eq "$OUT" 1 "$label excluded ignore row is not a candidate"
        assert_not_contains "$body" '.secret-scan-ignore' "$label excluded ignore file has no heading"
        assert_not_contains "$body" 'added-ignore-row-example' "$label excluded ignore file has no rows"
    else
        assert_eq "$OUT" 2 "$label unmatched ignore row is a candidate"
        assert_contains "$body" '=== .secret-scan-ignore  [code]' "$label unmatched ignore file is sent"
        assert_contains "$body" 'added-ignore-row-example' "$label unmatched ignore row is sent"
    fi
}

test_payload_head_ignore_file_is_sent_only_when_no_pattern_matches_it() {
    local merge
    for merge in no yes; do
        lp_ignore_case '.secret-scan-ignore' "$merge" self || return 1
        lp_ignore_case '.secret-scan-*' "$merge" glob || return 1
        lp_ignore_case '' "$merge" none || return 1
    done
}

test_payload_closes_after_the_byte_limit_and_carries_rendered_overlap() {
    lp_repo || return 1
    local path=example%00%25.txt
    printf 'before-1\nbefore-2%%00%%25\nbefore-3\nold\nafter-5\nafter-6\nafter-7\n' >"$path" || return 1
    gitx add . && lp_head || return 1
    {
        printf 'before-1\nbefore-2%%00%%25\nbefore-3\nlong %0102314d\000done\n' 0 &&
            printf 'after-5\nafter-6\nafter-7\n'
    } >"$path" && gitx add . || return 1
    printf '%s\0' "$path" 3 >"$LP_WORK/hits" || return 1
    lp_run
    assert_rc 0 "byte-limited payload"
    cmp -s "$path" "$LP_WORK/payload/context/$path" || fail "the context scanner receives the original percent sequences and NUL"
    local sizes second
    sizes="$(LC_ALL=C awk 'NR > 2 { total += length($0) + 1 } END { print total }' "$LP_WORK/payload/body.1")" || return 1
    assert_eq "$sizes" 102400 "row reaching 100 KiB is included whole, including the replaced NUL"
    second="$(<"$LP_WORK/payload/body.2")"
    assert_contains "$second" "=== $path"$'  [code]\n@@ -1,7 +1,7 @@\n    2     before-2%00%25\n    3     [withheld]\n    4     long ' "continued hunk repeats rendered rows"
    assert_contains "$second" $'?done\n    5     after-5' "byte-complete overlap before next row"
    assert_not_contains "$second" "before-1" "limited to the last three same-hunk rows"
}

test_payload_keeps_exact_limit_rows_and_records_oversized_rows_unscanned() {
    lp_repo || return 1
    printf '%0262133d\noversized-row%0262121d\nlast\n' 0 0 >oversize.txt || return 1
    gitx add . || return 1
    lp_run
    assert_rc 0 "oversized row does not prevent other records"
    local kind raw line
    {
        IFS= read -r -d '' kind && IFS= read -r -d '' raw && IFS= read -r -d '' line || return 1
        if IFS= read -r -d '' _; then fail "only one row should be unscanned"; fi
    } <"$LP_WORK/payload/unscanned"
    assert_eq "$kind:$raw:$line" file:oversize.txt:2 "unscanned original path and staged line"
    line="$(LC_ALL=C awk 'NR == 3 { print length($0) + 1 }' "$LP_WORK/payload/body.1")" || return 1
    assert_eq "$line" 262144 "hard limit excludes only rows above it"
    assert_contains "$(<"$LP_WORK/payload/body.2")" '    3  +  last' "later row was sent"
    if LC_ALL=C grep -q 'oversized-row' "$LP_WORK/payload"/block.*; then fail "oversized row was sent"; fi
}

test_payload_large_commit_closes_at_two_thousand_additions_and_is_bounded() {
    lp_repo || return 1
    local body first second
    awk 'BEGIN { for (i = 1; i <= 2000; i++) print "first example " i }' >a.txt &&
        awk 'BEGIN { for (i = 1; i <= 2001; i++) print "second example " i }' >b.txt || return 1
    gitx add . || return 1
    lp_run
    assert_rc 0 "4001 additions chunked inside the 30-second driver timeout"
    assert_eq "$(<"$LP_WORK/payload/chunk-count")" 3 "two count-limited chunks and one continuation"
    assert_contains "$(<"$LP_WORK/payload/body.1")" ' 2000  +  first example 2000' "included the 2000th added row"
    body="$(<"$LP_WORK/payload/body.2")"
    assert_contains "$body" $'=== b.txt  [code]\n@@ -0,0 +1,2001 @@\n    1  +  second example 1' "next file begins without overlap"
    assert_not_contains "$body" 'first example' "no preceding file data"
    assert_not_contains "$body" 'second example 2001' "saved next addition for the next chunk"
    body="$(<"$LP_WORK/payload/body.3")"
    assert_contains "$body" $'=== b.txt  [code]\n@@ -0,0 +1,2001 @@\n 1998     second example 1998\n 1999     second example 1999\n 2000     second example 2000\n 2001  +  second example 2001' "three former additions are context-only"
    IFS= read -r first <"$LP_WORK/payload/block.1" && IFS= read -r second <"$LP_WORK/payload/block.2" || return 1
    [ "$first" != "$second" ] || fail "chunks drew the same delimiter"
    if [ "$TEST_IS_WINDOWS" -eq 0 ]; then
        assert_eq "$(stat -c '%a' "$LP_WORK/payload")" 700 "private payload directory"
        assert_eq "$(stat -c '%a' "$LP_WORK/payload/block.1")" 600 "private stdin block"
    fi
}

test_payload_delimiter_redraws_when_the_token_is_in_the_header_or_body() {
    local block="$SANDBOX/example-block" entropy="$SANDBOX/example-entropy"
    local first second third first_byte
    printf -v first '%032d' 0
    printf -v second '42%030d' 0
    printf -v third '7a%030d' 0
    for first_byte in '\0' '\0102' '\0172'; do
        printf '%b' "$first_byte" && printf '\0%.0s' {1..15} || return 1
    done >"$entropy" || return 1
    # shellcheck source=lib/scan/llm-payload.sh
    source "$GSG_PROJECT/lib/scan/llm-payload.sh" || return 1
    _llm_payload_block "allow-descriptions:"$'\n'"example $first"$'\n' "body $second"$'\n' "$block" <"$entropy" || return 1
    assert_eq "$(<"$block")" "<<<DATA-$third>>>>"$'\n'"allow-descriptions:"$'\n'"example $first"$'\n'"body $second"$'\n'"<<<END-DATA-$third>>>>" \
        "boundaries repeat the third token and the block preserves its bytes"
    if _llm_payload_block "$first$second$third" "example" "$block" <"$entropy"; then
        fail "no delimiter may be published after entropy is exhausted"
    fi
    if _llm_payload_block "$first" "" "$block" </dev/zero; then
        fail "the redraw limit must fail closed on repeated collisions"
    fi
}

test_payload_wire_literal_uses_the_same_transform_without_a_record_terminator() {
    # shellcheck source=lib/scan/extract.sh
    source "$GSG_PROJECT/lib/scan/extract.sh" || return 1
    # shellcheck source=lib/scan/llm-payload.sh
    source "$GSG_PROJECT/lib/scan/llm-payload.sh" || return 1
    local wire input=$'a\n\t\377\303\251\r\n'
    wire="$(llm_payload_wire_text "$input")" || return 1
    assert_eq "$wire" $'a?\t?\303\251??' "literal, including its terminal LF, uses the wire transform"
}

test_payload_deletion_only_has_no_candidates_or_blocks() {
    lp_repo || return 1
    printf 'before\nremove\nafter\n' >example.txt && gitx add . && lp_head || return 1
    printf 'before\nafter\n' >example.txt && gitx add . || return 1
    lp_run
    assert_rc 0 "empty payload is valid"
    assert_eq "$OUT" 0 "removed rows never make the commit eligible"
    assert_eq "$(<"$LP_WORK/payload/chunk-count")" 0 "no chunk generated"
}

test_payload_next_hunk_does_not_inherit_previous_hunk_overlap() {
    lp_repo || return 1
    awk 'BEGIN {for (i = 1; i <= 40; i++) print "baseline " i}' >example.txt && gitx add . && lp_head || return 1
    awk '{
        if (NR == 10) for (i = 1; i <= 2000; i++) print "insert " i
        if (NR == 30) print "new hunk"
        else print
    }' example.txt >change && mv -- change example.txt && gitx add . || return 1
    lp_run
    assert_rc 0 "two separate hunks"
    local body rest
    body="$(<"$LP_WORK/payload/body.2")"
    assert_contains "$body" ' 2009     insert 2000' "first hunk continues"
    assert_contains "$body" ' 2030  +  new hunk' "second hunk follows"
    rest="${body#*@@ -27,7 +2027,7 @@}"
    assert_contains "$rest" $'\n 2027     baseline 27\n' "second hunk starts with its own context"
    assert_not_contains "$rest" 'insert ' "overlap does not cross hunks"
}

test_payload_matches_the_c3_example_byte_for_byte() {
    # shellcheck source=lib/scan/extract.sh
    source "$GSG_PROJECT/lib/scan/extract.sh" || return 1
    local example_dir="$SANDBOX/c3-example" arn
    arn='arn:aws:iam::<account-id>:role/deploy'
    mkdir -- "$example_dir" || return 1
    printf 'code\tterraform/main.tf\npath\tdocs/runbooks/<host>-failover.md\n' >"$example_dir/selection" &&
        printf '1\n' >"$example_dir/active" || return 1
    printf '%s\t%s\t%s\n' H 1 '@@ -38,6 +38,7 @@' \
        R 40 ' resource "aws_iam_role" "deploy" {' R 41 '   name = "deploy"' \
        R 42 "+  role_arn = \"$arn\"" R 43 ' }' >"$example_dir/hunk" || return 1
    printf 'F\tterraform/main.tf\n' >"$example_dir/rows" && cat "$example_dir/hunk" >>"$example_dir/rows" || return 1
    local index
    for index in local-failed failed hits positions; do : >"$example_dir/$index" || return 1; done
    # shellcheck source=lib/scan/llm-payload.sh
    source "$GSG_PROJECT/lib/scan/llm-payload.sh" || return 1
    local header body
    LP_DIR="$example_dir" LC_ALL=C _llm_payload_awk -v phase=render "$example_dir/rows" || return 1
    header=$'allow-descriptions:\nline 12: T1592 docs/** ~lab hostnames of the tutorial\n'
    body="$(cat -- "$example_dir/body.1" && printf '.')" || return 1
    _llm_payload_block "$header" "${body%.}" "$example_dir/actual" </dev/zero || return 1
    local example_token
    printf -v example_token '%032d' 0
    {
        printf '<<<DATA-%s>>>>\n' "$example_token"
        cat <<EXAMPLE
allow-descriptions:
line 12: T1592 docs/** ~lab hostnames of the tutorial
=== terraform/main.tf  [code]
@@ -38,6 +38,7 @@
   40     resource "aws_iam_role" "deploy" {
   41       name = "deploy"
   42  +    role_arn = "$arn"
   43     }
=== :paths  [code]
    1  +  docs/runbooks/<host>-failover.md
EXAMPLE
        printf '<<<END-DATA-%s>>>>\n' "$example_token"
    } >"$example_dir/expected" || return 1
    cmp -s "$example_dir/expected" "$example_dir/actual" || fail "the C3 example differs byte for byte"
}

lp_check_scope_paths() {
    local platform="$1" expected="$2" expected_heading="$3"
    shift 3
    local scope_dir="$SANDBOX/$platform-paths" path invalid=$'bad\377.txt'
    mkdir -p -- "$scope_dir/context" || return 1
    # shellcheck source=lib/scan/extract.sh
    source "$GSG_PROJECT/lib/scan/extract.sh" || return 1
    # shellcheck source=lib/scan/llm-payload.sh
    source "$GSG_PROJECT/lib/scan/llm-payload.sh" || return 1
    printf '%s\n' 1 >"$scope_dir/active" || return 1
    local index
    for index in candidates selection rows local-failed positions hits failed; do : >"$scope_dir/$index" || return 1; done
    for path in "$@" "$invalid" $'ok-\303\251.txt'; do
        printf 'file\t%s\n' "$path" >>"$scope_dir/candidates" &&
            printf 'code\t%s\n' "$path" >>"$scope_dir/selection" &&
            printf 'F\t%s\nH\t1\t@@ -1,2 +1,2 @@\nR\t1\t before\nR\t2\t+after\n' "$path" >>"$scope_dir/rows" || return 1
    done
    LP_DIR="$scope_dir" LC_ALL=C _llm_payload_awk -v phase=context -v "$platform=1" "$scope_dir/rows" || return 1
    LP_DIR="$scope_dir" LC_ALL=C _llm_payload_awk -v phase=render "$scope_dir/rows" || return 1
    assert_eq "$(<"$scope_dir/local-failed")" "$expected" "only unsafe paths withheld on $platform"
    [ ! -e "$scope_dir/context/$invalid" ] || fail "invalid UTF-8 path was opened for context"
    local output
    output="$(<"$scope_dir/body.1")"
    assert_contains "$output" "$expected_heading"$'\n@@ -1,2 +1,2 @@\n    1     [withheld]\n    2  +  after' "unsafe filesystem spelling still has citable additions"
    assert_contains "$output" $'=== ok-\303\251.txt  [code]\n@@ -1,2 +1,2 @@\n    1     before' "valid UTF-8 can use the native scope"
    # ^ security reprocessing the same scope would replace an existing scan file => fail before publishing a second scope
    if LP_DIR="$scope_dir" LC_ALL=C _llm_payload_awk -v phase=context -v "$platform=1" "$scope_dir/rows"; then
        fail "a colliding scan path was opened for writing"
    fi
}

test_payload_windows_scope_withholds_paths_that_cannot_be_materialized() {
    lp_check_scope_paths windows $':paths\nnested/COM1.txt\ntrailing.\nbad\377.txt' '=== ./:paths  [code]' \
        ':paths' 'nested/COM1.txt' 'trailing.'
}

test_payload_macos_scope_withholds_invalid_utf8_paths_and_keeps_additions() {
    lp_check_scope_paths macos $'bad\377.txt' '=== "bad\377.txt"  [code]'
}

run_file_tests
