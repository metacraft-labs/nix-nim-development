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
  # Standard library only, in upstream's order: each patch applies on top of
  # the ones before it, and all of them on top of the chunked-body patches.
  httpBackportPatches = [
    ./http-backport/01-asynchttpserver-protocol-version.patch
    ./http-backport/02-asynchttpserver-read-timeout.patch
    ./http-backport/03-asynchttpserver-complete-bodies.patch
    ./http-backport/04-asynchttpserver-ambiguous-framing.patch
    ./http-backport/05-httpclient-redirect-credentials.patch
    ./http-backport/06-httpclient-line-breaks.patch
    ./http-backport/07-httpclient-header-names.patch
    ./http-backport/08-httpclient-max-body-size.patch
    ./http-backport/09-httpclient-title-case-credentials.patch
    ./http-backport/10-httpclient-multipart-headers.patch
  ];
in
searchPathsFix.overrideAttrs (old: {
  # Standard library only: the chunked request-body bound and the response
  # chunk-size check from Nim 2.2.14, then the later HTTP corrections.
  patches =
    old.patches
    ++ [
      ./asynchttpserver-chunked-body-bound.patch
      ./httpclient-chunk-size-overflow.patch
    ]
    ++ httpBackportPatches;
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
    # The library hunks of these nim-lang/Nim commits: the first eight from the
    # version-2-2 branch, the last two from devel. Only the last one is adapted,
    # by a space at the end of a comment line that it removes. The upstream
    # tests are in tests/http-backport (checks.nim-http-backport).
    httpBackport = {
      ownerCommits = [
        "3bef7fe920fb3e893ec1c5d3cfa75bca65c423be"
        "b0309bec77fabdd2d92d9f0850b7c2e083cc3b25"
        "01a8929925a02f8d52fd974feeec22096fae845a"
        "74d62c7cc545e80e2213ac77f18d10f2d9078f20"
        "c1d5e1983352f37b177cb8d1047ccdf75107d92a"
        "59850c2034019651170df9a36f52c25082975a62"
        "e04c677f7601b14612f1be96f1e67444cf45ec65"
        "8e188200e37073caac80ff97b4263715bbf3e065"
        "d211b49470e1d3d821b393222c57c07df2f97a5f"
        "124308317e9efc0552019f3b5f2be84bff232343"
      ];
      patches = httpBackportPatches;
    };
  };
})
