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

## Bounded chunked HTTP bodies (Nim 2.2.14 backport)

Stock 2.2.4 applies `newAsyncHttpServer(maxBody = ...)` only to bodies framed
by `Content-Length`. A request body sent with `Transfer-Encoding: chunked` is
read in full before the handler runs, with no limit on a chunk or on the
total, and each chunk's buffer is allocated at its declared size up front. On
the client side, `httpclient` accumulates a response chunk size without an
overflow check, so a size with more hex digits than fit into an `int` wraps
around and the rest of the body is misframed.

Two standard-library patches carry Nim 2.2.14's corrections, unchanged:

- `asynchttpserver-chunked-body-bound.patch` from
  [27e7d082db4cf438f601f05c86f7ebc640937067](https://github.com/nim-lang/Nim/commit/27e7d082db4cf438f601f05c86f7ebc640937067)
  ([nim-lang/Nim#26326](https://github.com/nim-lang/Nim/pull/26326), fixing
  [nim-lang/Nim#26325](https://github.com/nim-lang/Nim/issues/26325); released in v2.2.14
  as `aa5816251dad`). Before reading each chunk, the server compares its size
  with what is left of `maxBody`; a chunk that does not fit is answered with
  `413` and the connection is closed. A size too large for an `int`, which this
  patch alone would answer with `413` as a negative number, gets `400` with the
  [later corrections](#later-http-corrections-nim-22-and-devel-backport).
- `httpclient-chunk-size-overflow.patch` from
  [01c617853241756cc55cc15d4383c4c872117594](https://github.com/nim-lang/Nim/commit/01c617853241756cc55cc15d4383c4c872117594)
  (STD-009; released in v2.2.14 as `6b6a94ec5748`). A chunk size that does not
  fit into an `int` raises `ProtocolError`, like any other invalid size.

In the 2.2.4 `asynchttpserver.nim` and `httpclient.nim` the regions the
upstream commits change (the chunked loop in `processRequest`, and
`parseChunks` in the client) are identical, so the hunks apply with only line
offsets; the files differ elsewhere. The upstream commits' own test files are
not carried: `checks.nim-chunked-body` covers both fixes, the negative chunk
size included.

Effect on users of this `nim`: a server built with it on `std/asynchttpserver`
answers a chunked request body over its `maxBody` (8 MiB by default) with `413`
and closes the connection before its handler runs, as it already did for a
`Content-Length` body; a service that takes larger chunked uploads must pass a
larger `maxBody`. `std/httpclient` raises `ProtocolError` (an `IOError`, as for
any other invalid size) on a chunk size of 2^63 or more instead of misreading
it. Every package built with this `nim` rebuilds.

Provenance: the owner commits are recorded in `passthru.chunkedBody` and in the
check's `provenance.txt`. The same two fixes are carried by the CodeTracer Nim
fork as cherry-picks (`git cherry-pick -x`, whose trailer names the upstream
commit); the upstream messages' AI co-author trailer is not carried there, by
this project's commit policy. Services keep their own, usually
smaller, body bounds; this one is the default every `asynchttpserver` user
gets.

Run `nix build .#checks.x86_64-linux.nim-chunked-body` (or the host system).
It compiles one fixture with both the wrapper and the unwrapped compiler, and
runs a server with `maxBody = 4096` and its client in one process over
loopback, one case per process. A chunked body within the limit and
`Content-Length` bodies at and over the limit keep their behavior. A chunk
declared far over the limit is refused with `413` before any allocation of
that size, an unending series of small chunks is refused once it passes the
limit, a chunk size too large for an `int` is refused, and an overflowing response chunk size
raises `ProtocolError`. The same wrapper over the compiler without the
standard-library patches must still show all four defects, while its within-limit and
`Content-Length` cases pass. The output retains the logs, the case matrix and
source, patch, library and binary provenance.

## Later HTTP corrections (Nim 2.2 and devel backport)

Ten more patches in `packages/nim/http-backport` carry upstream's later
corrections of `std/asynchttpserver` and `std/httpclient`. Each file holds the
library hunks of one commit, and they apply in the order of their numbers.
Patches 01 to 08 are from the 2.2 branch, 09 and 10 from devel. Patch 10 is
adapted to 2.2.4 by a space at the end of a comment line that it removes; the
others are unchanged.

This is a selection. Later upstream changes to TLS connections, informational
responses and folded header values are not carried.

| Patch | Upstream commit                                                                                 | What changes                                                                                                                                               |
| ----- | ----------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 01    | [`3bef7fe920`](https://github.com/nim-lang/Nim/commit/3bef7fe920fb3e893ec1c5d3cfa75bca65c423be) | Server: a protocol without a minor version (`HTTP/1`) no longer ends the process with an `IndexDefect`.                                                    |
| 02    | [`b0309bec77`](https://github.com/nim-lang/Nim/commit/b0309bec77fabdd2d92d9f0850b7c2e083cc3b25) | Server: `newAsyncHttpServer` takes `readTimeout`, in milliseconds. The default, 0, waits without a limit, as before. Patches 03 and 04 build on this one.  |
| 03    | [`01a8929925`](https://github.com/nim-lang/Nim/commit/01a8929925a02f8d52fd974feeec22096fae845a) | Server: chunked bodies are read for every method, with extensions and trailers. An error that leaves unread bytes closes the connection.                   |
| 04    | [`74d62c7cc5`](https://github.com/nim-lang/Nim/commit/74d62c7cc545e80e2213ac77f18d10f2d9078f20) | Server: a request whose body length is ambiguous gets `400`, one with a transfer coding other than `chunked` gets `501`, and the connection closes.        |
| 05    | [`c1d5e19833`](https://github.com/nim-lang/Nim/commit/c1d5e1983352f37b177cb8d1047ccdf75107d92a) | Client: after a redirect to another scheme, host or port, `Authorization`, `Cookie` and a `Host` set by the caller are not sent. Other headers are.        |
| 06    | [`59850c2034`](https://github.com/nim-lang/Nim/commit/59850c2034019651170df9a36f52c25082975a62) | Client: CR, LF or NUL in the request target or in a header raises `ValueError`. CR or LF in a URL given as a string raises `AssertionDefect`.              |
| 07    | [`e04c677f76`](https://github.com/nim-lang/Nim/commit/e04c677f7601b14612f1be96f1e67444cf45ec65) | Client: a header name that is not an RFC 9110 token raises `ValueError`.                                                                                   |
| 08    | [`8e188200e3`](https://github.com/nim-lang/Nim/commit/8e188200e37073caac80ff97b4263715bbf3e065) | Client: `newHttpClient` and `newAsyncHttpClient` take `maxBodySize`. The default, -1, sets no limit, as before.                                            |
| 09    | [`d211b49470`](https://github.com/nim-lang/Nim/commit/d211b49470e1d3d821b393222c57c07df2f97a5f) | Client: patch 05 also covers title-case headers and keys written directly to `headers.table`.                                                              |
| 10    | [`124308317e`](https://github.com/nim-lang/Nim/commit/124308317e9efc0552019f3b5f2be84bff232343) | Client: the `Content-Type` and `Content-Length` of a multipart body are sent with that body only, not with the client's next requests or after a redirect. |

What programs built with this `nim` may notice:

- **Server, headers.** Repeated header fields are combined; a program that
  reads one as a single string gets the first value. More than one `Host`
  header, or a header line without a valid name directly before its colon, gets
  `400`.
- **Server, errors.** After `400` for a bad request line, `Content-Length` or
  chunk, the connection closes, where it used to wait for the next request.
- **Client, redirects.** A subdomain, another port, or a change from `https` to
  `http` now counts as another origin. A 301, 302 or 303 redirect no longer
  sends a multipart body again.
- **Client, headers.** With `titleCase = true`, the headers that `httpclient`
  adds itself are sent in title case too.

`readTimeout` and `maxBodySize` protect only programs that set them.

Run `nix build .#checks.x86_64-linux.nim-http-backport` (or the host system). It
runs the tests of the upstream commits, with longer time limits in the read
timeout test, and one of our own for patch 01, which has none upstream. Each
test runs with the wrapped compiler, with the wrapped compiler and `--mm:refc`, and
with the unwrapped one and `--mm:arc`. Each must also fail over the same library
without these patches, for the expected reason. Patches 04, 07, 09 and 10 are
also taken out one at a time, and their test must fail then too. For patches 02
and 08 the expected failure is the missing parameter.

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
to build and force-rebuild all six behavior checks on x86_64-linux, retaining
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
