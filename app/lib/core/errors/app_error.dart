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
