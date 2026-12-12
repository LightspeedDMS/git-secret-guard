# shellcheck shell=bash disable=SC2034 # AUDIT_LAYER_UNIT and the exemption rows are read by lib/audit/engines.sh and report.sh

# ^ invariant row i of HEAD's .secret-scan-ignore = AUDIT_IGN_LINE[i] (its line), AUDIT_IGN_PAT[i], AUDIT_IGN_REASON[i]; AUDIT_EXCLUDED[path] = i
AUDIT_IGN_LINE=()
AUDIT_IGN_PAT=()
AUDIT_IGN_REASON=()
declare -gA AUDIT_EXCLUDED=()
declare -gA AUDIT_LAYER_UNIT=()
AUDIT_LAYERS=0
AUDIT_POLICY_BL=0
# ^ coupled the markers trufflehog and betterleaks honour on a scanned line (case-sensitive substrings, probed on 3.99.2 and 1.9.0)
AUDIT_MARKERS=(trufflehog:ignore gitleaks:allow betterleaks:allow)

# ^ invariant args = work dir; never fails on a bad exemption file (a gap, the scan goes on without it); rc 1 = a write failed
# ^ security only HEAD's files count, read by the hook's own readers => a scan applies what the hook applies, never the work tree's version
audit_policy_load() {
    local w="$1" p="$1/policy" rc
    mkdir -p -- "$p" "$w/with" || return 1
    if [ "$AUDIT_HAS_HEAD" -eq 0 ]; then return 0; fi
    exempt_head_blob "$GSG_IGNORE_FILE" "$p/ignore-head"
    rc=$?
    case "$rc" in
        0) _audit_ignore_rows "$p" || return 1 ;;
        1) ;;
        2) audit_gap exemptions "$GSG_IGNORE_FILE at HEAD cannot be read${EXEMPT_GIT_ERR:+ (git said: $EXEMPT_GIT_ERR)}; no path exemption applied" ;;
        *) audit_gap exemptions "$GSG_IGNORE_FILE at HEAD is not a regular file; no path exemption applied" ;;
    esac
    _load_gitleaks_files "$w/with" 2>"$p/gitleaks.err"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        first_message "$p/gitleaks.err"
        audit_gap exemptions "the betterleaks files at HEAD could not be applied (${REPLY:-no message}); scanned without them"
        rm -f -- "$w/with/$GSG_REPO_GITLEAKS_TOML" "$w/with/$GSG_REPO_GITLEAKS_IGNORE" || return 1
        return 0
    fi
    cat -- "$p/gitleaks.err" >&2 || return 1
    if [ -f "$w/with/$GSG_REPO_GITLEAKS_TOML" ] || [ -f "$w/with/$GSG_REPO_GITLEAKS_IGNORE" ]; then AUDIT_POLICY_BL=1; fi
    return 0
}

