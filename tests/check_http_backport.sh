#!/usr/bin/env bash
# The HTTP corrections of packages/nim/http-backport, checked with the tests
# their upstream commits added (tests/http-backport; one is ours). Real
# compilers and real loopback sockets; nothing is mocked.
#
# The baseline is the same compiler over the same standard library without
# these patches. Every test must fail there, and for the expected reason: the
# defect itself, or the missing parameter where a commit adds one. Patches 04,
# 07, 09 and 10 are also taken out one at a time.
#
# The retained lines do not depend on timing. A failing run's own output names
# ports, so it is shown on an unexpected result and not retained.
set -euo pipefail
: "${WRAPPED_NIM:?}" "${UNWRAPPED_NIM:?}" "${BASELINE_LIB:?}" "${HTTP_BACKPORT_OUTPUT:?}"
: "${LIB_WITHOUT_04:?}" "${LIB_WITHOUT_07:?}" "${LIB_WITHOUT_09:?}" "${LIB_WITHOUT_10:?}"
root=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$HTTP_BACKPORT_OUTPUT"
out=$(cd "$HTTP_BACKPORT_OUTPUT" && pwd)
logs=$(mktemp -d)
trap 'rm -rf "$logs"' EXIT
test -x "$WRAPPED_NIM"
test -x "$UNWRAPPED_NIM"
test -f "$BASELINE_LIB/system.nim"

# What the baseline must report. "compile:" is an error of the compiler.
declare -A baseline=(
  [tasynchttpserver_protocol]="run: index out of bounds"
  [tasynchttpserver_readtimeout]="compile: readTimeout"
  [tasynchttpserver_smuggling]='run: "GET /admin '
  [thttpclient_redirect]="run: not h.hasKey(\"Authorization\")"
  [thttpclient_crlf]="run: await rejected(u)"
  [thttpclient_maxbody]="compile: maxBodySize"
  [thttpclient_multipart]="run: \$c.headers == before"
)
tests=(tasynchttpserver_protocol tasynchttpserver_readtimeout tasynchttpserver_smuggling
  thttpclient_crlf thttpclient_maxbody thttpclient_multipart thttpclient_redirect)

# What the library without one patch must report: "<patch> <test> <text>".
singles=(
  '04 tasynchttpserver_smuggling rejected("Content-Length: 3\r\nTransfer-Encoding: chunked\r\n")'
  '07 thttpclient_crlf rejected(u, newHttpHeaders({name: "v"}))'
  '09 thttpclient_redirect not h.hasKey("Authorization")'
  "10 thttpclient_multipart \$c.headers == before"
)

# compile <label> <test> <compiler> [option...]
compile() {
  local label=$1 name=$2 compiler=$3
  shift 3
  "$compiler" c "$@" --hints:off --warnings:off --nimcache:"$out/$label-$name-cache" \
    --out:"$out/$label-$name" "$root/http-backport/$name.nim" > "$logs/$label-$name.compile" 2>&1
}

unexpected() {
  echo "$1 $2: $3" >&2
  cat "$logs/$1-$2".* >&2
  exit 1
}

for name in "${tests[@]}"; do
  compile wrapped "$name" "$WRAPPED_NIM" || unexpected wrapped "$name" "does not compile"
  compile refc "$name" "$WRAPPED_NIM" --mm:refc || unexpected refc "$name" "does not compile"
  compile unwrapped "$name" "$UNWRAPPED_NIM" --mm:arc || unexpected unwrapped "$name" "does not compile"
  for label in wrapped refc unwrapped; do
    timeout 90 "$out/$label-$name" > "$logs/$label-$name.run" 2>&1 ||
      unexpected "$label" "$name" "failed"
    echo "$label $name: PASS" >> "$out/matrix.log"
  done

  wanted=${baseline[$name]}
  if compile baseline "$name" "$UNWRAPPED_NIM" --lib:"$BASELINE_LIB"; then
    [[ $wanted == "run: "* ]] || unexpected baseline "$name" "compiled, expected '$wanted'"
    if timeout 90 "$out/baseline-$name" > "$logs/baseline-$name.run" 2>&1; then
      unexpected baseline "$name" "passed, expected '$wanted'"
    fi
    grep -qF -- "${wanted#run: }" "$logs/baseline-$name.run" ||
      unexpected baseline "$name" "failed, but not with '$wanted'"
  else
    [[ $wanted == "compile: "* ]] || unexpected baseline "$name" "does not compile"
    grep -qF -- "${wanted#compile: }" "$logs/baseline-$name.compile" ||
      unexpected baseline "$name" "does not compile, but not with '$wanted'"
  fi
  echo "baseline $name: FAIL as expected ($wanted)" >> "$out/matrix.log"
done

for single in "${singles[@]}"; do
  read -r number name wanted <<< "$single"
  library=LIB_WITHOUT_$number
  label=without-$number
  test -f "${!library}/system.nim"
  compile "$label" "$name" "$UNWRAPPED_NIM" --lib:"${!library}" ||
    unexpected "$label" "$name" "does not compile"
  if timeout 90 "$out/$label-$name" > "$logs/$label-$name.run" 2>&1; then
    unexpected "$label" "$name" "passed, expected '$wanted'"
  fi
  grep -qF -- "$wanted" "$logs/$label-$name.run" ||
    unexpected "$label" "$name" "failed, but not with '$wanted'"
  echo "$label $name: FAIL as expected ($wanted)" >> "$out/matrix.log"
done

# With TLS compiled in, the client must type-check as well.
"$UNWRAPPED_NIM" check -d:ssl --hints:off --warnings:off \
  "$root/http-backport/thttpclient_redirect.nim" > "$logs/ssl-check.compile" 2>&1 ||
  unexpected ssl check "the client does not compile with -d:ssl"
printf 'http-backport: 3 configurations x %s tests, %s baseline and %s single-patch failures reproduced\n' \
  "${#tests[@]}" "${#tests[@]}" "${#singles[@]}" > "$out/result.txt"
