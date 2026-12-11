# shellcheck shell=bash

LLM_SCAN_WARNING='' LLM_SCAN_STATE_WARNING=''

GSG_SCANNERS=(trufflehog betterleaks)
# ^ invariant GSG_TRUFFLEHOG_DEFERRED = 1 => pre-commit left trufflehog to commit-msg (hooks/secret-scan); report_scan_pass_line names it
GSG_TRUFFLEHOG_DEFERRED=0

# ^ security only rows (scanner, detector, status, file, line) and error messages are ever printed => adapters never write a value into these files
# ^ invariant args = dir, rows|errors, scanner names (none = GSG_SCANNERS)
collect() {
    local s
    case "$2" in rows | errors) ;; *) return 1 ;; esac
    [ -d "$1" ] || return 1
    local -a scanners=("${@:3}")
    if [ "${#scanners[@]}" -eq 0 ]; then scanners=("${GSG_SCANNERS[@]}"); fi
    for s in "${scanners[@]}"; do
        if [ -f "$1/$s.$2" ]; then
            cat -- "$1/$s.$2" || return 1
        elif [ "$2" = errors ]; then
            printf '%s: the scanner wrapper produced no result; failing closed\n' "$s"
        fi
    done
}

# ^ invariant prints "<n> <word>" with an s when n is not 1
_report_count() {
    if [ "$1" -eq 1 ]; then
        printf '%s %s' "$1" "$2"
    else
        printf '%s %ss' "$1" "$2"
    fi
}

