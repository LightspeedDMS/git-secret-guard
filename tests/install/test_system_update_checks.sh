#!/usr/bin/env bash
# shellcheck disable=SC2016 # the bodies are expanded by the child bash of sys_lib_bash
# ^ invariant #188 trusted core without an install = the D9 checkout check, the isolated git, the update child's let-in, the trust terms
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/system.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/system.sh"
# shellcheck source=tests/support/release_key.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/release_key.sh"

# ^ invariant the sources each body adds to sys_lib_bash's; the tools are the suite's, a run of the updater gets the judged ones
UC_LIBS='source "$p/lib/install/tools.sh" && source "$p/lib/autoupdate/autoupdate.sh" && source "$p/lib/autoupdate/sysupdate_checkout.sh" &&
    source "$p/lib/install/install_system_update.sh" || exit 9
    set -u
    SYS_EXEC_ENV="$(type -P env)" INSTALL_TIMEOUT_BIN="$(type -P timeout)" TIMEOUT_BIN="$(type -P timeout)" SETSID_BIN="$(type -P setsid)"
    SYS_LOCK_READLINK="$(type -P readlink)"
'
UC_CACHE="" UC_URL=""

# ^ invariant uc_fixture builds once per file a bare origin and a checkout made by the isolated git with the allowlisted config (the enrolment's keys)
uc_fixture() {
    UC_CACHE="$SANDBOX/uc-cache"
    UC_URL="$(lc_file_url "$UC_CACHE/origin.git")"
    if [ -f "$UC_CACHE/done" ]; then return 0; fi
    rm -rf -- "$UC_CACHE" && mkdir -p -- "$UC_CACHE/src/bin" || return 1
    printf '#!/bin/sh\nexit 0\n' >"$UC_CACHE/src/bin/git-secret-guard" && chmod 755 "$UC_CACHE/src/bin/git-secret-guard" || return 1
    printf '1.0.0\n' >"$UC_CACHE/src/VERSION" || return 1
    gitx init -q -b main "$UC_CACHE/src" && gitx -C "$UC_CACHE/src" add -A && gitx -C "$UC_CACHE/src" commit -q --no-verify -m one || return 1
    gitx clone -q --bare "$UC_CACHE/src" "$UC_CACHE/origin.git" && gitx -C "$UC_CACHE/src" remote add origin "$UC_CACHE/origin.git" || return 1
    sys_lib_bash "$UC_LIBS"'co="$1" url="$2"
        mkdir -- "$co" && sys_checkout_git "$co" && "${AU_GIT[@]}" init -q -b main && "${AU_GIT[@]}" config remote.origin.url "$url" &&
            "${AU_GIT[@]}" config remote.origin.fetch +refs/heads/main:refs/remotes/origin/main && "${AU_GIT[@]}" config branch.main.remote origin &&
            "${AU_GIT[@]}" config branch.main.merge refs/heads/main && "${AU_GIT[@]}" fetch -q origin &&
            "${AU_GIT[@]}" checkout -q --no-track -B main refs/remotes/origin/main' "$UC_CACHE/checkout" "$UC_URL"
    assert_rc 0 "setup: the isolated git makes the checkout" || return 1
    : >"$UC_CACHE/done"
}

# ^ invariant uc_copy NAME copies the fixture checkout to SYS_OPT/NAME (a new folder => a new identity); prints the copy
uc_copy() { cp -a -- "$UC_CACHE/checkout" "$SYS_OPT/$1" && printf '%s' "$SYS_OPT/$1"; }

# ^ invariant one row = what is done in a fresh copy of the checkout, the words the refusal names ("" = the check passes)
# ^ coupled uc_fixture; the allowlisted config has 11 lines => a section appended starts at line 12, a key git adds to [core] is line 6
test_the_checkout_check_refuses_each_untrusted_shape_and_passes_a_clean_checkout() {
    local i act want co
    local -a dirs=() wants=() got=()
    local -a rows=(
        "|"
        "printf '[include]\n\tpath = /dev/null\n' >>.git/config|.git/config line 12 is outside the allowlist"
        "printf '[includeIf \"gitdir:/\"]\n\tpath = /dev/null\n' >>.git/config|.git/config line 12 is outside the allowlist"
        "\"\$GIT\" config --file .git/config core.hooksPath /dev/null|.git/config line 6 is outside the allowlist"
        "\"\$GIT\" config --file .git/config core.fsmonitor true|.git/config line 6 is outside the allowlist"
        "\"\$GIT\" config --file .git/config remote.origin.url https://example.invalid/x.git|.git/config line 7 is outside the allowlist"
        "\"\$GIT\" config --file .git/config remote.origin.pushurl https://example.invalid/x.git|.git/config line 9 is outside the allowlist"
        "mkdir -p .git/objects/info && echo /tmp >.git/objects/info/alternates|.git/objects/info/alternates exists"
        "echo .. >.git/commondir|.git/commondir exists"
        "mkdir -p .git/worktrees/w|.git/worktrees exists"
        "rm -rf .git && echo 'gitdir: /tmp' >.git|.git is not a directory"
        "chmod g+w VERSION|VERSION is writable by group or other"
        "chmod g+w .git/objects/pack/*.pack|an entry below CO/.git/objects is not owned by root"
        "ln -s ../../HEAD .git/refs/heads/link|.git/refs/heads/link is a link"
        ": >.git/shallow|.git/shallow exists"
        "IDENTITY|CO was replaced since the enrolment"
    )
    sys_begin && uc_fixture || return 1
    mkdir -p -- "$SYS_OPT" || return 1
    for i in "${!rows[@]}"; do
        act="${rows[$i]%%|*}"
        co="$(uc_copy "$i")" || return 1
        if [ -n "$act" ] && [ "$act" != IDENTITY ]; then
            (cd -- "$co" && env -i PATH="$TEST_BASE_PATH" GIT="$GIT" bash -c "$act") || return 1
        fi
        dirs+=("$co") wants+=("${rows[$i]#*|}")
    done
    sys_lib_bash "$UC_LIBS"'url="$1" && shift
        for co in "$@"; do
            sys_target_identity "$co" || REPLY=""
            id="$REPLY"
            if [ "${co##*/}" = 15 ]; then id=0:0; fi
            REPLY="" rc=0
            sys_checkout_trusted "$co" "$url" "$id" || rc=$?
            printf "%s\n" "$rc:$REPLY"
        done' "$UC_URL" "${dirs[@]}"
    assert_rc 0 "every row runs"
    mapfile -t got <<<"$OUT"
    for i in "${!rows[@]}"; do
        want="${wants[$i]//CO/${dirs[$i]}}"
        if [ -z "$want" ]; then
            assert_eq "${got[$i]:-}" "0:" "row $i [${rows[$i]%%|*}] passes"
        else
            assert_contains "${got[$i]:-}" "1:" "row $i [${rows[$i]%%|*}] is refused"
            assert_contains "${got[$i]:-}" "$want" "row $i names why"
        fi
    done
    assert_not_contains "$OUT" "example.invalid" "a config value is never printed"
}

