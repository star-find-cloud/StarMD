/// StarMD: numeric remote failure copied while libgit2's error is still valid.
/// Never retains the native message, URL or credential data.
class RemoteOperationError implements Exception {
  const RemoteOperationError(this.code, this.category);
  final int code;
  final int? category;
  @override
  String toString() => 'RemoteOperationError($code, $category)';
}