# ^ security the version comes from the settings file and reaches the terminal => only digits and dots are shown, anything else drops the version
_report_tool_label() {
    if [[ ${2:-} =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
        printf '%s %s' "$1" "$2"
    else
        printf '%s' "$1"
    fi
}

# ^ invariant args = files, added lines, exempted files, elapsed whole seconds, 1 = trufflehog left to commit-msg; numbers the hook counted, no scanner text
# ^ invariant one line on stderr; the exempted count appears only when above 0
report_pass_line() {
    local exempt="" tools tf gl
    if [ "$3" -gt 0 ]; then exempt=", $(_report_count "$3" file) exempted"; fi
    tf="$(_report_tool_label trufflehog "${TRUFFLEHOG_VERSION:-}")" gl="$(_report_tool_label betterleaks "${BETTERLEAKS_VERSION:-}")"
    tools="$tf, $gl"
    if [ "${5:-0}" -eq 1 ]; then tools="$gl; $tf at commit-msg"; fi
    ui_prefix 2 ok
    printf '%s%s: scanned %s, %s (%s): no findings%s, %ss\n' "$REPLY" "$GSG_NAME" "$(_report_count "$1" file)" "$(_report_count "$2" "added line")" \
        "$tools" "$exempt" "$4" >&2
}

# ^ invariant the one pass line after the pre-commit scanners passed, on a clean commit and before an LLM block; a paths-only commit names one file
report_scan_pass_line() {
    local files="$GSG_EXTRACT_FILES"
    if [ "$GSG_PATHS_ONLY" -eq 1 ]; then files=1; fi
    report_pass_line "$files" "$GSG_EXTRACT_LINES" "$GSG_EXEMPTED" "$SECONDS" "$GSG_TRUFFLEHOG_DEFERRED"
}

# ^ invariant arg = exempted files; the scan tree held no file, no scanner ran
report_nothing_line() {
    ui_prefix 2 ok
    if [ "$1" -gt 0 ]; then
        printf '%s%s: no added lines to scan (%s exempted)\n' "$REPLY" "$GSG_NAME" "$(_report_count "$1" file)" >&2
    else
        printf '%s%s: no added lines to scan\n' "$REPLY" "$GSG_NAME" >&2
    fi
}

# ^ invariant rc 1 = nothing to re-check (no file, an empty file, or exactly the magic line and a time line); rc 0 = anything else
# ^ why a damaged file counts as due, not as clean; the re-check validates the record and says so, the hook does not parse it
report_reminder_due() {
    local l1="" l2="" l3="" rc=0
    if [ ! -s "$1" ]; then return 1; fi
    { { IFS= read -r l1; IFS= read -r l2; IFS= read -r l3 || rc=1; } <"$1"; } 2>/dev/null || return 0
    if [ "$l1" = "$GSG_FINDINGS_MAGIC" ] && [[ $l2 == "time "* ]] && [ "$rc" -eq 1 ] && [ -z "$l3" ]; then return 1; fi
    return 0
}

# ^ invariant report_reminder lists <= GSG_REPORT_MAX_REMINDER_LINES PROBLEMs plus one "... and N more" line; its count line counts all
GSG_REPORT_MAX_REMINDER_LINES=5

# ^ invariant $1 = a file with doctor --recheck's stdout, $2 = the findings record; prints the reminder on stderr, rc 1 and no output = unreadable
# ^ security only PROBLEM texts doctor already sanitised are copied, control characters mapped to "?" again here; no stderr of doctor is used
# ^ coupled inspect/doctor_findings.sh:doctor_rec_print_machine and doctor_rec_print_kept print the shapes named in the awk BEGIN block (path, PROBLEM lines)
report_reminder() {
    local l1 l2 date out lines n
    { { IFS= read -r l1 && IFS= read -r l2; } <"$2"; } 2>/dev/null || return 1
    if [[ ! $l2 =~ ^time\ ([0-9]{4}-[0-9]{2}-[0-9]{2})T ]]; then return 1; fi
    date="${BASH_REMATCH[1]}"
    out="$(awk -v controls="$GSG_REPORT_CONTROL_CLASS" -v max="$GSG_REPORT_MAX_REMINDER_LINES" '
        function clean(s) { gsub(controls, "?", s); return s }
        function emit(s) { n++; if (n <= max) listed = listed s "\n" }
        BEGIN { path_indent = "  "; machine_prefix = "  PROBLEM  "; repo_prefix = "    PROBLEM  " }
        /^machine:$/ { sec = "m"; next }
        /^repos with findings:$/ { sec = "r"; next }
        sec == "r" && /^  [^ ]/ { path = clean(substr($0, length(path_indent) + 1)); next }
        sec == "m" && index($0, machine_prefix) == 1 { emit("  machine: " clean(substr($0, length(machine_prefix) + 1))); next }
        sec == "r" && index($0, repo_prefix) == 1 { emit("  " path ": " clean(substr($0, length(repo_prefix) + 1))) }
        END {
            if (n == 0) exit
            printf "%d\n%s", n, listed
            if (n > max) print "  ... and " (n - max) " more"
        }
    ' "$1")" || return 1
    if [ -z "$out" ]; then return 1; fi
    n="${out%%$'\n'*}"
    lines="${out#*$'\n'}"
    if [[ ! $n =~ ^[0-9]+$ ]] || [ -z "$lines" ]; then return 1; fi
    ui_prefix 2 WARNING
    printf '%s%s: %s still open (doctor run %s):\n%s\n  run %s doctor for the full report\n' "$REPLY" "$GSG_NAME" "$(_report_count "$n" "coverage problem")" "$date" "$lines" "$GSG_NAME" >&2
}

# ^ invariant $1 = a short reason made of text the hook wrote itself, never of doctor's output
report_reminder_failed() {
    printf '%s: coverage re-check failed (%s); run %s doctor\n' "$GSG_NAME" "$1" "$GSG_NAME" >&2
}

GSG_REPORT_MAX_FINGERPRINTS=10
# ^ coupled the pattern guidance and the LLM guidance print these two lines; one wording for both blocks
GSG_REPORT_AGENT_LINE='An automated agent asks its user before adding an exemption or using --no-verify.'
GSG_REPORT_COMMIT_FIRST='commit the entry by itself first (git add <file> && git commit -m "<message>" <file>), then commit this change.'

# ^ invariant $1 = the sorted rows file, $2 = "", staged, message or identity; prints fixed words and fields of the rows, never a value
# ^ invariant at most GSG_REPORT_MAX_FINGERPRINTS fingerprint lines and one "... and N more" line; no icon, no escape sequence; --no-verify is printed after
# ^ why skip, not guess, the fingerprint when the line is "?", the path has "?" or "\", or it is a root ignore file; the row may not match betterleaks
_report_guidance() {
    awk -F'\t' -v mode="${2:-}" -v identity_mode="$GSG_IDENTITY_SCOPE" -v max_fp="$GSG_REPORT_MAX_FINGERPRINTS" \
        -v agent="$GSG_REPORT_AGENT_LINE" -v commit_first="$GSG_REPORT_COMMIT_FIRST" '
        $6 == "path" { paths = 1; next }
        $1 == "trufflehog" { tf = 1 }
        $1 == "betterleaks" {
            bl = 1
            if ($6 == "redacted" || $5 == "?" || index($4, "?") || index($4, "\\") || $4 == ".gitleaksignore" || $4 == ".betterleaksignore") next
            if (listed < max_fp) { listed++; fp[listed] = $4 ":" $2 ":" $5 } else { more++ }
        }
        END {
            print "What to do:"
            if (mode == "message") {
                print "  1. Write the message again without the value, and rotate a real credential."
                print "  2. A false positive that must stay in the message: put the marker of every scanner that reports the line on that same line"
                print "     (trufflehog: trufflehog:ignore, betterleaks: betterleaks:allow). The marker stays in the commit message."
            } else if (mode == identity_mode) {
                print "  Remove the value from the author or committer identity and rotate any real credential."
            } else if (tf || bl || !paths) {
                print "  1. A real credential: remove it from the change and rotate it. Nothing below is for a real credential."
                print "  2. A false positive or a test value, one line: put the marker of every scanner that reports the line on that same line."
                if (tf && bl) print "       trufflehog: trufflehog:ignore    betterleaks: betterleaks:allow    both: trufflehog:ignore betterleaks:allow"
                else if (tf) print "       trufflehog: trufflehog:ignore"
                else print "       betterleaks: betterleaks:allow"
                print "     A marker works in this commit."
                step = 3
                if (listed > 0) {
                    print "  3. A betterleaks finding on a line that cannot hold a marker: add its line to .gitleaksignore at the repository root:"
                    for (i = 1; i <= listed; i++) print "       " fp[i]
                    if (more > 0) print "       ... and " more " more (<path>:<rule>:<line> of each betterleaks row above)"
                    step = 4
                }
                print "  " step ". A whole path of test data: add \"<glob>  # <reason>\" to .secret-scan-ignore at the repository root."
                if (tf) print "     trufflehog has no per-finding file: its finding on a line that cannot hold a marker needs this step."
                if (listed > 0) print "  .gitleaksignore and .secret-scan-ignore are read from the last commit, never from the commit being made:"
                else print "  .secret-scan-ignore is read from the last commit, never from the commit being made:"
                print "  " commit_first
            }
            if (paths) print "  For a path finding, rename the file or directory to remove the value, and rotate a real credential."
            print agent
        }' "$1" >&2
}

# ^ invariant args = work dir, sorted rows, collected errors; one PROBLEM line per scanner whose own record did not reach them; rc 1 when any
# ^ security bash builtins only (no cat, sort, wc, grep, awk) => a PATH tool losing the rows cannot hide the loss too (#31)
# ^ why the scanner's exit-status marker and its own errors file, not the merged files; the merged files are what a lying tool empties
_report_cross_check() {
    local work="$1" rows="$2" errs="$3" s line need=" " seen=" " lost=0
    local -a scanners=("${@:4}")
    if [ "${#scanners[@]}" -eq 0 ]; then scanners=("${GSG_SCANNERS[@]}"); fi
    for s in "${scanners[@]}"; do
        if [ -e "$work/$s.found" ]; then need+="$s "; fi
    done
    if [ "$need" != " " ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            for s in "${scanners[@]}"; do
                if [[ $line == "$s"$'\t'* ]]; then seen+="$s "; fi
            done
        done <"$rows" || return 1
    fi
    for s in "${scanners[@]}"; do
        if [[ $need == *" $s "* ]] && [[ $seen != *" $s "* ]]; then
            ui_prefix 2 PROBLEM
            printf '%s%s: %s reported findings but none reached the report; nothing was decided\n' "$REPLY" "$GSG_NAME" "$s" >&2
            lost=1
        fi
        if [ -s "$work/$s.errors" ] && [ ! -s "$errs" ]; then
            ui_prefix 2 PROBLEM
            printf '%s%s: %s recorded errors but none reached the report; nothing was decided\n' "$REPLY" "$GSG_NAME" "$s" >&2
            lost=1
        fi
    done
    [ "$lost" -eq 0 ]
}

# ^ security alias the synthetic file and mask matching content-row paths before both display and fingerprint guidance
_report_path_rows() {
    LC_ALL=C awk -F'\t' -v scan="${1##*/}" '
        BEGIN { OFS = FS }
        phase == "paths" {
            name = ""
            for (i = 1; i <= length($0); i++) {
                c = substr($0, i, 1)
                if (c == "\\") name = name c
                name = name c
            }
            names[FNR] = name
            next
        }
        phase == "match" {
            if ($4 == scan) {
                if ($5 in names) masked[names[$5]] = 1
                else for (line in names) masked[names[line]] = 1
            }
            next
        }
        $4 == scan { $4 = "paths of this commit"; $6 = "path"; print; next }
        $4 in masked { $4 = "content of a flagged path"; $6 = "redacted" }
        { print }
    ' phase=paths "$1" phase=match "$2" phase=show "$2"
}

# ^ invariant args = work dir, mode, path scan file, names of the scanners run (none = GSG_SCANNERS); only their files are judged
report_results() {
    local work="${1:-}" rows errs n heading="in lines this commit adds" shown="" s
    local -a scanners=("${@:4}")
    if [ "${#scanners[@]}" -eq 0 ]; then scanners=("${GSG_SCANNERS[@]}"); fi
    for s in "${scanners[@]}"; do
        if [[ " ${GSG_SCANNERS[*]} " != *" $s "* ]]; then
            printf '%s: internal error: unknown scanner [%s]; failing closed\n' "$GSG_NAME" "${s//[^[:print:]]/?}" >&2
            return 1
        fi
    done
    case "${2:-}" in
        "" | "$GSG_STAGED_SCOPE") ;;
        message)
            heading="in the commit message"
            shown="commit message"
            ;;
        "$GSG_IDENTITY_SCOPE")
            heading="in the commit identity"
            shown="commit identity"
            ;;
        *)
            printf '%s: internal error: unknown report mode [%s]; failing closed\n' "$GSG_NAME" "${2//[^[:print:]]/?}" >&2
            return 1
            ;;
    esac
    if [ -z "$work" ] || [ ! -d "$work" ]; then
        printf '%s: internal error: no work dir to report from; failing closed\n' "$GSG_NAME" >&2
        return 1
    fi
    rows="$work/all.rows"
    errs="$work/all.errors"
    collect "$work" rows "${scanners[@]}" >"$work/all.rows.unsorted" || return 1
    LC_ALL=C sort -u -- "$work/all.rows.unsorted" >"$rows" || return 1
    collect "$work" errors "${scanners[@]}" >"$errs" || return 1
    local lost=0
    _report_cross_check "$work" "$rows" "$errs" "${scanners[@]}" || lost=1

    if [ -s "$errs" ]; then
        ui_prefix 2 PROBLEM
        printf '%s%s: a scanner did not complete, so the commit is blocked:\n' "$REPLY" "$GSG_NAME" >&2
        sed 's/^/  /' "$errs" >&2
    fi
    if [ -s "$rows" ]; then
        if [ -n "${3:-}" ]; then
            _report_path_rows "$3" "$rows" >"$work/display.rows" || return 1
            rows="$work/display.rows"
            [ -s "$rows" ] || return 1
        fi
        n="$(wc -l <"$rows")" || return 1
        # ^ external BSD wc pads the count with spaces and GNU wc does not; the printed line is the same on both
        n="${n//[[:space:]]/}"
        ui_prefix 2 PROBLEM
        printf '%s%s: %s potential secret(s) %s:\n' "$REPLY" "$GSG_NAME" "$n" "$heading" >&2
        awk -F'\t' -v shown="$shown" '{ printf "  %-11s %s (%s)  %s:%s\n", $1, $2, $3, (shown != "" ? shown : $4), $5 }' "$rows" >&2
        printf '  (values are not shown; remove them and rotate any real credential)\n' >&2
        _report_guidance "$rows" "${2:-}" || return 1
    fi
    if [ -s "$errs" ] || [ -s "$rows" ] || [ "$lost" -eq 1 ]; then
        return 1
    fi
    return 0
}

