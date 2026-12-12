#!/usr/bin/env bash
# ^ invariant gates of the LLM step on the repository itself; #132 T10 = adapter registry, hook lists, locale overrides, own allow file
# ^ invariant #143 = no jq contains( or inside( in the hook or lib
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/project/hook_lists.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/hook_lists.sh"

LG_MIN_ADAPTERS=1
LG_MIN_LLM_FILES=15
LG_MIN_LOCALE_FUNCTIONS=10
LG_MIN_JQ_FILES=60
LG_STEPS=(version_ok argv env classify extract estimate)
LG_ALLOW_PATHS=$'lib/scan/llm-prompt.md\ntests/scan/test_llm_allow.sh'

# ^ invariant lg_findings OUT = OUT without its count line; awk exits 0 on an empty result => empty output = clean scan, never a failed filter
lg_findings() { awk '$0 !~ /^count /' <<<"$1"; }

# ^ invariant lg_count OUT prints N of the last line "count N" of OUT; rc 1 = no such line (the scan did not finish)
lg_count() {
    local last="${1##*$'\n'}"
    [[ $last =~ ^count\ ([0-9]+)$ ]] || return 1
    printf '%s' "${BASH_REMATCH[1]}"
}

# ^ invariant lg_defines FILE FUNCTION rc 0 = a child bash sourcing FILE without error defines FUNCTION; adapter files hold definitions only
# shellcheck disable=SC2016 # the child bash expands its own arguments
lg_defines() {
    [ -f "$1" ] || return 1
    bash -c 'source "$1" >/dev/null 2>&1 || exit 2; declare -F "$2" >/dev/null' _ "$1" "$2" </dev/null
}

# ^ invariant lg_has_arm FILE NAME STEP rc 0 = llm_run_call holds "NAME/STEP) llm_cli_NAME_STEP", with "$@" except for env; 1 = no such arm; 2 = cannot check
# ^ why a text match of the arm, not a call; a call runs the adapter, an arm dropping "$@" fails only under set -u at run time
lg_has_arm() {
    local body args='[[:space:]]+"\$@"' re rc
    [ -f "$1" ] || return 2
    if [ "$3" = env ]; then args=''; fi
    re='^[[:space:]]*'"$2/$3"'\)[[:space:]]+llm_cli_'"$2_$3$args"'[[:space:]]*;;$'
    body="$(sed -n '/^llm_run_call() {/,/^}/p' "$1")" || return 2
    [ -n "$body" ] || return 1
    grep -qE "$re" <<<"$body"
    rc=$?
    if [ "$rc" -le 1 ]; then return "$rc"; fi
    return 2
}

# ^ invariant lg_dispatches ROOT NAME rc 0 = llm_locate_describe of ROOT answers for NAME and fills LLM_CLI_DISPLAY
# shellcheck disable=SC2016 # the child bash expands its own arguments
lg_dispatches() {
    bash -c 'source "$1/lib/core/common.sh" && source "$1/lib/core/llm-cli/registry.sh" || exit 2
        source "$1/lib/core/llm-cli/$2.sh" >/dev/null 2>&1 || exit 2
        source "$1/lib/core/llm-locate.sh" || exit 2
        GSG_UNAME_S=Linux GSG_UNAME_M=x86_64 llm_locate_describe "$2" && [ -n "${LLM_CLI_DISPLAY:-}" ]' _ "$1" "$2" </dev/null >/dev/null 2>&1
}

