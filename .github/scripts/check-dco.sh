#!/usr/bin/env bash
# ^ invariant exit 0 all signed, 1 unsigned commits, 2 usage or git error; sign-off must equal the author, merge commits skipped
# ^ invariant Dependabot's own commits pass unsigned only when DCO_PR_AUTHOR = dependabot[bot] (#223)
set -u
set -o pipefail

# ^ why a bound, not an unbounded walk; a range longer than this is refused, never truncated into a pass
max_commits="${DCO_MAX_COMMITS:-1000}"
# ^ security DCO_PR_AUTHOR = the event's pull request author (CI); a commit author alone never skips, anyone can set it (#223)
pr_author="${DCO_PR_AUTHOR:-}"
# ^ external Dependabot cannot sign off as its author (support@github.com != its noreply author email); login and email of GitHub's bot
bot_login='dependabot[bot]'
bot_email='49699333+dependabot[bot]@users.noreply.github.com'

die() {
    printf 'check-dco: %s\n' "$*" >&2
    exit 2
}

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

[ "$#" -eq 2 ] || die "usage: check-dco.sh BASE HEAD"
# ^ why no leading zero, not a numeric test alone; bash arithmetic reads 08 as a bad octal number
bound_ok=1
case "$max_commits" in '' | 0* | *[!0-9]*) bound_ok=0 ;; esac
[ "$bound_ok" -eq 1 ] || die "DCO_MAX_COMMITS must be a whole number from 1 (no leading zero), got [$max_commits]"

base="$1"
head="$2"
git rev-parse --verify --quiet "$base^{commit}" >/dev/null || die "unknown base revision [$base]"
git rev-parse --verify --quiet "$head^{commit}" >/dev/null || die "unknown head revision [$head]"

commits="$(git rev-list --no-merges --reverse --max-count=$((max_commits + 1)) "$base..$head")" || die "git rev-list failed for $base..$head"

total=0
bots=0
bad=0
offenders=""
while IFS= read -r sha; do
    [ -n "$sha" ] || continue
    total=$((total + 1))
    if [ "$total" -gt "$max_commits" ]; then
        die "more than $max_commits commits in $base..$head; raise DCO_MAX_COMMITS to check them all"
    fi
    name="$(git log -1 --format=%an "$sha")" || die "cannot read the author of $sha"
    email="$(git log -1 --format=%ae "$sha")" || die "cannot read the author of $sha"
    subject="$(git log -1 --format=%s "$sha")" || die "cannot read the subject of $sha"
    short="$(git rev-parse --short "$sha")" || die "cannot shorten $sha"
    signoffs="$(git log -1 --format='%(trailers:key=Signed-off-by,valueonly,unfold)' "$sha")" || die "cannot read the trailers of $sha"
    want_email="$(lower "$email")"
    if [ "$pr_author" = "$bot_login" ] && [ "$name" = "$bot_login" ] && [ "$want_email" = "$bot_email" ]; then
        bots=$((bots + 1))
        continue
    fi
    found=0
    while IFS= read -r line; do
        # ^ why name exact and email lower-cased, not both exact; mail addresses ignore case in practice, a name is spelled as written
        rest="${line##* <}"
        [ "$rest" != "$line" ] || continue
        [ "${rest%>}>" = "$rest" ] || continue
        if [ "${line%" <"*}" = "$name" ] && [ "$(lower "${rest%>}")" = "$want_email" ]; then
            found=1
            break
        fi
    done <<<"$signoffs"
    if [ "$found" -eq 0 ]; then
        bad=$((bad + 1))
        offenders+="  $short $subject  (author: $name <$email>)"$'\n'
    fi
done <<<"$commits"

if [ "$bad" -gt 0 ]; then
    printf 'check-dco: %d of %d commits lack a Signed-off-by line matching the author:\n%s' "$bad" "$total" "$offenders" >&2
    printf 'Fix the last commit: git commit --amend -s --no-edit\nFix a whole branch:  git rebase --signoff origin/main   (then push with --force-with-lease)\nSee CONTRIBUTING.md and DCO.txt.\n' >&2
    exit 1
fi
noun=commits
if [ "$total" -eq 1 ]; then noun=commit; fi
by_bot=""
if [ "$bots" -gt 0 ]; then by_bot=", $bots by Dependabot in its own pull request"; fi
printf 'check-dco: %d %s checked, all signed off by their author%s\n' "$total" "$noun" "$by_bot"