# ^ security only local paths and catalogue rows enter the rendered report; a value is used solely as part of the deduplication key
llm_report_merge() {
    local dir name="" raw="" kind line rule value rejected key id i n accepted=0 dropped=0
    local -a paths=() lines=() rules=() rejects=()
    local -A seen=() path_rank=()
    local clean="$LLM_SCAN_JOBS/clean" report="$LLM_SCAN_JOBS/report"
    : >"$clean" || return 1
    for i in "${LLM_SCAN_VALID[@]}"; do
        dir="$LLM_SCAN_JOBS/result.$i"
        [ -f "$dir/findings" ] && [ -f "$dir/counts" ] && cat -- "$dir/clean" >>"$clean" || return 1
        while IFS='=' read -r name n; do
            [[ $n =~ ^[0-9]{1,9}$ ]] || return 1
            case "$name" in
                accepted) accepted=$((accepted + n)) ;;
                literal | star | scope) dropped=$((dropped + n)) ;;
                identity | organization) ;;
                *) return 1 ;;
            esac
        done <"$dir/counts" || return 1
        while IFS= read -r -d '' raw; do
            IFS= read -r -d '' kind && IFS= read -r -d '' line && IFS= read -r -d '' rule &&
                IFS= read -r -d '' value && IFS= read -r -d '' rejected || return 1
            [ -n "$raw" ] && _llm_verdict_coordinate "$line" && [[ $rule =~ ^[a-z0-9-]+$ && $rejected == [01] ]] || return 1
            key="${#raw}:$raw:$line:$rule:$value"
            id="${seen[$key]:-}"
            if [ -z "$id" ]; then
                id="${#paths[@]}"
                seen["$key"]="$id"
                paths+=("$raw") lines+=("$line") rules+=("$rule") rejects+=("$rejected")
                path_rank["$raw"]=0
            elif [ "$rejected" -eq 1 ]; then
                rejects[id]=1
            fi
        done <"$dir/findings" || return 1
        [ -z "$raw" ] || return 1
    done

    llm_verdict_rules_load "$LLM_SCAN_CATALOGUE" &&
        llm_verdict_mask_load "$LLM_SCAN_PAYLOAD" "$clean" || return 1
    if [ -s "$LLM_SCAN_PAYLOAD/unscanned" ]; then
        llm_scan_unavailable local 'row exceeds 256 KB'
    fi
    : >"$report" || return 1
    [ "${#paths[@]}" -gt 0 ] || return 0
    printf '%s\0' "${!path_rank[@]}" | LC_ALL=C sort -z >"$LLM_SCAN_JOBS/path-order" || return 1
    n=0
    while IFS= read -r -d '' raw; do
        path_rank["$raw"]="$n"
        n=$((n + 1))
    done <"$LLM_SCAN_JOBS/path-order"
    [ "$n" -eq "${#path_rank[@]}" ] || return 1
    # ^ security keep path bytes and values out of the line-oriented sort; path rank was sorted by raw bytes above
    {
        for i in "${!paths[@]}"; do
            printf '%s\t%s\t%s\t%s\n' "${path_rank[${paths[i]}]}" "${lines[i]}" "${rules[i]}" "$i" || return 1
        done
    } | LC_ALL=C sort -t $'\t' -k1,1n -k2,2n -k3,3 -k4,4n >"$LLM_SCAN_JOBS/finding-order" || return 1
    {
        n=0
        while IFS=$'\t' read -r _ line rule i; do
            llm_verdict_report_line "${paths[i]}" "$line" "$rule" "${rejects[i]}" || return 1
            n=$((n + 1))
        done <"$LLM_SCAN_JOBS/finding-order" || return 1
        [ "$n" -eq "${#paths[@]}" ] || return 1
        printf '%s exceptions accepted, %s findings dropped by allow entries or scope\n' "$accepted" "$dropped" || return 1
    } >"$report" || return 1
    LLM_SCAN_FINDINGS="${#paths[@]}"
}