# ^ invariant lg_registry_problems ROOT prints one line per missing piece per name of GSG_LLM_CLIS, "count N" last = names seen; rc 1 = registry unreadable
# shellcheck disable=SC2016 # the child bash expands its own arguments
lg_registry_problems() {
    local root="$1" name step n=0 names rc
    names="$(bash -c 'source "$1/lib/core/llm-cli/registry.sh" && printf "%s\n" "${GSG_LLM_CLIS[@]}"' _ "$root" </dev/null)" || return 1
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        n=$((n + 1))
        if [[ ! $name =~ ^[a-z][a-z0-9_]*$ ]]; then printf 'registry name [%s] is not a lower-case function-name word\n' "$name"; continue; fi
        lg_defines "$root/lib/core/llm-cli/$name.sh" "llm_cli_${name}_describe" || printf '%s: lib/core/llm-cli/%s.sh does not define llm_cli_%s_describe\n' "$name" "$name" "$name"
        lg_dispatches "$root" "$name" || printf '%s: llm_locate_describe has no dispatch entry that answers\n' "$name"
        for step in "${LG_STEPS[@]}"; do
            lg_defines "$root/lib/scan/llm-cli/$name.sh" "llm_cli_${name}_$step" || printf '%s: lib/scan/llm-cli/%s.sh does not define llm_cli_%s_%s\n' "$name" "$name" "$name" "$step"
            rc=0
            lg_has_arm "$root/lib/scan/llm-run.sh" "$name" "$step" || rc=$?
            case "$rc" in
                0) ;;
                1) printf '%s: llm_run_call has no %s/%s arm\n' "$name" "$name" "$step" ;;
                *) printf '%s: llm_run_call of lib/scan/llm-run.sh cannot be read\n' "$name" ;;
            esac
        done
    done <<<"$names"
    printf 'count %d\n' "$n"
}

# ^ invariant lg_registry_findings ROOT prints the problems of lg_registry_problems without its count line; rc 1 = the scan failed
lg_registry_findings() {
    local out
    out="$(lg_registry_problems "$1")" || return 1
    lg_findings "$out"
}

# ^ invariant lg_copy NAME = lib/core and lib/scan copied to SANDBOX/NAME/lib, the root printed
lg_copy() {
    local root="$SANDBOX/$1"
    mkdir -p -- "$root/lib" && cp -r -- "$GSG_PROJECT/lib/core" "$GSG_PROJECT/lib/scan" "$root/lib/" || return 1
    printf '%s\n' "$root"
}

test_every_registered_llm_cli_has_its_files_functions_arms_and_dispatch_entry() {
    local out count found
    out="$(lg_registry_problems "$GSG_PROJECT")" || { fail "the registry could not be read"; return 1; }
    found="$(lg_findings "$out")" || { fail "the findings filter failed"; return 1; }
    assert_empty "$found" "every name of GSG_LLM_CLIS has describe, the five execution functions, the llm_run_call arms and the dispatch entry"
    count="$(lg_count "$out")" || { fail "the registry scan printed no count line"; return 1; }
    [ "$count" -ge "$LG_MIN_ADAPTERS" ] || fail "only $count registered adapters read"
}

test_the_registry_gate_flags_each_missing_piece() {
    local root out
    root="$(lg_copy rg-ghost)" || return 1
    sed 's/^    claude$/    claude\n    ghost/' "$GSG_PROJECT/lib/core/llm-cli/registry.sh" >"$root/lib/core/llm-cli/registry.sh" || return 1
    out="$(lg_registry_findings "$root")" || { fail "the registry scan failed"; return 1; }
    assert_contains "$out" "ghost: lib/core/llm-cli/ghost.sh does not define llm_cli_ghost_describe" "a registered name without its discovery file"
    assert_contains "$out" "ghost: llm_locate_describe has no dispatch entry that answers" "a registered name without the dispatch entry"
    assert_contains "$out" "ghost: lib/scan/llm-cli/ghost.sh does not define llm_cli_ghost_extract" "a registered name without its execution file"
    assert_contains "$out" "ghost: llm_run_call has no ghost/classify arm" "a registered name without its arms"
    assert_not_contains "$out" "claude:" "the complete adapter stays clean"
    root="$(lg_copy rg-fn)" || return 1
    sed 's/llm_cli_claude_extract()/llm_cli_claude_extractor()/' "$GSG_PROJECT/lib/scan/llm-cli/claude.sh" >"$root/lib/scan/llm-cli/claude.sh" || return 1
    assert_eq "$(lg_registry_findings "$root")" "claude: lib/scan/llm-cli/claude.sh does not define llm_cli_claude_extract" "a missing C7 function, nothing else"
    root="$(lg_copy rg-arm)" || return 1
    sed '/^        claude\/argv) /d' "$GSG_PROJECT/lib/scan/llm-run.sh" >"$root/lib/scan/llm-run.sh" || return 1
    assert_eq "$(lg_registry_findings "$root")" "claude: llm_run_call has no claude/argv arm" "a missing arm, nothing else"
    root="$(lg_copy rg-noargs)" || return 1
    sed 's|^\( *claude/argv) llm_cli_claude_argv\) "\$@" ;;|\1 ;;|' "$GSG_PROJECT/lib/scan/llm-run.sh" >"$root/lib/scan/llm-run.sh" || return 1
    assert_contains "$(<"$root/lib/scan/llm-run.sh")" "claude/argv) llm_cli_claude_argv ;;" "the plant dropped the forwarded arguments of the arm"
    assert_eq "$(lg_registry_findings "$root")" "claude: llm_run_call has no claude/argv arm" "an arm that drops its arguments is no arm"
    root="$(lg_copy rg-dispatch)" || return 1
    sed '/^        claude) declare -F /d' "$GSG_PROJECT/lib/core/llm-locate.sh" >"$root/lib/core/llm-locate.sh" || return 1
    assert_eq "$(lg_registry_findings "$root")" "claude: llm_locate_describe has no dispatch entry that answers" "a missing dispatch entry, nothing else"
    rm -f -- "$root/lib/core/llm-cli/registry.sh" || return 1
    if lg_registry_problems "$root" >/dev/null; then fail "an unreadable registry must fail the scan, not pass it"; fi
}

