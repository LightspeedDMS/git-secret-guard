# shellcheck shell=bash
# ^ invariant the Claude Code execution adapter (#132 C7); the hook only, after lib/scan/llm-run.sh; facts from doc:llm-scan.md#claude-code-adapter
# ^ security translates engine-written fields only; never the result text or the answer, both of them written by the model

# ^ why a minimum version, not a pin of checked versions; the CLI updates almost daily and a pin would switch the check off after each update
LLM_CLI_CLAUDE_MIN_VERSION=(2 1 336)

# ^ invariant llm_cli_claude_version_ok BIN JOB REG; JOB a fresh job dir, REG the launcher registry (llm_run_version_line)
# ^ invariant rc 0 = BIN --version names a version >= the minimum; rc 1 prints "version <x.y.z|unknown> not supported", digits and dots only
llm_cli_claude_version_ok() {
    local line i got want re='^([0-9]{1,6})\.([0-9]{1,6})\.([0-9]{1,6}) \(Claude Code\)$'
    line="$(llm_run_version_line "$1" "$2" "$3")" || line=""
    if ! gsg_re "$line" "$re"; then
        printf 'version unknown not supported\n'
        return 1
    fi
    for i in 0 1 2; do
        got=$((10#${BASH_REMATCH[i + 1]})) want="${LLM_CLI_CLAUDE_MIN_VERSION[i]}"
        if [ "$got" -gt "$want" ]; then return 0; fi
        if [ "$got" -lt "$want" ]; then
            printf 'version %s.%s.%s not supported\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
            return 1
        fi
    done
    return 0
}

# ^ external --json-schema takes the schema text, a path fails; a .cmd shim's %* ends an argument at a newline => jq -c, one line (T0, T8)
# ^ invariant fills LLM_CLI_ARGV with the #132 Isolation row; model and effort fixed here, never the CLI's defaults or the user's settings
llm_cli_claude_argv() {
    local schema
    schema="$("$JQ_BIN" -c . "$2")" || return 1
    if [ -z "$schema" ] || [[ $schema == *$'\n'* ]]; then return 1; fi
    # shellcheck disable=SC2034 # read by llm_run_start
    LLM_CLI_ARGV=(-p --tools "" --setting-sources "" --strict-mcp-config --disable-slash-commands --no-session-persistence
        --output-format json --model sonnet --effort low --system-prompt-file "$1" --json-schema "$schema")
}

# ^ why USER passed, not dropped; the macOS desktop keychain login fails without it (the maintainer's desktop run)
# ^ external auto-memory loads despite the flags; MAX_RETRIES=0 ends a 429, 529 or 401 after 1 request, not 11 over 180 s (T0)
# ^ security Bedrock, Vertex and base-URL variables stay out; such a login fails open as unavailable
llm_cli_claude_env() {
    # shellcheck disable=SC2034 # read by llm_run_start
    LLM_CLI_ENV_PASS=(USER CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY CLAUDE_CONFIG_DIR HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy
        no_proxy NODE_EXTRA_CA_CERTS SSL_CERT_FILE SSL_CERT_DIR)
    # shellcheck disable=SC2034 # read by llm_run_start
    LLM_CLI_ENV_SET=(CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 CLAUDE_CODE_MAX_RETRIES=0)
}

# ^ invariant jq -R -s with try fromjson classifies arbitrary stdout, even empty input; a jq failure is internal
# ^ external T0 credit-balance HTTP 400 reports invalid_request_error and terminal_reason api_error; 429 gives no rate vs usage distinction
# ^ security availability uses engine fields only; no_credential = no login; 401 or authentication_error = refused token
# shellcheck disable=SC2016 # a jq program, $e is a jq variable
LLM_CLI_CLAUDE_CLASSIFY_JQ='(try fromjson catch null) as $e
| if ($e | type) != "object" or $e.type != "result" or ($e.is_error | type) != "boolean" then "shape"
  elif $e.api_error == "no_credential" or $e.api_error_status == 401 or $e.api_error_type == "authentication_error" then "login"
  elif $e.api_error_status == 429 or $e.api_error_type == "rate_limit_error" then "rate-limit"
  elif $e.is_error and $e.api_error_status == 400 and $e.api_error_type == "invalid_request_error"
    and $e.terminal_reason == "api_error" then "quota"
  elif $e.api_error_type == "overloaded_error" or (($e.api_error_status | type) == "number" and $e.api_error_status >= 500 and $e.api_error_status < 600)
    then "provider-down"
  elif $e.is_error and $e.terminal_reason == "api_error" and $e.api_error_status == null and $e.api_error_type == null
    and ($e.api_error == null or $e.api_error == "connection_failed") then "network"
  elif $e.is_error then "error"
  elif ($e.structured_output | type) != "object" then "noanswer"
  else "answer" end'

# ^ invariant prints valid, or unavailable <cause> with the cause from the envelope's own fields; rc 1 with no line = our failure (jq)
# ^ invariant decision (#132) network = connection_failed (2.1.340 dead proxy) or no status and no cause; other engine errors, no answer object = broken
# ^ invariant ERR_FILE ($2) carries no signal for this CLI (T0 saw stderr empty in every availability case); no reset field is known
llm_cli_claude_classify() {
    local token
    token="$("$JQ_BIN" -R -s -r "$LLM_CLI_CLAUDE_CLASSIFY_JQ" "$1" 2>/dev/null)" || return 1
    case "$token" in
        login | quota | rate-limit | provider-down | network) printf 'unavailable %s\n' "$token" ;;
        shape | error | noanswer) printf 'unavailable broken\n' ;;
        answer)
            if [ "$3" = 0 ]; then printf 'valid\n'; else printf 'unavailable broken\n'; fi
            ;;
        *) return 1 ;;
    esac
}