# ^ security mask before formatting every path; early failures use the candidate-name map and completed chunks use the verdict map
llm_report_warning() {
    local outcome="$1" cause="${LLM_SCAN_CAUSE}" raw kind line missing='' detail until
    local -a affected=()
    [ "$cause" != none ] || return 0
    detail="${LLM_SCAN_DETAILS[$cause]:-}"
    if [ "$cause" = timeout ]; then detail="$LLM_SCAN_TIMEOUT"; fi
    llm_scan_state cause "$cause" "$detail" || return 1
    local text="$REPLY"
    if [ -n "${LLM_SCAN_JOBS:-}" ] && [ -f "$LLM_SCAN_PAYLOAD/chunk-count" ]; then
        affected=("${!LLM_SCAN_MISSING[@]}")
    elif [ "$cause" = timeout ]; then
        affected=("${!LLM_SCAN_UNCHECKED[@]}")
    fi
    for raw in "${affected[@]}"; do
        llm_verdict_display_path "$raw" || return 1
        missing+="${missing:+, }$REPLY"
    done
    if [ -f "$LLM_SCAN_PAYLOAD/unscanned" ]; then
        while IFS= read -r -d '' kind; do
            IFS= read -r -d '' raw && IFS= read -r -d '' line || return 1
            llm_verdict_display_path "$raw" || return 1
            if [ "$kind" = file ]; then REPLY+=":$line"; fi
            missing+="${missing:+, }$REPLY"
        done <"$LLM_SCAN_PAYLOAD/unscanned" || return 1
    fi
    LLM_SCAN_WARNING="LLM check skipped ($LLM_SCAN_DISPLAY: $text); not checked: ${missing:-this commit}"
    if [ "$outcome" = cooldown ]; then
        llm_clock_text "$LLM_SCAN_COOLDOWN" || return 1
        until="$REPLY"
        LLM_SCAN_WARNING+="; retrying after $until, or now with git-secret-guard llm-scan enable"
    fi
}

