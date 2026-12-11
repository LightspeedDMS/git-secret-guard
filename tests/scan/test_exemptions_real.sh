#!/usr/bin/env bash
# ^ see doc:docs/exemptions.md#the-repositorys-own-betterleaks-configuration; real scanners; paths and markers = test_ignore_and_markers_real.sh
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/scan/guidance_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/guidance_helpers.sh"
# shellcheck source=tests/scan/real_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/real_helpers.sh"

internal_id() { printf '%s%s' "ACMEINT" "-482915730264"; }
# ^ security built from fragments at run time, never a literal => nothing in the tree looks like a credential; every run judges the same key
# ^ why a fixed key, not a random draw; the built-in rule skips a value holding a dictionary stopword (vpn is one), and a random draw can meet one
# ^ external betterleaks 1.9.0 reports this shape as generic-api-key (a built-in rule); trufflehog and our aws-access-key-id rule do not match it
GENERIC_KEY="$(printf '%s%s%s%s' "7Hk2QxM9" "vLp4ZtB8" "Rw3NcY6j" "Gd5SfX1q")"
generic_key() { printf '%s' "$GENERIC_KEY"; }
builtin_line() { printf 'api_key = "%s"' "$(generic_key)"; }
commit_gitleaks_toml() {
    stage_file .gitleaks.toml "$@" || return 1
    gitx commit -q --no-verify -m "betterleaks config"
}
INTERNAL_RULE=('[[rules]]' 'id = "acme-internal"' 'description = "internal id"' "regex = '''ACMEINT-[0-9]{12}'''")

test_real_a_custom_rule_in_the_head_gitleaks_toml_fires() {
    need_real_tools
    new_repo rg1 || return 1
    stage_file f.txt "internal = $(internal_id)"
    commit_cap "without the config"
    assert_rc 0 "control: the default rules do not know this id"
    commit_gitleaks_toml '[extend]' 'useDefault = true' "${INTERNAL_RULE[@]}"
    stage_file g.txt "internal = $(internal_id)"
    commit_cap "with the config"
    assert_rc 1 "the repo's rule fires"
    assert_contains "$ERR" "acme-internal" "rule id"
    assert_contains "$ERR" "g.txt:1" "real file and line"
    assert_contains "$ERR" "using .gitleaks.toml from HEAD" "announced"
    assert_not_contains "$ERR" "WARNING" "useDefault is set"
    no_leak "$(internal_id)"
    gitx rm -q --cached g.txt
    stage_file h.txt "$(builtin_line)"
    commit_cap "default rules too"
    assert_rc 1 "[extend] useDefault keeps the built-in rules"
    assert_contains "$ERR" "generic-api-key" "built-in rule"
}

test_real_an_allowlist_in_the_head_gitleaks_toml_suppresses_a_finding() {
    need_real_tools
    new_repo rg2 || return 1
    commit_gitleaks_toml '[extend]' 'useDefault = true' '[allowlist]' 'description = "docs carry sample ids"' "paths = ['''^docs/''']"
    stage_file docs/k.txt "$(builtin_line)"
    commit_cap "allowlisted path"
    assert_rc 0 "betterleaks' own allowlist applies"
    assert_contains "$ERR" "using .gitleaks.toml from HEAD" "announced"
    stage_file src/k.txt "$(builtin_line)"
    commit_cap "same key elsewhere"
    assert_rc 1 "the allowlist is limited to its paths"
    assert_contains "$ERR" "src/k.txt:1" "reported"
    no_leak "$(generic_key)"
}

test_real_a_gitleaksignore_fingerprint_at_head_suppresses_exactly_that_finding() {
    need_real_tools
    new_repo rg3 || return 1
    stage_file .gitleaksignore '# reviewed 2026-10' '' 'src/k.txt:generic-api-key:1'
    gitx commit -q --no-verify -m "ignore file"
    stage_file src/k.txt "$(builtin_line)" "filler" "$(builtin_line)"
    stage_file src/m.txt "$(builtin_line)"
    commit_cap "three keys, one fingerprint"
    assert_rc 1 "the other two are still reported"
    assert_contains "$ERR" "2 potential secret(s)" "exactly one of three was suppressed"
    assert_contains "$ERR" "src/k.txt:3" "same file, other line"
    assert_contains "$ERR" "src/m.txt:1" "other file, same line"
    assert_not_contains "$ERR" "src/k.txt:1" "the fingerprinted finding"
    assert_contains "$ERR" "using .gitleaksignore from HEAD" "announced"
    no_leak "$(generic_key)"
}

