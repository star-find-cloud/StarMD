import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/git/remote_access.dart';
import 'package:starmd/git/remote_repository_service.dart';

void main() {
  test('public HTTPS clone and pull with default TLS verification', () async {
    final root = await Directory.systemTemp.createTemp('starmd_https_');
    addTearDown(() => root.delete(recursive: true));
    final remote = RemoteRepositoryService(
      DocumentStore(root, WorkspaceQueue()),
    );
    await remote.clone(
      'https://github.com/octocat/Hello-World.git',
      const RemoteAccess(),
    );
    expect(await File('${root.path}/README').exists(), true);
    expect(await remote.pull(const RemoteAccess()), PullOutcome.upToDate);
  }, skip: Platform.environment['STARMDS_PUBLIC_HTTPS_TEST'] != '1');
}