llm_report_warnings() {
    if [ -n "$LLM_SCAN_WARNING" ]; then printf '%s: WARNING: %s\n' "$GSG_NAME" "$LLM_SCAN_WARNING" >&2; fi
    if [ -n "$LLM_SCAN_STATE_WARNING" ]; then printf '%s: WARNING: %s\n' "$GSG_NAME" "$LLM_SCAN_STATE_WARNING" >&2; fi
}

# ^ security bash builtins only => a PATH tool cannot drop lines of a block; $2 = the indent put before each line of file $1
_report_replay() {
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        printf '%s%s\n' "$2" "$line" >&2 || return 1
    done <"$1" || return 1
}

# ^ invariant fixed words, the merged report's catalogue rows and counts; never a value or model text; the hook prints --no-verify after
_llm_report_block() {
    ui_prefix 2 PROBLEM
    printf '%s%s: %s finding(s) from the LLM check (%s) in lines this commit adds:\n' "$REPLY" "$GSG_NAME" "$LLM_SCAN_FINDINGS" "$LLM_SCAN_DISPLAY" >&2
    _report_replay "$LLM_SCAN_JOBS/report" '  ' || return 1
    printf '%s\n' 'What to do:' \
        '  1. A real value: move it to configuration or to a file git ignores, and rotate it if it is a credential.' \
        '  2. A false positive, one line: put gsg:sensitive-ok <reason> on that same line, the reason saying what the value is.' \
        '     A marker works in this commit.' \
        "  3. A false positive across files or repeated: add an entry to $GSG_LLM_ALLOW_FILE at the repository root (docs/llm-allow.md)." \
        "     $GSG_LLM_ALLOW_FILE is read from the last commit, never from the commit being made:" \
        "     $GSG_REPORT_COMMIT_FIRST" \
        '  4. To turn the check off: git config --local gsg.llmScan false (this repository), git-secret-guard llm-scan disable (every repository).' \
        "$GSG_REPORT_AGENT_LINE" >&2
}