test_real_the_printed_fingerprint_committed_by_itself_with_the_flagged_file_staged_lets_the_change_pass() {
    need_real_tools
    new_repo rgfp || return 1
    local fp
    stage_file base.txt hello && gitx commit -q --no-verify -m base || return 1
    stage_file "src/a b.txt" "$(builtin_line)" || return 1
    commit_cap "blocked"
    assert_rc 1 "betterleaks reports the built-in rule finding"
    fp="$(guidance_fingerprint)" || fail "no fingerprint line in the output"
    assert_eq "$fp" "src/a b.txt:generic-api-key:1" "the line the hook printed, nested path with a space"
    stage_file .gitleaksignore "$fp" || return 1
    commit_cap "the entry by itself" .gitleaksignore
    assert_rc 0 "git commit <path> scans only the ignore file"
    assert_eq "$(gitx diff --cached --name-only)" "src/a b.txt" "the flagged file is still staged"
    commit_cap "the change"
    assert_rc 0 "the change passes once the entry is at HEAD"
    assert_contains "$ERR" "using .gitleaksignore from HEAD" "announced"
    no_leak "$(generic_key)"
}

test_real_a_repo_config_without_use_default_runs_only_its_own_rules() {
    need_real_tools
    new_repo rg4 || return 1
    commit_gitleaks_toml "${INTERNAL_RULE[@]}"
    stage_file k.txt "$(builtin_line)"
    commit_cap "key under a config without useDefault"
    assert_rc 0 "documented: the built-in generic-api-key rule is off, and trufflehog does not detect a bare key ID"
    assert_contains "$ERR" "WARNING: with .gitleaks.toml at HEAD, betterleaks does not detect its own built-in rules" "the warning says so"
    assert_contains "$ERR" "[extend] useDefault = true is missing" "and names the usual cause"
    no_leak "$(probe_secret)"
    stage_file f.txt "internal = $(internal_id)"
    commit_cap "its own rule"
    assert_rc 1 "its own rule still fires"
    assert_contains "$ERR" "acme-internal" "rule id"
    new_repo rg4b || return 1
    commit_gitleaks_toml '# a config without any rule'
    stage_file k.txt "$(builtin_line)"
    commit_cap "empty config"
    assert_rc 0 "an empty config detects nothing in betterleaks"
    assert_contains "$ERR" "WARNING" "and is announced as such"
}

# ^ external betterleaks 1.9.0 keeps the default rules for all of these (the AWS key is reported); a line scan of the TOML warned for 5 of them
USE_DEFAULT_SPELLINGS=(
    "plain|"$'[extend]\nuseDefault = true'
    "mixed-table-and-key|"$'[Extend]\nUseDefault = true'
    "upper-table-lower-key|"$'[EXTEND]\nusedefault = true'
    "inline-table|"$'extend = { useDefault = true }'
    "dotted-key|"$'extend.useDefault = true'
    "quoted-dotted-key|"$'"extend".useDefault = true'
)

test_real_every_spelling_that_keeps_the_default_rules_prints_no_warning() {
    need_real_tools
    local spec name body n=0
    for spec in "${USE_DEFAULT_SPELLINGS[@]}"; do
        name="${spec%%|*}"
        body="${spec#*|}"
        n=$((n + 1))
        new_repo "ud$n" || return 1
        commit_gitleaks_toml "$body" "${INTERNAL_RULE[@]}"
        stage_file k.txt "$(builtin_line)"
        commit_cap "key under [$name]"
        assert_rc 1 "[$name] the built-in generic-api-key rule is on, so the key blocks"
        assert_contains "$ERR" "generic-api-key" "[$name] reported by the built-in rule"
        assert_contains "$ERR" "using .gitleaks.toml from HEAD" "[$name] announced"
        assert_not_contains "$ERR" "WARNING" "[$name] no false warning"
        no_leak "$(generic_key)"
        no_leak "$(probe_secret)"
    done
}

test_real_a_use_default_setting_hidden_in_a_multi_line_string_still_warns() {
    need_real_tools
    new_repo rml || return 1
    commit_gitleaks_toml 'x = """' '[extend]' 'useDefault = true' '"""' '[[rules]]' 'id = "only-acme"' "regex = '''ACME_[A-Z0-9]{20}'''"
    stage_file k.txt "$(builtin_line)"
    commit_cap "key under a config whose useDefault text is inside a string"
    assert_rc 0 "betterleaks itself does not report the key here (rc 0, 0 findings), so nothing blocks"
    assert_contains "$ERR" "WARNING: with .gitleaks.toml at HEAD, betterleaks does not detect its own built-in rules" "the warning is printed"
    assert_contains "$ERR" "trufflehog and the AWS access key ID rule of git-secret-guard still run" "and says what remains"
    no_leak "$(generic_key)"
    no_leak "$(probe_secret)"
}