# ^ invariant the let-in child is a fresh bash started by the lock holder => the holder is its parent, as timeout's child is the updater's grandchild
UC_CHILD='p="$1" && for l in core/common core/state install/tools autoupdate/autoupdate install/install_system_paths install/install_system_lock \
    install/install_system_gen install/install_system_update; do source "$p/lib/$l.sh" || exit 9; done
    set -u
    sys_paths_init || exit 9
    SYS_LOCK_READLINK="${UC_RL:-$(type -P readlink)}" GSG_ROOT="$2"
    if sys_update_letin; then
        printf "in %s %s [%s] %s %s\n" "$SYS_UPDATE_CHILD" "$GSG_UPDATE_SIGNED_TAG" "$ST_VERSION" "$SYS_LOCK_ID" "$("$SYS_LOCK_READLINK" -- "$SYS_LOCK")"
    else
        printf "out %s\n" "$SYS_UPDATE_CHILD"
    fi'

# ^ security only a live ancestor holding the lock with an update-auth naming the same lock, this export, its digest and its version lets a child in
test_only_the_child_of_the_lock_holder_with_a_matching_authorization_is_let_in() {
    local me v re line n
    sys_begin || return 1
    v="$(<"$SYS_SRC/VERSION")" || return 1
    sys_lib_bash "$UC_LIBS"'child="$1" src="$(cd -P -- "$2" && pwd -P)" tag="v$3" c=0123456789abcdef0123456789abcdef01234567
        mkdir -p -- "$SYS_VAR" && chmod 700 -- "$SYS_VAR" || exit 8
        sys_update_digest "$src" || exit 8
        dg="$REPLY"
        sys_proc_identity "$$" && me="$REPLY" && sys_proc_identity 1 && init="$REPLY" || exit 8
        auth() { sys_record_write "$SYS_VAR/update-auth" "$SYS_UPDATE_AUTH_MAGIC" "lock=$1" "tag=$2" "commit=$c" "export=$3" "digest=$4" || exit 8; }
        row() { printf "%s: " "$1"; "$BASH" -c "$child" _ "$p" "$src"; }
        left() { local n=0 a; for a in "$SYS_LOCK".handover.*; do if [ -L "$a" ]; then n=$((n + 1)); fi; done
            printf "  lock=%s asides=%s\n" "$([ "$("$SYS_LOCK_READLINK" -- "$SYS_LOCK")" = "$1" ] && echo third || echo other)" "$n"; }
        relock() { rm -f -- "$SYS_LOCK" && ln -sT -- "$1" "$SYS_LOCK" || exit 8; }
        # ^ why a readlink stand-in, not a race; on call N it points the lock at a third holder => the handover step after it is hit exactly
        printf "#!%s\nn=0; [ -f \"\$UC_RL_N\" ] && n=\"\$(<\"\$UC_RL_N\")\"; n=\$((n + 1)); echo \"\$n\" >\"\$UC_RL_N\"\n%s\n%s\n" "$BASH" \
            "out=\"\$(\"$SYS_LOCK_READLINK\" \"\$@\")\" || exit 1; l=\"\${!#}\"" \
            "if [ \"\$n\" = \"\$UC_RL_AT\" ]; then ln -sfT -- \"\$UC_RL_THIRD\" \"\${l%.handover.*}\" || exit 1; fi; printf \"%s\\n\" \"\$out\"" \
            >"$SYS_VAR/../uc-rl" && chmod 755 -- "$SYS_VAR/../uc-rl" || exit 8
        swap() { rm -f -- "$SYS_VAR/../uc-rl.n"; printf "%s: " "$1"
            UC_RL="$SYS_VAR/../uc-rl" UC_RL_N="$SYS_VAR/../uc-rl.n" UC_RL_AT="$2" UC_RL_THIRD="$init" "$BASH" -c "$child" _ "$p" "$src"; left "$init"; }
        row "no lock"
        ln -sT -- "$init" "$SYS_LOCK" && auth "$init" "$tag" "$src" "$dg" && row "a lock of a non-ancestor"
        relock "$me"
        auth 4194303:1 "$tag" "$src" "$dg" && row "a stale authorization"
        auth "$me" "$tag" "$SYS_VAR" "$dg" && row "another export"
        auth "$me" "$tag" "$src" 0000000000000000000000000000000000000000000000000000000000000000 && row "a digest mismatch"
        auth "$me" v0.0.1 "$src" "$dg" && row "a version mismatch"
        relock "${me%%:*}:1" && auth "${me%%:*}:1" "$tag" "$src" "$dg" && row "a reused pid (right pid, other start time)"
        relock "$me" && auth "$me" "$tag" "$src" "$dg" && swap "a lock replaced before the move aside" 1
        relock "$me" && swap "a lock taken by a third command after the move aside" 2
        relock "$me" && printf "through timeout: " && "$TIMEOUT_BIN" 30 "$BASH" -c "$child" _ "$p" "$src"
        relock "$me" && row "a valid authorization"
        ln -sT -- "$me" "$SYS_LOCK.handover.4194303" && ln -sT -- "$me" "$SYS_LOCK.handover.$$" || exit 8
        sys_stage_prune >/dev/null || exit 8
        printf "prune dead=%s live=%s\n" "$([ -L "$SYS_LOCK.handover.4194303" ] && echo kept || echo gone)" \
            "$([ -L "$SYS_LOCK.handover.$$" ] && echo kept || echo gone)"
        printf "holder %s\n" "$me"' "$UC_CHILD" "$SYS_SRC" "$v"
    assert_rc 0 "every row runs"
    me="${OUT##*holder }"
    assert_eq "$(sed -n '1,7p' <<<"$OUT")" "no lock: out 0
a lock of a non-ancestor: out 0
a stale authorization: out 0
another export: out 0
a digest mismatch: out 0
a version mismatch: out 0
a reused pid (right pid, other start time): out 0" "every mismatch takes the normal path; a pid with another start time is no ancestor (F1)"
    assert_eq "$(sed -n '8,11p' <<<"$OUT")" "a lock replaced before the move aside: out 0
  lock=third asides=0
a lock taken by a third command after the move aside: out 0
  lock=third asides=0" "the handover never overwrites a third command's lock and leaves no aside (F4)"
    re="^(through timeout|a valid authorization): in 1 v${v//./[.]} \\[\\] ([0-9]+:[0-9]+) ([0-9]+:[0-9]+)\$"
    for n in 12 13; do
        line="$(sed -n "${n}p" <<<"$OUT")"
        [[ $line =~ $re ]] || fail "line $n is let in with the tag and no ST_VERSION (F2: line 12 through timeout): [$line]" || return 1
        assert_eq "${BASH_REMATCH[3]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}: the lock now names the child, which holds it as its own"
        assert_not_contains "${BASH_REMATCH[2]}" "$me" "${BASH_REMATCH[1]}: the lock no longer names the parent"
    done
    assert_contains "$OUT" "prune dead=gone live=kept" "sys_stage_prune removes a dead child's handover aside only (F5)"
}