# ^ invariant an invalid file => one gap per complaint (they name the line) and no row applies, as the hook applies none and blocks
_audit_ignore_rows() {
    local p="$1" n pat line
    local -a text=()
    if ! scan_ignore_parse "$p/ignore-head" >"$p/ignore.rows" 2>"$p/ignore.err"; then
        while IFS= read -r line || [ -n "$line" ]; do
            audit_gap exemptions "${line#"$GSG_NAME: "} (HEAD; no path exemption applied)"
        done <"$p/ignore.err"
        return 0
    fi
    mapfile -t text <"$p/ignore-head" || return 1
    while IFS=$'\t' read -r n pat _; do
        line="${text[n - 1]%$'\r'}"
        # ^ coupled lib/scan/exempt.sh:scan_ignore_parse; reason = the text after the first # following the pattern
        _trim_ws "$line"
        line="${REPLY#"${REPLY%%[[:space:]]#*}"}"
        _trim_ws "${line#*#}"
        AUDIT_IGN_LINE+=("$n")
        AUDIT_IGN_PAT+=("$pat")
        AUDIT_IGN_REASON+=("${REPLY//[[:cntrl:]]/?}")
    done <"$p/ignore.rows"
    return 0
}

# ^ why git's own pathspec in a probe index, not a bash glob; ** and * follow git's glob rules exactly as the hook's diff applies them
# ^ coupled lib/scan/exempt.sh:scan_ignore_pathspec builds the hook's exclude form; this is the same magic without exclude => the paths a row removes
# ^ hazard a path as file in one commit and folder in another cannot share one index => never excluded; more findings, never fewer
audit_policy_paths() {
    local probe="$1/policy/probe" empty p i
    local -A seen=()
    if [ "${#AUDIT_IGN_PAT[@]}" -eq 0 ]; then return 0; fi
    for p in "${AUDIT_FILE_PATH[@]}" "${AUDIT_NAME[@]}"; do seen["$p"]=1; done
    if [ "${#seen[@]}" -eq 0 ]; then return 0; fi
    mkdir -p -- "$probe" && _probe_git "$probe" init -q --template= . || return 1
    empty="$(_probe_git "$probe" hash-object --stdin </dev/null)" || return 1
    for p in "${!seen[@]}"; do printf '100644 %s\t%s\0' "$empty" "$p"; done >"$probe.info" || return 1
    _probe_git "$probe" update-index -z --index-info <"$probe.info" || return 1
    for i in "${!AUDIT_IGN_PAT[@]}"; do
        _probe_git "$probe" ls-files -z -- ":(top,glob)${AUDIT_IGN_PAT[i]}" >"$probe.match" || return 1
        while IFS= read -r -d '' p; do
            if [ "$p" != "$GSG_IGNORE_FILE" ] && [ -z "${AUDIT_EXCLUDED[$p]:-}" ]; then AUDIT_EXCLUDED["$p"]="$i"; fi
        done <"$probe.match"
    done
}

# ^ invariant with/ = base minus excluded files and names (line N stays N), HEAD's betterleaks files beside it; without/ = base with every marker blanked
audit_policy_trees() {
    local w="$1" k i path
    cp -a -- "$w/base/scan" "$w/with/scan" && cp -a -- "$w/base/identity" "$w/with/identity" || return 1
    for i in "${!AUDIT_FILE_PATH[@]}"; do
        path="${AUDIT_FILE_PATH[i]}"
        if [ -n "${AUDIT_EXCLUDED[$path]:-}" ]; then rm -f -- "$w/with/scan/u${AUDIT_FILE_UNIT[i]}/$path" || return 1; fi
    done
    if [ "${#AUDIT_EXCLUDED[@]}" -gt 0 ]; then
        for k in "${!AUDIT_UNIT_ID[@]}"; do
            if [ -f "$w/with/scan/p$k" ]; then _audit_blank_names "$k" "$w/with/scan/p$k" || return 1; fi
        done
    fi
    if [ "$AUDIT_POLICY_BL" -eq 1 ]; then _audit_layers "$w/with" || return 1; fi
    mkdir -p -- "$w/without" && cp -a -- "$w/base/scan" "$w/without/scan" && cp -a -- "$w/base/identity" "$w/without/identity" || return 1
    _audit_scrub_markers "$w/without"
}

_audit_blank_names() {
    local k="$1" file="$2" line n=0
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        if [ -n "${AUDIT_EXCLUDED[${AUDIT_NAME[$k/$n]:-}]:-}" ]; then line=""; fi
        printf '%s\n' "$line" || return 1
    done <"$file" >"$file.kept" || return 1
    mv -f -- "$file.kept" "$file"
}

# ^ why layers with each path at the root, not the batch; a HEAD .gitleaks.toml path rule or .gitleaksignore fingerprint names the path as committed
# ^ invariant layer j holds the j-th scanned version of each path; AUDIT_LAYER_UNIT[j/path] = its unit; rest/ holds the messages and names
_audit_layers() {
    local v="$1" i k path j
    local -A count=()
    for i in "${!AUDIT_FILE_PATH[@]}"; do
        k="${AUDIT_FILE_UNIT[i]}" path="${AUDIT_FILE_PATH[i]}"
        if [ ! -f "$v/scan/u$k/$path" ]; then continue; fi
        j="${count[$path]:-0}"
        count["$path"]=$((j + 1))
        AUDIT_LAYER_UNIT["$j/$path"]="$k"
        if [ "$j" -ge "$AUDIT_LAYERS" ]; then AUDIT_LAYERS=$((j + 1)); fi
        mkdir -p -- "$(dirname -- "$v/layers/L$j/scan/$path")" && cp -- "$v/scan/u$k/$path" "$v/layers/L$j/scan/$path" || return 1
    done
    mkdir -p -- "$v/rest/scan" || return 1
    for k in "${!AUDIT_UNIT_ID[@]}"; do
        for path in "m$k" "p$k"; do
            if [ -f "$v/scan/$path" ]; then cp -- "$v/scan/$path" "$v/rest/scan/$path" || return 1; fi
        done
    done
}

# ^ invariant each marker becomes as many spaces => columns and line numbers stay; grep exit 1 = no marker anywhere
_audit_scrub_markers() {
    local -x LC_ALL=C
    local v="$1" f rc
    grep -rl --null -F -e "${AUDIT_MARKERS[0]}" -e "${AUDIT_MARKERS[1]}" -e "${AUDIT_MARKERS[2]}" -- "$v/scan" "$v/identity" >"$v.marked"
    rc=$?
    if [ "$rc" -eq 1 ]; then return 0; fi
    if [ "$rc" -ne 0 ]; then return 1; fi
    while IFS= read -r -d '' f; do
        awk -v a="${AUDIT_MARKERS[0]}" -v b="${AUDIT_MARKERS[1]}" -v c="${AUDIT_MARKERS[2]}" '
            function blank(s,   t) { t = s; gsub(/./, " ", t); return t }
            { gsub(a, blank(a)); gsub(b, blank(b)); gsub(c, blank(c)); print }' "$f" >"$f.scrub" && mv -f -- "$f.scrub" "$f" || return 1
    done <"$v.marked"
}

# ^ invariant args = engine, scanned file, line; REPLY = the first marker of the engine on the line; rc 1 = none or no such line
audit_marker_on() {
    local -x LC_ALL=C
    local engine="$1" file="$2" want="$3" line n=0 m
    local -a markers=("${AUDIT_MARKERS[@]:1}")
    if [ "$engine" = trufflehog ]; then markers=("${AUDIT_MARKERS[0]}"); fi
    [[ $want =~ ^[1-9][0-9]*$ ]] && [ -f "$file" ] || return 1
    while [ "$n" -lt "$want" ] && IFS= read -r line; do n=$((n + 1)); done <"$file"
    [ "$n" -eq "$want" ] || return 1
    for m in "${markers[@]}"; do
        if [[ $line == *"$m"* ]]; then
            REPLY="$m"
            return 0
        fi
    done
    return 1
}
