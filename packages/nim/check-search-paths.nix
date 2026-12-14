{
  runCommand,
  stdenv,
  bash,
  coreutils,
  gnugrep,
  nim,
  nim-unwrapped,
  baseline,
}:
let
  # The same wrapper over the compiler without the search-path patch.
  beforeFix = baseline.override {
    nim-unwrapped-2_2 = nim-unwrapped.searchPaths.beforeFix;
  };
in
runCommand "nim-search-paths-check"
  {
    nativeBuildInputs = [
      stdenv.cc
      bash
      coreutils
      gnugrep
    ];
  }
  ''
    export HOME="$TMPDIR"
    export WRAPPED_NIM=${nim}/bin/nim UNWRAPPED_NIM=${nim-unwrapped}/bin/nim
    export BASELINE_NIM=${beforeFix}/bin/nim SEARCH_PATHS_OUTPUT="$out"
    bash ${../../tests}/check_search_paths.sh
    cat > "$out/provenance.txt" <<ANCHORS
    source=${nim-unwrapped.src}
    wrapper=${nim}
    unwrapped=${nim-unwrapped}
    baseline=${beforeFix}
    ANCHORS
    sha256sum ${nim-unwrapped.searchPaths.patch} ${nim-unwrapped}/nim/bin/nim \
      ${nim}/bin/*-nim ${nim-unwrapped.searchPaths.beforeFix}/nim/bin/nim \
      ${beforeFix}/bin/*-nim >> "$out/provenance.txt"
  ''
