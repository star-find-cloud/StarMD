enum AppErrorCode {
  invalidPath,

  /// Link is unsupported, outside the workspace, missing or has no handler.
  linkUnavailable,

  /// The local HTML was read, but its dependencies could not be parsed.
  htmlDependenciesUnparseable,

  /// The platform could not launch a file manager for the selected directory.
  fileManagerUnavailable,

  /// The selected original was moved or its document grant was revoked.
  linkAccessLost,
  linkReadOnly,
  linkedDocumentTooLarge,

  /// Creating or renaming would replace an existing path.
  pathAlreadyExists,

  /// The 30-day directory recovery window has closed.
  trashExpired,

  /// Another StarMD instance changed the directory catalog.
  workspaceCatalogChanged,

  /// A separately recycled descendant still needs its original parent.
  directoryContainsTrash,
  unsupportedEncoding,
  fileChangedExternally,
  storageFailed,

  /// A recovery record has an unknown version or malformed content.
  draftIncompatible,

  /// Worktree data is untouched but private draft backup could not be written.
  draftStorageFailed,
  gitFailed,

  /// Existing Git metadata could not be opened as a repository.
  gitRepositoryUnavailable,

  /// The selected directory is Git metadata without a working tree.
  gitWorkingTreeRequired,
  repositoryBusy,
  nothingStaged,
  invalidInput,

  /// Model base URL is not a credential-free HTTPS endpoint.
  invalidModelEndpoint,

  /// Unknown or damaged private preference schema; preserve it.
  preferencesIncompatible,

  /// Another settings writer changed the loaded baseline.
  preferencesChanged,

  /// Private settings cannot be read or atomically replaced.
  preferencesStorageFailed,

  /// A selected reference no longer belongs to this workspace index.
  chatReferenceInvalid,

  /// No production model request adapter has been configured.
  modelTransportUnavailable,

  /// Safe model error without raw provider messages or request content.
  modelRequestFailed,
  modelRequestWithEffortRejected,

  /// Provider refused the supplied model credential.
  modelAuthenticationFailed,

  /// Do not forward document content or credentials to a redirect target.
  modelRedirectRejected,
  modelRateLimited,
  chatGptUsageLimit,
  chatGptUsageUnavailable,
  chatGptListenerFailed,
  chatGptBrowserFailed,
  chatGptCallbackInvalid,
  chatGptExchangeFailed,
  chatGptExchangeNetworkFailed,
  chatGptExchangeProxyFailed,
  chatGptExchangeTlsFailed,
  chatGptExchangeTimedOut,
  chatGptKeysFailed,
  chatGptIdentityInvalid,
  chatGptSignInFailed,
  chatGptCatalogDenied,
  modelTimeout,

  /// The complete request exceeds the explicit local transfer limit.
  modelContextTooLarge,

  /// A streaming response ended before its protocol terminator.
  modelStreamInterrupted,

  /// Malformed or unsupported provider response; never apply it.
  modelResponseInvalid,
  modelOutputLimit,

  /// The endpoint did not return an SSE stream for a streaming request.
  modelStreamingRequired,

  /// An attached document has a pending recovery choice in the editor.
  aiDraftRecoveryRequired,

  /// The model exceeded the number of tool calls allowed in one request.
  aiToolLimit,

  /// The provider returned tool markup as text even after one correction.
  aiToolProtocol,

  /// Git stage would ignore unsaved changes in the attached document.
  aiGitSaveFirst,

  /// The current Index also contains files outside the model's scope.
  aiGitUnapprovedIndex,

  /// A selected document, selection, repository or authorization changed.
  aiContextChanged,

  /// Model proposal targets an unauthorized path/range or ambiguous source.
  aiProposalInvalid,
  invalidRemoteUrl,
  insecureCredentials,

  /// The confirmed destination/account no longer matches the secret's scope.
  credentialScopeChanged,

  /// System protected storage is unavailable; session-only input can continue.
  credentialStorageUnavailable,

  /// Stored envelope is corrupt or incompatible; preserve until explicit delete.
  credentialInvalid,

  /// No saved credential exists for this exact purpose, account and endpoint.
  credentialMissing,

  /// The protected OS record is too small for this payload.
  credentialTooLarge,
  remoteFailed,

  /// The branch, remote or endpoint changed while the settings were open.
  remoteSettingsChanged,

  /// Server refused authentication; re-enter the scoped credential.
  remoteAuthenticationFailed,

  /// HTTP moved to another target; review the configured endpoint explicitly.
  remoteRedirectRejected,

  /// Cancellation reached a safe boundary; do not force-stop native writes.
  operationCancelled,
  pushNonFastForward,

  /// Branch, endpoint or HEAD changed after the confirmation snapshot.
  pushPlanChanged,
  pushRejected,

  /// Push may have applied; inspect remote state before retrying.
  pushVerificationFailed,
  serverVerificationFailed,
  unsavedDocuments,
  worktreeNotClean,

  /// The checked-out branch or the available choices changed while selecting.
  branchSelectionChanged,

  /// A new local branch needs a valid Git branch name.
  invalidBranchName,

  /// The requested local reference collides with an existing branch.
  branchNameTaken,

  /// No commit exists yet to use as the new branch's starting point.
  branchNeedsCommit,

  /// A branch switch left a named stash available for manual recovery.
  branchStashRetained,
  missingUpstream,
  branchesDiverged,
  pullRecoveryRequired,

  /// Merge parents, conflict stages, disk or confirmed Index changed.
  mergeStale,
  mergeUnsupported,

  /// Wiki snapshots belong to independently created libraries.
  wikiLibraryMismatch,

  /// Neither the event history nor Git provides a reliable baseline.
  wikiBaseUnavailable,

  /// The SQLite snapshot uses an unsupported schema.
  wikiSchemaUnsupported,
  mergeUnresolved,
  mergeDraftIncompatible,
  mergeDraftStorageFailed,

  /// Result is on disk; the recovery record permits retrying Index only.
  mergeIndexUpdateFailed,

  /// A merge commit exists but repository state cleanup must be retried.
  mergeCleanupRequired,

  /// The document changed while its editing menu was open.
  editorChanged,

  /// The editor refused a requested block insertion.
  aiEditorLimit,
  editorInsertFailed,

  /// An unclosed top-level fence would absorb the new HTML reference.
  editorCloseFenceBeforeHtml,

  /// The platform could not write the requested text to the clipboard.
  clipboardWriteFailed,
}

/// Safe, structured failure. Platform exception text never reaches the UI.
class AppError implements Exception {
  const AppError(this.code, {this.nativeErrorClass});
  final AppErrorCode code;

  /// Native numeric category only; never retain a native message or URL.
  final int? nativeErrorClass;
  @override
  String toString() => 'AppError(${code.name}, nativeClass=$nativeErrorClass)';
}

/// Only locally classified media and payload labels may cross into the UI.
class ModelStreamFormatError extends AppError {
  const ModelStreamFormatError({
    required this.status,
    required this.media,
    required this.shape,
  }) : super(AppErrorCode.modelStreamingRequired);
  final int status;
  final String media, shape;
}

/// Last Markdown page present in the tools-disabled conclusion request.
typedef ModelReadPage = ({String path, int from, int to});

class ModelToolProtocolError extends AppError {
  ModelToolProtocolError(List<ModelReadPage> pages)
    : pages = List.unmodifiable(pages),
      super(AppErrorCode.aiToolProtocol);
  final List<ModelReadPage> pages;
}
