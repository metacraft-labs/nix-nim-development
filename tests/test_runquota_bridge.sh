#!/usr/bin/env bash
# test_runquota_bridge
#
# RQE-M6b: the heavy local builds of this repository, the build and forced rebuild that
# tests/check_artifact_reproducibility.py runs per check, each take a RunQuota lease of exactly the
# `--cores` they pass nix, instead of assuming the host is theirs. A build that lost its bridge still
# PASSES (it just takes no share of the budget), so only a test of the bound itself can notice. This
# is that test.
#
# WHAT IS REAL. A private `runquotad` (small CPU budget, socket in a scratch directory,
# RUNQUOTA_SOCKET + RUNQUOTA_ENDPOINT_SCOPE=private, so no other daemon is touched); the REAL
# `runquota run` with its REAL `nix` adapter; the REAL scripts/runquota-bridge.sh; and the REAL
# tests/check_artifact_reproducibility.py, run end to end by several sessions at once. The script is
# copied into a scratch tree (so the negative control can edit the copy); scripts/ is symlinked, so
# the bridge under test is the real one.
#
# WHAT IS STUBBED, AND WHY. `nix` is a shim first on PATH. The real builds compile and run the Nim
# checks twice each (long, and the unit under test is WHICH commands reach the bridge and WITH WHAT
# ARGUMENTS, not what nix does). The shim answers `eval` with a derivation path and `path-info` with
# a directory holding the retention census the script reads; for `build` it records argv and
# RUNQUOTA_RUN_WIDTH, then starts one `sleep $STUB_SLEEP` per slot nix would use (max-jobs x cores)
# and holds them all together until every one is running and the /proc sampler has made a full pass
# after that (at least 0.25 s), then ends them. STUB_SLEEP is unique to this run (derived from its
# pid), so sampling /proc by exact command line counts this run's slots only, even when another copy
# of a test of this shape runs on the same host. Not exercised: real nix, and Nix's --rebuild
# comparison itself.
#
# TIMING. Nothing here depends on how the host schedules the test: a build holds all its slots
# together until the /proc sampler has made a full pass that began after they were up, and the
# sessions start only after the sampler's first pass. In the RQ= and --mutate controls the first two
# builds also wait for each other, holding their slots, so the controls exceed the budget by
# construction.
#
# LIMITS OF ITS PROCESS HANDLING. An interrupt stops what this script started by walking parent
# links from the processes it recorded (stop_tree), so a descendant that was reparented away from
# them first (a double fork, or a child whose parent exited) is not found and is left running. Only
# the concurrent sessions of a measurement are bounded in time (RQB_SESSION_TIMEOUT): the single
# foreground calls of `check` elsewhere in the test have no time limit, and a hung one hangs the
# test.
#
# WHAT IT ASSERTS
#   1. static: every list in tests/*.py that holds the words "nix", "build" (parsed with Python's
#      ast, so a list split over lines counts) starts with *RQ_BRIDGE, and the lease is 1:CORES;
#   2. one check: both builds run under a lease, with --cores equal to the grant and the rest of
#      argv unchanged, and the script still passes;
#   3. N sessions at once never exceed the budget, and some instant has more than one slot in use
#      (so the bound is not met by running nothing);
#   3b. on a budget of ONE cpu the check is still admitted and passes, at --cores 1 (a fixed
#      `--width 2` was refused there: "no lease at width 2 or above", and nix never ran);
#   4. a failing build still fails the script;
#   5. controls: RQ= is off, a runquota lacking the verb is not used, no runquota on PATH runs nix
#      unchanged;
#   6. NEGATIVE CONTROL (--mutate): the bridge is deleted from a copy of the script and the same
#      measurement must then exceed the budget. Prints "MUTATION KILLED" when it does.
#
# Needs runquota and runquotad on PATH; the dev shell (`nix develop`) provides them. CI runs it, and
# --mutate after it, in that shell (the runquota-bridge job of .github/workflows/ci.yml).
# Usage: tests/test_runquota_bridge.sh [--mutate]
set -uo pipefail

