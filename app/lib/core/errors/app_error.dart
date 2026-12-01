enum AppErrorCode {
  invalidPath,

  /// Creating or renaming would replace an existing path.
  pathAlreadyExists,
  unsupportedEncoding,
  fileChangedExternally,
  storageFailed,

  /// A recovery record has an unknown version or malformed content.
  draftIncompatible,

  /// Worktree data is untouched but private draft backup could not be written.
  draftStorageFailed,
  gitFailed,
  repositoryBusy,
  nothingStaged,
  invalidInput,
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
  serverVerificationFailed,
  unsavedDocuments,
  worktreeNotClean,
  missingUpstream,
  branchesDiverged,
  pullRecoveryRequired,

  /// The document changed while its editing menu was open.
  editorChanged,

  /// The editor refused a requested block insertion.
  editorInsertFailed,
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
