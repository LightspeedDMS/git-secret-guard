#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

RX_MIN_PATTERNS=20

# ^ external the Git for Windows bash (cygwin regcomp) refuses an empty alternative => [[ =~ ]] gives status 2; "!" reads it as no match (#104 W1)
# ^ invariant prints one line per re=, NAME_RE= or name_re= value, =~ operand (up to ]]) or gsg_re pattern holding "(|", "|)" or "||"
# ^ invariant "count N" last; comment lines skipped
# shellcheck disable=SC2016 # the awk program's $ fields are awk's, never expanded by the shell
RX_AWK='
/^[[:space:]]*#/ { next }
{
    line = $0
    if (match(line, /(^|[^A-Za-z0-9_])([A-Za-z0-9_]*_)?(RE|re)=/)) {
        e = RSTART + RLENGTH - 1
        rx_arg(substr(line, e + 1))
        check(ARG)
        line = substr(line, 1, e) REST
    }
    while ((i = index(line, "=~")) > 0) {
        t = substr(line, i + 2); line = t
        j = index(t, "]]"); if (j > 0) t = substr(t, 1, j - 1)
        check(t)
    }
    line = $0
    while ((i = index(line, "gsg_re ")) > 0) {
        rx_arg(substr(line, i + 7)); rx_arg(REST)
        check(ARG); line = REST
    }
}
function rx_arg(s,    q, k) {
    sub(/^[[:space:]]+/, "", s)
    q = substr(s, 1, 1)
    if (q == "$" && (substr(s, 2, 1) == "\047" || substr(s, 2, 1) == "\"")) { s = substr(s, 2); q = substr(s, 1, 1) }
    if (q == "\047" || q == "\"") {
        k = index(substr(s, 2), q)
        if (k == 0) k = length(s)
        ARG = substr(s, 2, k - 1); REST = substr(s, k + 2)
        return
    }
    k = match(s, /[[:space:];]/)
    if (k == 0) { ARG = s; REST = "" } else { ARG = substr(s, 1, k - 1); REST = substr(s, k) }
}
function check(t) {
    n++
    if (index(t, "(|") || index(t, "|)") || index(t, "||")) printf "%s:%d: an empty alternative in a regex; the Git for Windows bash regcomp refuses it ([[ =~ ]] status 2): write (x)? instead\n", FILENAME, FNR
}
END { printf "count %d\n", n }
'

# ^ invariant rx_scan ROOT writes the scan of the hook, the CLI and lib/ under ROOT to SANDBOX/rx.out; rc 1 = the scan could not run
rx_scan() {
    (
        cd -- "$1" || exit 1
        shopt -s nullglob
        awk "$RX_AWK" hooks/secret-scan bin/git-secret-guard lib/*/*.sh lib/*/*/*.sh
    ) >"$SANDBOX/rx.out"
}

test_no_regex_in_the_product_has_an_empty_alternative() {
    local count
    rx_scan "$GSG_PROJECT" || fail "the regex lint could not run" || return 1
    assert_empty "$(grep -v '^count ' "$SANDBOX/rx.out")" "no pattern in hooks/, bin/ or lib/ has an empty alternative"
    count="$(sed -n 's/^count //p' "$SANDBOX/rx.out")"
    [ "${count:-0}" -ge "$RX_MIN_PATTERNS" ] || fail "only ${count:-0} patterns scanned, the scan missed files"
}

# shellcheck disable=SC2016 # the planted lines are literal text, written to a file, never expanded
test_the_regex_lint_flags_each_planted_empty_alternative() {
    local root="$SANDBOX/rx-root" found
    mkdir -p -- "$root/hooks" "$root/bin" "$root/lib/core" || return 1
    : >"$root/hooks/secret-scan" && : >"$root/bin/git-secret-guard" || return 1
    printf '%s\n' "X_RE='^(a|)\$'" 'if [[ $v =~ (|b) ]]; then :; fi' 'if [[ $v =~ a||b ]]; then :; fi' "OK_RE='^(a)?\$'" \
        'if [[ $v =~ ^x$ ]] || [[ $v =~ ^y$ ]]; then :; fi' '    # ^ hazard never X_RE=(a|)' 'Y_RE=x || exit 1' \
        'Z_RE=x; [[ $v =~ (a|) ]]' "if gsg_re \"\$v\" '^(a|)\$' X; then :; fi" '    local re="^(b|)$"' "    local re='^(c)?\$'" \
        'gsg_re "$v" "$Y_RE" Y_RE || [ "$?" -eq 1 ]' >"$root/lib/core/x.sh" || return 1
    rx_scan "$root" || fail "the regex lint could not run" || return 1
    found="$(grep -v '^count ' "$SANDBOX/rx.out" | cut -d: -f1,2 | tr '\n' ' ')"
    assert_eq "$found" "lib/core/x.sh:1 lib/core/x.sh:2 lib/core/x.sh:3 lib/core/x.sh:8 lib/core/x.sh:9 lib/core/x.sh:10 " \
        "the variable, both literals, the operand after an assignment, a gsg_re pattern and a local re=; not the clean lines or the comment"
    assert_contains "$(<"$SANDBOX/rx.out")" "Git for Windows bash regcomp refuses it" "each finding states the rule"
}

# shellcheck disable=SC2016 # the planted line is literal text, written to a file, never expanded
test_the_regex_lint_reaches_the_nested_llm_adapter_folders() {
    local root="$SANDBOX/rx-nested" found
    mkdir -p -- "$root/hooks" "$root/bin" "$root/lib/core/llm-cli" "$root/lib/scan/llm-cli" || return 1
    : >"$root/hooks/secret-scan" && : >"$root/bin/git-secret-guard" || return 1
    printf '%s\n' 'X_RE="^(a|)\$"' >"$root/lib/core/llm-cli/y.sh" && printf '%s\n' 'if [[ $v =~ (|b) ]]; then :; fi' >"$root/lib/scan/llm-cli/z.sh" || return 1
    rx_scan "$root" || fail "the regex lint could not run" || return 1
    found="$(grep -v '^count ' "$SANDBOX/rx.out" | cut -d: -f1,2 | tr '\n' ' ')"
    assert_eq "$found" "lib/core/llm-cli/y.sh:1 lib/scan/llm-cli/z.sh:1 " "an empty alternative in an adapter folder, core and scan"
}

run_file_tests
