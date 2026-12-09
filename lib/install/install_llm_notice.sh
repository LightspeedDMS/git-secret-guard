# shellcheck shell=bash

# ^ invariant prints the first-use notice of the LLM check when the settings file records a notice_rev below GSG_LLM_NOTICE_REV; absent, unclear or old = 0
# ^ invariant writes nothing => the hook's first eligible commit shows the notice and claims it; a reinstall before the claim repeats it
# ^ invariant never fails the install; an unreadable notice file is one stderr note
install_llm_notice() {
    local rev=0 cli="${GSG_LLM_CLIS[0]}" display
    if llm_settings_read; then
        rev="$LLM_S_NOTICE_REV" cli="$LLM_S_CLI"
    fi
    if [ "$rev" -ge "$GSG_LLM_NOTICE_REV" ]; then return 0; fi
    if llm_adapter_display "$cli"; then display="$REPLY"; else display="$cli"; fi
    llm_notice_text "$display" || printf '%s: note: the LLM check notice %s cannot be read; run %s status\n' "$GSG_NAME" "$GSG_LLM_NOTICE_FILE" "$GSG_NAME" >&2
    return 0
}

# ^ security only llm-scan and llm-scan.last go, regular files, never a link => a user's file or a live save's lock folder is untouched
# ^ why keep llm-scan.lock and the llm-scan*.tmp.* names, not glob them; a name does not prove them ours or idle, docs/rarities.md
uninstall_llm_files() {
    local f
    for f in "$GSG_STATE_DIR/llm-scan" "$GSG_STATE_DIR/llm-scan.last"; do
        if [ -f "$f" ] && [ ! -L "$f" ]; then
            rm -f -- "$f" || { printf '%s: cannot remove %s\n' "$GSG_NAME" "$f" >&2; return 1; }
        fi
    done
}
