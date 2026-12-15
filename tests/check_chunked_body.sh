#!/usr/bin/env bash
# asynchttpserver must hold a chunked request body to `maxBody`, and
# httpclient must refuse a response chunk size that does not fit in an int.
# Real compilers, real loopback sockets; nothing is mocked. The baseline is
# the same compiler without the two standard-library patches: it must still
# show both defects, which shows this check detects them rather than passing
# vacuously, while its unaffected cases (bodies within the limit, and
# Content-Length framing) must pass, so the baseline's failures come from the
# missing bound and not from a broken fixture.
#
# Sources sit at fixed (content-addressed) paths, and every build writes its
# nimcache and binary under the output directory, so the retained cache
# records are reproducible. Each case prints one line whose bytes do not
# depend on timing.
set -euo pipefail
: "${WRAPPED_NIM:?}" "${UNWRAPPED_NIM:?}" "${BASELINE_NIM:?}" "${CHUNKED_BODY_OUTPUT:?}"
root=$(cd "$(dirname "$0")" && pwd)
fixture=$root/chunked-body/chunked_body_bound.nim
mkdir -p "$CHUNKED_BODY_OUTPUT"
out=$(cd "$CHUNKED_BODY_OUTPUT" && pwd)
for compiler in "$WRAPPED_NIM" "$UNWRAPPED_NIM" "$BASELINE_NIM"; do
  test -x "$compiler"
done

cases=(chunked-within-limit content-length-limit oversized-chunk endless-chunks
       client-chunk-overflow negative-chunk)
declare -A fixed=(
  [chunked-within-limit]="chunked-within-limit: PASS status=HTTP/1.1 200 OK"
  [content-length-limit]="content-length-limit: PASS at=HTTP/1.1 200 OK over=HTTP/1.1 413 Request Entity Too Large"
  [oversized-chunk]="oversized-chunk: PASS status=HTTP/1.1 413 Request Entity Too Large heap-growth=<64MiB"
  [endless-chunks]="endless-chunks: PASS status=HTTP/1.1 413 Request Entity Too Large fed=<=8KiB"
  [client-chunk-overflow]="client-chunk-overflow: PASS ProtocolError: Invalid chunk size: 10000000000000005"
  [negative-chunk]="negative-chunk: PASS status=HTTP/1.1 413 Request Entity Too Large"
)
# Without the patches: no response to the oversized chunk while its buffer is
# allocated, every chunk read up to the client's cap, and the overflowing
# size read as 5, and a negative chunk size read (the server's connection task
# fails; which defect it reports is the runtime's, so only its form is fixed).
declare -A baseline=(
  [chunked-within-limit]="${fixed[chunked-within-limit]}"
  [content-length-limit]="${fixed[content-length-limit]}"
  [oversized-chunk]="oversized-chunk: FAIL status=<none within 2000 ms> heap-growth=>=64MiB"
  [endless-chunks]="endless-chunks: FAIL status=<none> fed=256KiB"
  [client-chunk-overflow]="client-chunk-overflow: FAIL body=hello"
  [negative-chunk]="negative-chunk: FAIL status=<*>"
)

# verify <compiler> <label> <expectations array name>
verify() {
  local compiler=$1 label=$2
  local -n wanted=$3
  "$compiler" c --hints:off --nimcache:"$out/$label-cache" --out:"$out/$label" \
    "$fixture" > "$out/$label.log" 2>&1 || { cat "$out/$label.log" >&2; return 1; }
  local name line rc passed
  for name in "${cases[@]}"; do
    rc=0
    line=$(timeout 60 "$out/$label" "$name" 2>> "$out/$label.log") || rc=$?
    printf '%s %s (rc=%s)\n' "$label" "$line" "$rc" >> "$out/matrix.log"
    # An expectation is matched as a glob: only the baseline's negative-chunk
    # line uses one (`*`); every other one is literal text.
    if [[ $line != ${wanted[$name]} ]]; then
      echo "$label $name: expected '${wanted[$name]}', got '$line'" >&2
      return 1
    fi
    # PASS lines exit 0; a FAIL line must come with a failing status.
    if [[ $line == *": PASS "* ]]; then passed=yes; else passed=no; fi
    if [[ $passed == yes && $rc != 0 || $passed == no && $rc != 1 ]]; then
      echo "$label $name: status $rc does not match '$line'" >&2
      return 1
    fi
  done
}

verify "$WRAPPED_NIM" wrapped fixed
verify "$UNWRAPPED_NIM" unwrapped fixed
verify "$BASELINE_NIM" baseline baseline
printf 'chunked-body: 2 compilers x 6 bounded cases, 4 baseline defects reproduced\n' \
  > "$out/result.txt"
