# shellcheck shell=bash

# shellcheck disable=SC2034 # consumed by llm_locate and adapter selection callers
GSG_LLM_CLIS=(
    claude
)

# ^ invariant rc 0 = $1 is a name in GSG_LLM_CLIS; the one membership check of the locator, the settings library and the CLI
llm_cli_registered() {
    local name
    for name in "${GSG_LLM_CLIS[@]}"; do
        if [ "$name" = "$1" ]; then return 0; fi
    done
    return 1
}
