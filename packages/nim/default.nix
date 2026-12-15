{ nim-unwrapped-2_2 }:
# Nixpkgs bootstraps from c_code, then `koch boot` recompiles patched .nim
# sources. Keep a reproducible first-fix-only compiler as a negative control.
assert nim-unwrapped-2_2.version == "2.2.4";
let
  referentFix = nim-unwrapped-2_2.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./prepare-concrete-referent-hooks.patch ];
  });
  constructorFix = referentFix.overrideAttrs (old: {
    patches = old.patches ++ [ ./consume-owning-constructor-fields.patch ];
  });
  symbolOwnerFix = constructorFix.overrideAttrs (old: {
    patches = old.patches ++ [ ./supported-symbol-owner.patch ];
  });
  searchPathsFix = symbolOwnerFix.overrideAttrs (old: {
    patches = old.patches ++ [ ./record-import-search-paths.patch ];
  });
in
searchPathsFix.overrideAttrs (old: {
  # Standard library only: the chunked request-body bound and the response
  # chunk-size check from Nim 2.2.14.
  patches = old.patches ++ [
    ./asynchttpserver-chunked-body-bound.patch
    ./httpclient-chunk-size-overflow.patch
  ];
  passthru = (old.passthru or { }) // {
    ownershipFix = {
      ownerCommit = "5267deca91eb58a7aac3ebcae056688e292b180b";
      patch = ./prepare-concrete-referent-hooks.patch;
      constructorOwnerCommit = "74f379ac90c38c199686e63f5d48535e4c3ceddf";
      constructorPatch = ./consume-owning-constructor-fields.patch;
      beforeConstructorFix = referentFix;
    };
    symbolOwner = {
      ownerCommit = "05c9a809bed098833590573c113bce8656e1785d";
      patch = ./supported-symbol-owner.patch;
      beforeAccessor = constructorFix;
    };
    # Original to this package: neither the 2.2 line nor nim-lang/Nim devel
    # (checked at 045377bc4c) records the search paths in the build record.
    searchPaths = {
      ownerCommit = null;
      patch = ./record-import-search-paths.patch;
      beforeFix = symbolOwnerFix;
    };
    # nim-lang/Nim devel commits (PR #26326; STD-009), released in v2.2.14 as
    # aa5816251dad and 6b6a94ec5748; their library hunks apply to 2.2.4
    # unchanged (their test files are not carried: checks.nim-chunked-body).
    chunkedBody = {
      ownerCommits = [
        "27e7d082db4cf438f601f05c86f7ebc640937067"
        "01c617853241756cc55cc15d4383c4c872117594"
      ];
      patches = [
        ./asynchttpserver-chunked-body-bound.patch
        ./httpclient-chunk-size-overflow.patch
      ];
      beforeFix = searchPathsFix;
    };
  };
})
