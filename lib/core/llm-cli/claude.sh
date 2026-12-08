# shellcheck shell=bash

llm_cli_claude_describe() {
    [ -n "${GSG_UNAME_S:-}" ] || return 1
    # shellcheck disable=SC2034 # descriptor outputs consumed by llm_locate
    LLM_CLI_DISPLAY=claude LLM_CLI_NAMES=(claude)
    LLM_CLI_KNOWN_DIRS=('HOME/.local/bin' 'HOME/.claude/local')
    if gsg_is_windows; then
        # shellcheck disable=SC2034 # Windows candidate names consumed by llm_locate
        LLM_CLI_NAMES=(claude.exe claude.cmd)
        LLM_CLI_KNOWN_DIRS+=('APPDATA/npm')
    else
        LLM_CLI_KNOWN_DIRS+=('HOME/.npm-global/bin' '/usr/local/bin')
        if [ "$GSG_UNAME_S" = Darwin ]; then LLM_CLI_KNOWN_DIRS+=('/opt/homebrew/bin'); fi
    fi
}
