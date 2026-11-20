#!/usr/bin/env bash
# Renders the browser chain headlessly and diffs the plug-in chain against it,
# sample for sample. Needs the render_compare target built:
#   cmake --build native/build --target render_compare
#
# Usage: native/Tests/render_compare.sh [out-dir] [--profiles | --presets | <profile>]
#   no argument -> the diagnostic profiles and the factory-program matrix
#   --profiles  -> only the diagnostic profiles: 48 kHz, 2 s each
#   --presets   -> only the factory programs at every host rate and oversampling
#   <profile>   -> bypass | bare | nomb | nopitch | nostrength | nobands | noformant
#                  | default
#
# The two halves of the sound regression render the same factory programs, rates
# and oversampling factors: golden_audio_test fingerprints them natively and this
# compares them against the browser chain. The matrix is not repeated here — the
# comparator prints it from FactoryPresetParams.h — so a rate or factor added to
# one half cannot be left behind by the other. A program's parameters are written
# by native/Tests/render_compare.cpp from FactoryPresets.h, so the web render is
# the same program rather than a second transcription of it.
#
# Exit codes: 0 every case is within tolerance, 1 a case is outside it or the
# comparator was not built, 3 JavaScriptCore's jsc shell is not installed, so the
# browser half could not be rendered at all. A gate that runs this may treat 3 as
# a recorded skip; every other non-zero code is a failure.
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
out="${1:-/tmp/vx-render}"
only="${2:-}"
jsc="/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc"
compare="${RENDER_COMPARE:-$root/native/build/render_compare}"

[ -x "$jsc" ] || { echo "JavaScriptCore's jsc shell not found at $jsc" >&2; exit 3; }
[ -x "$compare" ] || {
  echo "build the comparator first: cmake --build native/build --target render_compare" >&2
  exit 1
}

# bypass: the dry path alone · bare: trims and limiter · then one stage at a
# time, up to the full chain with the defaults the panel ships
profiles=(bypass bare nomb nopitch nostrength nobands noformant default)

run_profiles=1
run_presets=1
single=""
case "$only" in
  "") ;;
  --profiles) run_presets=0 ;;
  --presets)  run_profiles=0 ;;
  *)          run_presets=0; single="$only" ;;
esac

mkdir -p "$out"
failed=0
total=0
cd "$root"

# The comparator prints one PASS or FAIL line per case, so a pass is one line and
# a failure is that line plus the diagnostics it only prints when the two chains
# disagree.
run_case() { # run_case <label> <status> <log>
  total=$((total + 1))
  if [ "$2" -eq 0 ]; then
    tail -1 "$3"
    return
  fi
  failed=1
  printf 'FAIL %s\n' "$1"
  sed 's/^/  /' "$3" | head -14
}

run_one() { # run_one <label> <dir> <jsc globals> [comparator arguments...]
  local label="$1" dir="$2" globals="$3"
  shift 3
  mkdir -p "$dir"
  # jsc's shell exposes no argv, so the run arrives in globals
  if ! "$jsc" -e "globalThis.__OUT__ = '$dir'; $globals load('tools/render-web-chain.js');" > "$dir/web.log" 2>&1; then
    run_case "$label" 1 "$dir/web.log"
    return
  fi
  "$compare" "$dir" "$@" > "$dir/compare.log" 2>&1
  run_case "$label" "$?" "$dir/compare.log"
}

if [ "$run_profiles" -eq 1 ]; then
  for profile in "${profiles[@]}"; do
    [ -z "$single" ] || [ "$single" = "$profile" ] || continue
    run_one "$profile" "$out/$profile" "globalThis.__PROFILE__ = '$profile';" "$profile"
  done
fi

if [ "$run_presets" -eq 1 ]; then
  cases_file="$out/cases.json"
  cases="$("$compare" --write-cases "$cases_file")" || {
    echo "could not write the sound-regression cases" >&2
    exit 1
  }
  while IFS=$'\t' read -r preset rate os; do
    [ -n "$preset" ] || continue
    run_one "$preset $rate Hz ${os}x" "$out/preset-${preset// /_}-$rate-${os}x" \
      "globalThis.__RATE__ = $rate; globalThis.__OS__ = $os; globalThis.__PRESET__ = '$preset'; globalThis.__CASES__ = '$cases_file';" \
      --preset "$preset" "$rate" "$os"
  done <<< "$cases"
fi

if [ "$failed" -eq 0 ]; then
  echo "all $total case(s) within 2e-4 of the browser chain"
else
  echo "at least one of $total case(s) is outside 2e-4 of the browser chain" >&2
fi
exit $failed