test_real_an_allowlist_that_covers_everything_also_warns_that_the_built_in_rules_are_off() {
    need_real_tools
    new_repo ral || return 1
    commit_gitleaks_toml '[extend]' 'useDefault = true' '[allowlist]' 'description = "everything"' "paths = ['''.*''']"
    stage_file k.txt "$(builtin_line)"
    commit_cap "key under an allowlist of everything"
    assert_rc 0 "documented: a global allowlist is the repository's own exemption"
    assert_contains "$ERR" "WARNING: with .gitleaks.toml at HEAD, betterleaks does not detect its own built-in rules" "the probe sees the allowlist"
    assert_contains "$ERR" "an allowlist or disabledRules" "and the message names it as a cause"
    no_leak "$(generic_key)"
    no_leak "$(probe_secret)"
}

test_real_a_config_betterleaks_cannot_load_is_skipped_and_the_key_is_still_blocked() {
    need_real_tools
    new_repo rbad || return 1
    commit_gitleaks_toml '[[rules]]' 'description = "a rule without an id"' "regex = '''x'''"
    stage_file k.txt "$(builtin_line)"
    local before
    before="$(gitx rev-parse HEAD)"
    commit_cap "broken config"
    no_leak "$(generic_key)" || return 1
    no_leak "$(probe_secret)" || return 1
    assert_rc 1 "the skipped config mutes nothing: the key blocks (#115)"
    assert_contains "$ERR" "k.txt:1" "the key is reported"
    assert_contains "$ERR" "does not load on its own" "the pre-flight names the config"
    assert_not_contains "$ERR" "using .gitleaks.toml from HEAD" "and it is not announced as applied"
    assert_eq "$(gitx rev-parse HEAD)" "$before" "no commit was created"
}

test_real_a_staged_gitleaks_config_cannot_replace_the_one_at_head() {
    need_real_tools
    new_repo rg5 || return 1
    commit_gitleaks_toml '[extend]' 'useDefault = true'
    stage_file .gitleaks.toml '[allowlist]' "paths = ['''.*''']"
    stage_file .gitleaksignore '*' 'k.txt:generic-api-key:1'
    stage_file k.txt "$(builtin_line)"
    commit_cap "mute attempt on top of a HEAD config"
    assert_rc 1 "still blocked"
    assert_contains "$ERR" "k.txt:1" "reported"
    no_leak "$(generic_key)"
}

AWS_RULE=$'[[rules]]\nid = "aws-custom"\nregex = \'\'\'AKIA[A-Z0-9]{16}\'\'\''
EXTEND_SPELLINGS=(
    "plain|$AWS_RULE"$'\n[extend]\npath = "base.toml"'
    "upper-table|$AWS_RULE"$'\n[EXTEND]\npath = "base.toml"'
    "mixed-table|$AWS_RULE"$'\n[Extend]\npath = "base.toml"'
    "upper-key|$AWS_RULE"$'\n[extend]\nPath = "base.toml"'
    "upper-both|$AWS_RULE"$'\n[Extend]\nPATH = "base.toml"'
    "mlstring-single-hides-a-table|$AWS_RULE"$'\n[extend]\nx = \'\'\'\n[other]\n\'\'\'\npath = "base.toml"'
    "mlstring-double-hides-a-table|$AWS_RULE"$'\n[extend]\nx = """\n[other]\n"""\npath = "base.toml"'
    "unicode-escaped-key|$AWS_RULE"$'\n[extend]\n"\\u0070ath" = "base.toml"'
    "unicode-escaped-table|$AWS_RULE"$'\n["\\u0065xtend"]\npath = "base.toml"'
    "root-dotted-quoted-path|"$'extend."path" = "base.toml"\n'"$AWS_RULE"
    "root-dotted-double-quoted-extend|"$'"extend".path = "base.toml"\n'"$AWS_RULE"
    "root-dotted-single-quoted-extend|"$'\'extend\'.path = "base.toml"\n'"$AWS_RULE"
    "root-dotted-capitalised|"$'Extend.Path = "base.toml"\n'"$AWS_RULE"
    "inline-table|"$'extend = { path = "base.toml" }\n'"$AWS_RULE"
    "inline-table-upper-key|"$'extend = { PATH = "base.toml" }\n'"$AWS_RULE"
    "inline-table-upper-name|"$'Extend = { path = "base.toml" }\n'"$AWS_RULE"
    "crlf|$AWS_RULE"$'\n[extend]\r\npath = "base.toml"\r'
    "tabs|$AWS_RULE"$'\n\t[\textend\t]\t\n\tpath\t=\t"base.toml"'
    "header-comment|$AWS_RULE"$'\n[extend] # base\npath = "base.toml" # x'
    "multi-line-value|$AWS_RULE"$'\n[extend]\npath = """base.toml"""'
    "parent-directory-into-the-scan-tree|$AWS_RULE"$'\n[extend]\npath = "../scan/base.toml"'
    "proc-self-cwd|$AWS_RULE"$'\n[extend]\npath = "/proc/self/cwd/base.toml"'
)