MUTATE=0
[ "${1:-}" = "--mutate" ] && MUTATE=1
REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
BUDGET=3
# The RQ= and --mutate controls must exceed the budget by construction, not by timing: an
# unbounded build here is --cores CORES, and their first RV_MIN=2 builds rendezvous (see the stub),
# so they hold 2 x CORES slots at once.
# CORES is read from the script under test, so a change of its width cannot silently weaken them.
CORES="$(sed -n 's/^CORES = \([0-9][0-9]*\)$/\1/p' "$REPO_ROOT/tests/check_artifact_reproducibility.py")"
[ -n "$CORES" ] || { echo "test_runquota_bridge: no CORES = N in check_artifact_reproducibility.py" >&2; exit 2; }
[ $((2 * CORES)) -gt "$BUDGET" ] || { echo "test_runquota_bridge: 2 builds x $CORES slots must exceed BUDGET" >&2; exit 2; }
SESSIONS=6
# How long the sessions of one measurement may run before they are stopped and it fails. They take
# seconds; the bound exists so that a hung `runquota run` or build fails the test instead of hanging it.
SESSION_TIMEOUT="${RQB_SESSION_TIMEOUT:-300}"
case "$SESSION_TIMEOUT" in
  ''|*[!0-9]*|0*) echo "test_runquota_bridge: RQB_SESSION_TIMEOUT must be a positive integer of seconds, not [$SESSION_TIMEOUT]" >&2; exit 2 ;;
esac
PASS=0; FAILED=0
pass() { PASS=$((PASS + 1)); echo "  ok   $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  FAIL $1"; }
die() { echo "test_runquota_bridge: $*" >&2; exit 2; }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected [$2], got [$3])"; fi; }
assert_ge() { if [ "$3" -ge "$2" ]; then pass "$1 ($3 >= $2)"; else fail "$1 (expected >= $2, got $3)"; fi; }
assert_le() { if [ "$3" -le "$2" ]; then pass "$1 ($3 <= $2)"; else fail "$1 (expected <= $2, got $3)"; fi; }
assert_contains() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 (missing [$2] in [$3])" ;; esac; }

command -v runquota >/dev/null || die "runquota and runquotad are required on PATH"
command -v runquotad >/dev/null || die "runquota and runquotad are required on PATH"
PY="$(command -v python3)" || die "python3 is required"

