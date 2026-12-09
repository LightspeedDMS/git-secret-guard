# shellcheck shell=bash

# ^ invariant the llm-scan lines come from static facts (settings file, locator verdict, outcome record) => the engine is never started
# ^ invariant no line here is a PROBLEM => neither command's exit status depends on the LLM check
LLM_ST_LEVEL=()
LLM_ST_TEXT=()

llm_status_add() {
    LLM_ST_LEVEL+=("$1")
    LLM_ST_TEXT+=("${2//[[:cntrl:]]/?}")
}

# ^ invariant REPLY = HH:MM of an epoch in local time
llm_status_clock() { printf -v REPLY '%(%H:%M)T' "$1"; }

# ^ invariant LLM_S_ROOTS = work tree, git dir and common dir of the current repository as the hook excludes them; empty outside one
# ^ invariant rc 1 = inside a repository with a folder git cannot name => no locate with a partial exclusion
llm_status_roots() {
    local inside top gitdir common
    LLM_S_ROOTS=()
    inside="$("${GSG_GIT:-git}" rev-parse --is-inside-work-tree 2>/dev/null)" || return 0
    gitdir="$("${GSG_GIT:-git}" rev-parse --absolute-git-dir 2>/dev/null)" || return 1
    common="$("${GSG_GIT:-git}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    LLM_S_ROOTS=("$gitdir" "$common")
    # ^ why --show-toplevel only inside a work tree, not always; a git dir or a bare repository makes it fail
    if [ "$inside" = true ]; then
        top="$("${GSG_GIT:-git}" rev-parse --show-toplevel 2>/dev/null)" || return 1
        LLM_S_ROOTS=("$top" "${LLM_S_ROOTS[@]}")
    fi
}

# ^ invariant REPLY = the descriptor's display name of the selected adapter, else its registry key
llm_status_name() {
    if ! llm_adapter_display "$LLM_S_CLI"; then REPLY="$LLM_S_CLI"; fi
}

llm_status_engine() {
    local display rc=0
    llm_status_name
    display="$REPLY"
    LLM_S_ROOTS=()
    if [ "${1:-machine}" = repo ] && ! llm_status_roots; then
        llm_status_add WARNING "on, $display not located; git cannot name this repository's folders"
        return 0
    fi
    llm_locate "$LLM_S_CLI" "${LLM_S_ROOTS[@]}" || rc=$?
    case "$rc" in
        0) llm_status_add ok "on, $display" ;;
        1) llm_status_add WARNING "on, $display not found" ;;
        *) llm_status_add WARNING "on, $display refused: $REPLY" ;;
    esac
}

llm_status_record() {
    local rc=0 level=info text
    llm_record_read || rc=$?
    case "$rc" in
        0) ;;
        1) return 0 ;;
        *)
            llm_status_add WARNING "last check unreadable; the next commit writes a new record"
            return 0
            ;;
    esac
    llm_status_clock "$LLM_R_TIME"
    text="last check $REPLY: $LLM_R_OUTCOME"
    case "$LLM_R_OUTCOME" in
        clean) level=ok ;;
        findings) text+=" ($LLM_R_FINDINGS)" ;;
        unavailable | invalid-answer | hook-error | allow-invalid) level=WARNING ;;
    esac
    if [ "$LLM_R_CAUSE" != none ] && llm_cause_text "$LLM_R_CAUSE"; then text+=" ($REPLY)"; fi
    llm_status_add "$level" "$text"
}

llm_status_cooldown() {
    local until name
    llm_cooldown_get "$LLM_S_CLI" || return 0
    llm_clock_text "$LLM_COOL_UNTIL" || return 0
    until="$REPLY"
    llm_status_name
    name="$REPLY"
    llm_cause_text "$LLM_COOL_CAUSE" || return 0
    llm_status_add WARNING "$name skipped until $until ($REPLY)"
}

# ^ invariant fills LLM_ST_LEVEL and LLM_ST_TEXT with the machine-level lines; an unclear settings file is one WARNING naming the repairing command
llm_status_facts() {
    local rc=0 fix="run git-secret-guard llm-scan enable or disable to write a new one"
    LLM_ST_LEVEL=() LLM_ST_TEXT=()
    llm_settings_read || rc=$?
    case "$rc" in
        0) ;;
        1)
            llm_status_add WARNING "the settings file cannot be read; $fix"
            return 0
            ;;
        *)
            llm_status_add WARNING "the settings file is not valid ($LLM_S_WHY); $fix"
            return 0
            ;;
    esac
    # ^ why timeout and last outcome print when off, not only when on; they are settings and history, the lookup and cooldown need an engine on
    if [ "$LLM_S_ENABLED" -eq 1 ]; then llm_status_engine "${1:-machine}"; else llm_status_add info off; fi
    llm_status_add info "timeout $LLM_S_TIMEOUT s"
    if [ "$LLM_S_ENABLED" -eq 1 ]; then llm_status_cooldown; fi
    llm_status_record
}

# ^ invariant adds the opt-out of the repository in the current directory; outside a repository, or when git cannot say, nothing is added
llm_status_repo() {
    "${GSG_GIT:-git}" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
    llm_optout_read
    case "$LLM_OPTOUT" in
        false) llm_status_add info "off for this repository (gsg.llmScan=false)" ;;
        unreadable) llm_status_add WARNING "gsg.llmScan of this repository cannot be read; set it to true or false" ;;
    esac
}

# ^ invariant llm_status_emit CALLBACK PREFIX = CALLBACK level PREFIX+text per collected line; the one loop behind status and both doctor outputs
llm_status_emit() {
    local i
    for i in "${!LLM_ST_LEVEL[@]}"; do
        "$1" "${LLM_ST_LEVEL[i]}" "$2${LLM_ST_TEXT[i]}"
    done
}

llm_status_print() { status_line "$1" llm-scan "$2"; }

llm_status_lines() {
    llm_status_facts repo
    llm_status_repo
    status_section llm-scan
    llm_status_emit llm_status_print ""
}

llm_doctor_lines() {
    llm_status_facts
    llm_status_emit doctor_machine_line "llm-scan: "
}

# ^ invariant a line only when the machine verdict finds the engine and this repository's exclusion hides it; no line for any other combination
llm_doctor_repo_engine() {
    local name
    llm_settings_read || return 0
    [ "$LLM_S_ENABLED" -eq 1 ] || return 0
    llm_locate "$LLM_S_CLI" >/dev/null || return 0
    llm_status_name
    name="$REPLY"
    llm_status_roots || { llm_status_add WARNING "$name cannot be located here; git cannot name this repository's folders"; return 0; }
    llm_locate "$LLM_S_CLI" "${LLM_S_ROOTS[@]}" >/dev/null && return 0
    llm_status_add WARNING "$name is not found when this repository's folders are excluded"
}

# ^ invariant called inside the repository's directory with GSG_GIT = doctor's bounded git shim
llm_doctor_repo() {
    LLM_ST_LEVEL=() LLM_ST_TEXT=()
    llm_doctor_repo_engine
    llm_status_repo
    llm_status_emit doctor_repo_finding "llm-scan: "
}