test_real_every_spelling_of_extend_path_is_refused() {
    need_real_tools
    local spec name body n=0 before
    for spec in "${EXTEND_SPELLINGS[@]}"; do
        name="${spec%%|*}"
        body="${spec#*|}"
        # ^ external macOS has no /proc; the proc-self-cwd spelling names no file there and its control run cannot mute anything
        if [ "$name" = proc-self-cwd ] && { [ "$TEST_OS" = Darwin ] || [ "$TEST_IS_WINDOWS" -eq 1 ]; }; then continue; fi
        n=$((n + 1))
        mkdir -p -- "$SANDBOX/ev$n/scan" "$SANDBOX/ev$n/ign"
        printf '[allowlist]\npaths = [%s]\n' "'''.*'''" >"$SANDBOX/ev$n/scan/base.toml"
        printf 'k = "%s"\n' "$(fake_aws_key)" >"$SANDBOX/ev$n/scan/k.txt"
        printf '%s\n' "$body" >"$SANDBOX/ev$n/cfg.toml"
        # shellcheck disable=SC2016
        run_cap bash -c 'cd -- "$1" && shift && exec "$@"' _ "$SANDBOX/ev$n/scan" "$REAL_BETTERLEAKS" dir . \
            --config "$SANDBOX/ev$n/cfg.toml" --gitleaks-ignore-path "$SANDBOX/ev$n/ign" --redact \
            --report-format json --report-path "$SANDBOX/ev$n/r.json" --exit-code 42 --no-banner --no-color
        assert_rc 0 "[$name] control: run from the scan tree the old way, betterleaks honours the base file and mutes the key"
        new_repo "rx$n" || return 1
        stage_file .gitleaks.toml "$body"
        gitx commit -q --no-verify -m cfg
        before="$(gitx rev-parse HEAD)"
        stage_file base.toml '[allowlist]' "paths = ['''.*''']"
        stage_file .gitleaks.toml '[allowlist]' "paths = ['''.*''']"
        stage_file src/k.txt "$(builtin_line)"
        commit_cap "mute attempt"
        assert_rc 1 "[$name] blocked, not muted"
        assert_contains "$ERR" "does not load on its own" "[$name] says why"
        assert_eq "$(gitx rev-parse HEAD)" "$before" "[$name] no commit was created"
        no_leak "$(generic_key)"
    done
}

test_real_an_absolute_extend_path_to_an_existing_file_still_loads_a_documented_residual() {
    need_real_tools
    new_repo rabs || return 1
    printf '[[rules]]\nid = "from-base"\nregex = %s\n' "'''BASEMARK-[0-9]{6}'''" >"$SANDBOX/abs-base.toml"
    commit_gitleaks_toml '[extend]' 'useDefault = false' "path = \"$SANDBOX/abs-base.toml\""
    stage_file f.txt "x = BASEMARK-123456"
    commit_cap "absolute path"
    assert_rc 1 "documented residual: an absolute path to a file outside the scan tree is local, HEAD-reviewed config and loads"
    assert_contains "$ERR" "from-base" "the rule of the base file fired"
}

