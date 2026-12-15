{
  runCommand,
  stdenv,
  bash,
  coreutils,
  nim,
  nim-unwrapped,
  baseline,
}:
let
  # The same wrapper over the compiler without the two standard-library patches.
  beforeFix = baseline.override {
    nim-unwrapped-2_2 = nim-unwrapped.chunkedBody.beforeFix;
  };
in
runCommand "nim-chunked-body-check"
  {
    nativeBuildInputs = [
      stdenv.cc
      bash
      coreutils
    ];
    # The fixture's server and client talk over loopback.
    __darwinAllowLocalNetworking = true;
  }
  ''
    export HOME="$TMPDIR"
    export WRAPPED_NIM=${nim}/bin/nim UNWRAPPED_NIM=${nim-unwrapped}/bin/nim
    export BASELINE_NIM=${beforeFix}/bin/nim CHUNKED_BODY_OUTPUT="$out"
    bash ${../../tests}/check_chunked_body.sh
    cat > "$out/provenance.txt" <<ANCHORS
    owners=${builtins.concatStringsSep " " nim-unwrapped.chunkedBody.ownerCommits}
    source=${nim-unwrapped.src}
    wrapper=${nim}
    unwrapped=${nim-unwrapped}
    baseline=${beforeFix}
    ANCHORS
    sha256sum ${builtins.concatStringsSep " " (map (p: "${p}") nim-unwrapped.chunkedBody.patches)} \
      ${nim-unwrapped}/nim/lib/pure/asynchttpserver.nim ${nim-unwrapped}/nim/lib/pure/httpclient.nim \
      ${nim-unwrapped}/nim/bin/nim ${nim}/bin/*-nim \
      ${nim-unwrapped.chunkedBody.beforeFix}/nim/lib/pure/asynchttpserver.nim \
      ${nim-unwrapped.chunkedBody.beforeFix}/nim/lib/pure/httpclient.nim \
      ${nim-unwrapped.chunkedBody.beforeFix}/nim/bin/nim \
      ${beforeFix}/bin/*-nim >> "$out/provenance.txt"
  ''
