#!/usr/bin/env bash
# ^ invariant one glob matcher decides [settings], [skip], [allow], ~ entries and the built-in lists => the table below is its whole contract
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

# shellcheck disable=SC2016 # the child bash expands $1, not this shell
LA_PRELUDE='set -u; source "$1/lib/core/common.sh" && source "$1/lib/scan/exempt.sh" && source "$1/lib/scan/llm-allow.sh" || exit'

# ^ invariant runs every "function|arg|...|want" row of a table file in one bash => prints one line per row whose exit status differs from want
# shellcheck disable=SC2016 # the child bash expands its arguments, not this shell
la_table() {
    run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" bash -c "$LA_PRELUDE"'
        if [ -n "${3:-}" ]; then llm_allow_parse "$3" "$4" || exit; fi
        while IFS="|" read -r -a row; do
            want="${row[${#row[@]} - 1]}"
            unset "row[${#row[@]} - 1]"
            "${row[@]}"; got=$?
            if [ "$got" -ne "$want" ]; then printf "row [%s] want %s got %s\n" "${row[*]}" "$want" "$got"; fi
        done <"$2"' _ "$SHARE" "$1" "${2:-}" "$SANDBOX/rules.tsv"
}

# ^ invariant la_check FUNCTION TABLE [ALLOW_FILE] runs rows "arg|...|want" of TABLE after parsing ALLOW_FILE => no output means every row agrees
la_check() {
    local row
    while IFS= read -r row; do printf '%s|%s\n' "$1" "$row"; done <<<"$2" >"$SANDBOX/rows"
    la_table "$SANDBOX/rows" "${3:-}"
    assert_rc 0 "the table driver ran"
    assert_empty "$OUT" "every row of the table agrees with $1"
}

# ^ invariant COVERS_TABLE columns = field, rule id, want => want 0 = the field covers the rule, 1 = not
COVERS_TABLE='T1590.005|net-ip-address|0
net-ip-address|net-ip-address|0
T1590|net-ip-address|0
T1590|net-topology|0
T1590|net-internal-domain|0
T1590|cloud-identifier|0
T1590|internal-url|1
T1590.005|net-topology|1
T1590.00|net-ip-address|1
T159|net-ip-address|1
T1592|host-name|0
T1592|host-config|0
T1592.002|host-config|0
T1592.002|host-name|1
T1589|id-email-role|0
T1589|id-email-personal|0
T1589|id-person-name|0
T1589|id-account-name|0
T1589|org-roles|1
T1591|org-roles|0
CWE-540|internal-url|0
CWE-540|host-path|0
CWE-540|artifact-weakness-note|1
CWE-615|artifact-weakness-note|0
host-name|host-config|1
conduct-unprofessional|conduct-unprofessional|0
bogus|net-ip-address|1
net-ip-address|bogus|1
T1590|T1590.005|1'

# ^ invariant lookup tests cite file lines => 2 skip, 4 literal, 5 quoted, 6 :paths literal, 7 star, 8 and 9 ~ descriptions, 10 star
la_lookup_allow() {
    la_catalogue
    printf '%s\n' '[skip]' 'vendor/** # third party' '[allow]' 'T1590 docs/** corp.internal # the lab domain' 'host-name docs/** "lab host" # quoted' \
        'T1592 :paths srv-new # a new name' 'net-ip-address docs/** * # whole rule' 'T1590 docs/** ~lab network of the tutorial # why' \
        'T1590.005 **/*.md ~addresses of the docs # why' 'T1589 star/** * # whole code' >"$SANDBOX/allow"
}

# ^ invariant LITERAL_TABLE columns = path, kind, finding value, cited row, want => want 0 = dropped, 1 = reported
LITERAL_TABLE='docs/a.md|file|corp.internal|see corp.internal here|0
docs/a.md|file|corp.internal|ssh db7.corp.internal|0
docs/a.md|file|db7.corp.internal|ssh db7.corp.internal|1
docs/a.md|file|internal|see corp.internal here|0
docs/a.md|file|corp|see corp.internal here|0
docs/a.md|file|corp.internal|something else|1
docs/a.md|file|corp.internal|corp internal|1
docs/a.md|file|CORP.INTERNAL|see corp.internal here|1
docs/a.md|file|corp.internal|see CORP.INTERNAL here|1
docs/a/b/c.md|file|corp.internal|corp.internal|0
src/a.md|file|corp.internal|corp.internal|1
docs|file|corp.internal|corp.internal|1
docs/a.md|file|lab host|a lab host b|0
docs/a.md|file|lab|a lab host b|0
docs/a.md|file|lab host|a lab b host|1
docs/a.md|file|zzz|zzz|1
docs/a.md|file||corp.internal|1
docs/a.md|paths|corp.internal|docs/corp.internal.md|1
x/y.md|paths|srv-new|docs/srv-new.md|0
x/y.md|paths|srv|docs/srv-new.md|0
x/y.md|paths|srv-new|docs/other.md|1
x/y.md|file|srv-new|srv-new|1
docs/a.md|other|corp.internal|corp.internal|1'

# ^ invariant STAR_TABLE columns = path, kind, rule id, want => want 0 = dropped, 1 = reported
STAR_TABLE='docs/a.md|file|net-ip-address|0
docs/a.md|file|net-topology|1
docs/a/b/c.md|file|net-ip-address|0
other/a.md|file|net-ip-address|1
docs/a.md|paths|net-ip-address|1
star/x|file|id-person-name|0
star/x|file|id-email-role|0
star/x|file|org-roles|1
star/x|paths|id-person-name|1
docs/a.md|file|net-internal-domain|1
docs/a.md|file|host-name|1
docs/a.md|other|net-ip-address|1'