test_real_a_replace_ref_cannot_substitute_a_permissive_gitleaks_config() {
    need_real_tools
    new_repo rrr2 || return 1
    stage_file base.txt hello && gitx commit -q --no-verify -m base
    replace_head_with_permissive_commit .gitleaks.toml '[extend]' 'useDefault = true' '[allowlist]' "paths = ['''.*''']" || return 1
    stage_file src/k.txt "$(builtin_line)"
    commit_cap "replaced HEAD"
    assert_rc 1 "the key is still reported"
    assert_contains "$ERR" "src/k.txt:1" "real path and line"
    assert_not_contains "$ERR" "using .gitleaks.toml from HEAD" "the substitute config was never read"
    no_leak "$(generic_key)"
}

test_real_the_pre_flight_message_carries_betterleaks_message_words_and_no_fields() {
    need_real_tools
    new_repo rmw || return 1
    commit_gitleaks_toml '[extend]' 'path = "ci/base.toml"'
    stage_file src/a.txt hello
    commit_cap "skipped"
    no_leak "$(probe_secret)" || return 1
    assert_rc 0 "a config betterleaks cannot load is skipped and the clean commit lands (#115)"
    assert_contains "$ERR" "betterleaks said: unable to load config" "the message words, without colour codes"
    assert_not_contains "$ERR" "error=" "and so does the field name"
    assert_not_contains "$ERR" "scan failed (exit 1)" "refused up front, not as an opaque scanner failure"
    assert_not_contains "$ERR" $'\033' "no escape characters reach the terminal"
}

test_real_an_aws_access_token_fingerprint_at_head_also_mutes_a_lone_key_id() {
    need_real_tools
    local n=0 variant
    for variant in none permissive; do
        n=$((n + 1))
        new_repo "rold$n" || return 1
        if [ "$variant" = permissive ]; then commit_gitleaks_toml '[extend]' 'useDefault = true' || return 1; fi
        stage_file .gitleaksignore 'k.txt:aws-access-token:1'
        gitx commit -q --no-verify -m "aws-access-token fingerprint" || return 1
        stage_file k.txt "$(fake_aws_key)"
        commit_cap "muted by the aws-access-token fingerprint"
        assert_rc 0 "[$variant] the aws-access-token fingerprint also mutes a lone ID, which our aws-access-key-id rule reports"
        stage_file m.txt "$(fake_aws_key)"
        commit_cap "other file"
        assert_rc 1 "[$variant] the fingerprint names one file and line only"
    done
}

test_real_a_crlf_aws_access_token_fingerprint_at_head_also_mutes_a_lone_key_id() {
    need_real_tools
    new_repo rcrlf || return 1
    stage_file .gitleaksignore $'k.txt:aws-access-token:1\r'
    gitx commit -q --no-verify -m "crlf fingerprint" || return 1
    stage_file k.txt "$(fake_aws_key)"
    commit_cap "muted by the CRLF fingerprint"
    assert_rc 0 "a CRLF aws-access-token entry also mutes a lone ID"
    stage_file m.txt "$(fake_aws_key)"
    commit_cap "other file"
    assert_rc 1 "the entry names one file and line only"
}

# ^ see doc:docs/exemptions.md#the-repositorys-own-betterleaks-configuration; a HEAD config betterleaks refuses is skipped, never applied in part (#115)
# ^ external the fixture names jfrog-identity-token, a gitleaks rule betterleaks 1.9.0 lacks => "unable to load config"
SKIPPED_NOTICE="WARNING: .gitleaks.toml at HEAD does not load on its own and was skipped"
commit_unloadable_gitleaks_toml() {
    cp -- "$GSG_PROJECT/tests/fixtures/gitleaks/unknown-target-rule.toml" .gitleaks.toml && printf '%s' "${1:-}" >>.gitleaks.toml &&
        gitx add -- .gitleaks.toml && gitx commit -q --no-verify -m "a config written for gitleaks"
}

