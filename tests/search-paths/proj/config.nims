# The dependency directory reaches the compile only through this switch, the
# way a dev shell hands a Nix store path to a project through an environment
# variable. The file itself never changes when the variable does.
switch("path", getEnv("DEP_SRC"))