test_a_literal_entry_drops_a_finding_only_when_the_value_sits_inside_the_literal_and_the_literal_on_the_row() {
    la_lookup_allow
    la_check llm_allow_drop_literal "$LITERAL_TABLE" "$SANDBOX/allow"
}

# ^ invariant DESC_TABLE columns = allow line, path, kind, rule id, want => want 0 = the ~ entry of the given line allows it, 1 = not
DESC_TABLE='8|docs/a.md|file|net-topology|0
8|docs/a.md|file|net-ip-address|0
8|docs/a.md|file|host-name|1
8|src/a.md|file|net-topology|1
8|docs/a.md|paths|net-topology|1
9|foo/a.md|file|net-ip-address|0
9|a.md|file|net-ip-address|0
9|foo/a.md|file|net-topology|1
9|a.md|paths|net-ip-address|1
4|docs/a.md|file|net-internal-domain|1
7|docs/a.md|file|net-ip-address|1
10|star/x|file|id-person-name|1
99|docs/a.md|file|net-topology|1
0|docs/a.md|file|net-topology|1
x|docs/a.md|file|net-topology|1
|docs/a.md|file|net-topology|1
8|docs/a.md|file|bogus|1'

# ^ invariant SKIPPED_TABLE columns = path, want => want 0 = a [skip] entry matches, 1 = none does; the built-in list is not asked here
SKIPPED_TABLE='vendor/a|0
vendor/a/b/c.txt|0
vendor|1
vendorx/a|1
src/vendor/a|1
package-lock.json|1'

test_a_description_is_verified_by_line_number_rule_and_glob() {
    la_lookup_allow
    la_check llm_allow_desc_verify "$DESC_TABLE" "$SANDBOX/allow"
}

test_skip_entries_apply_on_top_of_the_built_in_list_but_are_asked_separately() {
    la_lookup_allow
    la_check llm_allow_is_skipped "$SKIPPED_TABLE" "$SANDBOX/allow"
    la_check llm_allow_is_skipped "$(printf 'vendor/a|1')"
}

# ^ invariant ORG_TABLE columns = rule id, value, want => want 0 = dropped, 1 = reported; entries = Example.COM, www.example.org, Hi@Example.net
ORG_TABLE='net-internal-domain|example.com|0
net-internal-domain|EXAMPLE.com|0
net-internal-domain|db.example.com|0
net-internal-domain|a.b.EXAMPLE.com|0
net-internal-domain|badexample.com|1
net-internal-domain|example.com.evil.test|1
net-internal-domain|example.co|1
net-internal-domain||1
host-name|www.example.com|0
internal-url|https://example.com/x|0
internal-url|HTTPS://www.Example.com:8443/x?y#z|0
internal-url|https://user@db.example.com/p|0
internal-url|git+ssh://git@example.com/r.git|0
internal-url|https://badexample.com/x|1
internal-url|https://evil.test/example.com|1
internal-url|https://evil.test/?h=example.com|1
internal-url|https://evil.test#example.com|1
internal-url|https://example.com.evil.test/x|1
internal-url|https://evil.test:80@example.com.evil.test/|1
internal-url|https://[::1]/x|1
id-email-role|ops@example.com|0
id-email-role|ops@mail.example.com|0
id-email-personal|a@example.com|0
id-email-role|ops@badexample.com|1
id-email-role|ops@example.com.evil.test|1
id-email-role|example.com@evil.test|1
host-name|www.example.org|0
host-name|WWW.example.ORG|0
internal-url|https://www.example.org/a|0
internal-url|https://www.example.org:8080/a|0
internal-url|https://a.www.example.org/|1
host-name|a.www.example.org|1
host-name|example.org|1
host-name|ww.example.org|1
id-email-role|hi@example.net|0
id-email-role|HI@example.NET|0
id-email-personal|hi@example.net|0
id-email-role|x@example.net|1
id-email-role|hi@example.net.evil.test|1
net-ip-address|example.com|1
id-person-name|example.com|1
id-account-name|example.com|1
host-config|example.com|1
net-topology|example.com|1
cloud-identifier|example.com|1
bogus|example.com|1'

test_organization_entries_drop_only_the_five_rules_they_apply_to() {
    la_catalogue
    printf '%s\n' '[organization]' 'public-domain Example.COM # published' 'public-host www.example.org # site' 'public-email Hi@Example.net # contact' >"$SANDBOX/allow"
    la_check llm_allow_org_drop "$ORG_TABLE" "$SANDBOX/allow"
    la_check llm_allow_org_drop "$(printf 'net-internal-domain|example.com|1')"
}

# ^ invariant la_header FILE parses FILE and prints the rendered allow-descriptions header (OUT) and the byte count of what it printed on the last line
# shellcheck disable=SC2016 # the child bash expands its arguments, not this shell
la_header() {
    la_catalogue
    run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" bash -c "$LA_PRELUDE"'
        llm_allow_parse "$2" "$3" || exit
        llm_allow_descriptions_header >"$4"' _ "$SHARE" "$1" "$SANDBOX/rules.tsv" "$SANDBOX/header"
}