# A Unix socket path is limited to ~100 bytes: keep the scratch directory under a short parent.
S="$(mktemp -d "/tmp/rqd.XXXXXX")" || die "mktemp failed"
DAEMON_PID=""; DAEMON1_PID=""
# stop_daemon PID SOCKET: stop a daemon this script started, and only if the pid still names its
# socket: TERM, up to 5 s for it to exit (a zombie has exited; it is this script's child), then KILL.
stop_daemon() {
  local pid="$1" sock="$2" st
  [ -n "$pid" ] || return 0
  ps -o args= -p "$pid" 2>/dev/null | grep -q -- "--socket $sock" || return 0
  kill "$pid" 2>/dev/null
  for _ in $(seq 50); do
    st="$(ps -o stat= -p "$pid" 2>/dev/null)"
    case "$st" in ''|Z*) return 0 ;; esac
    sleep 0.1
  done
  kill -9 "$pid" 2>/dev/null
}
# --- processes started during a measurement -------------------------------------------------------
# measure_peak runs the sampler and the sessions in the background. Each is recorded here as
# "<pid> <start time>", so cleanup can stop the ones still running when the script is interrupted:
# a Ctrl-C does not reach them (a non-interactive shell starts background jobs with SIGINT ignored),
# and TERM is delivered to this script only.
PIDDIR="$S/pids"
mkdir -p "$PIDDIR" || die "mkdir"
# start_of PID: set START to the process's start time (field 22 of /proc/PID/stat, proc(5)); with
# the pid it names one process, where a pid alone may name a later process once this one is gone.
# Fails when there is no such process or it is a zombie (it has exited and only waits to be reaped).
# Builtins only (no command substitution, no fork), so measure_into can call it while it holds
# INT and TERM.
start_of() {
  local s f
  START=""
  { read -r s <"/proc/$1/stat"; } 2>/dev/null || return 1
  s="${s##*) }"   # drop "pid (comm) ": comm may hold spaces, and ends at the last ") "
  read -r -a f <<<"$s"
  [ "${f[0]:-}" != Z ] && [ -n "${f[19]:-}" ] || return 1
  START="${f[19]}"
}
# is_running PID START: PID still names the process that started at START.
is_running() { start_of "$1" && [ "$START" = "$2" ]; }
# record_pid NAME PID / forget_pid NAME...: note, or drop the note of, a process cleanup must stop.
record_pid() { start_of "$2" && echo "$2 $START" >"$PIDDIR/$1"; return 0; }
forget_pid() { local n; for n in "$@"; do rm -f "$PIDDIR/$n"; done; }
# recorded_running NAME: the process recorded as NAME is still running.
recorded_running() {
  local pid st
  [ -f "$PIDDIR/$1" ] && read -r pid st <"$PIDDIR/$1" && is_running "$pid" "$st"
}
# stop_recorded_one NAME: stop the process recorded as NAME, and what it started, if it still runs.
stop_recorded_one() {
  local pid st
  [ -f "$PIDDIR/$1" ] && read -r pid st <"$PIDDIR/$1" && stop_tree "$pid" "$st"
  return 0
}
# stop_tree PID [START]: stop PID and everything it started: TERM, up to 5 s for them to exit, then
# KILL. With START, only if PID still names the process that started then. Each process is stopped
# (SIGSTOP) before its children are listed, so none can start another unseen; the list is taken
# before any is ended, because a child whose parent has gone can no longer be found from it.
stop_tree() {
  local want="${2:-}" queue=("$1") procs=() p st i
  if [ -n "$want" ]; then is_running "$1" "$want" || return 0; fi
  while [ "${#queue[@]}" -gt 0 ]; do
    p="${queue[0]}"; queue=("${queue[@]:1}")
    start_of "$p" || continue
    kill -STOP "$p" 2>/dev/null || continue
    procs+=("$p:$START")
    # shellcheck disable=SC2207 # pids: no spaces or globs
    queue+=($(ps -o pid= --ppid "$p" 2>/dev/null))
  done
  [ "${#procs[@]}" -gt 0 ] || return 0
  for p in "${procs[@]}"; do kill -TERM "${p%%:*}" 2>/dev/null; done
  for p in "${procs[@]}"; do kill -CONT "${p%%:*}" 2>/dev/null; done
  for i in $(seq 50); do
    st=0
    for p in "${procs[@]}"; do is_running "${p%%:*}" "${p#*:}" && st=1; done
    [ "$st" = 0 ] && return 0
    sleep 0.1
  done
  for p in "${procs[@]}"; do is_running "${p%%:*}" "${p#*:}" && kill -KILL "${p%%:*}" 2>/dev/null; done
  return 0
}
# stop_recorded: stop every recorded process still running, with what it started.
stop_recorded() {
  local f pid st
  for f in "$PIDDIR"/*; do
    [ -f "$f" ] || continue
    read -r pid st <"$f" && stop_tree "$pid" "$st"
  done
}
cleanup() {
  # A second INT or TERM must not cut cleanup short: it would leave processes SIGSTOPped in the middle
  # of stop_tree, the daemon running and $S behind. The processes it starts inherit the ignore; none
  # of them needs either signal.
  trap '' INT TERM
  # Daemons are stopped on every exit, RQB_KEEP included: RQB_KEEP keeps the files, never a process.
  # (A kept run once left its daemon running for hours after its directory had been deleted.)
  # The sessions and the sampler go first: their `runquota run` clients talk to the daemon.
  stop_recorded
  stop_daemon "$DAEMON_PID" "$S/rq.sock"
  stop_daemon "$DAEMON1_PID" "$S/rq1.sock"
  [ -n "${RQB_KEEP:-}" ] && { echo "kept $S" >&2; return; }
  rm -rf "$S"
}
trap cleanup EXIT
# A signal ends the script through `exit`, so the EXIT trap (cleanup) runs then too.
trap 'exit 130' INT
trap 'exit 143' TERM

# --- the tree under test: a scratch copy of the real runner (or of the mutated one) --------------
TREE="$S/tree"
UNDER=tests/check_artifact_reproducibility.py
mkdir -p "$TREE/tests" || die "mkdir"
ln -s "$REPO_ROOT/scripts" "$TREE/scripts"
if [ "$MUTATE" = 1 ]; then
  # Delete the bridge from every call site: `*RQ_BRIDGE, "nix", "build", ...` becomes `"nix", ...`.
  sed -e 's/\*RQ_BRIDGE, //g' "$REPO_ROOT/$UNDER" >"$TREE/$UNDER" || die "mutate"
  grep -q '\*RQ_BRIDGE, ' "$TREE/$UNDER" && die "the mutation left a bridge in place"
else
  cp "$REPO_ROOT/$UNDER" "$TREE/$UNDER" || die "copy $UNDER"
fi

# --- private daemon ------------------------------------------------------------------------------
export RUNQUOTA_SOCKET="$S/rq.sock" RUNQUOTA_ENDPOINT_SCOPE=private
# Isolate the private daemon from this host's configuration. Without --host-config it reads
# /etc/runquota/runquotad.toml where one exists, and settings there (predictive admission into the
# tails of running leases, an admission order, a starvation bound) would make what this test
# measures depend on the host it runs on. The file names only the default it relies on.
printf '[admission]\npredictive = "off"\n' >"$S/host.toml"
# CPU pressure is read from a file held at zero for the same reason. It has no effect in the runquota
# installed today, where pressure only gates predictive admission and widening; newer builds also
# hold declared-width admissions on pressure (above a floor of one slot at this budget), and a
# loaded host would then serialise the leases this test measures.
printf 'some avg10=0.00 avg60=0.00 avg300=0.00 total=0\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=0\n' >"$S/psi"
runquotad --socket "$S/rq.sock" --cpu-milli $((BUDGET * 1000)) --memory-bytes 17179869184 \
  --no-write-stats --host-config "$S/host.toml" --cpu-pressure-file "$S/psi" --estimate-db "$S/est.db" --observation-db "$S/obs.db" --log-file "$S/rqd.log" \
  >"$S/rqd.out" 2>&1 &
DAEMON_PID=$!
for _ in $(seq 100); do runquota status >/dev/null 2>&1 && break; sleep 0.1; done
runquota status >/dev/null 2>&1 || die "the private runquotad did not answer: $(tail -3 "$S/rqd.log" "$S/rqd.out" 2>/dev/null)"

# --- the nix stub --------------------------------------------------------------------------------
# A slot's command line: a long sleep the stub ends itself, unique to this run (see the header).
STUB_SLEEP="59.$(printf '%07d' "$$")"; export STUB_SLEEP
mkdir -p "$S/bin"
DRV="/nix/store/00000000000000000000000000000000-check.drv"
mkdir -p "$S/out"
printf 'epoch=1\ncache-records=3\noutputs=1\n' >"$S/out/artifact-retention.txt"
export DRV NIX_STUB_OUT="$S/out"
cat >"$S/bin/nix" <<'EOF2'
#!/usr/bin/env bash
# test shim: answer eval and path-info like nix; for build record argv and the granted width and
# hold the slots the build would use.
case "${1:-}" in
  eval) printf '%s' "$DRV"; exit 0 ;;
  path-info) echo "$NIX_STUB_OUT"; exit 0 ;;
  build) ;;
  *) exit 0 ;;
esac
# One write per line: sessions append at once, and a line written in pieces interleaves.
line="$(printf 'nix-build W=%s' "${RUNQUOTA_RUN_WIDTH:-unset}"; for a in "$@"; do printf ' [%s]' "$a"; done)"
printf '%s\n' "$line" >>"$NIX_STUB_LOG"
if [ -n "${NIX_STUB_FAIL:-}" ]; then echo "error: stub build failed" >&2; exit 7; fi
jobs=1; cores=8
while [ $# -gt 0 ]; do
  case "$1" in
    --max-jobs|-j) jobs="$2"; shift ;;
    --cores) cores="$2"; shift ;;
  esac
  shift
done
t0="$(date +%s.%N)"
# Hold the slots TOGETHER: start them all, keep them until every one is running and the sampler
# has made a full pass after that (at least 0.25 s), then end them. Separate fixed-length sleeps
# overlapped only by luck: on a saturated host the second slot of a build could start after the
# first had ended, and a run read a peak of 1.
slots=()
trap 'kill "${slots[@]}" 2>/dev/null' EXIT   # a stub that is killed leaves no slot behind
for _ in $(seq $((jobs * cores))); do sleep "$STUB_SLEEP" & slots+=($!); done
# A fork that has returned is not yet a `sleep` in /proc: wait until every slot has exec'd it
# (bounded, 5 s per slot), so the sampler passes counted below can see all of them.
for pid in "${slots[@]}"; do
  for _ in $(seq 500); do
    [ "$(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null)" = "sleep $STUB_SLEEP " ] && break
    sleep 0.01
  done
done
# Rendezvous, in the RQ= and --mutate controls only (RV_DIR is set there, never in the bridged run):
# the first RV_MIN builds wait for each other while holding their slots, so the controls see
# RV_MIN unbounded builds at once by construction, not by luck. Bounded at 30 s; a timeout is
# recorded in the timeline and the control then fails on its own measurement.
rv=""
if [ -n "${RV_DIR:-}" ] && [ ! -e "$RV_DIR/met" ]; then
  : >"$RV_DIR/present.$$"; rv=timeout
  for _ in $(seq 300); do
    [ -e "$RV_DIR/met" ] && { rv=met; break; }
    n=0; for f in "$RV_DIR"/present.*; do [ -e "$f" ] && n=$((n + 1)); done
    [ "$n" -ge "${RV_MIN:-2}" ] && { : >"$RV_DIR/met"; rv=met; break; }
    sleep 0.1
  done
fi
# Keep holding until the sampler (when one is running) has made a full pass that began after the
# slots were all up, so it sees them however the host schedules it. Bounded at 30 s.
c0=""; [ -n "${SAMPLER_PASSES:-}" ] && [ -e "$SAMPLER_PASSES" ] && c0="$(cat "$SAMPLER_PASSES" 2>/dev/null)"
sleep 0.25
if [ -n "$c0" ]; then
  for _ in $(seq 300); do c="$(cat "$SAMPLER_PASSES" 2>/dev/null)"; [ "${c:-0}" -ge $((c0 + 2)) ] && break; sleep 0.1; done
fi
kill "${slots[@]}" 2>/dev/null
wait "${slots[@]}" 2>/dev/null || true
slots=()   # reaped: the EXIT trap must not signal pids that may have been reused
# One write per line, as for the log: when this build held its slots, for the failure dump.
printf '%s %s W=%s slots=%s%s\n' "$t0" "$(date +%s.%N)" "${RUNQUOTA_RUN_WIDTH:-unset}" "$((jobs * cores))" "${rv:+ rendezvous=$rv}" >>"$NIX_STUB_TIMELINE"
echo "$NIX_STUB_OUT"
EOF2
chmod +x "$S/bin/nix"
export PATH="$S/bin:$PATH" NIX_STUB_LOG="$S/stub.log" NIX_STUB_TIMELINE="$S/timeline"
unset RUNQUOTA_RUN_WIDTH RQ NIX_STUB_FAIL

cat >"$S/sample.py" <<'EOF2'
import os, sys, time
stop, out, dur, ready, passes_file = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
passes = 0
want = b'sleep\x00' + dur.encode() + b'\x00'
peak = 0
while not os.path.exists(stop):
    n = 0
    for p in os.listdir('/proc'):
        if p.isdigit():
            try:
                with open('/proc/%s/cmdline' % p, 'rb') as f:
                    if f.read() == want:
                        n += 1
            except OSError:
                pass
    peak = max(peak, n)
    passes += 1
    with open(passes_file + '.tmp', 'w') as f:
        f.write(str(passes))
    os.replace(passes_file + '.tmp', passes_file)  # a reader never sees half a number
    if not os.path.exists(ready):
        open(ready, 'w').close()  # one full pass done: the caller may start the sessions
    time.sleep(0.005)
open(out, 'w').write(str(peak))
EOF2

# check <output-dir>: run the real script in TREE for one check.
check() {
  "$PY" -I -B "$TREE/$UNDER" --check nim-ownership --output "$1"
}

# measure_peak <label>: SESSIONS sessions at once; print the peak slots in use.
# dump_timeline <label>: when each stub build held its slots and when each session ran, relative to
# the first session's start; printed when the "more than one slot" check fails, to diagnose it.
dump_timeline() {
  echo "  diagnosis: builds (start end width slots), then sessions, seconds from the first session start"
  local t0; t0="$(sort -k4 -n "$S/sessions.$1" | awk 'NR == 1 { print $4 }')"
  sort -n "$NIX_STUB_TIMELINE" | awk -v t="$t0" '{ printf "    build %.3f %.3f %s %s %s\n", $1 - t, $2 - t, $3, $4, $5 }'
  sort -k4 -n "$S/sessions.$1" | awk -v t="$t0" '{ printf "    session %s %s %.3f %s\n", $2, $3, $4 - t, $5 }'
}

# await_sessions LABEL N: wait for sessions 1..N of one measurement, for at most SESSION_TIMEOUT
# seconds in all. A plain `wait` has no bound, and one hung `runquota run` or build hung the test.
# Each session is followed through its record (pid and start time), so a pid reused after it ended
# is never mistaken for it; the caller's `wait` then only collects the statuses. On time-out, stop
# the sessions still running (and what they started) and fail.
await_sessions() {
  local label="$1" n="$2" deadline=$((SECONDS + SESSION_TIMEOUT)) i late=0
  for i in $(seq "$n"); do
    while recorded_running "$label.session.$i" && [ "$SECONDS" -lt "$deadline" ]; do sleep 0.1; done
  done
  for i in $(seq "$n"); do
    recorded_running "$label.session.$i" || continue
    late=$((late + 1)); stop_recorded_one "$label.session.$i"
  done
  [ "$late" = 0 ] && return 0
  echo "test_runquota_bridge: $late of $n sessions ($label) did not finish within $SESSION_TIMEOUT s (RQB_SESSION_TIMEOUT); they were stopped" >&2
  return 1
}

# measure_into VAR LABEL: set VAR to the peak measure_peak LABEL prints (empty when it failed). It
# runs measure_peak in the background and waits for it rather than inside $(...): bash runs a trap
# only once a command substitution has ended, so an INT or TERM would otherwise reach cleanup only
# after every session had finished. Recorded, so cleanup stops it and what it started.
measure_into() {
  local out="$S/measure.$2" mp pending=""
  : >"$out"
  # Between the fork and its record an interrupt would leave the measurement unrecorded: hold INT and
  # TERM across that gap (noted, not acted on; the background child gets the default actions back),
  # then act on one that came. record_pid uses builtins only, so no fork defers the trap further.
  trap 'pending=130' INT; trap 'pending=143' TERM
  measure_peak "$2" >"$out" & mp=$!
  record_pid "$2.measure" "$mp"
  trap 'exit 130' INT; trap 'exit 143' TERM
  [ -n "$pending" ] && exit "$pending"
  wait "$mp"
  forget_pid "$2.measure"
  printf -v "$1" '%s' "$(cat "$out")"
}

measure_peak() {
  local label="$1" pids=() sp i p
  rm -rf "$S/stop" "$S/peak.$label" "$S/ready.$label" "$S/passes.$label" "$S/rv.$label"; : >"$NIX_STUB_LOG"; : >"$NIX_STUB_TIMELINE"; : >"$S/sessions.$label"
  python3 -I "$S/sample.py" "$S/stop" "$S/peak.$label" "$STUB_SLEEP" "$S/ready.$label" "$S/passes.$label" & sp=$!
  record_pid "$label.sampler" "$sp"
  # Start the sessions only after the sampler has made one full pass over /proc. A sampler that
  # starts late misses the builds and reports a low peak, which passes the budget check without
  # measuring anything (measured: with its start delayed 2.3 s, the peak read 0).
  for _ in $(seq 1200); do [ -e "$S/ready.$label" ] && break; sleep 0.05; done
  if [ ! -e "$S/ready.$label" ]; then
    # `die` here would only end the background subshell measure_into runs this in: stop the
    # sampler, print nothing, and let the caller fail on the empty peak.
    : >"$S/stop"; stop_recorded_one "$label.sampler"; wait "$sp" 2>/dev/null; forget_pid "$label.sampler"
    echo "test_runquota_bridge: the /proc sampler did not complete a pass within 60 s" >&2
    return 1
  fi
  mkdir -p "$S/rv.$label"
  for i in $(seq "$SESSIONS"); do
    ( export SAMPLER_PASSES="$S/passes.$label"; [ "$label" = on ] || export RV_DIR="$S/rv.$label" RV_MIN=2; echo "session $i start $(date +%s.%N)" >>"$S/sessions.$label"; check "$S/o.$label.$i" >"$S/session.$label.$i.out" 2>&1; rc=$?; echo "session $i end $(date +%s.%N) rc=$rc" >>"$S/sessions.$label"; exit "$rc" ) & pids+=($!)
    record_pid "$label.session.$i" "$!"
  done
  if ! await_sessions "$label" "${#pids[@]}"; then
    : >"$S/stop"; stop_recorded_one "$label.sampler"; wait "$sp" 2>/dev/null
    forget_pid "$label.sampler"; rm -f "$PIDDIR/$label".session.*
    return 1
  fi
  for p in "${pids[@]}"; do wait "$p"; done
  : >"$S/stop"; wait "$sp"
  forget_pid "$label.sampler"; rm -f "$PIDDIR/$label".session.*
  cat "$S/peak.$label"
}

if [ "$MUTATE" = 1 ]; then
  echo "== negative control: the bridge deleted from a copy of $UNDER =="
  measure_into peak mutant
  [ -n "$peak" ] || die "no peak was measured (mutant)"
  if [ "$peak" -gt "$BUDGET" ]; then
    echo "MUTATION KILLED: without the bridge the peak was $peak slots, over the budget of $BUDGET"
    exit 0
  fi
  dump_timeline mutant
  echo "MUTATION SURVIVED: peak $peak did not exceed the budget of $BUDGET; the test cannot see a missing bridge"
  exit 1
fi

echo "== 1. static: every nix build argv in tests/*.py goes through the bridge =="
cat >"$S/scan.py" <<'EOF2'
# Prints "<file>:<line> bridged|UNBRIDGED" for every list literal holding "nix" directly followed by
# "build", wherever the elements sit on separate lines.
import ast, sys
for path in sys.argv[1:]:
    for node in ast.walk(ast.parse(open(path).read(), path)):
        if not isinstance(node, ast.List):
            continue
        words = [e.value if isinstance(e, ast.Constant) else None for e in node.elts]
        for i in range(len(words) - 1):
            if words[i] == "nix" and words[i + 1] == "build":
                first = node.elts[0]
                ok = (i == 1 and isinstance(first, ast.Starred)
                      and isinstance(first.value, ast.Name) and first.value.id == "RQ_BRIDGE")
                print("%s:%d %s" % (path, node.lineno, "bridged" if ok else "UNBRIDGED"))
EOF2
builds="$(python3 -I "$S/scan.py" "$REPO_ROOT"/tests/*.py)" || die "scan failed"
assert_ge "tests/ has at least one nix build" 1 "$(printf '%s\n' "$builds" | grep -c . || true)"
assert_eq "every nix build list starts with *RQ_BRIDGE" "" "$(printf '%s\n' "$builds" | grep UNBRIDGED || true)"
assert_contains "the lease is 1 to CORES slots, so it is admitted on any budget" '"--width", f"1:{CORES}"' "$(grep -n 'RQ_BRIDGE =' "$REPO_ROOT/$UNDER")"

echo "== 2. one check =="
: >"$NIX_STUB_LOG"
out="$(check "$S/o.one" 2>&1)"; assert_eq "the script succeeds" 0 "$?"
assert_contains "it still reports the comparison" "PASS complete Nix output comparison: nim-ownership" "$out"
# expect W: the argv a build gets under a W-slot grant (--cores lowered to W, all else unchanged).
expect() { echo "nix-build W=$1 [build] [$DRV^*] [--no-link] [--print-out-paths] [--max-jobs] [1] [--cores] [$1] [--builders] [] [-L]"; }
assert_eq "the build runs under a 2-slot lease (budget $BUDGET) at --cores 2" "$(expect 2)" "$(sed -n 1p "$NIX_STUB_LOG")"
assert_eq "the forced rebuild does too" "$(expect 2) [--rebuild] [--keep-failed]" "$(sed -n 2p "$NIX_STUB_LOG")"
assert_eq "exactly two builds" 2 "$(grep -c '^nix-build ' "$NIX_STUB_LOG")"

echo "== 3. concurrency: $SESSIONS sessions, budget $BUDGET =="
measure_into peak on
[ -n "$peak" ] || die "no peak was measured (on)"
cp "$NIX_STUB_LOG" "$S/stub.on.log"   # kept for RQB_KEEP=1 diagnosis
assert_le "the peak slots in use never exceed the budget" "$BUDGET" "$peak"
assert_ge "more than one slot was in use at some instant (the bound is not met by running nothing)" 2 "$peak"
[ "$peak" -ge 2 ] || dump_timeline on
assert_eq "every session ran its build and rebuild" "$((SESSIONS * 2))" "$(grep -c '^nix-build ' "$NIX_STUB_LOG")"
assert_eq "every session passed" "$SESSIONS" "$(cat "$S"/session.on.*.out | grep -c '^PASS complete Nix output comparison')"
bad="$(grep '^nix-build ' "$NIX_STUB_LOG" | grep -v -E '^nix-build W=([12]) .*\[--cores\] \[\1\]' || true)"
assert_eq "every build ran at --cores equal to its grant of 1 or 2" "" "$bad"

echo "== 3b. a budget of one cpu =="
runquotad --socket "$S/rq1.sock" --cpu-milli 1000 --memory-bytes 17179869184 \
  --no-write-stats --host-config "$S/host.toml" --cpu-pressure-file "$S/psi" --estimate-db "$S/est1.db" --observation-db "$S/obs1.db" --log-file "$S/rqd1.log" \
  >"$S/rqd1.out" 2>&1 &
DAEMON1_PID=$!
for _ in $(seq 100); do RUNQUOTA_SOCKET="$S/rq1.sock" runquota status >/dev/null 2>&1 && break; sleep 0.1; done
: >"$NIX_STUB_LOG"
out="$(RUNQUOTA_SOCKET="$S/rq1.sock" check "$S/o.cpu1" 2>&1)"; assert_eq "the check is admitted and passes on a 1-cpu budget" 0 "$?"
assert_eq "both builds ran, at --cores 1" "$(expect 1) $(expect 1) [--rebuild] [--keep-failed]" "$(tr '\n' ' ' <"$NIX_STUB_LOG" | sed 's/ $//')"

echo "== 4. failure =="
NIX_STUB_FAIL=1 check "$S/o.fail" >/dev/null 2>&1; assert_eq "a failed build fails the script" 1 "$?"
assert_contains "the build log keeps nix's message" "stub build failed" "$(cat "$S/o.fail/nim-ownership-build.log" 2>/dev/null)"
"$REPO_ROOT/scripts/runquota-bridge.sh" >/dev/null 2>&1; assert_eq "no verb is a usage error" 2 "$?"
"$REPO_ROOT/scripts/runquota-bridge.sh" run nix build >/dev/null 2>&1; assert_eq "a missing -- is a usage error" 2 "$?"

echo "== 5. the escape hatch and its controls =="
: >"$NIX_STUB_LOG"
RQ='' "$REPO_ROOT/scripts/runquota-bridge.sh" run -- nix build .#x >/dev/null
assert_eq "RQ= runs nix with no lease and no width flag" "nix-build W=unset [build] [.#x]" "$(cat "$NIX_STUB_LOG")"
RQ='' measure_into peak_off off
[ -n "$peak_off" ] || die "no peak was measured (off)"
assert_ge "RQ= turns the bridge off: the same sessions then exceed the budget" $((BUDGET + 1)) "$peak_off"
[ "$peak_off" -gt "$BUDGET" ] || dump_timeline off
# A runquota that predates the verb prints usage and exits 0 -- it must not be used.
mkdir -p "$S/old"; printf '#!/usr/bin/env bash\necho "usage: runquota ..."; exit 0\n' >"$S/old/runquota"; chmod +x "$S/old/runquota"
: >"$NIX_STUB_LOG"
PATH="$S/old:$PATH" "$REPO_ROOT/scripts/runquota-bridge.sh" run -- nix build .#x >/dev/null
assert_eq "a runquota without the run verb is not used; nix runs unchanged" "nix-build W=unset [build] [.#x]" "$(cat "$NIX_STUB_LOG")"
# A PATH of symlinks to just the tools the script and the stub use: whole tool directories can also
# hold `runquota`, which would defeat the control.
mkdir -p "$S/nort"
for t in bash env tr dirname basename seq sleep cat date; do ln -sf "$(command -v "$t")" "$S/nort/$t"; done
: >"$NIX_STUB_LOG"
PATH="$S/bin:$S/nort" "$REPO_ROOT/scripts/runquota-bridge.sh" run -- nix build .#x >/dev/null
assert_eq "with no runquota on PATH nix runs unchanged" "nix-build W=unset [build] [.#x]" "$(cat "$NIX_STUB_LOG")"

echo
echo "test_runquota_bridge: $PASS passed, $FAILED failed"
[ "$FAILED" = 0 ]
