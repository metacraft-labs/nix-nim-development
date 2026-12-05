# nix-nim-development

A Nix flake offering essential tools for Nim development

## Stock compiler with ownership corrections

`packages.<system>.nim` exports the nixpkgs Nim 2.2.4 wrapper around
`packages.<system>.nim-unwrapped`, rebuilt from the existing stock source.
The default package remains langserver, which also uses this compiler.
The overlay exposes these as `pkgs.metacraft-labs.nim` and
`pkgs.metacraft-labs.nim-unwrapped`; it does not replace global `pkgs.nim`.
Consumers can apply `overlays.default` to a matching nixpkgs input without
upgrading that input. This backport supports the locked Nim 2.2.4 source and
builder API; other compiler versions or alternate Nim package sets are refused.
Pin the provider revision before consuming the overlay.

The first compiler-only patch comes from
[5267deca91eb58a7aac3ebcae056688e292b180b](https://github.com/metacraft-labs/nim/commit/5267deca91eb58a7aac3ebcae056688e292b180b).
It prepares concrete referent hooks when canonical reference hooks are reused.
The backport omits `gcYrc`, which stock 2.2.4 does not declare, matching the
release's existing ARC/ORC/atomicARC selection in `atomicRefOp`. The surrounding
context retains the release's `isTrival` spelling. No tracing changes are used.
The second compiler-only patch comes from
[74f379ac90c38c199686e63f5d48535e4c3ceddf](https://github.com/metacraft-labs/nim/commit/74f379ac90c38c199686e63f5d48535e4c3ceddf).
It consumes the fields of owning custom-destructor constructor temporaries.
Its stock 2.2.4 branch matches exactly; only source line offsets differ.
The source version and nixpkgs lock remain unchanged. Nixpkgs bootstraps from
pregenerated C, then `koch boot` rebuilds the final compiler from patched Nim
sources; changing the wrapper alone would not carry the correction.

Run `nix build .#checks.x86_64-linux.nim-ownership` (or the host system).
This sandboxed check runs the original ten-case hook harness and the four-case
constructor/control harness with both the actual unwrapped binary and wrapper.
Stock Nim must still reproduce the hook failure, while a reproducible compiler
carrying only the first patch must pass that harness and still reproduce the
constructor defect with its explicit-transfer controls passing.

The check also runs 18 C/C++ ARC/ORC/atomicARC hook variants, the 12 C/C++
ARC/ORC two-type/single-type/nongeneric constructor variants, and 16 retained
ownership/default/inherited/evaluation-order/exception variants with sink
inference on and off. The first-fix-only compiler must refuse the same twelve
constructor cases. Marker-only custom callbacks validate every nonempty nominal
tag and report callback multiplicity; four separately identified owned resources
must each finalize exactly once. A deliberately wrong nominal-hook mutation must
compile, then fail its unchanged marker assertion. Compile failures and broken
positive controls fail the gate. Unsupported YRC is not requested on stock 2.2.4.

Its output retains compile/runtime evidence and `provenance.txt` with source,
owner commits, patch hashes and artifact hashes. Use these identities and runtime
checks to establish the capability: the version string remains 2.2.4 and cannot
identify either correction. The check driver is `tests/check_ownership.sh`;
it requires explicit absolute compiler paths and an output directory.

## Supported symbol ownership inspection

The package also backports `std/macros.getOwner` from
[05c9a809bed098833590573c113bce8656e1785d](https://github.com/metacraft-labs/nim/commit/05c9a809bed098833590573c113bce8656e1785d).
It exposes the existing `SymOwner` operation without a deprecated entry point;
the existing `owner` API remains deprecated and its behavior is unchanged.
The library-only backport adapts the availability annotation to `(2, 2, 4)`
and documents availability in this Metacraft-patched stock package. It does
not claim that an upstream Nim 2.2.4 release provides the API. No VM or tracing
changes are included.

Run `nix build .#checks.x86_64-linux.nim-symbol-owner` (or the host system).
The required check compiles the unchanged owning typed-symbol assertions using
both real wrapper and unwrapped compilers, under C and JS with deprecated
warnings treated as errors. It checks module, procedure, field, type, local,
capture, nested overload, generic and ownerless-symbol behavior. Exact
non-symbol and legacy-deprecation refusals remain required. A reproducible
compiler with only the first two backports must refuse the absent API on both
backends. An isolated library mutation returning the input symbol must fail
the unchanged ownership assertion on both backends. Its output retains all
compiler logs plus source, patch, library and binary provenance.

## Rebuilding `nim c -r` when an import search path moves

`nim c -r` skips the build when its build record says nothing changed. Stock
2.2.4 compares the command line, the config file names and the hashes of the
files the last build read. A `--path` that `config.nims` computes from an
environment variable (`switch("path", getEnv("DEP_SRC"))`, the usual way a dev
shell hands a Nix store path to a project) changes none of these when the
variable names a different directory: the config file is byte-identical and
the previously imported files still exist unchanged. The old binary runs.
Hashing the imported files cannot catch this, because the check never
re-resolves the imports; only the search paths say that the same import would
now resolve elsewhere.

The fourth patch, `record-import-search-paths.patch` (compiler only), records the
search paths in the build record and rebuilds when they differ. Explicit paths
keep their order, because the first match wins. Nimble package paths are
compared as a sorted set, because the compiler moves each hit to the front
while compiling. A record written by a compiler without the patch lacks the
new field, so the first `nim c -r` after upgrading prints `Warning: JSON
processing failed for: <record>` and rebuilds once; later runs read the new
record. Neither the 2.2 line nor nim-lang/Nim devel records
the search paths; the patch is original to this package.

Run `nix build .#checks.x86_64-linux.nim-search-paths` (or the host system).
It builds a project whose `config.nims` takes its dependency directory from an
environment variable, then switches the variable between two directories that
hold different versions of the same module. Both the wrapper and the unwrapped
compiler must run the matching version after every switch, record the new
directory, and still reuse the build when nothing changed. The same wrapper
over the compiler without this patch must keep running the stale binary.

`python3 tests/check_ci_package_inventory.py` evaluates the actual Linux and
Darwin package/check catalogs and rejects missing package checks, including its
real removed-checks negative control. All exported package builds, including
the existing langserver build, remain in `checks` alongside the required gates.

## Reproducible retained check evidence

The compiler behavior checks retain deterministic, exclusive evidence directories
for each invocation, without changing standalone harnesses' random-directory
default. Archive finalization runs only after every behavioral assertion and
negative control has passed. It validates Nim cache timestamps against the actual
retained output files, then archives those mtimes and nonempty cache timestamp
fields at the Nix store epoch (Unix second 1). Empty timestamp fields and every
other source, cache, compiler, command and log byte remain unchanged. The retained
`artifact-retention.txt` receipts describe this archive policy and its census;
canonical timestamps are not wall-clock execution provenance.

The checks also run from fixed paths and build every program from sources at
fixed paths. Nim records the working directory in every cache record, derives
C type names from each module's absolute source path, and embeds that path in
the executable. The Darwin builder has no chroot: its build directory is
randomised, and a forced rebuild writes to a scratch output path that Nix
rewrites only as literal bytes afterwards. So every check runs from its
read-only tests source path, and a derived fixture that is built into a
program, such as the wrong-hook mutant, is a store path of its own instead of
a copy under the output. The symbol-owner library mutant stays under the
output: each compilation with it is refused before code generation, so only
its logs name it.

`nim-artifact-retention` exercises metadata corruption and containment refusals,
byte preservation, and real C runtime / JS compiler output with the packaged
compiler. Run `python3 tests/check_artifact_reproducibility.py --output /tmp/nim-check-comparison`
to build and force-rebuild all four behavior checks on x86_64-linux, retaining
both logs and requiring Nix's complete output comparison. Use `--system` for a
different local platform, such as `aarch64-darwin`, or `--check` to select a
focused check. A successful
ordinary build alone does not establish byte reproducibility. On a host shared
by several checkouts, each of those builds waits for a
[RunQuota](https://github.com/metacraft-labs/runquota) lease of one or two
slots and runs with `--cores` lowered to the grant, so the build and the
rebuild may run at different widths, which the byte comparison must survive
(`scripts/runquota-bridge.sh`; `RQ=` turns it off, and where `runquota` is not
installed the builds run with `--cores 2` as before).
`tests/test_runquota_bridge.sh [--mutate]` checks that against a private
`runquotad`; it needs `runquota` and `runquotad` on `PATH`, which the dev shell
(`nix develop`) provides. CI runs it and its `--mutate` negative control in
that shell.

On Linux, `tests/check_ownership_memory.sh` additionally requires real Valgrind.
Set `WRAPPED_NIM` to the combined package compiler, `FIRST_FIX_NIM` to its
reproducible first-fix-only control, and `OWNERSHIP_OUTPUT` to a fresh directory.
It requires old subjects to produce actual memory errors, positive controls to
remain clean, and sixteen combined C/C++ report/semantic variants to report zero
errors and no remaining heap blocks. Missing tools fail explicitly.
