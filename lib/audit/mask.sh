# shellcheck shell=bash

# ^ invariant shown = first AUDIT_MASK_HEAD and last AUDIT_MASK_TAIL characters, one * per hidden one; under AUDIT_MASK_MIN all hidden; doc:docs/audit.md
AUDIT_MASK_MIN=12
AUDIT_MASK_HEAD=4
AUDIT_MASK_TAIL=2

# ^ invariant sets REPLY = $1 stars; printf pads with spaces and each space becomes one star
_audit_stars() {
    local star='*'
    printf -v REPLY '%*s' "$1" ''
    REPLY="${REPLY// /$star}"
}

# ^ invariant a character = byte 0, or a byte outside 0x80-0xBF, plus the continuation bytes after it => a UTF-8 character is never cut, no locale needed
# ^ security a shown control character becomes ? => one line, and no value byte beyond the shown characters reaches REPLY
# ^ see test:test_the_mask_counts_multibyte_characters_and_never_cuts_one, test:test_a_value_with_a_newline_or_a_control_character_gives_one_line
audit_mask() {
    local -x LC_ALL=C
    local s="$1" i n="${#1}" k head tail
    local -a starts=()
    for ((i = 0; i < n; i++)); do
        if [ "$i" -eq 0 ] || [[ ${s:i:1} != [$'\x80'-$'\xbf'] ]]; then starts+=("$i"); fi
    done
    k="${#starts[@]}"
    if [ "$k" -lt "$AUDIT_MASK_MIN" ]; then
        _audit_stars "$k"
        return 0
    fi
    head="${s:0:${starts[AUDIT_MASK_HEAD]}}"
    tail="${s:${starts[k - AUDIT_MASK_TAIL]}}"
    _audit_stars "$((k - AUDIT_MASK_HEAD - AUDIT_MASK_TAIL))"
    REPLY="${head//[[:cntrl:]]/?}$REPLY${tail//[[:cntrl:]]/?}"
}

# ^ invariant args = path, the values flagged in new path names; sets REPLY = the path with each value masked and control characters as ?
# ^ security a path finding names its value in the path => no printed path holds it whole, in any scope
# ^ why a quoted "$v" pattern, not a bare one; bash matches a quoted pattern literally; test:test_a_flagged_value_inside_a_path_is_shown_masked
audit_path_shown() {
    local -x LC_ALL=C
    local shown="$1" v
    shift
    for v in "$@"; do
        if [ -z "$v" ]; then continue; fi
        audit_mask "$v"
        shown="${shown//"$v"/"$REPLY"}"
    done
    REPLY="${shown//[[:cntrl:]]/?}"
}