# ^ order the pass line comes first and the findings block last in a block (#140); the hook adds the --no-verify line after it
llm_scan_finish() {
    local outcome="$1"
    if [ "$outcome" != cooldown ] && ! llm_scan_cooldown; then
        LLM_SCAN_STATE_WARNING='could not save the LLM cooldown'
    fi
    if ! llm_report_warning "$outcome"; then
        LLM_SCAN_WARNING='LLM check did not cover this commit'
    fi
    llm_scan_state record "$outcome" || LLM_SCAN_STATE_WARNING='could not save the LLM check outcome'
    # shellcheck disable=SC2034 # the hook EXIT trap records a stop only before a terminal outcome
    LLM_SCAN_STARTED=0
    case "$outcome" in
        hook-error | invalid-answer | findings | allow-invalid)
            report_scan_pass_line
            if [ -n "$LLM_SCAN_ALLOW_ERRORS" ]; then _report_replay "$LLM_SCAN_ALLOW_ERRORS" '' || return 1; fi
            if [ "$outcome" = hook-error ]; then
                printf '%s: the LLM check failed inside git-secret-guard (%s); commit blocked, run git-secret-guard doctor\n' \
                    "$GSG_NAME" "$LLM_SCAN_ERROR" >&2
            fi
            if [ "$LLM_SCAN_INVALID" -eq 1 ]; then
                printf '%s: the LLM answer from %s broke its contract; commit blocked, retry or disable llm-scan\n' \
                    "$GSG_NAME" "$LLM_SCAN_DISPLAY" >&2
            fi
            llm_report_warnings
            if [ "$LLM_SCAN_FINDINGS" -gt 0 ]; then _llm_report_block || return 1; fi ;;
    esac
}
