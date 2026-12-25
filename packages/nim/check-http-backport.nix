{
  lib,
  runCommand,
  stdenv,
  bash,
  coreutils,
  nim,
  nim-unwrapped,
}:
let
  inherit (nim-unwrapped.httpBackport) ownerCommits;
  # Interpolated one by one: `toString` on a path gives its name without making
  # it an input, and the sandboxed build then does not have the file.
  patches = map (patch: "${patch}") nim-unwrapped.httpBackport.patches;
  # The packaged standard library with these patches taken out again. The
  # patches change nothing else, so no second compiler is needed.
  baselineLib = runCommand "nim-lib-before-http-backport" { } ''
    cp -r ${nim-unwrapped}/nim/lib lib
    chmod -R u+w lib
    for patch in ${lib.concatStringsSep " " (lib.reverseList patches)}; do
      patch --reverse --force --strip=1 --fuzz=0 < "$patch"
    done
    if cmp -s lib/pure/httpclient.nim ${nim-unwrapped}/nim/lib/pure/httpclient.nim; then
      echo "the baseline still has the corrections" >&2
      exit 1
    fi
    cp -r lib "$out"
  '';
  # The packaged standard library without one patch, for the patches whose part
  # of a test comes after a part that already fails over the baseline.
  withoutPatch =
    number:
    let
      matching = lib.filter (patch: lib.hasInfix "-${number}-" patch) patches;
    in
    assert lib.length matching == 1;
    runCommand "nim-lib-without-http-backport-${number}" { } ''
      cp -r ${nim-unwrapped}/nim/lib lib
      chmod -R u+w lib
      patch --reverse --force --strip=1 --fuzz=0 < ${lib.head matching}
      cp -r lib "$out"
    '';
  singleLibs = lib.genAttrs [ "04" "07" "09" "10" ] withoutPatch;
in
runCommand "nim-http-backport-check"
  {
    nativeBuildInputs = [
      stdenv.cc
      bash
      coreutils
    ];
    # The tests' servers and clients talk over loopback.
    __darwinAllowLocalNetworking = true;
  }
  ''
    export HOME="$TMPDIR"
    export WRAPPED_NIM=${nim}/bin/nim UNWRAPPED_NIM=${nim-unwrapped}/bin/nim
    export BASELINE_LIB=${baselineLib} HTTP_BACKPORT_OUTPUT="$out"
    export LIB_WITHOUT_04=${singleLibs."04"} LIB_WITHOUT_07=${singleLibs."07"}
    export LIB_WITHOUT_09=${singleLibs."09"} LIB_WITHOUT_10=${singleLibs."10"}
    bash ${../../tests}/check_http_backport.sh
    cat > "$out/provenance.txt" <<ANCHORS
    owners=${lib.concatStringsSep " " ownerCommits}
    source=${nim-unwrapped.src}
    wrapper=${nim}
    unwrapped=${nim-unwrapped}
    baseline-lib=${baselineLib}
    ANCHORS
    sha256sum ${lib.concatStringsSep " " patches} \
      ${nim-unwrapped}/nim/lib/pure/asynchttpserver.nim ${nim-unwrapped}/nim/lib/pure/httpclient.nim \
      ${baselineLib}/pure/asynchttpserver.nim ${baselineLib}/pure/httpclient.nim \
      ${nim-unwrapped}/nim/bin/nim ${nim}/bin/*-nim >> "$out/provenance.txt"
  ''