test_the_descriptions_header_lists_every_tilde_entry_in_file_order() {
    printf '%s\n' '[allow]' 'T1592 docs/** ~lab hostnames of the tutorial # r' 'T1592 docs/** plain.example.test # r' $'T1590.005 :paths ~new\tnames of  x  # r' >"$SANDBOX/allow"
    la_header "$SANDBOX/allow"
    assert_rc 0 "valid"
    assert_eq "$(<"$SANDBOX/header")" "$(printf '%s\n' 'allow-descriptions:' 'line 2: T1592 docs/** ~lab hostnames of the tutorial' 'line 4: T1590.005 :paths ~new?names of  x')" "one line per ~ entry"
    printf '%s\n' '[allow]' 'T1592 docs/** plain.example.test # r' '[skip]' 'a # r' >"$SANDBOX/allow"
    la_header "$SANDBOX/allow"
    assert_rc 0 "valid"
    assert_eq "$(wc -c <"$SANDBOX/header" | tr -d ' ')" 0 "no ~ entry, no header"
}

test_the_descriptions_header_is_bounded_to_16384_bytes() {
    # ^ invariant la_big TARGET writes 40 ~ entries (file lines 2 to 41) whose rendered header is exactly TARGET bytes; the last row takes the remainder
    la_big() {
        local fixed=20 i p d n rem
        for ((i = 2; i <= 41; i++)); do
            p="line $i: T1592 docs/** ~"
            fixed=$((fixed + ${#p} + 1))
        done
        n=$((($1 - fixed) / 40))
        rem=$((($1 - fixed) % 40))
        {
            printf '[allow]\n'
            for ((i = 2; i <= 41; i++)); do
                printf -v d '%*s' "$((n + (i == 41 ? rem : 0)))" ''
                printf 'T1592 docs/** ~%s # r\n' "${d// /d}"
            done
        } >"$SANDBOX/allow"
    }
    la_big 16384
    la_header "$SANDBOX/allow"
    assert_rc 0 "exactly 16384 bytes"
    assert_eq "$(wc -c <"$SANDBOX/header" | tr -d ' ')" 16384 "the header, newlines included, is exactly the bound"
    la_big 16385
    la_header "$SANDBOX/allow"
    assert_rc 1 "one byte more"
    assert_contains "$ERR" "git-secret-guard: .sensitive-info-allow: the allow-descriptions header would be 16385 bytes, above 16384" "names the file and both numbers"
}

# ^ invariant la_ends_blocked asserts the last line of ERR = hook prefix plus the closing sentence of the loader
la_ends_blocked() {
    local last="${ERR##*$'\n'}"
    case "$last" in
        "git-secret-guard: "*"; the LLM check did not run; commit blocked") ;;
        *) fail "the last line is not the closing sentence: [$last]" ;;
    esac
}

test_the_file_is_read_from_head_only() {
    new_repo loadhead || return 1
    la_catalogue
    la_load
    assert_rc 0 "no HEAD yet means no allow file"
    assert_empty "$OUT" "the tables are empty"
    assert_empty "$ERR" "and nothing is said"
    stage_file other.txt hello
    gitx commit -q --no-verify -m "base without the file"
    stage_file .sensitive-info-allow '[skip]' 'staged/** # staged, not committed'
    la_load
    assert_rc 0 "a file that is only staged is not at HEAD"
    assert_empty "$OUT" "so it allows nothing"
    gitx commit -q --no-verify -m "allow file"
    la_load
    assert_rc 0 "committed"
    assert_eq "$OUT" "K staged/**" "HEAD's content is loaded"
    printf '[skip]\nworktree/** # edited\n' >.sensitive-info-allow
    stage_file .sensitive-info-allow '[skip]' 'index/** # edited and staged'
    printf '[skip]\nworktree/** # edited again\n' >.sensitive-info-allow
    la_load
    assert_eq "$OUT" "K staged/**" "neither the index nor the work tree counts"
    rm -f -- .sensitive-info-allow
    la_load
    assert_eq "$OUT" "K staged/**" "a deleted work tree file changes nothing"
}

test_head_problems_block_with_the_closing_sentence() {
    local tree
    new_repo headlink || return 1
    la_catalogue
    stage_symlink '[skip]' .sensitive-info-allow || return 1
    gitx commit -q --no-verify -m "a link"
    la_load
    assert_rc 1 "a symlink at HEAD"
    assert_contains "$ERR" "git-secret-guard: .sensitive-info-allow at HEAD must be a regular file" "names the file and the rule"
    la_ends_blocked
    new_repo headdir || return 1
    stage_file .sensitive-info-allow/inner.txt hello
    gitx commit -q --no-verify -m "a directory"
    la_load
    assert_rc 1 "a directory at HEAD"
    assert_contains "$ERR" "git-secret-guard: .sensitive-info-allow at HEAD must be a regular file" "names the file and the rule"
    la_ends_blocked
    new_repo headbad || return 1
    stage_file .sensitive-info-allow '[allow]' 'bogus docs/** x # r' 'T1592 docs/** y'
    gitx commit -q --no-verify -m "a broken file"
    la_load
    assert_rc 1 "an invalid file at HEAD"
    la_lines_named 2 3
    la_ends_blocked
    assert_empty "$OUT" "nothing is loaded"
    rm -f -- "$SANDBOX/rules.tsv"
    la_load
    assert_rc 1 "a valid file but no catalogue"
    assert_contains "$ERR" "git-secret-guard: the rule catalogue is missing or empty" "says what is wrong"
    la_ends_blocked
    new_repo headtree || return 1
    la_catalogue
    stage_file .sensitive-info-allow '[skip]' 'a/** # r'
    gitx commit -q --no-verify -m "a good file"
    tree="$(gitx rev-parse 'HEAD^{tree}')"
    rm -f -- ".git/objects/${tree:0:2}/${tree:2}"
    la_load
    assert_rc 1 "an unreadable root tree is an error, not an absent file"
    assert_contains "$ERR" "git-secret-guard: cannot read .sensitive-info-allow at HEAD" "names the file"
    la_ends_blocked
}

test_a_star_entry_drops_a_finding_of_a_covered_rule_in_a_matching_file() {
    la_lookup_allow
    la_check llm_allow_drop_star "$STAR_TABLE" "$SANDBOX/allow"
}

test_rule_coverage_by_id_code_parent_code_and_shared_code() {
    la_catalogue
    printf '[skip]\na # r\n' >"$SANDBOX/allow"
    la_check llm_allow_rule_covers "$COVERS_TABLE" "$SANDBOX/allow"
}

# ^ invariant GLOB_TABLE columns = glob, path, kind, want => want 0 = match, 1 = no match, 2 = bad kind
GLOB_TABLE='docs/*.md|docs/a.md|file|0
docs/*.md|docs/x/a.md|file|1
docs/*.md|docs/.md|file|0
docs/*.md|docs/a.mdx|file|1
docs/**/a.md|docs/a.md|file|0
docs/**/a.md|docs/x/a.md|file|0
docs/**/a.md|docs/x/y/a.md|file|0
docs/**/a.md|docs/x/y/b.md|file|1
docs/**/a.md|other/docs/a.md|file|1
**/*.min.js|app.min.js|file|0
**/*.min.js|web/app.min.js|file|0
**/*.min.js|web/deep/er/app.min.js|file|0
**/*.min.js|app.min.jsx|file|1
**|a|file|0
**|a/b/c|file|0
**|x|paths|1
docs/**|docs|file|1
docs/**|docs/a|file|0
docs/**|docs/a/b/c|file|0
docs/**|docsx/a|file|1
docs/**|x/docs/a|file|1
**/configs/**|configs/a.yaml|file|0
**/configs/**|a/b/configs/c/d.yaml|file|0
**/configs/**|a/myconfigs/c.yaml|file|1
**/configs/**|svc/configs|file|1
**/configs/**|configs|file|1
**/overlays/*/**|overlays/prod/k.yaml|file|0
**/overlays/*/**|app/overlays/prod/sub/k.yaml|file|0
**/overlays/*/**|overlays/k.yaml|file|1
**/overlays/*/**|overlays/README.md|file|1
**/overlays/*/**|k8s/overlays/kustomization.yaml|file|1
**/overlays/*/**|overlays/prod|file|1
**/overlays/*/**|overlays|file|1
**/overlays/*/**|app/overlay/prod/k.yaml|file|1
a.txt|a.txt|file|0
a.txt|b/a.txt|file|1
a.txt|a.txt.bak|file|1
a.txt|aXtxt|file|1
*.txt|a.txt|file|0
*.txt|d/a.txt|file|1
*|a|file|0
*|a/b|file|1
a?c|abc|file|0
a?c|ac|file|1
a?c|a/c|file|1
a?c|abbc|file|1
?|x|file|0
?|/|file|1
a*b*c|aXbYc|file|0
a*b*c|abc|file|0
a*b*c|a/b/c|file|1
[a]|[a]|file|0
[a]|a|file|1
a[b|a[b|file|0
a\b|a\b|file|0
a\b|ab|file|1
a.b|aXb|file|1
a+b|a+b|file|0
a b|a b|file|0
a(b)|a(b)|file|0
{a,b}|a|file|1
{a,b}|{a,b}|file|0
Docs/a|docs/a|file|1
a/**/b/**/c|a/b/c|file|0
a/**/b/**/c|a/x/b/y/z/c|file|0
a/**/b/**/c|a/x/c|file|1
**/**|a/b|file|0
**/a/**|a|file|1
**/a/**|x/y/a/b|file|0
**/a/**|x/y/a|file|1
x/**/**/y|x/y|file|0
x/**/**/y|x/p/q/y|file|0
:paths|docs/<new>.md|paths|0
:paths|docs/<new>.md|file|1
:paths|:paths|file|1
**|docs/a.md|paths|1
*|name|paths|1
docs/*.md|docs/a.md|paths|1
**/*.min.js|a.min.js|paths|1
.sensitive-info-allow|.sensitive-info-allow|file|0
.sensitive-info-allow|d/.sensitive-info-allow|file|1
é.txt|é.txt|file|0
?.txt|é.txt|file|1
??.txt|é.txt|file|0
*.tfvars|x.tfvars|file|0
a|a|other|2'

test_the_glob_truth_table_holds_for_every_row() {
    la_check llm_glob_match "$GLOB_TABLE"
}

# ^ invariant VALID_TABLE columns = glob, paths allowed (0 or 1), want => want 0 = well formed, 1 = malformed
VALID_TABLE='docs/*.md|0|0
docs/**/a.md|0|0
**|0|0
**/*.min.js|0|0
a/**|0|0
[abc]|0|0
a\b|0|0
.hidden/x|0|0
a..b/c|0|0
..hidden|0|0
:paths|1|0
:paths|0|1
/abs|0|1
a//b|0|1
a/|0|1
/|0|1
.|0|1
a/./b|0|1
..|0|1
a/../b|0|1
../a|0|1
a**|0|1
**b|0|1
***|0|1
a/**b/c|0|1
a/b**|0|1
:paths/x|1|0
x/:paths|1|0
a'$'\t''b|0|1
a'$'\033''b|0|1'

# ^ invariant SETTINGS_TABLE columns = path, want => want 0 = built-in settings file, 1 = not
SETTINGS_TABLE='prod.tfvars|0
env/prod.tfvars|0
a/b/c/x.auto.tfvars|0
x.auto.tfvars|0
vars.tfvars.json|0
deep/dir/vars.tfvars.json|0
values.yaml|0
values-prod.yaml|0
charts/app/values-eu.yml|0
values.yml|0
global.yaml|0
helm/global.yaml|0
configs/app.yaml|0
svc/configs/app/x.json|0
overlays/prod/patch.yaml|0
k8s/overlays/prod/deep/patch.yaml|0
variables.tf|1
main.tf|1
locals.tf|1
modules/net/main.tf|1
src/values.py|1
myconfigs/x.yaml|1
overlay/prod/x.yaml|1
values.yaml.bak|1
global.yml|1
prod.tfvars.bak|1'

# ^ invariant SKIP_TABLE columns = path, want => want 0 = built-in skip, 1 = not
SKIP_TABLE='package-lock.json|0
web/package-lock.json|0
yarn.lock|0
a/b/yarn.lock|0
pnpm-lock.yaml|0
x/pnpm-lock.yaml|0
go.sum|0
cmd/go.sum|0
Cargo.lock|0
crates/x/Cargo.lock|0
poetry.lock|0
py/poetry.lock|0
Gemfile.lock|0
rb/Gemfile.lock|0
composer.lock|0
php/composer.lock|0
app.min.js|0
static/js/app.min.js|0
site.min.css|0
static/css/site.min.css|0
.sensitive-info-allow|0
d/.sensitive-info-allow|1
app.js|1
app.min.js.map|1
package.json|1
my-package-lock.json|1
notes.lock|1
go.mod|1'

test_the_glob_validity_table_holds_for_every_row() {
    la_check llm_glob_valid "$VALID_TABLE"
}

test_the_matcher_ignores_extglob_and_nocasematch_in_the_callers_shell() {
    local out
    out="$(env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" bash -c "$LA_PRELUDE"'
        shopt -s extglob nocasematch dotglob nullglob
        if llm_glob_match "Docs/a" "docs/a" file; then echo "case-insensitive match"; fi
        if llm_glob_match "a+(b)" "abb" file; then echo "extglob plus match"; fi
        if llm_glob_match "!(a)" "b" file; then echo "extglob negation match"; fi
        if shopt -q nocasematch; then echo "nocasematch restored"; fi
        shopt -u nocasematch
        if llm_glob_match "x" "x" file && ! shopt -q nocasematch; then echo "nocasematch stays off"; fi' _ "$SHARE")"
    assert_eq "$out" "$(printf 'nocasematch restored\nnocasematch stays off')" "no pattern matches more than it says, and the option is put back as it was"
}

test_the_built_in_lists_apply_at_the_root_and_at_any_depth() {
    la_check llm_allow_is_settings "$SETTINGS_TABLE"
    la_check llm_allow_builtin_skip "$SKIP_TABLE"
}

# ^ coupled la_catalogue with the TSV format of lib/scan/llm-rules.tsv only; header, rule id, code, name, scope; rows = what these tests need, not the C1 table
# ^ invariant rows cover a code shared by rules (CWE-540), a bare parent beside its sub-techniques (T1590), the five org rules and both scopes
la_catalogue() {
    local f="$SANDBOX/rules.tsv" t=$'\t'
    {
        printf 'rule id\tcode shown\tname shown\tscope\n'
        printf '%s\n' "net-internal-domain${t}T1590.002${t}DNS${t}settings-only" "net-ip-address${t}T1590.005${t}IP Addresses${t}settings-only" \
            "net-topology${t}T1590.004${t}Network Topology${t}settings-only" "cloud-identifier${t}T1590${t}Network Information${t}settings-only" \
            "internal-url${t}CWE-540${t}Source Code Information${t}settings-only" "host-name${t}T1592${t}Host Information${t}settings-only" \
            "host-config${t}T1592.002${t}Software${t}settings-only" "id-email-role${t}T1589.002${t}Email Addresses${t}settings-only" \
            "host-path${t}CWE-540${t}Source Code Information${t}never" "id-person-name${t}T1589.003${t}Employee Names${t}never" \
            "id-email-personal${t}T1589.002${t}Email Addresses${t}never" "org-roles${t}T1591.004${t}Identify Roles${t}never" "id-account-name${t}T1589${t}Identity Information${t}never" \
            "artifact-weakness-note${t}CWE-615${t}Source Code Comments${t}never" "conduct-unprofessional${t}conduct-unprofessional${t}Unprofessional content${t}never"
    } >"$f"
}

# ^ invariant la_parse LINE... writes the allow file, parses it, prints rows S, K, O kind value, A line|field|glob|kind|value
la_parse() {
    printf '%s\n' "$@" >"$SANDBOX/allow"
    la_catalogue
    la_parse_file "$SANDBOX/allow"
}

# ^ invariant la_dump FUNCTION ARG... runs FUNCTION in a fresh bash with the library loaded, prints rows S K O A, keeps its exit status
# shellcheck disable=SC2016 # the child bash expands its arguments, not this shell
la_dump() {
    run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" bash -c "$LA_PRELUDE"'
        shift
        "$@"; rc=$?
        for g in "${LLM_ALLOW_SETTINGS[@]}"; do printf "S %s\n" "$g"; done
        for g in "${LLM_ALLOW_SKIP[@]}"; do printf "K %s\n" "$g"; done
        for ((i = 0; i < ${#LLM_ALLOW_ORG_KIND[@]}; i++)); do printf "O %s %s\n" "${LLM_ALLOW_ORG_KIND[i]}" "${LLM_ALLOW_ORG_VALUE[i]}"; done
        for ((i = 0; i < ${#LLM_ALLOW_A_LINE[@]}; i++)); do printf "A %s|%s|%s|%s|%s\n" "${LLM_ALLOW_A_LINE[i]}" "${LLM_ALLOW_A_FIELD[i]}" "${LLM_ALLOW_A_GLOB[i]}" "${LLM_ALLOW_A_KIND[i]}" "${LLM_ALLOW_A_VALUE[i]}"; done
        exit "$rc"' _ "$SHARE" "$@"
}

la_parse_file() {
    la_dump llm_allow_parse "$1" "$SANDBOX/rules.tsv"
}

# ^ invariant la_load runs llm_allow_load in the current repository, work dir in the sandbox, fixture catalogue; prints rows like la_parse_file
la_load() {
    mkdir -p -- "$SANDBOX/work" || return 1
    la_dump llm_allow_load "$SANDBOX/work" "$SANDBOX/rules.tsv"
}

# ^ invariant la_lines_named N... asserts ERR names each of the given lines of the allow file with the hook prefix
la_lines_named() {
    local n
    for n in "$@"; do assert_contains "$ERR" "git-secret-guard: .sensitive-info-allow line $n:" "line $n named"; done
}

# ^ invariant la_bad FRAGMENT HEADER ENTRY parses the two lines and expects rc 1, an empty table dump and ERR naming line 2 with FRAGMENT
la_bad() {
    local fragment="$1"
    shift
    la_parse "$@"
    assert_rc 1 "refused: $fragment / $2"
    assert_eq "$OUT" "" "an invalid file leaves the tables empty: $fragment / $2"
    la_lines_named 2
    assert_contains "$ERR" "$fragment" "says why: $2"
}

test_every_invalid_entry_is_refused_with_its_line_number() {
    local reason='a reason is required'
    la_bad "$reason" '[allow]' 'T1592 docs/** x'
    la_bad "$reason" '[allow]' 'T1592 docs/** x #reason'
    la_bad "$reason" '[allow]' 'T1592 docs/** x #'
    la_bad "$reason" '[allow]' 'T1592 docs/** x #    '
    la_bad "$reason" '[allow]' $'T1592 docs/** x #\treason'
    la_bad "$reason" '[allow]' $'T1592 docs/** ~x #\treason'
    la_bad "$reason" '[settings]' 'docs/**'
    la_bad "$reason" '[organization]' 'public-domain example.com'
    la_bad 'unknown rule or code' '[allow]' 'bogus docs/** x # r'
    la_bad 'unknown rule or code' '[allow]' 'T1590.001 docs/** x # r'
    la_bad 'unknown rule or code' '[allow]' 'host-names docs/** x # r'
    la_bad 'three fields' '[allow]' 'T1592 docs/** # r'
    la_bad 'three fields' '[allow]' 'T1592 docs/** a b # r'
    la_bad 'one glob' '[settings]' 'a b # r'
    la_bad 'one glob' '[skip]' 'x y # r'
    la_bad 'a public-domain, public-host or public-email entry' '[organization]' 'public-thing x # r'
    la_bad 'a public-domain, public-host or public-email entry' '[organization]' 'public-domain # r'
    la_bad 'a public-domain, public-host or public-email entry' '[organization]' 'public-domain a b # r'
    la_bad 'empty field' '[allow]' 'T1592 docs/** "" # r'
    la_bad 'bad quoting' '[allow]' 'T1592 docs/** "abc # r'
    la_bad 'bad quoting' '[allow]' 'T1592 docs/** "a\x" # r'
    la_bad 'bad quoting' '[allow]' 'T1592 docs/** "a"b # r'
    la_bad 'bad quoting' '[allow]' 'T1592 docs/** "a\" # r'
    la_bad 'cannot be quoted' '[allow]' '"T1592" docs/** x # r'
    la_bad 'cannot be quoted' '[allow]' 'T1592 "docs/**" x # r'
    la_bad 'cannot be quoted' '[skip]' '"docs/**" # r'
    la_bad 'must be quoted' '[allow]' 'T1592 docs/** a#b # r'
    la_bad 'malformed glob' '[allow]' 'T1592 /abs x # r'
    la_bad 'malformed glob' '[allow]' 'T1592 a//b x # r'
    la_bad 'malformed glob' '[allow]' 'T1592 a** x # r'
    la_bad 'malformed glob' '[allow]' 'T1592 a/../b x # r'
    la_bad 'malformed glob' '[settings]' ':paths # r'
    la_bad 'malformed glob' '[skip]' ':paths # r'
    la_bad 'malformed glob' '[skip]' 'a/ # r'
    la_bad 'description is empty' '[allow]' 'T1592 docs/** ~ # r'
    la_bad 'description is empty' '[allow]' 'T1592 docs/** ~    # r'
    la_bad 'control character' '[allow]' $'T1592 docs/** a\033b # r'
    la_bad 'control character' '[allow]' $'T1592 docs/** a\vb # r'
    la_bad 'control character' '[settings]' $'a\177b # r'
}

test_every_bad_line_is_reported_not_only_the_first() {
    la_parse '[allow]' 'T1592 docs/** x' 'T1592 docs/** ok # fine' 'bogus docs/** x # r' '' 'T1592 docs/** "a # r' $'T1592 docs/** x\033 # r'
    assert_rc 1 "invalid"
    la_lines_named 2 4 6 7
    assert_not_contains "$ERR" "line 3:" "the valid line is not named"
    assert_not_contains "$ERR" $'\033' "a control character is never echoed"
}

test_section_headers_stand_alone_and_unknown_or_missing_ones_are_refused() {
    la_parse 'T1592 docs/** x # r' '[allow]' 'T1592 docs/** x # r'
    assert_rc 1 "an entry before the first header"
    assert_contains "$ERR" ".sensitive-info-allow line 1: an entry before the first section header" "line 1 named"
    assert_not_contains "$ERR" "line 3:" "the entry under a good header is fine"
    la_parse '[Skip]' 'a/** # r' '[skip] # why' 'b/** # r' '[ skip ]' '[]' '[allow] x'
    assert_rc 1 "unknown or decorated headers"
    la_lines_named 1 3 6 7
    assert_not_contains "$ERR" "line 2:" "no follow-up error under an unknown header"
    assert_not_contains "$ERR" "line 4:" "no follow-up error under a header that was refused"
    la_bad 'one glob' '[skip]' '[ skip ] # r'
}

test_crlf_tabs_comments_and_repeated_sections_merge() {
    la_parse $'[skip]\r' $'a/** # r1\r' $'\r' $'   # indented comment\r' $'[settings]\t\r' $'s/**\t# r2\r' '[skip]' $'b/**\t\t# r3' '[settings]' $'  t/*.yaml   # r4  ' \
        $'[allow]' $'T1592\tdocs/**\tx.example.test\t# r5\r' $'[allow]' $'T1590 :paths * # r6'
    assert_rc 0 "valid"
    assert_eq "$OUT" "$(printf '%s\n' 'S s/**' 'S t/*.yaml' 'K a/**' 'K b/**' 'A 12|T1592|docs/**|lit|x.example.test' 'A 14|T1590|:paths|star|*')" "CRLF and tabs work, repeated sections merge in file order"
}

test_the_file_is_bounded_to_1000_lines_and_a_nul_byte_blocks() {
    local i long
    long="$(printf 'x%.0s' {1..300})"
    la_catalogue
    { printf '[skip]\n'; for ((i = 2; i <= 1000; i++)); do printf 'd%s/%s/** # r\n' "$i" "$long"; done; } >"$SANDBOX/allow"
    la_parse_file "$SANDBOX/allow"
    assert_rc 0 "exactly 1000 long lines are fine"
    assert_eq "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" 999 "all of them are loaded"
    printf '# one more\n' >>"$SANDBOX/allow"
    la_parse_file "$SANDBOX/allow"
    assert_rc 1 "1001 lines"
    assert_contains "$ERR" "git-secret-guard: .sensitive-info-allow has more than 1000 lines" "names the file and the bound"
    assert_not_contains "$ERR" "the LLM check did not run" "the parser leaves the closing sentence to the loader"
    assert_empty "$OUT" "nothing is loaded"
    printf '[skip]\na/** # r\0\nb/** # r\n' >"$SANDBOX/allow"
    la_parse_file "$SANDBOX/allow"
    assert_rc 1 "a NUL byte"
    assert_contains "$ERR" "git-secret-guard: .sensitive-info-allow holds a NUL byte" "names the file"
    mkdir -p -- "$SANDBOX/a-directory"
    la_parse_file "$SANDBOX/a-directory"
    assert_rc 1 "a path that cannot be read as a file"
    assert_eq "$ERR" "git-secret-guard: cannot read .sensitive-info-allow" "names the file and nothing else"
}

test_a_missing_or_malformed_rule_catalogue_blocks() {
    printf '[skip]\na/** # r\n' >"$SANDBOX/allow"
    rm -f -- "$SANDBOX/rules.tsv"
    la_parse_file "$SANDBOX/allow"
    assert_rc 1 "no catalogue"
    assert_eq "$ERR" "git-secret-guard: the rule catalogue is missing or empty" "says what is wrong"
    printf 'rule id\tcode shown\n' >"$SANDBOX/rules.tsv"
    la_parse_file "$SANDBOX/allow"
    assert_rc 1 "a header only"
    printf 'rule id\tcode shown\nnet-ip-address\n' >"$SANDBOX/rules.tsv"
    la_parse_file "$SANDBOX/allow"
    assert_rc 1 "a row without a code column"
    assert_eq "$ERR" "git-secret-guard: the rule catalogue is malformed" "says what is wrong"
}

test_every_section_and_value_form_is_parsed_into_the_tables() {
    la_parse '# a comment' '' '[settings]' 'deploy/*.yaml   # per-environment values' $'  \t[skip]  ' $'vendor/**\t# third party' \
        '[organization]' 'public-domain  example.com  # published' 'public-host www.example.com # site' 'public-email  hi@example.com # contact' \
        '[allow]' 'T1592  docs/**  lab.example.test  # tutorial host' 'host-name :paths "two words" # quoted' 'net-ip-address a/b.md * # wildcard' \
        'T1590 docs/** ~lab hostnames of the tutorial  # why' 'internal-url  x/**  "say \"hi\" \\ # now"  # escapes'
    assert_rc 0 "valid file"
    assert_eq "$OUT" "$(printf '%s\n' 'S deploy/*.yaml' 'K vendor/**' 'O public-domain example.com' 'O public-host www.example.com' 'O public-email hi@example.com' \
        'A 12|T1592|docs/**|lit|lab.example.test' 'A 13|host-name|:paths|lit|two words' 'A 14|net-ip-address|a/b.md|star|*' \
        'A 15|T1590|docs/**|desc|lab hostnames of the tutorial' 'A 16|internal-url|x/**|lit|say "hi" \ # now')" "every entry lands in its table with its own line number"
    assert_empty "$ERR" "a valid file prints nothing"
}

test_the_compiled_glob_and_split_path_caches_never_leak_between_calls() {
    local out
    # shellcheck disable=SC2016 # the child bash expands $1 and $2 of m()
    out="$(env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" bash -c "$LA_PRELUDE"'
        m() { if llm_glob_match "$1" "$2" file; then printf y; else printf n; fi; }
        for round in 1 2; do
            m "a/*" "a/b"; m "a/*" "x/b"; m "a/*" "a/b"; m "a/*" "a/b/c"; m "**/c" "a/b/c"; m "**/c" "c"; m "**/c" "a/b/d"
            m "a/**/c" "a/c"; m "a/**/c" "b/c"; m "a/**/c" "a/x/y/c"; m "**" ""; m "a/b" "a"
        done' _ "$SHARE")"
    assert_eq "$out" "ynynyynynyynynynyynynyyn" "a warm cache answers like a cold call, whatever came before"
}