# ^ security Q5 A; a per-user install has no clean start => SYS_UPDATE_CHILD from the environment must never mark an update child
test_sys_update_child_from_the_environment_grants_no_key_replace_and_no_update_verdict() {
    local dir="$SANDBOX/uc-q5"
    mkdir -p -- "$dir" && printf '1.10.0\n' >"$dir/VERSION" || return 1
    run_cap env -i PATH="$TEST_BASE_PATH" SYS_UPDATE_CHILD=1 bash -c 'set -u
        for l in core/common gitup/gitup install/tools install/install_path install/install_release_key install/install_release_record \
            install/install_system_update; do source "$1/lib/$l.sh" || exit 99; done
        GSG_ROOT="$2" GSG_STATE_DIR="$2" AU_LET_IN=0 IRK_LINES=(tree) IRK_REC_LINES=(recorded) IRK_REC_OK=0 IRK_TAG="" IRK_WHY=why
        IRK_FPRS=() IRK_REC_FPRS=(SHA256:rec) ST_VERSION="" GSG_UPDATE_SIGNED_TAG=v1.10.0
        show() { install_release_key_action && install_release_record_write && mapfile -t r <"$2/release" && printf "%s %s %s\n" "$IRK_ACTION" "${r[2]}" "${r[3]}"; }
        show "$@" && SYS_UPDATE_CHILD=1 && show "$@"' _ "$GSG_PROJECT" "$dir" </dev/null
    assert_rc 0 "both rows run"
    assert_eq "$OUT" "keep verdict=not-verified by=install
replace verdict=verified by=update" "the inherited value is reset at load; only the let-in's assignment counts"
    # ^ invariant review F5, D1; only the system update child with this version's checked tag says the update's verdict; per-user output is unchanged
    run_cap env -i PATH="$TEST_BASE_PATH" SYS_UPDATE_CHILD=1 bash -c 'set -u
        for l in core/common gitup/gitup install/tools install/install_path install/install_release_key install/install_release_record \
            install/install_system_update; do source "$1/lib/$l.sh" || exit 99; done
        GSG_ROOT="$2" GSG_STATE_DIR="$2" GSG_RELEASE_KEY_RECORD="$2/allowed_signers" IRK_ACTION=replace IRK_FPRS=(SHA256:k) IRK_REC_FPRS=(SHA256:k) IRK_TAG="" IRK_WHY="no .git" ST_VERSION=""
        for row in "env 0 0 v1.10.0" "system 1 0 v1.10.0" "per-user 0 1 v1.10.0" "other-tag 1 0 v1.9.0"; do
            read -r name SYS_UPDATE_CHILD AU_LET_IN GSG_UPDATE_SIGNED_TAG <<<"$row"
            printf "%s|%s\n" "$name" "$(install_release_key_report 2>&1 | sed -n 2p)"
        done' _ "$GSG_PROJECT" "$dir" </dev/null
    assert_rc 0 "the report rows run"
    assert_eq "$OUT" "env|git-secret-guard: not a verified release (no .git); auto-update checks every release against the recorded key
system|git-secret-guard: tag v1.10.0 was checked by update against the recorded key, a verified release
per-user|git-secret-guard: not a verified release (no .git); auto-update checks every release against the recorded key
other-tag|git-secret-guard: not a verified release (no .git); auto-update checks every release against the recorded key" \
        "only the system update child with this version's checked tag says verified"
}

# ^ security design §3.7; a job file is ours only with our marker and the recorded hash or exactly the text install writes; anything else refuses
# ^ invariant review F2, F3; a link to our exact text, a drop-in elsewhere and a fragment elsewhere each refuse; test:mutants M2b M3 M6
test_a_job_file_is_ours_only_with_the_marker_and_its_recorded_hash_or_its_text() {
    local u n=git-secret-guard-system-update.service
    sys_begin && sys_job_standin || return 1
    u="$SYS_ROOT/etc/systemd/system/$n"
    sys_lib_bash "$UC_LIBS"'source "$p/lib/autoupdate/timer.sh" && source "$p/lib/autoupdate/sysupdate_enrol.sh" &&
        source "$p/lib/autoupdate/sysupdate_job.sh" || exit 9
        SYS_BASH=/usr/bin/bash SYS_TARGET="$1" show="$2/$SYS_JOB_SERVICE.show" && sys_job_tools && sys_job_texts "${SYS_TARGET%/*}" || exit 8
        f="${SYS_JOB_PATHS[1]}" zero="$(printf "%064d" 0)" run=/run/systemd/system/$SYS_JOB_SERVICE
        for name in absent text recorded changed foreign link drop-in drop-in-elsewhere fragment-elsewhere; do
            rm -rf -- "$f" "$f.d" "$f.real" "$show" && rec="$zero" || exit 7
            case "$name" in
                text) printf "%s\n" "${SYS_JOB_TEXTS[1]}" >"$f" ;;
                recorded | changed) printf "%s\nold\n" "$SYS_JOB_MARKER" >"$f" && sys_job_sha_file "$f" && rec="$REPLY" ;;
                foreign) printf "[Unit]\n" >"$f" ;;
                link) printf "%s\n" "${SYS_JOB_TEXTS[1]}" >"$f.real" && ln -s -- "$f.real" "$f" ;;
                drop-in) mkdir -- "$f.d" ;;
                drop-in-elsewhere) printf "FragmentPath=\nDropInPaths=%s.d/x.conf\nActiveState=inactive\n" "$run" >"$show" ;;
                fragment-elsewhere) printf "FragmentPath=%s\nDropInPaths=\nActiveState=inactive\n" "$run" >"$show" ;;
            esac || exit 7
            if [ "$name" = changed ]; then rec="$zero"; fi
            SYS_AU_SHAS=("" "$rec" "")
            if sys_job_owned write; then printf "%s|ours\n" "$name"; else printf "%s|%s\n" "$name" "$REPLY"; fi
        done
        rm -f -- "$show"' "$SYS_TARGET" "$SYS_ROOT/run/systemctl-standin"
    assert_rc 0 "the rows run"
    assert_eq "$OUT" "absent|ours
