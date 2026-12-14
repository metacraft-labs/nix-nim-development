#!/usr/bin/env bash
# runquota-bridge.sh -- put a heavy, finite build command under a RunQuota lease when one is available.
#
#   runquota-bridge.sh run [FLAGS] -- CMD [ARG...]    CMD takes a width flag; `runquota run` adds it
#
# It `exec`s either `runquota run FLAGS -- CMD` or plain `CMD`, so the command's output and exit
# status are untouched (a captured stdout, such as `nix build --print-out-paths`, still holds only
# what CMD printed) and, where RunQuota is absent, the command runs exactly as it did before.
#
# WHY. Several checkouts and agent sessions share each host, and every `nix build` assumed every core
# was its own (`max-jobs` x `cores` from nix.conf), so together they oversubscribed it. Under a lease
# the build takes its slots from the host's shared budget, waits its turn, and runs at the granted
# width: the `nix` adapter of `runquota run` inserts `--max-jobs 1 --cores N` right after `build`
# (an explicit --max-jobs/-j or --cores is kept while jobs x cores fits the grant, and lowered to it
# otherwise: `--cores 4` under a 3-slot grant runs as `--cores 3`). The idiom is documented in
# reprobuild/docs/user-guide/runquota-in-justfiles.md. This repository has no Justfile; its heavy
# local builds are the build and forced rebuild of tests/check_artifact_reproducibility.py, which
# calls this script with `--width` equal to the `--cores` it passes nix.
#
# CONTROL. RQ unset     auto: bridge when the installed `runquota` has the `run` verb
#          RQ=          (empty) off: run CMD directly
#          RQ="PREFIX"  any other value replaces `runquota run FLAGS --`, e.g.
#                       RQ="runquota run --width 2 --" pins a width
#
# PROBE THE VERB, NOT THE BINARY. A `runquota` that predates `run` prints its usage and exits 0 rather
# than rejecting the word, so a bridged build would "pass" without running anything. `--adapter list`
# prints a table starting `adapters` only on a build that has the verb, and takes no lease.
#
# Wrap the command that does the work: the lease is held for the command's whole life.
set -uo pipefail

_rq_run_available() {
  command -v runquota >/dev/null 2>&1 || return 1
  # Captured, not piped into `grep -q`: under pipefail grep's early exit would SIGPIPE the writer and
  # read as "verb absent".
  local out
  out="$(runquota run --adapter list 2>/dev/null </dev/null)" || true
  case "$out" in adapters*|*$'\n'adapters*) return 0 ;; esac
  return 1
}

verb="${1:-}"
if [ "$verb" != run ]; then
  echo "usage: runquota-bridge.sh run [FLAGS] -- CMD [ARG...]" >&2
  exit 2
fi
shift

flags=()
while [ $# -gt 0 ] && [ "$1" != "--" ]; do flags+=("$1"); shift; done
[ "${1:-}" = "--" ] || { echo "runquota-bridge.sh: missing '--' before the command" >&2; exit 2; }
shift
[ $# -gt 0 ] || { echo "runquota-bridge.sh: missing command" >&2; exit 2; }

if [ "${RQ+set}" = set ]; then
  if [ -n "$RQ" ]; then
    # shellcheck disable=SC2086  # the prefix is a command line on purpose
    exec $RQ "$@"
  fi
  exec "$@"
fi
if _rq_run_available; then
  exec runquota run ${flags[@]+"${flags[@]}"} -- "$@"
fi
exec "$@"