test_a_later_load_with_no_file_or_a_failure_forgets_the_catalogue() {
    local out
    new_repo reload || return 1
    la_catalogue
    printf '%s\n' '[skip]' 'a/** # r' >"$SANDBOX/good"
    printf '%s\n' '[skip]' 'a/** x' >"$SANDBOX/bad"
    mkdir -p -- "$SANDBOX/work" || return 1
    # shellcheck disable=SC2016 # the child bash expands its arguments, not this shell
    out="$(env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" bash -c "$LA_PRELUDE"'
        c() { if llm_allow_rule_covers T1592 host-name; then echo covers; else echo forgotten; fi; }
        llm_allow_parse "$2" "$3"; c
        llm_allow_load "$5" "$3"; echo "load rc=$?"; c
        llm_allow_parse "$2" "$3"; c
        llm_allow_parse "$4" "$3" 2>/dev/null; echo "parse rc=$?"; c' _ "$SHARE" "$SANDBOX/good" "$SANDBOX/rules.tsv" "$SANDBOX/bad" "$SANDBOX/work")"
    assert_eq "$out" "$(printf '%s\n' covers 'load rc=0' forgotten covers 'parse rc=1' forgotten)" "an empty or failed load leaves no catalogue behind"
}

test_a_nocasematch_caller_changes_no_grammar_token() {
    local out
    la_catalogue
    printf '%s\n' '[Settings]' 'docs/** # r' >"$SANDBOX/bad-section"
    printf '%s\n' '[organization]' 'Public-Domain example.com # r' >"$SANDBOX/bad-kind"
    printf '%s\n' '[organization]' 'public-domain example.com # r' >"$SANDBOX/good"
    # shellcheck disable=SC2016 # the child bash expands its arguments, not this shell
    out="$(env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" bash -c "$LA_PRELUDE"'
        shopt -s nocasematch
        for f in "$2" "$3" "$4"; do llm_allow_parse "$f" "$5" 2>/dev/null; echo "parse rc=$?"; done
        if llm_allow_org_drop host-name www.example.com; then echo drop; else echo keep; fi
        if llm_allow_org_drop HOST-NAME www.example.com; then echo drop; else echo keep; fi
        if llm_allow_is_settings x/A.TFVARS; then echo settings; else echo plain; fi
        shopt -q nocasematch && echo still-on' _ "$SHARE" "$SANDBOX/bad-section" "$SANDBOX/bad-kind" "$SANDBOX/good" "$SANDBOX/rules.tsv")"
    assert_eq "$out" "$(printf '%s\n' 'parse rc=1' 'parse rc=1' 'parse rc=0' drop keep plain still-on)" "grammar tokens and lookups are exact, the caller's option stays on"
}