text|ours
recorded|ours
changed|$u was changed after git-secret-guard wrote it
foreign|$u exists and was not written by git-secret-guard
link|$u exists and was not written by git-secret-guard (not a regular file)
drop-in|$u.d exists: a drop-in changes the unit
drop-in-elsewhere|the unit $n has drop-ins (/run/systemd/system/$n.d/x.conf)
fragment-elsewhere|the unit $n is loaded from /run/systemd/system/$n" "each shape"
}

# ^ security review F1; root execs only the one valid generation the state names; test:mutants M1 M1b
# ^ invariant review F4, F7; a checkout of another dev:ino is kept and the line drops it; the update child never runs the job phase; no record = off
test_the_action_runs_one_valid_generation_and_unenrol_and_off_touch_only_what_the_record_names() {
    local s
    sys_begin && sys_job_standin || return 1
    s="$SYS_VAR/state"
    sys_lib_bash "$UC_LIBS"'source "$p/lib/autoupdate/timer.sh" && source "$p/lib/autoupdate/sysupdate_enrol.sh" &&
        source "$p/lib/autoupdate/sysupdate_job.sh" && source "$p/lib/autoupdate/sysupdate.sh" || exit 9
        SYS_BASH="$BASH" SYS_TARGET="$1" && sys_job_tools && sys_job_texts "${SYS_TARGET%/*}" || exit 8
        cli="$SYS_RELEASES/1.0.0.1/share/bin/git-secret-guard" m="$SYS_STATE_MAGIC" g=generation=1.0.0.1
        mkdir -p -- "$SYS_VAR" "${cli%/*}" && printf "printf \"ran %%s\\\\n\" \"\$*\"\n" >"$cli" &&
            printf "%s\n" "${SYS_JOB_TEXTS[0]}" >"${SYS_JOB_PATHS[0]}" || exit 7
        for row in "good|$m|$g" "no-magic|x|$g" "21-lines|$m|$(printf "k=v|%.0s" {1..19})$g" "two|$m|$g|$g" "dotdot|$m|generation=../../../tmp/x" \
            "serial-0|$m|generation=1.0.0.0" "none|$m"; do
            IFS="|" read -ra l <<<"${row#*|}"
            printf "%s\n" "${l[@]}" >"$SYS_STATE" || exit 7
            rc=0
            out="$("$BASH" "${SYS_JOB_PATHS[0]}" 2>&1)" || rc=$?
            printf "%s|%s|%s\n" "${row%%|*}" "$rc" "$(printf "%s\n" "$out" | head -n 1)"
        done
        SYS_AU_ENROLLED=1 SYS_AU_CHECKOUT="$SYS_OPT/checkout" SYS_AU_SHAS=("${SYS_JOB_SHAS[@]}")
        for id in 0:0 recorded; do
            mkdir -p -- "$SYS_AU_CHECKOUT" && printf "%s\n" "${SYS_JOB_TEXTS[0]}" >"${SYS_JOB_PATHS[0]}" || exit 7
            sys_target_identity "$SYS_AU_CHECKOUT" || exit 7
            if [ "$id" = recorded ]; then SYS_AU_IDENTITY="$REPLY"; else SYS_AU_IDENTITY="$id"; fi
            sys_job_unenrol 1.0.0.1 || exit 6
            printf "checkout %s\n" "$([ -d "$SYS_AU_CHECKOUT" ] && echo kept || echo gone)"
        done
        SYS_AU_ENROLLED=0 SYS_UPDATE_CHILD=1 SYS_UNENROL=1 && sys_job_finish 1.0.0.1 && SYS_UNENROL=0 SYS_ENROL=1 && sys_job_finish 1.0.0.1 || exit 5
        printf "child done\n"
        system_update_run || exit 4
        printf "lock=%s update=%s\n" "$([ -L "$SYS_LOCK" ] && echo held || echo none)" "$([ -e "$SYS_VAR/update" ] && echo written || echo none)"' \
        "$SYS_TARGET"
    assert_rc 0 "the rows run"
    assert_eq "$(sed -n '1,7p' <<<"$OUT")" "good|0|ran update --system
no-magic|1|update-action: $s is not a machine state record
21-lines|1|update-action: $s is not a machine state record
two|1|update-action: $s names two generations
dotdot|1|update-action: $s names no valid generation
serial-0|1|update-action: $s names no valid generation
none|1|update-action: $s names no valid generation" "the action execs only the one valid generation"
    assert_eq "$(sed -n '8,$p' <<<"$OUT")" "git-secret-guard: kept $SYS_OPT/checkout: it is not the checkout the auto-update record names
git-secret-guard: auto-update: turned off; removed the job and the action; generation 1.0.0.1 keeps scanning
checkout kept
git-secret-guard: auto-update: turned off; removed the job, the action and the checkout; generation 1.0.0.1 keeps scanning
checkout gone
child done
git-secret-guard: auto-update is off (install --system --auto-update turns it on)
lock=none update=none" "only the recorded checkout goes; the child writes no job; no record = off, no lock, no outcome"
}

