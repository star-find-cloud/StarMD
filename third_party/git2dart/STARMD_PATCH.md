# StarMD local transport patch

Based on the already configured git2dart 0.5.6 source from the local pub cache;
original LICENSE is retained. Native git2dart_binaries remains 1.14.1.

- Expose libgit2's per-operation redirect policy on clone, fetch, push and
  reference listing. Windows WinHTTP only checks the host (not port/path), so
  this flag alone does NOT guarantee redirect refusal or credential isolation.
- Validate the requested credential URL before returning any credentials.
- Allow safe cancellation at transfer progress callbacks; never kill a Git worker.
- Preserve numeric remote return/category codes without retaining native error text.
- Return native authentication errors from the credential callback rather than
  throwing a Dart exception across the FFI callback boundary.
- Expose the existing reference-name validator for explicit Push target checks.
- W07: use UTF-8 byte length for `Index.addFromBuffer`, and expose a validated
  stage setter on an owned entry copy. This allows exact Unicode merge results
  at stage 0 without worktree filters rewriting BOM or mixed line endings.

The default callback options remain compatible with upstream callers. StarMD opts
into the stricter credential policy. StarMD's HTTP transport instead routes
native Git through an ephemeral loopback bridge: Dart sends only allowlisted
Git service requests to the confirmed endpoint with automatic redirects off.
HTTP secrets never enter native Git. SSH retains native transport with host pin
and credential destination checks. Validation is owned by app host and
Windows Debug controlled-remote tests; this is not a toolchain or libgit2 upgrade.