test_org_folding_is_the_same_under_a_turkish_locale() {
    local out loc
    loc="$(locale -a 2>/dev/null | grep -iE '^tr_TR\.utf-?8$' | head -n 1)"
    if [ -z "$loc" ]; then
        loc=C
        printf 'note: no tr_TR UTF-8 locale installed, the fold is checked under C\n' >&2
    else
        printf 'note: the fold is checked under %s\n' "$loc" >&2
    fi
    la_catalogue
    printf '%s\n' '[organization]' 'public-host info.example.org # site' >"$SANDBOX/allow"
    # shellcheck disable=SC2016 # the child bash expands its arguments, not this shell
    out="$(env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" LC_ALL="$loc" LANG="$loc" bash -c "$LA_PRELUDE"'
        llm_allow_parse "$2" "$3" || exit
        for v in INFO.EXAMPLE.ORG info.example.org Info.Example.Org; do
            if llm_allow_org_drop host-name "$v"; then echo drop; else echo keep; fi
        done' _ "$SHARE" "$SANDBOX/allow" "$SANDBOX/rules.tsv")"
    assert_eq "$out" "$(printf '%s\n' drop drop drop)" "ASCII text folds the same under $loc as under C"
}

test_a_hash_followed_by_a_tab_stays_inside_a_description() {
    la_parse '[allow]' $'T1590 docs/** ~lab #\tnames # why'
    assert_rc 0 "valid"
    assert_eq "$OUT" "$(printf 'A 2|T1590|docs/**|desc|lab #\tnames')" "only whitespace, hash, space opens the reason"
}

run_file_tests