# ^ invariant review F1; the pins write one pack per fetch, the repack rule merges them, nothing loose => the D9 walk stays bounded as the checkout ages
test_a_checkout_aged_by_fetches_and_exports_stays_trusted_with_packs_only_and_a_0022_export() {
    local co
    sys_begin && uc_fixture || return 1
    mkdir -p -- "$SYS_OPT" && co="$(uc_copy checkout)" || return 1
    sys_lib_bash "$UC_LIBS"'co="$1" src="$2" url="$3"
        mkdir -p -- "$SYS_VAR" && chmod 700 -- "$SYS_VAR" && AU_WORK="$(mktemp -d "$SYS_VAR/update-work.XXXXXX")" && sys_checkout_git "$co" || exit 8
        SYS_CHECKOUT_MAX_PACKS=2
        for i in 1 2 3 4 5; do
            mkdir -p -- "$src/d$i" && printf "%s\n" "$i" >"$src/d$i/f" && "$SYS_GIT" -C "$src" add -A &&
                "$SYS_GIT" -C "$src" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null commit -q -m "$i" &&
                "$SYS_GIT" -C "$src" push -q origin main || exit 7
            autoupdate_fetch || { cat -- "$AU_WORK/git.err"; exit 6; }
            sys_checkout_repack "$co" || exit 5
            autoupdate_git_bounded merge --ff-only refs/remotes/origin/main || exit 4
            rm -rf -- "$AU_WORK/tree" && autoupdate_export round refs/remotes/origin/main || { echo "$REPLY"; exit 3; }
        done
        sys_target_identity "$co" && sys_checkout_trusted "$co" "$url" "$REPLY" || { echo "d9: $REPLY"; exit 2; }
        packs=("$co"/.git/objects/pack/*.pack)
        printf "objects=%s packs=%s\n" "$(cd -- "$co/.git/objects" && echo *)" "${#packs[@]}"
        tar -tvf "$AU_WORK/export.tar" >"$AU_WORK/list" || exit 1
        printf "modes=%s %s\n" "$(awk "substr(\$1, 6, 1) == \"w\" || substr(\$1, 9, 1) == \"w\"" "$AU_WORK/list" | wc -l)" \
            "$(awk "\$NF == \"bin/git-secret-guard\" || \$NF == \"VERSION\" { print \$1 }" "$AU_WORK/list" | sort | tr "\n" " ")"' \
        "$co" "$UC_CACHE/src" "$UC_URL"
    assert_rc 0 "five rounds of fetch, fast-forward and export, then the check"
    assert_contains "$OUT" "objects=info pack packs=2" "no loose object; the fifth fetch left two packs after the repack rule merged the others"
    # ^ why the archive's own modes, not the extracted tree; a non-root tar -x applies its umask, root's keeps them (probe P1)
    assert_contains "$OUT" "modes=0 -rw-r--r-- -rwxr-xr-x " "tar.umask=0022: no entry of the export is writable by group or other"
}

# ^ security review F6; every key #188 adds to a machine record, one row each way; a value the reader refuses is never written either
test_every_record_key_of_the_updater_accepts_its_shape_and_refuses_the_rest() {
    local h64 h40
    local -a rows=()
    h64="$(printf '%064d' 0)" h40="$(printf '%040d' 0)"
    rows=(
        "seam|origin|https://example.invalid/o/gsg.git|0" "seam|origin|https://example.invalid:8443/gsg|0"
        "seam|origin|https://u@example.invalid/gsg|1" "seam|origin|https://example.invalid/gsg?x=1|1" "seam|origin|http://example.invalid/gsg|1"
        "seam|origin|ssh://example.invalid/gsg|1" "seam|origin|file:///srv/o.git|0" "plain|origin|file:///srv/o.git|1"
        "seam|checkout|/opt/c|0" "seam|checkout|opt/c|1" "seam|target_dir|/etc|0" "seam|target_dir|etc|1" "seam|export|/v/t|0" "seam|export|t|1"
        "seam|checkout_identity|12:34|0" "seam|checkout_identity|12|1" "seam|lock|5:6|0" "seam|lock|x:6|1"
        "seam|job|pending|0" "seam|job|enabled|0" "seam|job|off|1"
        "seam|action_sha256|$h64|0" "seam|timer_sha256|${h64%0}|1" "seam|digest|$h64|0" "seam|digest|${h64%0}g|1"
        "seam|commit|$h40|0" "seam|commit|${h40%0}|1" "seam|tag|v1.2.3|0" "seam|tag|1.2.3|1"
        "seam|checked_at|2026-12-18T01:02:03Z|0" "seam|checked_at|2026-12-18 01:02|1"
        "seam|result|failed|0" "seam|result|off|1" "seam|result||1"
        "seam|reason||0" "seam|reason|config-drift|0" "seam|reason|the network is down|1"
        "seam|from||0" "seam|to|1.2.3|0" "seam|to|next|1" "seam|pending_seen|3|0" "seam|pending_seen|-1|1"
    )
    sys_begin || return 1
    sys_lib_bash 'for row in "$@"; do
            IFS="|" read -r mode k v want <<<"$row"
            rc=0
            if [ "$mode" = plain ]; then (unset GSG_SYSTEM_TEST_ROOT; sys_record_value_ok "$k" "$v") || rc=1; else sys_record_value_ok "$k" "$v" || rc=1; fi
            if [ "$rc" != "$want" ]; then printf "wrong %s\n" "$row"; fi
        done
        sys_record_value_ok reason "$(printf "pending\nx")" && printf "wrong control character\n"
        printf "done\n"' "${rows[@]}"
    assert_rc 0 "every row runs"
    assert_eq "$OUT" "done" "each value is accepted or refused as its row says; file:// only under the seam"
}

# ^ security design §3.7; each refusal of the enrolment comes before the lock => no generation, no checkout, no record (F10 for the keep case)
test_enrolment_refuses_a_non_https_origin_a_pin_mismatch_and_a_record_it_would_keep() {
    local v
    sys_begin && rk_require && sys_job_standin || return 1
    v="$(<"$SYS_SRC/VERSION")"
    rk_put "$SYS_SRC" alpha && gitx init -q -b main "$SYS_SRC" && gitx -C "$SYS_SRC" add -A && gitx -C "$SYS_SRC" commit -q --no-verify -m release &&
        rk_tag "$SYS_SRC" alpha "v$v" && gitx -C "$SYS_SRC" remote add origin http://example.invalid/gsg.git && chmod -R go-w -- "$SYS_SRC" || return 1
    gsgsys install --system --auto-update
    assert_rc 1 "an http origin"
    assert_contains "$ERR" "--auto-update needs an https origin; got a URL with the scheme http; nothing changed" "names the kind"
    assert_not_contains "$OUT$ERR" "example.invalid" "the value is never printed"
    sys_machine_untouched "an http origin"
    gitx -C "$SYS_SRC" remote set-url origin "$(lc_file_url "$SANDBOX/origin.git")" || return 1
    gsgsys install --system --auto-update --signing-key-fingerprint "$(rk_fpr beta)"
    assert_rc 1 "a pin naming another key"
    assert_contains "$ERR" "not the $(rk_fpr beta) given with --signing-key-fingerprint" "names the pin"
    sys_machine_untouched "a pin mismatch"
    mkdir -p -- "$SYS_VAR" && chmod 700 -- "$SYS_VAR" && rk_signers beta >"$SYS_VAR/allowed_signers" || return 1
    gsgsys install --system --auto-update
    assert_rc 1 "a recorded key that signs no tag at HEAD"
    assert_contains "$ERR" "--auto-update would keep the recorded release key $(rk_fpr beta)" "names the recorded key"
    assert_contains "$ERR" "(its key is $(rk_fpr alpha)); every update would be refused; nothing changed" "and the tree's"
    assert_no_file "$SYS_OPT" "no generation and no checkout"
    assert_eq "$(cd -- "$SYS_VAR" && printf '%s ' *)" "allowed_signers " "no record and no lock is left"
    # ^ invariant design §3.7; systemd must answer before the lock => a machine without a reachable manager is never enrolled
    rm -f -- "$SYS_VAR/allowed_signers" && mkdir -p -- "$SYS_ROOT/run/systemctl-standin" && printf 'show' >"$SYS_ROOT/run/systemctl-standin/fail" || return 1
    gsgsys install --system --auto-update
    assert_rc 1 "a system manager that does not answer"
    assert_contains "$ERR" "the system manager cannot be reached (systemctl show exited with status 1); nothing changed" "names the manager"
    assert_no_file "$SYS_OPT" "no generation and no checkout"
    assert_no_file "$SYS_VAR/autoupdate" "no record"
    rm -f -- "$SYS_ROOT/run/systemctl-standin/fail" || return 1
    # ^ security review F1; design §3.7 the checkout is bound to the tag object verified at HEAD and to origin main; test:mutant m3
    local org="$SANDBOX/origin.git" row why
    gitx clone -q --bare "$SYS_SRC" "$org" && gitx -C "$org" tag -f -a "v$v" -m other "v$v^{commit}" || return 1
    for row in "tag-object|tag v$v on origin is not the tag verified at HEAD of" "not-on-main|tag v$v is not merged into main on origin"; do
        why="${row#*|}"
        if [ "${row%%|*}" = not-on-main ]; then
            gitx -C "$SYS_SRC" push -q -f origin "refs/tags/v$v" &&
                gitx -C "$org" update-ref refs/heads/main "$(gitx -C "$org" commit-tree "$(gitx -C "$org" mktree </dev/null)" -m other)" || return 1
        fi
        rm -f -- "$SYS_VAR/allowed_signers" || return 1
        gsgsys install --system --auto-update
        assert_rc 1 "${row%%|*}: refused"
        assert_contains "$ERR" "--auto-update: $why" "${row%%|*}: names the mismatch"
        assert_no_file "$SYS_OPT/checkout" "${row%%|*}: no checkout"
        assert_no_file "$SYS_VAR/autoupdate" "${row%%|*}: no record"
        assert_eq "$(compgen -G "$SYS_OPT/.checkout.build.*" | wc -l)" 0 "${row%%|*}: no build folder is left"
    done
}

# ^ invariant review F6; design §3.3 failed, skip, failed... still reaches 3 => an always failing child is not started every second run
test_pending_seen_counts_failed_runs_with_pending_and_a_skip_keeps_it() {
    sys_begin || return 1
    sys_lib_bash "$UC_LIBS"'source "$p/lib/autoupdate/sysupdate_enrol.sh" && source "$p/lib/autoupdate/sysupdate.sh" || exit 9
        for row in "none updated - 2" "install failed tools 1" "install skipped fetch-failed 2" "install skipped pending 3" "install updated - 2" \
            "install current - 2"; do
            read -r SU_PEND AU_RESULT AU_REASON SU_SEEN_PREV <<<"$row"
            sys_update_seen
            printf "%s=%s\n" "$row" "$SU_SEEN"
        done'
    assert_rc 0 "the rows run"
    assert_eq "$OUT" "none updated - 2=0
install failed tools 1=2
install skipped fetch-failed 2=2
install skipped pending 3=3
install updated - 2=0
install current - 2=2" "0 without pending or after an update, +1 per failed run, kept by a skip"
}

# ^ security OQ5 and R2-1; a third command holding the lock when the child ends => the parent writes its outcome only, never its lock or its auth
# ^ invariant review F3; a child refused before its handover leaves the lock naming the parent => kept, checked, released, the auth removed
test_the_reclaim_keeps_its_own_lock_and_a_lock_lost_to_a_third_command_leaves_only_a_failed_outcome() {
    sys_begin || return 1
    sys_lib_bash "$UC_LIBS"'source "$p/lib/autoupdate/sysupdate_enrol.sh" && source "$p/lib/autoupdate/sysupdate.sh" || exit 9
        mkdir -p -- "$SYS_VAR" && chmod 700 -- "$SYS_VAR" && SYS_LOCK_SLEEP="$(type -P sleep)" || exit 8
        sleep 30 &
        third=$!
        sys_proc_identity "$third" && ln -sT -- "$REPLY" "$SYS_LOCK" && held="$REPLY" || exit 8
        : >"$SYS_VAR/update-auth" || exit 8
        SYS_LOCK_ID=gone SU_AUTH=1 SU_PEND=none SU_SEEN_PREV=0 AU_FROM=1.0.0 AU_TO=1.0.1 SYS_ST_GENERATION=1.0.0.1 AU_WORK="" AU_TIMED_OUT=""
        sys_update_reclaim 0
        rc=0
        sys_update_finish || rc=$?
        printf "rc=%s lock=%s auth=%s\n" "$rc" "$([ "$("$SYS_LOCK_READLINK" -- "$SYS_LOCK")" = "$held" ] && echo third || echo other)" \
            "$([ -e "$SYS_VAR/update-auth" ] && echo kept || echo gone)"
        kill "$third"
        cp -- "$SYS_VAR/update" "$SYS_VAR/update.lost" && rm -f -- "$SYS_LOCK" && sys_proc_identity "$$" && ln -sT -- "$REPLY" "$SYS_LOCK" || exit 8
        : >"$SYS_VAR/update-auth" && SYS_LOCK_ID="$REPLY" SU_AUTH=1 AU_RESULT="" AU_REASON="" AU_DETAIL="" || exit 8
        rc=0
        { sys_update_reclaim 1; sys_update_finish || rc=$?; } 2>"$SYS_VAR/own.err"
        printf "own rc=%s lock=%s auth=%s err=%s\n" "$rc" "$([ -L "$SYS_LOCK" ] && echo held || echo released)" \
            "$([ -e "$SYS_VAR/update-auth" ] && echo kept || echo gone)" "$(tr "\n" " " <"$SYS_VAR/own.err")"'
    assert_rc 0 "the rows run"
    assert_contains "$OUT" "rc=1 lock=third auth=kept" "lost: failed, the third holder's lock and the auth untouched"
    assert_contains "$ERR" "update --system: failed (install-failed): another command took the lock after the child install" "lost: the line"
    assert_eq "$(sys_state_value result update.lost) $(sys_state_value reason update.lost)" "failed install-failed" "lost: the outcome is the only write"
    assert_contains "$OUT" "own rc=1 lock=released auth=gone err=" "own lock: kept for the check, then released with the auth"
    assert_contains "$OUT" "update --system: failed (install-failed): install --system exited with status 1" "own lock: the child's status, not a lost lock"
    assert_not_contains "$(sed -n 's/^own //p' <<<"$OUT")" "another lifecycle command" "own lock: never refused as its own holder"
}

# ^ invariant design §5 levels; enrolled root => PROBLEM for a broken job, other accounts info at most; ok rows in test 1 of test_system_update.sh
# ^ security the drift lines quote the state's command (a quote in it too) and run as printed; neither the live command nor a drop-in path is printed (#87)
test_the_auto_update_rows_judge_the_job_the_last_outcome_and_the_drift_by_level() {
    local cmd="$SANDBOX/it's/secret-scan" t old j=git-secret-guard-system-update.timer s=git-secret-guard-system-update.service g
    sys_begin && sys_job_standin || return 1
    t="$(date -u +%Y-%m-%dT%H:%M:%SZ)" old="$(date -u -d '8 days ago' +%Y-%m-%dT%H:%M:%SZ)" g="'$SYS_GITBIN/git'"
    sys_lib_bash "$UC_LIBS"'source "$p/lib/autoupdate/timer.sh" && source "$p/lib/autoupdate/autoupdate_report.sh" &&
        source "$p/lib/install/install_release_record.sh" && source "$p/lib/autoupdate/sysupdate_enrol.sh" &&
        source "$p/lib/autoupdate/sysupdate_job.sh" && source "$p/lib/autoupdate/sysupdate.sh" && source "$p/lib/inspect/status.sh" &&
        source "$p/lib/inspect/system_status.sh" || exit 9
        SYS_BASH="$BASH" SYS_TARGET="$1" st="$2" cmd="$3" t="$4" old="$5" STATUS_PROBLEMS=0 STATUS_WARNINGS=0 STATUS_SECTION=""
        sys_job_tools && sys_job_texts "${SYS_TARGET%/*}" || exit 8
        mkdir -p -- "$SYS_OPT/checkout" "$SYS_GENRECS/1.0.1.2" "$st" || exit 8
        for i in 0 1 2; do printf "%s\n" "${SYS_JOB_TEXTS[i]}" >"${SYS_JOB_PATHS[i]}" || exit 8; done
        : >"$st/$SYS_JOB_TIMER.enabled" && : >"$st/$SYS_JOB_TIMER.running" || exit 8
        SYS_AU_ORIGIN=file:///o SYS_AU_CHECKOUT="$SYS_OPT/checkout" SYS_AU_IDENTITY=1:1 SYS_AU_TARGET_DIR="${SYS_TARGET%/*}" SYS_AU_SHAS=("${SYS_JOB_SHAS[@]}")
        sys_autoupdate_write enabled && sys_autoupdate_load || exit 8
        show="$st/$SYS_JOB_TIMER.show"
        for row in "ok|" "masked|LoadState=masked UnitFileState=masked ActiveState=inactive" "gone|LoadState=not-found ActiveState=inactive" \
            "disabled|LoadState=loaded UnitFileState=disabled ActiveState=inactive" "failed|LoadState=loaded UnitFileState=enabled ActiveState=failed"; do
            rm -f -- "$show" || exit 7
            if [ -n "${row#*|}" ]; then printf "%s\n" ${row#*|} >"$show"; fi
            for root in 1 0; do printf "%s/%s" "${row%%|*}" "$root"; sys_status_job_row "$root" 1; done
        done
        rm -f -- "$show" && printf "notools/1" && sys_status_job_row 1 0
        SYS_AU_JOB=pending && printf "pending/1" && sys_status_job_row 1 1 && SYS_AU_JOB=enabled
        printf "x\n" >>"${SYS_JOB_PATHS[0]}" && printf "changed" && sys_status_identity_row
        printf "%s\n" "${SYS_JOB_TEXTS[0]}" >"${SYS_JOB_PATHS[0]}" && printf "FragmentPath=%s\nDropInPaths=/run/gsg-dropin-mark.conf\n" "${SYS_JOB_PATHS[1]}" \
            >"$st/$SYS_JOB_SERVICE.show" && printf "drop-in" && sys_status_identity_row
        rm -f -- "$st/$SYS_JOB_SERVICE.show" "${SYS_JOB_PATHS[2]}" && printf "no-timer" && sys_status_identity_row
        SYS_ST_GENERATION=1.0.1.2 SYS_ST_VERSION=1.0.1
        rel() { printf "%s\n" "$GSG_RELREC_MAGIC" version=1.0.1 "$@" >"$SYS_GENRECS/1.0.1.2/release" || exit 7; }
        last() {
            local -a ws=("window_start=${5-$1}")
            if [ "${5-}" = - ]; then ws=(); fi
            sys_record_write "$SYS_VAR/update" "$SYS_UPDATE_MAGIC" "checked_at=$1" "result=$2" "reason=$3" from=1.0.0 to=1.0.1 "generation=$4" pending_seen=0 \
                "${ws[@]}" || exit 7
            printf "%s/%s" "$2" "$4" && sys_status_last_row
        }
        printf "none" && sys_status_last_row
        rel verdict=verified by=update tag=v1.0.1 "signers=SHA256:$(printf "%043d" 0)"
        last "$t" updated "" 1.0.1.2 && last "$old" current "" 1.0.1.2 && last "$t" updated "" 1.0.1.1
        rel verdict=not-verified by=install "reason=no tag at HEAD"
        last "$t" updated "" 1.0.1.2 && last "$t" failed install-failed 1.0.1.2 && last "$t" skipped bad-signature 1.0.1.2 && last "$t" skipped locked 1.0.1.2
        last "$t" skipped fetch-failed 1.0.1.2 "$old" && last "$old" skipped locked 1.0.1.2 "$old" && last "$t" skipped locked 1.0.1.2 -
        printf "x\n" >"$SYS_VAR/update" && printf "bad" && sys_status_last_row
        SYS_ST_EXISTS=1 SYS_ST_TARGET="$SYS_TARGET" SYS_ST_COMMAND="$cmd"
        c() { "$SYS_GIT" config --file "$SYS_TARGET" "$@" || exit 7; }
        c --replace-all hook.git-secret-guard.command "$cmd" && c --replace-all hook.git-secret-guard.event pre-commit && c --add hook.git-secret-guard.event commit-msg
        printf "same\n" && sys_status_drift_rows doctor
        c --replace-all hook.git-secret-guard.command gsg-foreign-live-mark
        printf "status" && sys_status_drift_rows status
        : >"$SYS_PENDING" && printf "pending\n" && sys_status_drift_rows doctor && rm -f -- "$SYS_PENDING"
        SYS_ST_TARGET=/elsewhere && printf "elsewhere\n" && sys_status_drift_rows doctor && SYS_ST_TARGET="$SYS_TARGET"
        sys_status_drift_rows doctor >"$st/lines" && printf "doctor" && cat -- "$st/lines"
        sed -n "s/^    //p" "$st/lines" >"$st/run.sh" && "$BASH" "$st/run.sh" && sys_cfg_values "$SYS_TARGET" && sys_cfg_is "$cmd" pre-commit commit-msg && echo restored
        for v in "2w 17h 17min 51.691619s" "3h 14min 7.613938s" "1y 1month 500ms" infinity "" "5 min" "1d 1d 1d 1d 1d 1d 1d 1d 1d 1d 1d 1d 1d"; do
            if sys_status_span "$v"; then printf "span %s=%s\n" "$v" "$REPLY"; else printf "span %s=no\n" "$v"; fi
        done' "$SYS_TARGET" "$SYS_ROOT/run/systemctl-standin" "$cmd" "$t" "$old"
    assert_rc 0 "the rows run"
    no_leak gsg-foreign-live-mark
    no_leak gsg-dropin-mark
    assert_eq "$OUT" "ok/1  ok       job: enabled, timer active, next run in about 30 min
ok/0  ok       job: enabled, timer active, next run in about 30 min
masked/1  PROBLEM  job: masked ($j); no update runs
masked/0  info     job: masked ($j); no update runs
gone/1  PROBLEM  job: missing ($j is not-found); run install --system --auto-update
gone/0  info     job: none ($j is not-found)
disabled/1  PROBLEM  job: disabled ($j); systemctl enable --now $j turns it on
disabled/0  info     job: disabled ($j); systemctl enable --now $j turns it on
failed/1  PROBLEM  job: enabled, timer failed; no update runs
failed/0  info     job: enabled, timer failed; no update runs
notools/1  PROBLEM  job: not checked (systemctl, sha256sum or timeout is not a protected program in the trusted folders)
pending/1  WARNING  job: setup incomplete; run install --system --auto-update
changed  PROBLEM  job identity: $SYS_OPT/update-action was changed after git-secret-guard wrote it
drop-in  PROBLEM  job identity: the unit $s has drop-ins (systemctl show $s lists them)
no-timer  PROBLEM  job identity: $SYS_ROOT/etc/systemd/system/$j is missing; run install --system --auto-update
none  info     last update: none recorded yet (the first run is 5 to 15 minutes after the timer starts; the job row gives the next run)
updated/1.0.1.2  ok       last update: updated 1.0.0 -> 1.0.1 at $t (generation 1.0.1.2, verified at update)
current/1.0.1.2  WARNING  last update: current 1.0.0 at $old (generation 1.0.1.2, verified at update); no run recorded for more than 7 days (journalctl -u $s)
updated/1.0.1.1  ok       last update: updated 1.0.0 -> 1.0.1 at $t (generation 1.0.1.1; the live generation is 1.0.1.2)
updated/1.0.1.2  ok       last update: updated 1.0.0 -> 1.0.1 at $t (generation 1.0.1.2; release: not a verified release (no tag at HEAD))
failed/1.0.1.2  WARNING  last update: failed (install-failed) at $t
skipped/1.0.1.2  WARNING  last update: skipped (bad-signature) at $t
skipped/1.0.1.2  info     last update: skipped (locked) at $t
skipped/1.0.1.2  WARNING  last update: skipped (fetch-failed) at $t; no current or updated run for more than 7 days (journalctl -u $s)
skipped/1.0.1.2  WARNING  last update: skipped (locked) at $old; no run recorded for more than 7 days (journalctl -u $s)
skipped/1.0.1.2  info     last update: skipped (locked) at $t
bad  WARNING  last update: $SYS_VAR/update is not a git-secret-guard system update 1 record
same
status  PROBLEM  system config: the managed keys differ from the machine state; automatic updates skip (config-drift) until they are restored; run doctor --system for the lines to restore them
pending
elsewhere
doctor  PROBLEM  system config: the managed keys differ from the machine state; automatic updates skip (config-drift) until they are restored; as root run:
    $g config --system --replace-all hook.git-secret-guard.command '$SANDBOX/it'\\''s/secret-scan'
    $g config --system --replace-all hook.git-secret-guard.event pre-commit
    $g config --system --add hook.git-secret-guard.event commit-msg
restored
span 2w 17h 17min 51.691619s=1271871
span 3h 14min 7.613938s=11647
span 1y 1month 500ms=34187400
span infinity=no
span =no
span 5 min=no
span 1d 1d 1d 1d 1d 1d 1d 1d 1d 1d 1d 1d 1d=no" "every level, the drift lines run as printed, the timespan parser"
}

run_file_tests
