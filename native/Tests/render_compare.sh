#!/usr/bin/env bash
# Renders the browser chain headlessly and diffs the plug-in chain against it,
# sample for sample. Needs the render_compare target built:
#   cmake --build native/build --target render_compare
#
# Usage: native/Tests/render_compare.sh [out-dir] [profile]
#   no profile  -> runs the whole suite below and summarises
#   profile     -> bypass | bare | nomb | nopitch | nostrength |
#                  nobands | noformant | default
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
out="${1:-/tmp/vx-render}"
only="${2:-}"
jsc="/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc"

[ -x "$jsc" ] || { echo "JavaScriptCore's jsc shell not found at $jsc" >&2; exit 1; }
[ -x "$root/native/build/render_compare" ] || {
  echo "build the comparator first: cmake --build native/build --target render_compare" >&2
  exit 1
}

# bypass: the dry path alone · bare: trims and limiter · then one stage at a
# time, up to the full chain with the defaults the panel ships
suite=(bypass bare nomb nopitch nostrength nobands noformant default)
[ -n "$only" ] && suite=("$only")

failed=0
cd "$root"
for profile in "${suite[@]}"; do
  dir="$out/$profile"
  mkdir -p "$dir"
  # jsc's shell exposes no argv, so the destination and profile go in globals
  "$jsc" -e "globalThis.__OUT__ = '$dir'; globalThis.__PROFILE__ = '$profile'; load('tools/render-web-chain.js');" > /dev/null
  report="$("$root/native/build/render_compare" "$dir" "$profile")"
  status=$?
  printf '%s\n' "$report" | grep -E 'max \||PASS|FAIL' | sed 's/^/  /'
  printf '%-11s %s\n' "$profile" "$([ $status -eq 0 ] && echo ok || echo FAILED)"
  [ $status -eq 0 ] || failed=1
done

if [ $failed -eq 0 ]; then
  echo "all ${#suite[@]} profile(s) within 1e-4 of the browser chain"
else
  echo "at least one profile is outside 1e-4 of the browser chain" >&2
fi
exit $failed