# ^ invariant lg_unlisted_llm_files ROOT prints one line per llm-* file of lib/core, lib/scan and their llm-cli/ outside its list; "count N" last
# ^ invariant LIST = GSG_HOOK_LIBS for a .sh file (the hook sources it), GSG_HOOK_FILES for the rest (the hook only reads it); the lists are never merged
lg_unlisted_llm_files() {
    local root="$1" libs files f rel n=0 want list
    libs="$(hk_list "$root" libs)" || return 1
    files="$(hk_list "$root" files)" || return 1
    libs=$'\n'"$libs"$'\n'
    files=$'\n'"$files"$'\n'
    for f in "$root"/lib/core/llm-* "$root"/lib/core/llm-cli/* "$root"/lib/scan/llm-* "$root"/lib/scan/llm-cli/*; do
        [ -f "$f" ] || continue
        n=$((n + 1))
        rel="${f#"$root"/lib/}"
        case "$rel" in
            *.sh) want=GSG_HOOK_LIBS list="$libs" ;;
            *) want=GSG_HOOK_FILES list="$files" ;;
        esac
        case "$list" in
            *$'\n'"$rel"$'\n'*) ;;
            *) printf 'lib/%s: not in %s\n' "$rel" "$want" ;;
        esac
    done
    printf 'count %d\n' "$n"
}

test_every_llm_file_of_lib_core_and_lib_scan_is_in_its_hook_list() {
    local out count found
    out="$(lg_unlisted_llm_files "$GSG_PROJECT")" || { fail "the hook lists could not be read"; return 1; }
    found="$(lg_findings "$out")" || { fail "the findings filter failed"; return 1; }
    assert_empty "$found" "the hook sources every LLM library and reads every asset from its own list, scan/llm-payload.awk and scan/llm-verdict.jq included"
    count="$(lg_count "$out")" || { fail "the list scan printed no count line"; return 1; }
    [ "$count" -ge "$LG_MIN_LLM_FILES" ] || fail "only $count LLM files found"
}

test_the_hook_list_gate_flags_an_unlisted_file_a_dropped_entry_and_a_wrong_list() {
    local root out
    root="$(lg_copy hl)" || return 1
    : >"$root/lib/scan/llm-extra.jq" && : >"$root/lib/core/llm-cli/other.sh" || return 1
    sed -e 's# scan/llm-payload.awk##' \
        -e 's# scan/llm-scan.sh##' -e 's#^\(GSG_HOOK_FILES=(.*\))$#\1 scan/llm-scan.sh)#' \
        -e 's# scan/llm-verdict.jq##' -e 's#^\(GSG_HOOK_LIBS=(.*\))$#\1 scan/llm-verdict.jq)#' "$GSG_PROJECT/lib/core/common.sh" >"$root/lib/core/common.sh" || return 1
    out="$(lg_unlisted_llm_files "$root")" || { fail "the list scan failed"; return 1; }
    assert_eq "$(lg_findings "$out")" $'lib/core/llm-cli/other.sh: not in GSG_HOOK_LIBS\nlib/scan/llm-extra.jq: not in GSG_HOOK_FILES\nlib/scan/llm-payload.awk: not in GSG_HOOK_FILES\nlib/scan/llm-scan.sh: not in GSG_HOOK_LIBS\nlib/scan/llm-verdict.jq: not in GSG_HOOK_FILES' \
        "a new library, a new asset, an asset dropped, a library moved to the files list and an asset moved to the library list; nothing else"
    : >"$root/lib/core/common.sh" || return 1
    if lg_unlisted_llm_files "$root" >/dev/null; then fail "unreadable hook lists must fail the scan, not pass it"; fi
}

# ^ external plain "local LC_ALL=C" = shell variable only => a child awk or sort runs in the caller's locale; #132 T6 F1; doc:llm-scan.md#orchestrator
# ^ invariant scope = function after local|declare|typeset of LC_ALL, LANG, LC_* without -x, before an export; flags awk sort sed grep tr cut uniq comm jq
# ^ invariant blind to quoted text, comments, a tool as an argument, by path, behind timeout or in a case arm; prefix LC_ALL= passes; "count N" last = overrides
# shellcheck disable=SC2016 # the awk program's $ and quotes are awk's
LG_LOCALE_AWK='
function starts_fn(l) { return l ~ /^[A-Za-z_][A-Za-z0-9_]*\(\) *[{(]/ }
function qscan(s, st0, lenmax,    i, c, p, st, lastsep, dstart) {
    st = st0; lastsep = 0; dstart = 0; p = ""
    for (i = 1; i <= lenmax; i++) {
        c = substr(s, i, 1)
        if (st == "s") { if (c == "\047") st = ""; p = c; continue }
        if (c == "\\") { i++; p = ""; continue }
        if (st == "d") {
            if (c == "\"" && lastsep <= dstart) st = ""
            else if (c == "(" && p == "$") lastsep = i
            else if (lastsep > dstart && index("|;&`", c) > 0) lastsep = i
            p = c; continue
        }
        if (c == "\047") st = "s"
        else if (c == "\"") { st = "d"; dstart = i }
        else if (index("|;&(`", c) > 0) lastsep = i
        else if (c == "{" && p != "$") lastsep = i
        else if (c == "!" && (p == "" || p == " ") && substr(s, i + 1, 1) == " ") lastsep = i
        p = c
    }
    QS = st; QSEP = lastsep; QD = dstart
}
function cmdclass(pre, st0,    n, toks, k, t, kw, hasloc, seen, seg) {
    qscan(pre, st0, length(pre))
    if (QS == "s" || (QS == "d" && QSEP <= QD)) return ""
    seg = substr(pre, QSEP + 1)
    n = split(seg, toks, /[[:space:]]+/)
    kw = " if then elif else while until do time exec command env nohup xargs ! { "
    hasloc = 0; seen = 0
    for (k = 1; k <= n; k++) {
        t = toks[k]
        if (t == "") continue
        if (!seen && index(kw, " " t " ") > 0) continue
        if (t ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { seen = 1; if (t ~ /^LC_ALL=/) hasloc = 1; continue }
        return ""
    }
    return hasloc ? "ok" : "plain"
}
FNR == 1 { infn = 0; unexp = 0; carry = "" }
starts_fn($0) { infn = 1; unexp = 0; carry = ""; next }
/^[})]/ { infn = 0; unexp = 0; carry = ""; next }
infn && $0 !~ /^[[:space:]]*#/ {
    line = $0
    if (line ~ /^[[:space:]]*(local|declare|typeset)([[:space:]]+-[A-Za-z]+)*[[:space:]].*(LC_ALL|LANG|LC_[A-Z]+)=/ && line !~ /^[[:space:]]*(local|declare|typeset)[[:space:]]+-[A-Za-z]*x/) { unexp = 1; n++ }
    else if (line ~ /^[[:space:]]*export[[:space:]].*(LC_ALL|LANG|LC_[A-Z]+)/) unexp = 0
    if (unexp) {
        s = line; off = 0
        while (match(s, /(awk|gawk|sort|sed|grep|tr|cut|uniq|comm|jq)([[:space:]]|$)/)) {
            at = off + RSTART
            p = (at > 1) ? substr(line, at - 1, 1) : " "
            w = substr(s, RSTART, RLENGTH)
            off += RSTART + RLENGTH - 1
            s = substr(s, RSTART + RLENGTH)
            if (p ~ /[A-Za-z0-9_.\/$=-]/) continue
            if (cmdclass(substr(line, 1, at - 1), carry) == "plain") printf "%s:%d: [%s%s]\n", FILENAME, FNR, substr(line, 1, at - 1), w
        }
    }
    qscan(line, carry, length(line)); carry = QS
}
END { printf "count %d\n", n }
'

# ^ invariant lg_locale_scan ROOT scans the hook and lib/scan under ROOT; rc 1 = the scan could not run
lg_locale_scan() {
    (
        cd -- "$1" || exit 1
        shopt -s nullglob
        awk "$LG_LOCALE_AWK" hooks/secret-scan lib/scan/*.sh lib/scan/*/*.sh
    )
}

