#!/usr/bin/env bash
# ^ invariant #87 design §5.1; run by lib/install/install_system_gen.sh:sys_gen_exec_check as an ordinary account, env -i, cwd /, stdin /dev/null
# ^ invariant prints ok, or one fail<TAB>path<TAB>status line per tool failing to run; the parent validates the shape and names the cause
set -u
# ^ why stderr into stdout, not left alone; both callers drop stderr (the Windows worker too) => a bash error of the check reached nobody (#190 r7)
exec 2>&1
SHARE="${1:-}"
case "$SHARE" in
    /*) ;;
    *) printf 'fail\t%s\t2\n' "the share argument" && exit 1 ;;
esac
# shellcheck source=lib/core/common.sh
source "$SHARE/lib/core/common.sh" || { printf 'fail\t%s\t2\n' "$SHARE/lib/core/common.sh"; exit 1; }
load_settings "$SHARE/settings" >/dev/null 2>&1 || { printf 'fail\t%s\t2\n' "$SHARE/settings"; exit 1; }
# ^ coupled hooks/secret-scan; GNUBIN_DIR first, a bad one fails => the check runs the hook's tools (#189 D3, macOS 12 has no /usr/bin/sha256sum)
if [ -n "${GNUBIN_DIR:-}" ]; then
    if gnubin_dir_unusable; then printf 'fail\t%s\t2\n' "$SHARE/settings" && exit 1; fi
    PATH="$GNUBIN_DIR:$PATH"
fi
bad=0
killer="setsid:${SETSID_BIN:-}"
if gsg_is_windows; then killer="taskkill:${TASKKILL_BIN:-}"; fi
for pair in "jq:${JQ_BIN:-}" "trufflehog:${TRUFFLEHOG_BIN:-}" "betterleaks:${BETTERLEAKS_BIN:-}" "$killer" "timeout:${TIMEOUT_BIN:-}"; do
    label="${pair%%:*}" path="${pair#*:}"
    if tool_unusable "$label" "$path" >/dev/null; then
        printf 'fail\t%s\t127\n' "${path:-$label}"
        bad=1
        continue
    fi
    rc=0
    case "$label" in
        trufflehog) "$path" --no-update --version >/dev/null 2>&1 || rc=$? ;;
        betterleaks) "$path" version >/dev/null 2>&1 || rc=$? ;;
        taskkill) MSYS_NO_PATHCONV=1 "$path" '/?' >/dev/null 2>&1 || rc=$? ;;
        *) "$path" --version >/dev/null 2>&1 || rc=$? ;;
    esac
    if [ "$rc" -ne 0 ]; then
        printf 'fail\t%s\t%s\n' "$path" "$rc"
        bad=1
    fi
done
if ! rule_file_hash_check "$SHARE/lib/scan/betterleaks-rule.toml" >/dev/null; then
    printf 'fail\t%s\t1\n' "$SHARE/lib/scan/betterleaks-rule.toml"
    bad=1
fi
if [ "$bad" -eq 0 ]; then printf 'ok\n'; fi
exit "$bad"
