import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/git/remote_access.dart';
import 'package:starmd/git/remote_repository_service.dart';

void main() {
  late Directory temporary;
  late Directory seed;
  late Directory origin;
  late String backend;
  Future<String> git(String root, List<String> args) async {
    final result = await Process.run('git', [
      '-c',
      'user.name=Synthetic',
      '-c',
      'user.email=test@example.invalid',
      '-c',
      'commit.gpgSign=false',
      '-c',
      'core.autocrlf=false',
      '-C',
      root,
      ...args,
    ]);
    expect(
      result.exitCode,
      0,
      reason: 'Git fixture command failed: ${args.first}',
    );
    return result.stdout as String;
  }

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('starmd_remote_');
    seed = await Directory('${temporary.path}/seed').create();
    origin = Directory('${temporary.path}/origin.git');
    await git(seed.path, ['init', '-b', 'main']);
    // Windows native checkout may write attributes before loading that file's
    // own rules. CRLF keeps this fixture identical with global autocrlf=true.
    await File('${seed.path}/.gitattributes').writeAsString(
      '* -text\r\neol-lf.md text eol=lf\r\neol-crlf.md text eol=crlf\r\n',
    );
    await File('${seed.path}/a.md').writeAsString('initial\n');
    for (final sample in {
      'lf.md': 'A\nB\n',
      'crlf.md': 'A\r\nB\r\n',
      'cr.md': 'A\rB\r',
      'mixed.md': 'A\r\nB\rC\n',
      'eol-lf.md': 'A\nB\n',
      'eol-crlf.md': 'A\nB\n',
    }.entries) {
      await File('${seed.path}/${sample.key}')
          .writeAsBytes(utf8.encode(sample.value));
    }
    await git(seed.path, ['add', '.']);
    await git(seed.path, ['commit', '-m', 'initial']);
    await git(seed.path, ['clone', '--bare', seed.path, origin.path]);
    final exec = (await Process.run('git', [
      '--exec-path',
    ])).stdout.toString().trim();
    backend = '$exec/git-http-backend${Platform.isWindows ? '.exe' : ''}';
  });
  tearDown(() async {
    await temporary.delete(recursive: true);
  });
  Future<void> advance(String value) async {
    await File('${seed.path}/a.md').writeAsString(value);
    await git(seed.path, ['add', 'a.md']);
    await git(seed.path, ['commit', '-m', value.trim()]);
    await git(seed.path, ['push', origin.path, 'main']);
  }

  Matcher failure(AppErrorCode code) =>
      isA<AppError>().having((e) => e.code, 'code', code);
  Future<HttpServer> http() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final body = await request.fold<List<int>>([], (a, b) => a..addAll(b));
      final process = await Process.start(
        backend,
        [],
        environment: {
          'GIT_PROJECT_ROOT': temporary.path,
          'GIT_HTTP_EXPORT_ALL': '1',
          'REQUEST_METHOD': request.method,
          'PATH_INFO': request.uri.path,
          'QUERY_STRING': request.uri.query,
          'CONTENT_TYPE': request.headers.contentType?.mimeType ?? '',
          'CONTENT_LENGTH': '${body.length}',
          'REMOTE_ADDR': '127.0.0.1',
        },
      );
      process.stdin.add(body);
      await process.stdin.close();
      final err = process.stderr.drain<void>();
      final bytes = await process.stdout.fold<List<int>>(
        [],
        (a, b) => a..addAll(b),
      );
      await process.exitCode;
      await err;
      var split = -1;
      var delimiter = 4;
      for (var i = 0; i < bytes.length - 3; i++) {
        if (bytes[i] == 13 &&
            bytes[i + 1] == 10 &&
            bytes[i + 2] == 13 &&
            bytes[i + 3] == 10) {
          split = i;
          break;
        }
      }
      if (split < 0) {
        delimiter = 2;
        for (var i = 0; i < bytes.length - 1; i++) {
          if (bytes[i] == 10 && bytes[i + 1] == 10) {
            split = i;
            break;
          }
        }
      }
      if (split < 0) {
        request.response.statusCode = 500;
        await request.response.close();
        return;
      }
      for (final line
          in latin1.decode(bytes.sublist(0, split)).split(RegExp(r'\r?\n'))) {
        final colon = line.indexOf(':');
        if (colon < 0) continue;
        final key = line.substring(0, colon);
        final value = line.substring(colon + 1).trim();
        if (key.toLowerCase() == 'status') {
          request.response.statusCode = int.parse(value.split(' ').first);
        } else {
          request.response.headers.set(key, value);
        }
      }
      request.response.add(bytes.sublist(split + delimiter));
      await request.response.close();
    });
    return server;
  }

  test('remote validation rejects secret URLs and plaintext credentials', () {
    for (final url in [
      'file:///tmp/a',
      'https://user:secret@host/a.git',
      'http://host/a?token=secret',
      'git://host/a',
      '../a',
    ]) {
      expect(
        () => RemoteAddress.parse(url),
        throwsA(failure(AppErrorCode.invalidRemoteUrl)),
      );
    }
    expect(
      RemoteAddress.parse('git@example.invalid:team/repo.git').protocol,
      RemoteProtocol.ssh,
    );
    expect(
      RemoteAddress.parse('ssh://git@example.invalid:2222/team/repo.git').host,
      'example.invalid',
    );
    expect(
      () => const RemoteAccess(
        username: 'a',
        password: 'b',
      ).validate(RemoteAddress.parse('http://host/a.git')),
      throwsA(failure(AppErrorCode.insecureCredentials)),
    );
  });
  test(
    'HTTP clone, managed workspace restore, safe pull and branch relationships',
    () async {
      final server = await http();
      addTearDown(() => server.close(force: true));
      final local = await Directory('${temporary.path}/local').create();
      final store = DocumentStore(local, WorkspaceQueue());
      await store.import('keep.md', utf8.encode('keep'));
      final manager = WorkspaceManager(store);
      await manager.load();
      final imported = await manager.importRepository(
        'http://127.0.0.1:${server.port}/origin.git',
        const RemoteAccess(),
      );
      expect(await File('${local.path}/keep.md').readAsString(), 'keep');
      final restored = await WorkspaceManager(store).load();
      expect(restored.root.path, imported.root.path);
      for (final sample in {
        'lf.md': 'A\nB\n',
        'crlf.md': 'A\r\nB\r\n',
        'cr.md': 'A\rB\r',
        'mixed.md': 'A\r\nB\rC\n',
        'eol-lf.md': 'A\nB\n',
        'eol-crlf.md': 'A\r\nB\r\n',
      }.entries) {
        expect(
          await File('${restored.root.path}/${sample.key}').readAsBytes(),
          utf8.encode(sample.value),
          reason: sample.key,
        );
      }
      final remote = RemoteRepositoryService(restored);
      expect(await remote.pull(const RemoteAccess()), PullOutcome.upToDate);
      await advance('remote A\n');
      expect(
        await remote.pull(const RemoteAccess()),
        PullOutcome.fastForwarded,
      );
      expect(
        await File('${restored.root.path}/a.md').readAsString(),
        'remote A\n',
      );
      expect(
        (await git(restored.root.path, ['rev-parse', 'HEAD'])).trim(),
        (await git(origin.path, ['rev-parse', 'HEAD'])).trim(),
      );
      expect(
        await git(restored.root.path, ['status', '--porcelain=v1']),
        isEmpty,
      );
      await File('${restored.root.path}/a.md').writeAsString('draft\n');
      await expectLater(
        remote.pull(const RemoteAccess()),
        throwsA(failure(AppErrorCode.worktreeNotClean)),
      );
      expect(
        await File('${restored.root.path}/a.md').readAsString(),
        'draft\n',
      );
      await File('${restored.root.path}/a.md').writeAsString('local\n');
      await git(restored.root.path, ['add', 'a.md']);
      await git(restored.root.path, ['commit', '-m', 'local']);
      expect(await remote.pull(const RemoteAccess()), PullOutcome.localAhead);
      await advance('remote B\n');
      final before = await git(restored.root.path, ['rev-parse', 'HEAD']);
      await expectLater(
        remote.pull(const RemoteAccess()),
        throwsA(failure(AppErrorCode.branchesDiverged)),
      );
      expect(await git(restored.root.path, ['rev-parse', 'HEAD']), before);
      expect(
        await File('${restored.root.path}/a.md').readAsString(),
        'local\n',
      );
      await git(restored.root.path, ['fsck', '--full']);
      await manager.select('local');
      expect((await WorkspaceManager(store).load()).root.path, store.root.path);
    },
  );
  test(
    'failed import and unknown metadata preserve the current local files',
    () async {
      final server = await http();
      addTearDown(() => server.close(force: true));
      final root = await Directory('${temporary.path}/local').create();
      final store = DocumentStore(root, WorkspaceQueue());
      await store.import('keep.md', utf8.encode('keep'));
      final manager = WorkspaceManager(store);
      await manager.load();
      await expectLater(
        manager.importRepository(
          'http://127.0.0.1:${server.port}/missing.git',
          const RemoteAccess(),
        ),
        throwsA(failure(AppErrorCode.remoteFailed)),
      );
      expect(manager.activeId, 'local');
      expect(manager.entries.length, 1);
      expect(await manager.metadata.exists(), false);
      await manager.metadata.writeAsString('{"version":999}');
      await expectLater(
        WorkspaceManager(store).load(),
        throwsA(failure(AppErrorCode.invalidInput)),
      );
      expect(await manager.metadata.readAsString(), '{"version":999}');
      expect(await File('${root.path}/keep.md').readAsString(), 'keep');
    },
  );
  test(
    'SSH clone/pull accepts pinned host and rejects a changed fingerprint',
    () async {
      final process = await Process.start('python', [
        'test/support/ssh_server.py',
        temporary.path,
        origin.path,
      ]);
      addTearDown(() => process.kill());
      process.stderr.drain<void>();
      final first = await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 15));
      final info = jsonDecode(first) as Map<String, dynamic>;
      final access = RemoteAccess(
        username: 'git',
        publicKey: await File('${temporary.path}/client.pub').readAsString(),
        privateKey: await File('${temporary.path}/client.pem').readAsString(),
        hostFingerprint: info['fingerprint'] as String,
      );
      final root = await Directory('${temporary.path}/ssh-clone').create();
      final remote = RemoteRepositoryService(
        DocumentStore(root, WorkspaceQueue()),
      );
      await remote.clone(
        'ssh://git@127.0.0.1:${info['port']}/repository.git',
        access,
      );
      await advance('via SSH\n');
      expect(await remote.pull(access), PullOutcome.fastForwarded);
      expect(await File('${root.path}/a.md').readAsString(), 'via SSH\n');
      final bad = RemoteAccess(
        username: 'git',
        publicKey: access.publicKey,
        privateKey: access.privateKey,
        hostFingerprint:
            'SHA256:${base64.encode(List.filled(32, 0)).replaceAll('=', '')}',
      );
      await expectLater(
        remote.pull(bad),
        throwsA(failure(AppErrorCode.serverVerificationFailed)),
      );
      expect(await git(root.path, ['status', '--porcelain=v1']), isEmpty);
      await git(root.path, ['fsck', '--full']);
    },
    skip: !File('build/test-tools/paramiko/__init__.py').existsSync(),
  );
  test('interrupted fast-forward retains journal and safely resumes after ref lock clears', () async {
    final server = await http();
    addTearDown(() => server.close(force: true));
    final root = await Directory('${temporary.path}/recovery').create();
    final remote = RemoteRepositoryService(
      DocumentStore(root, WorkspaceQueue()),
    );
    await remote.clone(
      'http://127.0.0.1:${server.port}/origin.git',
      const RemoteAccess(),
    );
    final before = await git(root.path, ['rev-parse', 'HEAD']);
    await advance('recover me\n');
    final lock = await File('${root.path}/.git/refs/heads/main.lock').create();
    await expectLater(
      remote.pull(const RemoteAccess()),
      throwsA(failure(AppErrorCode.pullRecoveryRequired)),
    );
    expect(await git(root.path, ['rev-parse', 'HEAD']), before);
    expect(await File('${root.path}/.git/starmd-pull.json').exists(), true);
    await lock.delete();
    expect(await remote.pull(const RemoteAccess()), PullOutcome.fastForwarded);
    expect(await File('${root.path}/a.md').readAsString(), 'recover me\n');
    expect(await git(root.path, ['status', '--porcelain=v1']), isEmpty);
    expect(await File('${root.path}/.git/starmd-pull.json').exists(), false);
    await git(root.path, ['fsck', '--full']);
  });
}
