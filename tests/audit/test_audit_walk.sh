#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

# ^ see test:test_the_whole_history_the_work_tree_and_head_exemptions_are_scanned_and_no_value_is_printed (test_audit_scan_real.sh), every unit kind
WALK_ENV=()

# ^ invariant prints "U <k> <id> <label>" per unit, "F <k> <path>" per file, "G <kind>" per gap, "GAPS <n>" last; WALK_ENV = extra env for the call
# ^ invariant a fresh work dir per call stays in $SANDBOX/walkwork for the assertions
# shellcheck disable=SC2016 # bash -c program, not shell
run_walk() {
    rm -rf -- "$SANDBOX/walkwork" && mkdir -p -- "$SANDBOX/walkwork" || return 1
    run_cap env -i "${GSG_ENV[@]}" "${WALK_ENV[@]}" bash -c 'set -u -o pipefail
        source "$1/lib/core/common.sh" && source "$1/lib/scan/extract.sh" && source "$1/lib/audit/walk.sh" || exit 9
        audit_open_repo "$2" && audit_objects_init "$3" && audit_walk "$3" || exit 8
        for k in "${!AUDIT_UNIT_ID[@]}"; do printf "U %s %s %s\n" "$k" "${AUDIT_UNIT_ID[k]}" "${AUDIT_UNIT_LABEL[k]}"; done
        for i in "${!AUDIT_FILE_UNIT[@]}"; do printf "F %s %s\n" "${AUDIT_FILE_UNIT[i]}" "${AUDIT_FILE_PATH[i]}"; done
        for i in "${!AUDIT_GAP_KIND[@]}"; do printf "G %s\n" "${AUDIT_GAP_KIND[i]}"; done
        printf "GAPS %s\n" "${#AUDIT_GAP_TEXT[@]}"' _ "$SHARE" "$REPO" "$SANDBOX/walkwork"
}

# ^ invariant unit_of ID prints the unit number the walk printed for commit or source ID
unit_of() {
    local line
    while IFS= read -r line; do
        case "$line" in "U "*" $1 "*) line="${line#U }"; printf '%s' "${line%% *}"; return 0 ;; esac
    done <<<"$OUT"
    return 1
}

# ^ security a no-op find first on PATH must not empty the file list (#25 in the CLI) => this walk runs with one
test_a_repository_without_commits_becomes_one_work_tree_unit_with_its_untracked_file() {
    new_repo nocommit || return 1
    printf 'untracked\n' >u.txt || return 1
    mkdir -p -- "$SANDBOX/nofind" && printf '#!/bin/sh\nexit 0\n' >"$SANDBOX/nofind/find" && chmod +x "$SANDBOX/nofind/find" || return 1
    WALK_ENV=(PATH="$SANDBOX/nofind:$REAL_HOME/.local/bin:$TEST_BASE_PATH")
    run_walk
    WALK_ENV=()
    assert_rc 0 "the walk"
    assert_contains "$OUT" "GAPS 0" "no commit is not a gap"
    local kw
    kw="$(unit_of worktree)" || { fail "no work tree unit: $OUT"; return 1; }
    assert_eq "$(grep '^U ' <<<"$OUT" | grep -cv -e ' staged staged$' -e ' worktree work tree$')" "0" "no commit unit"
    assert_eq "$(cat -- "$SANDBOX/walkwork/base/scan/u$kw/u.txt")" "untracked" "the untracked file whole"
    assert_contains "$OUT" "F $kw u.txt" "mapped to the work tree unit"
}

test_a_partial_clone_blob_that_is_not_local_is_an_extraction_gap_and_is_never_fetched() {
    new_repo promisor || return 1
    printf 'one\n' >a.txt && gitx add a.txt && gitx commit -q --no-verify -m "one" || return 1
    printf 'two\n' >a.txt && gitx add a.txt && gitx commit -q --no-verify -m "two" && gitx config uploadpack.allowFilter true || return 1
    gitx clone -q --filter=blob:none "file://$REPO" "$SANDBOX/repos/partial" || return 1
    REPO="$SANDBOX/repos/partial"
    cd -- "$REPO" || return 1
    local missing
    missing="$(gitx rev-list --objects --missing=print --all | grep -c '^?')"
    [ "$missing" -ge 1 ] || { fail "the clone holds every blob"; return 1; }
    run_walk
    assert_rc 0 "the walk"
    assert_contains "$OUT" "G extraction" "a blob that is not local is an extraction gap"
    assert_eq "$(gitx rev-list --objects --missing=print --all | grep -c '^?')" "$missing" "nothing was fetched"
}

# ^ perf the mask and cut tests share this file and its sandbox (a test file start costs seconds on Windows)
# ^ why the libraries in a plain bash, not the CLI; the mask and the cut are pure functions and a scan per case would cost seconds
# shellcheck disable=SC2016 # bash -c program, not shell
in_values() {
    run_cap env -i "${GSG_ENV[@]}" bash -c 'set -u; source "$1/lib/core/common.sh" && source "$1/lib/audit/mask.sh" && source "$1/lib/audit/engines.sh" && eval "$2"' _ "$SHARE" "$1"
}

# shellcheck disable=SC2016 # bash -c program, not shell
test_the_mask_hides_under_12_characters_and_shows_4_and_2_from_12_on() {
    in_values 'for v in abcdefghijk abcdefghijkl abcdefghijklm; do audit_mask "$v"; printf "[%s]" "$REPLY"; done'
    assert_rc 0 "audit_mask"
    assert_eq "$OUT" "[***********][abcd******kl][abcd*******lm]" "11 all stars, 12 and 13 show 4 and 2 with one star per hidden character"
}

