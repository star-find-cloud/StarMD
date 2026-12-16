# OpenCode v2.5.0: ordinary files, searches and file-level rewind

Source pin: OpenCode `e6b216fd824d02493c7696e0dd012ddead3e6135`.
StarMD prior accepted stage: `827488471838932e65a7d974df844d1cd0d0f4bd`.
This stage owns file tool execution and its session/journal boundary, not the production chat entry point.

| Pinned source | Stage behavior and exercise |
| --- | --- |
| `file-access.ts`; `tool/plugin/{read,glob,grep}.ts` | The selected ordinary host workspace and live app grant are separate from tool policy. Resolve canonical workspace resource paths; directory reads and searches enforce descendant scope, and content search cannot expose explicitly denied reads. Search prompts match the query (upstream action resources), file edits match actual destination paths. Existing workspace storage rejects metadata and symlink components; URI text is not accepted as a path. Editor selections expose only an actual attached revision and range; no file-wide write or search through that range grant. |
| `tool/read-filesystem.ts:111–159,177–355`; `tool/plugin/read.ts:354–438` | Small whole file and regular pageable file; line/UTF-8 byte budgets, forward/backward offsets, tail fallback, oversized-line advance, directory sort and paging. Same-directory filename recovery handles four lookalike folds with a separate grant for the corrected file; typo suggestions are limited to names the current scope can read. `opencode_file_read_search_test.dart` uses actual files for these and verifies scope and cancellation. |
| `tool/plugin/glob.ts:23–37,63–99`; `tool/plugin/grep.ts:43–77`; `ripgrep.ts:42–68,211–240,268–322` | Glob and content match output/limits, ignore and hidden-file examples, file-vs-directory behavior, ordering, line and submatch byte coordinates, truncation. Implemented host subset uses ordinary Dart files and no shell or hidden native search CLI. For patterns needing the Rust regex backend, the tool returns an explicit unsupported result. Local ignore subset is not full Git/user/global/ancestor semantics. |
| `tool/plugin/{write,edit,patch}.ts`; `file-write.ts`; `file-mutation.ts`; `packages/util/src/{bom,patch}.ts` | Whole write preserves an existing UTF-8 BOM; edit uses exact/typography/trailing-whitespace tiers and preserves unchanged LF/CRLF data, with explicit CR-only change semantics. Patch resolves complete batches and tracks individually landed effects, including a destination write followed by failed source removal. The model policy still selects patch vs write/edit. Mutation locks are by path; existing editor queue is used for physical replacement and recording its observed result. Non-UTF-8 edits do not rewrite lossy text. |
| `session/revert.ts`, `session/runner/step.ts`; StarMD's file-only product rule | Every confirmed effect records exact pre-write bytes, existence and last applied identity for the owning user turn only. Session stages write durable file-revert intent before hiding the chat suffix, and exact committed intent reconciles an implicit prompt commit without modifying Git. A partial recovery reports affected paths and does not hide chat until no failures remain. No whole workspace snapshot or Git rollback. |

Host run command (inside `app` with project SDK and cached deps):

```sh
flutter pub get --offline --enforce-lockfile
flutter test --no-pub \
  test/opencode_file_edit_patch_test.dart \
  test/opencode_file_read_search_test.dart \
  test/opencode_file_read_names_test.dart \
  test/opencode_turn_file_backup_test.dart \
  test/opencode_workspace_file_tools_test.dart
```

Known boundaries needing explicit evidence: Windows and Windows identity calls are supervisor-side, not claimed as run by Dot. Root storage is an ordinary host directory. Android's linked document source grants a single content URI and has no authorized directory walker/search provider; the URI must not be coerced to a Dart file path. No mobile device or build, real model account, complete upstream Bun suite, or production chat/UI acceptance. No general ripgrep/Rust regular expression parity, full ignore parity, arbitrary paired-environment/resource URIs, external formatter plug-ins, or media attachment/skill discovery from Read in this stage. Filename correction does not perform full Unicode NFC, locale collation or search for a moved/missing ancestor. POSIX file permission bits are preserved and deleted files recover their original permission bits, excluding setuid/setgid/sticky. File creation can create absent parent directories; the file-only revert does not delete empty parents. A patch that depends on converting an existing file into an intermediate directory at the same path is not covered by this adapter. A host mutation and its private journal are not a cross-filesystem atomic transaction; if a process is lost between physical effects and a verified receipt, recovery checks evidence and does not overwrite ambiguous state. Normal file-system changes are rechecked, not a guarantee against malicious OS-level link swaps between check and syscall.

## Reproducing the stage

- On a temporary ordinary workspace, run `opencode_workspace_file_tools_test.dart` for active grants, selection scope, actual write/read, same-target ordering, and a real local TLS Responses connection that drops after two physical writes and an unfinished third call. The reconnect must replay only the two recorded results; the selected turn restores only the first two paths.
- The recovery tests use an application-private SQLite file, reopen it, observe per-path success/failure (including same bytes from a different file), then verify exact bytes, permissions, move-source/target, and unaffected Git Index/HEAD in a separate fixture. Neither tool mutation nor recovery calls Git. Node 6 provides the separate native Git tool surface.
- Android source distinction: `LinkedDocumentAccess.kt` uses the exact persisted **single-document** grant to read, conditionally write and check missing; `WorkspaceDirectoryProvider.kt` serves a **read-only outgoing** SAF view of a directory already opened in StarMD. The latter is not an incoming tree grant or a search backend. The current verified identity adapter uses `statx`; even an ordinary directory is not assumed to have every native identity field on every Android release/filesystem. The Windows identity and case-folded rename path must be exercised under actual Windows Debug before that platform is marked verified.
