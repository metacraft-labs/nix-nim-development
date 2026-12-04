{ pkgs, runquota }:
with pkgs;
mkShell {
  packages = [
    figlet
    metacraft-labs.langserver
    # The tools the scripts under tests/ run, so they work in this shell
    # without the caller's PATH (CI enters it with `nix develop -i`):
    # tests/test_runquota_bridge.sh needs `runquota` and `runquotad`, and runs
    # Python helpers. The other test drivers (*.py) need python3 as well.
    runquota
    python3
  ]
  # The bridge test samples /proc and walks process trees with procps's
  # `ps --ppid`, so it runs on Linux only.
  ++ lib.optionals stdenv.isLinux [ procps ];

  shellHook = ''
    figlet -w"''${COLUMNS:-80}" "langserver"
  '';
}
