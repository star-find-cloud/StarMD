import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/git/remote_access.dart';
import 'package:starmd/git/remote_repository_service.dart';
import 'package:starmd/main.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android native HTTP and pinned SSH clone/pull', (tester) async {
    final path = (await filesChannel.invokeMethod<String>('root'))!;
    final fixture = jsonDecode(
      await File('${Directory(path).parent.path}/network-fixture.json')
          .readAsString(),
    ) as Map<String, dynamic>;
    final local = await Directory(
      '$path/remote-${DateTime.now().microsecondsSinceEpoch}',
    ).create();
    final manager = WorkspaceManager(DocumentStore(local, WorkspaceQueue()));
    await manager.load();
    Future<String> advance() async {
      final client = HttpClient();
      try {
        final request = await client.getUrl(
          Uri.parse(fixture['control'] as String),
        );
        final response = await request.close();
        expect(response.statusCode, 200);
        return await utf8.decoder.bind(response).join();
      } finally {
        client.close();
      }
    }

    final client = HttpClient();
    try {
      final response = await (await client.getUrl(
        Uri.parse('${fixture['httpUrl']}/info/refs?service=git-upload-pack'),
      )).close();
      expect(
        response.statusCode,
        200,
        reason: 'HTTP fixture reachable from Android',
      );
      expect(
        await utf8.decoder.bind(response).join(),
        startsWith('001e# service=git-upload-pack'),
      );
    } finally {
      client.close();
    }
    final http = await manager.importRepository(
      fixture['httpUrl'] as String,
      const RemoteAccess(),
    );
    for (final sample in {
      'lf.md': 'A\nB\n',
      'crlf.md': 'A\r\nB\r\n',
      'cr.md': 'A\rB\r',
      'mixed.md': 'A\r\nB\rC\n',
    }.entries) {
      final session = await http.open(sample.key);
      final controller = SourceTextController(session);
      expect(session.text, sample.value);
      expect(controller.text, logicalLines(sample.value));
      await http.save(session);
      expect(
        await File('${http.root.path}/${sample.key}').readAsBytes(),
        utf8.encode(sample.value),
      );
      controller.dispose();
      session.dispose();
    }
    final phase1 = await advance();
    expect(
      await RemoteRepositoryService(http).pull(const RemoteAccess()),
      PullOutcome.fastForwarded,
    );
    expect(await File('${http.root.path}/a.md').readAsString(), phase1);
    final access = RemoteAccess(
      username: 'git',
      publicKey: fixture['publicKey'] as String,
      privateKey: fixture['privateKey'] as String,
      hostFingerprint: fixture['hostFingerprint'] as String,
    );
    final ssh = await manager.importRepository(
      fixture['sshUrl'] as String,
      access,
    );
    final phase2 = await advance();
    expect(
      await RemoteRepositoryService(ssh).pull(access),
      PullOutcome.fastForwarded,
    );
    expect(await File('${ssh.root.path}/a.md').readAsString(), phase2);
    expect(
      (await WorkspaceManager(manager.local).load()).root.path,
      ssh.root.path,
    );
    if (fixture['publicHttps'] == true) {
      final public = await Directory(
        '$path/https-${DateTime.now().microsecondsSinceEpoch}',
      ).create();
      final https = RemoteRepositoryService(
        DocumentStore(public, manager.local.queue),
      );
      await https.clone(
        'https://github.com/octocat/Hello-World.git',
        const RemoteAccess(),
      );
      expect(await File('${public.path}/README').exists(), true);
      expect(await https.pull(const RemoteAccess()), PullOutcome.upToDate);
    }
    await tester.pumpWidget(StarMdApp(store: http));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
  });
}