test_no_function_of_the_hook_overrides_the_locale_without_export_in_front_of_an_external_tool() {
    local out count found
    out="$(lg_locale_scan "$GSG_PROJECT")" || { fail "the locale scan could not run"; return 1; }
    found="$(lg_findings "$out")" || { fail "the findings filter failed"; return 1; }
    assert_empty "$found" "every locale-sensitive tool after an unexported override carries its own LC_ALL="
    count="$(lg_count "$out")" || { fail "the locale scan printed no count line"; return 1; }
    [ "$count" -ge "$LG_MIN_LOCALE_FUNCTIONS" ] || fail "only $count overrides seen, the scan missed files"
}

# shellcheck disable=SC2016 # the planted lines are literal text, written to a file, never expanded
test_the_locale_gate_flags_each_planted_unexported_override() {
    local root="$SANDBOX/lg-locale" out
    mkdir -p -- "$root/hooks" "$root/lib/scan" || return 1
    : >"$root/hooks/secret-scan" || return 1
    printf '%s\n' 'bad_a() {' '    local LC_ALL=C dir="$1"' '    printf x | awk "{print}"' '    LC_ALL=C sort "$dir" | sort' '}' \
        'bad_b() (' '    local a LANG=C.UTF-8' '    x="$(tr a b)"' ')' \
        'bad_c() {' '    local LC_ALL=C' '    if awk "{print}" f; then :; fi' '    ! grep -q x f || return 1' '    [ -f f ] && sort f' \
        '    while read -r l; do cut -d: -f1; done' '    LC_ALL=C sed s/a/b/ || sort f' '    done < <(uniq f)' '}' \
        'good_exported() {' '    local -x LC_ALL=C' '    awk "{print}"' '}' \
        'good_export_cmd() {' '    local LC_ALL=C' '    export LC_ALL' '    if awk "{print}" f; then :; fi' '}' \
        'good_prefixed() {' '    local LC_ALL=C' '    FOO=1 LC_ALL=C sed s/a/b/ | LC_ALL=C grep x' '    if LC_ALL=C awk 1 f; then :; fi' '    env LC_ALL=C sort f' \
        '    # ^ hazard awk after the override' '    echo "no sort here | awk x"' "    printf '%s\\n' 'a; sort b'" '    command -v awk >/dev/null' '    LC_ALL=C grep -q awk f' '    x="a awk b"' '}' \
        'good_plain() {' '    awk "{print}"' '}' >"$root/lib/scan/x.sh" || return 1
    out="$(lg_locale_scan "$root")" || { fail "the locale scan could not run"; return 1; }
    assert_eq "$(lg_findings "$out")" $'lib/scan/x.sh:3: [    printf x | awk ]\nlib/scan/x.sh:4: [    LC_ALL=C sort "$dir" | sort]\nlib/scan/x.sh:8: [    x="$(tr ]\nlib/scan/x.sh:12: [    if awk ]\nlib/scan/x.sh:13: [    ! grep ]\nlib/scan/x.sh:14: [    [ -f f ] && sort ]\nlib/scan/x.sh:15: [    while read -r l; do cut ]\nlib/scan/x.sh:16: [    LC_ALL=C sed s/a/b/ || sort ]\nlib/scan/x.sh:17: [    done < <(uniq ]' \
        "calls in a pipe, a substitution, if, !, &&, do, || and a process substitution; none of the exported, prefixed, commented, quoted or argument forms"
    assert_eq "$(lg_count "$out")" 5 "the five unexported overrides of the planted file; local -x is not one"
}

