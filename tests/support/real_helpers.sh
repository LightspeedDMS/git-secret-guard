# shellcheck shell=bash
# ^ invariant shared by the *_real.sh files of tests/scan (exemption area) and tests/audit; sourced after tests/support/lib.sh
# ^ external trufflehog runs --no-verification => a fake credential is a "match"; see docs/scan.md#limits

need_real_tools() {
    [ -x "$REAL_TRUFFLEHOG" ] || skip_test "trufflehog not found at $REAL_TRUFFLEHOG"
    [ -x "$REAL_BETTERLEAKS" ] || skip_test "betterleaks not found at $REAL_BETTERLEAKS"
    use_real_tools
}
token_line() { printf 'token = "%s"%s' "$(fake_github_token)" "${1:+ $1}"; }
# ^ external fake_github_token => trufflehog "Github (match)" and betterleaks "github-pat (match)"; no other fake kind is seen by both
reported_by_trufflehog() { [[ "$ERR" =~ trufflehog\ +Github\ \(match\) ]]; }
reported_by_betterleaks() { [[ "$ERR" =~ betterleaks\ +github-pat\ \(match\) ]]; }