# ^ external list price of claude-sonnet-5-5 (alias sonnet), US cents per million tokens; platform.claude.com/docs/en/about-claude/pricing, read 2026-12-12
LLM_CLI_CLAUDE_EST_PRICE_IN=200
LLM_CLI_CLAUDE_EST_PRICE_OUT=1000
# ^ external measured 2026-12-12, CLI 2.1.346, 6 calls of 2.7 to 42.6 KB chunks; tokens of one pass = 8875 + bytes / 2.10 (docs/llm-cli-adapters.md)
LLM_CLI_CLAUDE_EST_BYTES_PER_TOKEN_X10=21
LLM_CLI_CLAUDE_EST_CALL_TOKENS=8900
# ^ external same run; 3 of 6 calls took a third turn and read the input twice => mean 1.5 passes; output 78 to 96 tokens without findings
LLM_CLI_CLAUDE_EST_PASSES_X10=15
LLM_CLI_CLAUDE_EST_OUT_TOKENS=100
# ^ see doc:llm-scan.md#limits-and-commit-outcomes, 9.7 s = the top of the #133 benchmark's p95 per commit
LLM_CLI_CLAUDE_EST_P95_X10=97

# ^ invariant prints bytes per token x10, prompt tokens per call, passes x10, output tokens per call, cents per Mtok in and out, p95 seconds x10
llm_cli_claude_estimate() {
    printf '%s %s %s %s %s %s %s\n' "$LLM_CLI_CLAUDE_EST_BYTES_PER_TOKEN_X10" "$LLM_CLI_CLAUDE_EST_CALL_TOKENS" "$LLM_CLI_CLAUDE_EST_PASSES_X10" \
        "$LLM_CLI_CLAUDE_EST_OUT_TOKENS" "$LLM_CLI_CLAUDE_EST_PRICE_IN" "$LLM_CLI_CLAUDE_EST_PRICE_OUT" "$LLM_CLI_CLAUDE_EST_P95_X10"
}

# ^ invariant writes the envelope's structured_output object to ANSWER_FILE ($2); the generic checker never sees the envelope
llm_cli_claude_extract() {
    "$JQ_BIN" -c '.structured_output | if type == "object" then . else error("no answer object") end' "$1" >"$2" 2>/dev/null && [ -s "$2" ]
}