test_real_a_head_config_naming_a_rule_betterleaks_lacks_is_skipped_until_a_commit_fixes_it() {
    need_real_tools
    enable_message_hook
    new_repo u1 || return 1
    commit_unloadable_gitleaks_toml || return 1
    stage_file src/a.txt hello || return 1
    commit_cap "clean"
    no_leak "$(probe_secret)" || return 1
    assert_rc 0 "a secret-free commit lands"
    assert_contains "$ERR" "$SKIPPED_NOTICE (betterleaks said: unable to load config, err: [[allowlists]] target rule ID 'jfrog-identity-token' does not exist; it names a rule this betterleaks does not have)" \
        "the notice, betterleaks' own words and the cause in plain words"
    assert_contains "$ERR" "upgrading git-secret-guard does not help, fix .gitleaks.toml; git-secret-guard doctor records it as a finding of this repository" \
        "no upgrade fixes it, the fix goes into the repository's config, and doctor keeps the finding"
    assert_not_contains "$ERR" "using .gitleaks.toml from HEAD" "the config is not announced as applied"
    assert_not_contains "$ERR" "nothing was scanned" "the commit was scanned"
    stage_file .gitleaks.toml '[extend]' 'useDefault = true' '' '[[allowlists]]' 'description = "fixtures"' "paths = ['''^docs/fixtures/''']" || return 1
    commit_cap "drop the rule betterleaks does not have"
    no_leak "$(probe_secret)" || return 1
    assert_rc 0 "the fixing commit lands"
    assert_contains "$ERR" "$SKIPPED_NOTICE" "HEAD still holds the old config"
    stage_file src/b.txt hello || return 1
    commit_cap "next"
    no_leak "$(probe_secret)" || return 1
    assert_rc 0 "the next commit lands"
    assert_contains "$ERR" "using .gitleaks.toml from HEAD" "and the fixed config applies"
    assert_not_contains "$ERR" "was skipped" "no notice any more"
}

test_real_under_a_skipped_head_config_a_fake_secret_is_blocked_in_a_file_and_in_the_message() {
    local before
    need_real_tools
    enable_message_hook
    new_repo u2 || return 1
    commit_unloadable_gitleaks_toml || return 1
    before="$(gitx rev-parse HEAD)"
    stage_file src/k.txt "$(token_line '')" || return 1
    # ^ why commit-msg disabled for this commit, not both events; both scanners must report at pre-commit (#161 leaves trufflehog to commit-msg)
    run_cap gitx -c hook.commit-msg.enabled=false commit -q -m "secret in a file"
    no_leak "$(fake_github_token)" || return 1
    assert_rc 1 "blocked"
    reported_by_trufflehog || fail "trufflehog row missing: ${ERR:0:300}"
    reported_by_betterleaks || fail "betterleaks row missing under the built-in rules: ${ERR:0:300}"
    assert_contains "$ERR" "$SKIPPED_NOTICE" "the notice is printed"
    gitx rm -q --cached src/k.txt && stage_file src/a.txt hello || return 1
    commit_cap "fix: rotate $(fake_github_token)"
    no_leak "$(fake_github_token)" || return 1
    assert_rc 1 "a secret in the message is blocked too"
    assert_contains "$ERR" "potential secret(s) in the commit message" "by the message scan"
    assert_eq "$(gitx rev-parse HEAD)" "$before" "no commit was created"
}

test_real_under_a_skipped_head_config_its_exemptions_do_not_apply_and_secret_scan_ignore_does() {
    need_real_tools
    new_repo u3 || return 1
    stage_file .gitleaksignore 'src/k.txt:github-pat:1' || return 1
    commit_unloadable_gitleaks_toml "$(printf '\n[[allowlists]]\ndescription = "everything"\npaths = [%s]\n' "'''.*'''")" || return 1
    commit_ignore_file 'fixtures/**   # synthetic keys for parser tests' || return 1
    stage_file src/k.txt "$(token_line '')" && stage_file fixtures/k.txt "$(token_line '')" || return 1
    commit_cap "secret plus fixture"
    no_leak "$(fake_github_token)" || return 1
    assert_rc 1 "blocked"
    reported_by_betterleaks || fail "the allowlist or the fingerprint of a skipped config applied: ${ERR:0:300}"
    assert_contains "$ERR" "src/k.txt:1" "the finding is the unexempted file"
    assert_not_contains "$ERR" "fixtures/k.txt" "the .secret-scan-ignore path is not part of the skipped config"
    assert_contains "$ERR" "1 staged file(s) excluded by .secret-scan-ignore" "the exclusion is announced"
    assert_contains "$ERR" "$SKIPPED_NOTICE" "next to the notice"
    assert_not_contains "$ERR" "using .gitleaksignore from HEAD" "the fingerprints are not announced as applied"
    gitx rm -q --cached src/k.txt || return 1
    commit_cap "fixture only"
    no_leak "$(fake_github_token)" || return 1
    no_leak "$(probe_secret)" || return 1
    assert_rc 0 "a commit whose only staged path is exempt by .secret-scan-ignore lands"
    assert_contains "$ERR" "1 staged file(s) excluded by .secret-scan-ignore" "the fixture is excluded, not scanned"
    assert_contains "$ERR" "$SKIPPED_NOTICE" "under the skipped config"
}

run_file_tests