# ^ invariant a character is a UTF-8 lead byte with its continuation bytes => 13 characters here, 4 of them two bytes long and one three bytes long
# shellcheck disable=SC2016 # bash -c program, not shell
test_the_mask_counts_multibyte_characters_and_never_cuts_one() {
    in_values 'audit_mask "äöüßabcdefgh€"; printf "[%s]" "$REPLY"; audit_mask "ääääääääääää"; printf "[%s]" "$REPLY"; audit_mask "€€€€€€€€€€€"; printf "[%s]" "$REPLY"'
    assert_rc 0 "audit_mask"
    assert_eq "$OUT" "[äöüß*******h€][ääää******ää][***********]" "whole characters are shown and the stars count characters, not bytes"
}

# ^ invariant ab LF cdefghijk TAB m = 14 characters => 4 shown, 8 hidden, 2 shown; the shown LF and TAB become ?
# shellcheck disable=SC2016 # bash -c program, not shell
test_a_value_with_a_newline_or_a_control_character_gives_one_line() {
    in_values 'audit_mask "$(printf "ab\ncdefghijk\tm")"; printf "[%s]" "$REPLY"; audit_mask "$(printf "a\nb")"; printf "[%s]" "$REPLY"'
    assert_rc 0 "audit_mask"
    assert_eq "$OUT" "[ab?c********?m][***]" "a shown newline or tab is ?, a hidden one is a star, the field has no line break"
}

# shellcheck disable=SC2016 # bash -c program, not shell
test_a_flagged_value_inside_a_path_is_shown_masked() {
    in_values 'audit_path_shown "dir/xx-abcdefghijklmn-yy/abcdefghijklmn.txt" abcdefghijklmn; printf "[%s]" "$REPLY"; audit_path_shown "$(printf "a\tb")" zzzzzzzzzzzzzz; printf "[%s]" "$REPLY"
        audit_path_shown "aXbcdefghijklm/a?bcdefghijklm" "a?bcdefghijklm"; printf "[%s]" "$REPLY"'
    assert_rc 0 "audit_path_shown"
    assert_eq "$OUT" "[dir/xx-abcd********mn-yy/abcd********mn.txt][a?b][aXbcdefghijklm/a?bc********lm]" \
        "every occurrence is masked, control characters become ?, a value with glob characters matches only itself"
}

# ^ external positions as betterleaks 1.9.0 reports them (#179); a match opening with line N's newline starts at its length + 1, EndColumn one short
# ^ invariant f.txt lines = 15, 15, 13 and 12 bytes; line 3 holds a two-byte letter, lines 3 and 4 end in CR; [e] = the cut refused (rc 1)
# shellcheck disable=SC2016 # bash -c program, not shell
test_a_betterleaks_match_that_opens_with_the_previous_newline_is_cut_from_the_next_line() {
    local prog
    printf 'kk=abcdefghijkl\nkk=mnopqrstuvwx\nkk=\303\244bcdefgh\r\nkk=xyz12345\r\n' >"$SANDBOX/f.txt" || return 1
    prog="f=$(printf '%q' "$SANDBOX/f.txt");"
    prog+=' for p in "1 1 1 15" "1 16 2 14" "1 4 2 3" "3 14 4 10" "1 16 2 15" "1 17 2 3"; do
            if audit_cut_value "$f" $p; then printf "[%s|%s]" "$AUDIT_CUT_LINE" "${REPLY//$'"'"'\n'"'"'/N}"; else printf "[e]"; fi
        done'
    in_values "$prog"
    assert_rc 0 "audit_cut_value"
    assert_eq "$OUT" "[1|kk=abcdefghijkl][2|kk=mnopqrstuvwx][1|abcdefghijklNkk=][4|kk=xyz12345][e][e]" \
        "one line, a match opening with the newline before it (CRLF too), one over two lines; a position past a line end is refused"
}

# ^ hazard NTFS ignores the mode and MSYS ln -s copies => the mode and link cases run off Windows only
# shellcheck disable=SC2016 # bash -c program, not shell
test_the_scan_worker_accepts_only_a_private_work_dir_of_the_scan_holding_at_most_its_report() {
    local expect="[ok][no][no][no]"
    run_cap env -i "${GSG_ENV[@]}" W="$TEST_IS_WINDOWS" bash -c 'set -u; source "$1/lib/core/common.sh" && source "$1/lib/audit/scan.sh" || exit 9
        c() { if audit_scan_work_ok "$1"; then printf "[ok]"; else printf "[no]"; fi; }
        umask 077 && base="$(audit_scan_base)" && mkdir -p -- "$base/sub" || exit 9
        w="$(mktemp -d "$base/gsg-scan.XXXXXX")" && : >"$w/report" && x="$(mktemp -d "$base/gsg-scan.XXXXXX")" && : >"$x/u.txt" || exit 9
        o="$(mktemp -d "$base/mine.XXXXXX")" && s="$(mktemp -d "$base/sub/gsg-scan.XXXXXX")" || exit 9
        c "$w"; c "$x"; c "$o"; c "$s"
        if [ "$W" -eq 1 ]; then exit 0; fi
        m="$(mktemp -d "$base/gsg-scan.XXXXXX")" && chmod 755 "$m" && ln -s "$w" "$base/gsg-scan.linked" || exit 9
        c "$m"; c "$base/gsg-scan.linked"' _ "$SHARE"
    if [ "$TEST_IS_WINDOWS" -eq 0 ]; then expect+="[no][no]"; fi
    assert_rc 0 "audit_scan_work_ok"
    assert_eq "$OUT" "$expect" "only its own name under the base, owner-only, not a link, at most the report inside"
}

run_file_tests
