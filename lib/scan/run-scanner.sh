#!/usr/bin/env bash
# ^ invariant started by hooks/secret-scan through lib/core/proc.sh => on Linux runner pid = its process group id, the group the hook's cleanup signals
set -u
set -o pipefail

LIBDIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
LIBROOT="${LIBDIR%/*}"
name="${1:-}"
case "$name" in
    trufflehog | betterleaks) ;;
    *) printf 'run-scanner: unknown scanner [%s]\n' "$name" >&2; exit 2 ;;
esac
[ "$#" -ge 3 ] || { printf 'run-scanner: expected 3 arguments plus any extra work dirs, got %s\n' "$#" >&2; exit 2; }

# shellcheck source=/dev/null
source "$LIBROOT/core/common.sh" || exit 1
# shellcheck source=/dev/null
source "$LIBDIR/scanners/$name.sh" || exit 1
# ^ order settings after the adapter lib => a settings-defined scan_<name> overrides it (used by tests/scan/test_hook.sh)
load_settings "${LIBROOT%/*}/settings" || exit 1

scan_dir="$2" work="$3"
shift 3
if [ "$name" = trufflehog ]; then
    "scan_$name" "$scan_dir" "$work" "$@"
    exit "$?"
fi

betterleaks_scan_inputs "$scan_dir" "$work" "$@"