# ^ invariant lg_allow_problems FILE prints one line per difference between FILE parsed by T2's parser and the approved exemptions; nothing = identical
# ^ invariant approved = LLM_ALLOW_SKIP equal to LG_ALLOW_PATHS in order; no settings, organization or allow entry; no descriptions header
# shellcheck disable=SC2016 # the child bash expands its own arguments
lg_allow_problems() {
    local file="$1" got want p
    got="$(bash -c 'set -u; source "$1/lib/core/common.sh" && source "$1/lib/scan/exempt.sh" && source "$1/lib/scan/llm-allow.sh" || exit 3
        llm_allow_parse "$2" "$1/lib/scan/llm-rules.tsv" || exit 4
        printf "skip %s\n" "${LLM_ALLOW_SKIP[@]}"
        printf "settings %d\norganization %d\nallow %d\ndescriptions %d\n" "${#LLM_ALLOW_SETTINGS[@]}" "${#LLM_ALLOW_ORG_KIND[@]}" "${#LLM_ALLOW_A_LINE[@]}" "${#LLM_ALLOW_DESC_HEADER}"' \
        _ "$GSG_PROJECT" "$file" </dev/null 2>"$SANDBOX/lg.err")" || {
        printf 'the allow file does not parse: %s\n' "$(<"$SANDBOX/lg.err")"
        return 0
    }
    want="$(while IFS= read -r p; do printf 'skip %s\n' "$p"; done <<<"$LG_ALLOW_PATHS")"$'\nsettings 0\norganization 0\nallow 0\ndescriptions 0'
    if [ "$got" != "$want" ]; then printf 'parsed exemptions differ from the approved ones; got [%s]\n' "${got//$'\n'/ | }"; fi
}

