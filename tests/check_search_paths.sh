#!/usr/bin/env bash
# `nim c -r` must rebuild when a `--path` that config.nims computes from an
# environment variable names a different directory. Real compilers and real
# files throughout; nothing is mocked. The baseline is the same compiler
# without the search-path patch: it must still reuse the stale binary, which
# shows this check detects the defect rather than passing vacuously.
#
# Sources sit at fixed (content-addressed) paths, and every build writes its
# nimcache and binary under the output directory, so the retained cache
# records are reproducible.
set -euo pipefail
: "${WRAPPED_NIM:?}" "${UNWRAPPED_NIM:?}" "${BASELINE_NIM:?}" "${SEARCH_PATHS_OUTPUT:?}"
root=$(cd "$(dirname "$0")" && pwd)
fixture=$root/search-paths
mkdir -p "$SEARCH_PATHS_OUTPUT"
out=$(cd "$SEARCH_PATHS_OUTPUT" && pwd)
for compiler in "$WRAPPED_NIM" "$UNWRAPPED_NIM" "$BASELINE_NIM"; do
  test -x "$compiler"
done

# run <compiler> <label> <dep dir>: one `nim c -r` against the shared nimcache
# of <label>; prints the program's output.
run() {
  local compiler=$1 label=$2 dep=$3
  DEP_SRC=$fixture/$dep "$compiler" c -r --hints:off \
    --nimcache:"$out/$label-cache" --out:"$out/$label" "$fixture/proj/main.nim" \
    2>> "$out/$label.log"
}
# stamp <label>: identifies the retained build (output mtime + cache record).
stamp() {
  printf '%s %s\n' "$(stat -c %y "$out/$1")" "$(sha256sum < "$out/$1-cache/$1.json")"
}
expect() {
  local label=$1 step=$2 actual=$3 wanted=$4
  printf '%s %s: %s\n' "$label" "$step" "$actual" >> "$out/matrix.log"
  if [[ $actual != "$wanted" ]]; then
    echo "$label $step: expected '$wanted', got '$actual'" >&2
    return 1
  fi
}

for variant in wrapped unwrapped; do
  if [[ $variant == wrapped ]]; then compiler=$WRAPPED_NIM; else compiler=$UNWRAPPED_NIM; fi
  expect "$variant" "a" "$(run "$compiler" "$variant" a)" "dep=A"
  expect "$variant" "a->b" "$(run "$compiler" "$variant" b)" "dep=B"
  grep -F "\"$fixture/b\"" "$out/$variant-cache/$variant.json" > /dev/null
  grep -F "$fixture/b/dep.nim" "$out/$variant-cache/$variant.json" > /dev/null
  expect "$variant" "b->a" "$(run "$compiler" "$variant" a)" "dep=A"
  # Unchanged paths must still reuse the build: no rebuild on every run.
  before=$(stamp "$variant")
  expect "$variant" "a->a" "$(run "$compiler" "$variant" a)" "dep=A"
  # Compare in the shell: the stamp holds a wall-clock time, which must not
  # reach the retained (reproducible) evidence.
  after=$(stamp "$variant")
  expect "$variant" "a->a reused" "$([[ $after == "$before" ]] && echo yes || echo no)" yes
done

# Negative control: without the patch the second run reuses the binary that
# was built against directory a.
expect baseline "a" "$(run "$BASELINE_NIM" baseline a)" "dep=A"
expect baseline "a->b (stale)" "$(run "$BASELINE_NIM" baseline b)" "dep=A"
if grep -F "$fixture/b" "$out/baseline-cache/baseline.json" > /dev/null; then
  echo "baseline unexpectedly recorded directory b" >&2
  exit 1
fi
printf 'search-paths: 2 compilers x 4 fresh-or-reused runs, 1 stale baseline refusal\n' > "$out/result.txt"
