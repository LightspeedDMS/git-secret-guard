#!/usr/bin/env bash
# ^ see doc:docs/exemptions.md; .secret-scan-ignore paths, real scanners; HEAD's betterleaks config = test_exemptions_real.sh
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/real_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/real_helpers.sh"

test_real_excluded_paths_are_not_scanned_and_the_rest_is() {
    need_real_tools
    new_repo rs1 || return 1
    commit_ignore_file 'tests/fixtures/**   # synthetic keys for parser tests'
    # ^ why token_line '', not bare; an empty marker prints the same line, a file with no call passing one => shellcheck SC2119
    stage_file tests/fixtures/k.txt "$(token_line '')"
    stage_file src/a.txt "$(token_line)"
    commit_cap "mixed"
    assert_rc 1 "the src finding blocks"
    assert_contains "$ERR" "src/a.txt:1" "src is reported"
    assert_not_contains "$ERR" "tests/fixtures" "the excluded path is not"
    assert_contains "$ERR" "2 potential secret(s)" "one row per tool, none for the fixture"
    assert_contains "$ERR" "1 staged file(s) excluded by .secret-scan-ignore" "the exclusion is announced"
    no_leak "$(fake_github_token)"
    gitx rm -q --cached src/a.txt
    commit_cap "fixture only"
    assert_rc 0 "the fixture alone commits"
    assert_contains "$ERR" "1 staged file(s) excluded" "still announced"
}

test_real_the_ignore_file_is_scanned_even_when_a_pattern_or_a_catch_all_matches_it() {
    need_real_tools
    local n=0 pats
    for pats in '.secret-scan-ignore' '.*' '**'; do
        n=$((n + 1))
        new_repo "rs3-$n" || return 1
        commit_ignore_file "$pats   # matches the ignore file itself"
        printf '%s\n' "extra/**   # $(token_line)" >>.secret-scan-ignore
        gitx add .secret-scan-ignore
        commit_cap "edit"
        assert_rc 1 "[$pats] a finding inside the ignore file is reported"
        assert_contains "$ERR" ".secret-scan-ignore:2" "[$pats] real file and line"
        reported_by_betterleaks || fail "[$pats] betterleaks row missing: ${ERR:0:300}"
        no_leak "$(fake_github_token)"
    done
}

# ^ invariant args = scanner name, rule name, path; rc 0 = the report holds the row of this scanner for the path at line 1
scanner_row_at() {
    local re="$1[[:space:]]+$2[[:space:]]+\\(match\\)[[:space:]]+"
    [[ $ERR =~ $re"$3":1 ]]
}

# ^ why both files in one commit, not one commit per file; the rc names no file, each path's verdict is its scanner row or the lack of one
# ^ coupled test_exemptions.sh:test_catch_all_variants_commit_but_every_commit_prints_a_warning pins the warning of every pattern
test_real_catch_all_patterns_exempt_what_git_glob_semantics_say() {
    local n=0 spec p top nested verdicts i path blocked excluded
    local -r scanners=2
    local -a paths=(top.txt deep/er/nested.txt)
    need_real_tools
    # ^ invariant rows p|top|nested; b = not excluded, both scanners report the path; x = excluded, no report names the path
    for spec in '**|x|x' '**/*|x|x' '/**|x|x' './**|x|x' '*|x|b' '*/**|b|x'; do
        IFS='|' read -r p top nested <<<"$spec"
        verdicts=("$top" "$nested")
        n=$((n + 1))
        new_repo "rs5-$n" || return 1
        commit_ignore_file "$p   # legacy repository"
        stage_file top.txt "$(token_line)"
        stage_file deep/er/nested.txt "$(token_line)"
        commit_cap "both files"
        blocked=0 excluded=0
        for i in "${!paths[@]}"; do
            path="${paths[$i]}"
            if [ "${verdicts[$i]}" = b ]; then
                blocked=$((blocked + 1))
                scanner_row_at trufflehog Github "$path" || fail "[$p] $path: no trufflehog row at line 1: ${ERR:0:400}"
                scanner_row_at betterleaks github-pat "$path" || fail "[$p] $path: no betterleaks row at line 1: ${ERR:0:400}"
            else
                excluded=$((excluded + 1))
                assert_not_contains "$ERR" "$path" "[$p] $path is excluded, no scanner reports it"
            fi
        done
        if [ "$blocked" -gt 0 ]; then
            assert_rc 1 "[$p] a finding outside the pattern blocks"
            assert_contains "$ERR" "$((blocked * scanners)) potential secret(s)" "[$p] one row per tool and per blocked file"
        else
            assert_rc 0 "[$p] every file is excluded"
            assert_contains "$ERR" "no added lines to scan ($excluded files exempted)" "[$p] nothing was left to scan"
        fi
        assert_contains "$ERR" "$excluded staged file(s) excluded by .secret-scan-ignore" "[$p] the exclusions are counted"
        assert_contains "$ERR" "line 1 (pattern '$p') exempts " "[$p] the catch-all warning names the pattern"
        no_leak "$(fake_github_token)"
    done
}

# ^ see test:test_the_whole_history_the_work_tree_and_head_exemptions_are_scanned_and_no_value_is_printed (audit t/g/a/a2.txt), one marker, both, either order
# ^ see test:test_real_the_printed_both_marker_applied_as_printed_makes_the_same_commit_pass (test_real.sh); the hook filters no marker itself

run_file_tests