test_the_repository_allow_file_skips_exactly_the_two_approved_literal_paths() {
    local p
    assert_empty "$(lg_allow_problems "$GSG_PROJECT/.sensitive-info-allow")" "the parsed skip array is the two literal paths and every other exemption table is empty"
    while IFS= read -r p; do
        [ -f "$GSG_PROJECT/$p" ] || fail "the approved path $p is not a file of the checkout"
    done <<<"$LG_ALLOW_PATHS"
}

test_the_allow_gate_flags_a_wildcard_and_every_other_exemption() {
    local d="$SANDBOX/lg-allow" case_name want
    mkdir -p -- "$d" || return 1
    printf '%s\n' '[skip]' 'lib/scan/llm-*.md # wildcard' 'tests/scan/test_llm_allow.sh # sample' >"$d/wildcard" &&
        printf '%s\n' '[skip]' 'lib/scan/llm-prompt.md # p' 'tests/scan/test_llm_allow.sh # t' 'docs/x.md # extra' >"$d/extra-skip" &&
        printf '%s\n' '[skip]' 'lib/scan/llm-prompt.md # p' 'tests/scan/test_llm_allow.sh # t' '[settings]' 'deploy/*.yaml # s' >"$d/settings" &&
        printf '%s\n' '[skip]' 'lib/scan/llm-prompt.md # p' 'tests/scan/test_llm_allow.sh # t' '[organization]' 'public-domain example.com # o' >"$d/organization" &&
        printf '%s\n' '[skip]' 'lib/scan/llm-prompt.md # p' 'tests/scan/test_llm_allow.sh # t' '[allow]' 'T1592 docs/** x.example.test # a' >"$d/allow" &&
        printf '%s\n' '[skip]' 'lib/scan/llm-prompt.md # p' 'tests/scan/test_llm_allow.sh' >"$d/no-reason" || return 1
    for case_name in wildcard extra-skip settings organization allow; do
        want="parsed exemptions differ from the approved ones"
        assert_contains "$(lg_allow_problems "$d/$case_name")" "$want" "$case_name is flagged"
    done
    assert_contains "$(lg_allow_problems "$d/wildcard")" "skip lib/scan/llm-*.md" "the wildcard shows in the parsed array"
    assert_contains "$(lg_allow_problems "$d/no-reason")" "the allow file does not parse" "a file the parser refuses is flagged"
    assert_contains "$(lg_allow_problems "$d/missing")" "the allow file does not parse" "an unreadable file is flagged"
}

# ^ external jq 1.6 builds (Ubuntu 22.04) => string contains("\u0000") = true and contains or inside stop at a NUL; doc:llm-scan#answer-checker
# ^ invariant lg_jq_contains_scan ROOT prints one finding per contains( or inside( outside a # line; last line = "count N" files read; rc 1 = no scan
lg_jq_contains_scan() {
    (
        cd -- "$1" || exit 1
        shopt -s nullglob
        awk '
            $0 !~ /^[[:space:]]*#/ && /(^|[^A-Za-z0-9_$.])(contains|inside)[[:space:]]*\(/ { printf "%s:%d: [%s]\n", FILENAME, FNR, $0 }
            END { printf "count %d\n", ARGC - 1 }
        ' hooks/secret-scan lib/*/*.sh lib/*/*/*.sh lib/*/*.jq lib/*/*/*.jq
    )
}

test_no_jq_program_of_the_hook_calls_contains_or_inside() {
    local out count found
    out="$(lg_jq_contains_scan "$GSG_PROJECT")" || { fail "the jq scan could not run"; return 1; }
    found="$(lg_findings "$out")" || { fail "the findings filter failed"; return 1; }
    assert_empty "$found" "no contains( or inside( in the hook or lib; a NUL test is explode | any(. == 0)"
    count="$(lg_count "$out")" || { fail "the jq scan printed no count line"; return 1; }
    [ "$count" -ge "$LG_MIN_JQ_FILES" ] || fail "only $count files read, the scan missed files"
}

# shellcheck disable=SC2016 # the planted lines are literal text, written to a file, never expanded
test_the_jq_contains_gate_flags_each_planted_call() {
    local root="$SANDBOX/lg-jq" out
    mkdir -p -- "$root/hooks" "$root/lib/scan/llm-cli" || return 1
    : >"$root/hooks/secret-scan" || return 1
    printf '%s\n' '| if contains("\u0000") then null else . end' '    # ^ hazard contains("x") in a comment' 'def x: .a | inside ("abc");' \
        '(explode | any(. == 0))' >"$root/lib/scan/x.jq" &&
        printf '%s\n' "    \"\$JQ_BIN\" -n '\"a\" | contains(\"b\")'" 'str_contains() { :; }' 'x=$y.contains(1)' >"$root/lib/scan/llm-cli/y.sh" ||
        return 1
    out="$(lg_jq_contains_scan "$root")" || { fail "the jq scan could not run"; return 1; }
    assert_eq "$(lg_findings "$out")" $'lib/scan/llm-cli/y.sh:1: [    "$JQ_BIN" -n \'"a" | contains("b")\']\nlib/scan/x.jq:1: [| if contains("\\u0000") then null else . end]\nlib/scan/x.jq:3: [def x: .a | inside ("abc");]' \
        "an inline call, a .jq call and inside with a space; not a comment, a shell name ending in contains or a .contains member"
    assert_eq "$(lg_count "$out")" 3 "the hook, the .jq file and the nested .sh file are read"
}

run_file_tests
