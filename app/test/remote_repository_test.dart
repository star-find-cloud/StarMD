import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/git/remote_access.dart';
import 'package:starmd/git/remote_repository_service.dart';
import 'package:starmd/git/remote_cancellation.dart';
import 'package:starmd/git/repository_service.dart';
import 'package:starmd/merge/merge_repository.dart';
import 'package:starmd/merge/merge_session.dart';

import 'support/http_git_server.dart';

void main() => remoteTests();

void remoteTests({bool native = false}) {
  void check(String name, FutureOr<void> Function() body, {bool skip = false}) {
    if (native) {
      testWidgets(name, (tester) async {
        await tester.runAsync(() async {
          await body();
        });
      }, skip: skip);
    } else {
      test(name, body, skip: skip);
    }
  }

  final evidence = Platform.environment['STARMDS_EVIDENCE'];
  final appRoot = evidence == null
      ? Directory.current.path
      : p.normalize(p.join(evidence, '..', '..', '..'));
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
    await git(origin.path, ['config', 'http.receivepack', 'true']);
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
  Future<HttpServer> http({
    SecurityContext? tls,
    bool authenticated = false,
    String? redirectTo,
    void Function(String?)? observe,
    Future<void>? waitUntil,
  }) => startGitHttpServer(
    root: temporary,
    backend: backend,
    tls: tls,
    authenticated: authenticated,
    redirectTo: redirectTo,
    observe: observe,
    waitUntil: waitUntil,
  );

  check('TLS trust, authentication retry and redirected credentials stay within the confirmed endpoint', () async {
    final generated = await Process.run('python', [
      p.join(appRoot, 'test/support/tls_certificate.py'),
      temporary.path,
    ]);
    expect(generated.exitCode, 0, reason: 'Synthetic TLS generation');
    final tls = SecurityContext()
      ..useCertificateChain('${temporary.path}/server.pem')
      ..usePrivateKey('${temporary.path}/server-key.pem');
    final server = await http(tls: tls, authenticated: true);
    addTearDown(() => server.close(force: true));
    final url = 'https://127.0.0.1:${server.port}/origin.git';
    await expectLater(
      RemoteRepositoryService.testConnection(url, const RemoteAccess()),
      throwsA(failure(AppErrorCode.serverVerificationFailed)),
    );
    final root = await Directory('${temporary.path}/untrusted').create();
    await expectLater(
      RemoteRepositoryService(DocumentStore(root, WorkspaceQueue())).clone(
        url,
        const RemoteAccess(username: 'synthetic', password: 'correct'),
      ),
      throwsA(failure(AppErrorCode.serverVerificationFailed)),
    );
    // Only this injected test client trusts the synthetic CA; production never
    // disables certificate validation and no Windows trust store is modified.
    final trusted = SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificates('${temporary.path}/ca.pem');
    HttpClient client() => HttpClient(context: trusted);
    final correct = await Directory('${temporary.path}/correct-password')
        .create();
    final remote = RemoteRepositoryService(
      DocumentStore(correct, WorkspaceQueue()),
      httpClientFactory: client,
    );
    await remote.clone(
      url,
      const RemoteAccess(username: 'synthetic', password: 'correct'),
    );
    expect(await remote.upstreamUrl(), url);
    expect(await File('${correct.path}/a.md').readAsString(), 'initial\n');
    await expectLater(
      remote.pull(const RemoteAccess(username: 'synthetic', password: 'wrong')),
      throwsA(failure(AppErrorCode.remoteAuthenticationFailed)),
    );
    expect(
      await remote.pull(
        const RemoteAccess(username: 'synthetic', password: 'correct'),
      ),
      PullOutcome.upToDate,
    );
    var reached = 0;
    var secretReached = false;
    final destination = await http(
      tls: tls,
      observe: (authorization) {
        reached++;
        secretReached |= authorization != null;
      },
    );
    addTearDown(() => destination.close(force: true));
    for (final host in ['127.0.0.1', 'localhost']) {
      final redirect = await http(
        tls: tls,
        authenticated: true,
        redirectTo: 'https://$host:${destination.port}/origin.git',
      );
      addTearDown(() => redirect.close(force: true));
      final redirectRoot = await Directory('${temporary.path}/redirect-$host')
          .create();
      await expectLater(
        RemoteRepositoryService(
          DocumentStore(redirectRoot, WorkspaceQueue()),
          httpClientFactory: client,
        ).clone(
          'https://127.0.0.1:${redirect.port}/origin.git',
          const RemoteAccess(username: 'synthetic', password: 'correct'),
        ),
        throwsA(failure(AppErrorCode.remoteRedirectRejected)),
      );
    }
    expect(secretReached, false);
    expect(reached, 0);
  });

  check('remote validation rejects secret URLs and plaintext credentials', () {
    for (final url in [
      'file:///tmp/a',
      'https://host/',
      'ssh://git@host:65536/repo.git',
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
  check('remote rows keep same-name branches distinct and reuse their local tracker', () async {
    final checkout = Directory('${temporary.path}/checkout');
    await git(seed.path, ['clone', origin.path, checkout.path]);
    await git(checkout.path, ['remote', 'add', 'fork', origin.path]);
    await git(checkout.path, ['fetch', 'fork']);
    final service = RepositoryService(
      DocumentStore(checkout, WorkspaceQueue()),
    );
    final catalog = await service.branchCatalog();
    final target = catalog.branches.singleWhere(
      (b) => b.remoteBranch == 'fork/main',
    );
    expect(target.createLocal, isTrue);
    expect(target.name, 'fork-main');
    await service.switchBranch(target, catalog);
    expect(
      (await git(checkout.path, ['rev-parse', '--abbrev-ref', '@{u}'])).trim(),
      'fork/main',
    );
    expect(
      (await git(checkout.path, [
        'rev-parse',
        '--abbrev-ref',
        'main@{u}',
      ])).trim(),
      'origin/main',
    );
    final updated = await service.branchCatalog();
    final originMain = updated.branches.singleWhere(
      (b) => b.remoteBranch == 'origin/main',
    );
    expect(originMain.createLocal, isFalse);
    await service.switchBranch(originMain, updated);
    expect(
      (await git(checkout.path, ['branch', '--show-current'])).trim(),
      'main',
    );
  });
  check('create local branch validates names and keeps the reviewed commit and changes', () async {
    final service = RepositoryService(DocumentStore(seed, WorkspaceQueue()));
    final snapshot = await service.branchCatalog();
    for (final (name, error) in [
      ('', AppErrorCode.invalidBranchName),
      ('bad..name', AppErrorCode.invalidBranchName),
      ('-topic', AppErrorCode.invalidBranchName),
      ('MAIN', AppErrorCode.branchNameTaken),
      ('main/topic', AppErrorCode.branchNameTaken),
    ]) {
      await expectLater(
        service.createAndSwitchBranch(name, snapshot),
        throwsA(failure(error)),
      );
    }
    final file = File('${seed.path}/a.md');
    await file.writeAsString('staged');
    await git(seed.path, ['add', 'a.md']);
    await file.writeAsString('working');
    final extra = File('${seed.path}/extra.txt');
    await extra.writeAsString('untracked');
    await service.createAndSwitchBranch('feature/notes', snapshot);
    final current = await service.branchCatalog();
    expect(current.branch, 'feature/notes');
    expect(current.headOid, snapshot.headOid);
    expect(await git(seed.path, ['show', ':a.md']), 'staged');
    expect(await file.readAsString(), 'working');
    expect(await extra.readAsString(), 'untracked');
    await expectLater(
      service.createAndSwitchBranch('stale', snapshot),
      throwsA(failure(AppErrorCode.branchSelectionChanged)),
    );
    expect(await git(seed.path, ['branch', '--list', 'stale']), isEmpty);
    final empty = await Directory('${temporary.path}/empty').create();
    await git(empty.path, ['init', '-b', 'main']);
    final unborn = RepositoryService(DocumentStore(empty, WorkspaceQueue()));
    await expectLater(
      unborn.createAndSwitchBranch('topic', await unborn.branchCatalog()),
      throwsA(failure(AppErrorCode.branchNeedsCommit)),
    );
  });
  check('switch a cloned remote branch and pull its own upstream', () async {
    await git(seed.path, ['switch', '-c', 'topic/docs']);
    final topic = File('${seed.path}/topic.md');
    await topic.writeAsString('first');
    await git(seed.path, ['add', 'topic.md']);
    await git(seed.path, ['commit', '-m', 'topic']);
    await git(seed.path, ['push', origin.path, 'topic/docs']);
    final server = await http();
    addTearDown(() => server.close(force: true));
    final local = await Directory('${temporary.path}/local').create();
    final manager = WorkspaceManager(DocumentStore(local, WorkspaceQueue()));
    await manager.load();
    final store = await manager.importRepository(
      'http://127.0.0.1:${server.port}/origin.git',
      const RemoteAccess(),
    );
    final service = RepositoryService(store);
    final root = store.root.path;
    final choices = await service.listBranches();
    expect(
      choices.where((b) => b.remote == null).single.upstream,
      'refs/remotes/origin/main',
    );
    expect(
      choices.where((b) => b.remote == 'origin').map((b) => b.remoteBranch),
      containsAll(['origin/main', 'origin/topic/docs']),
    );
    final target = choices.singleWhere(
      (b) => b.remoteBranch == 'origin/topic/docs',
    );
    expect(target.remoteBranch, 'origin/topic/docs');
    final from = await service.execute(RepositoryCommand.status);
    final pending = File('$root/local.txt');
    await File('$root/a.md').writeAsString('older change');
    await git(root, ['stash', 'push', '-m', 'preexisting stash']);
    final older = await git(root, ['rev-parse', 'refs/stash']);
    await File('$root/a.md').writeAsString('index');
    await git(root, ['add', 'a.md']);
    await File('$root/a.md').writeAsString('working');
    await pending.writeAsBytes([0, 255, 37]);
    final lock = File('$root/.git/HEAD.lock');
    await lock.create(exclusive: true);
    await expectLater(
      service.switchBranch(target, from),
      throwsA(isA<AppError>()),
    );
    await lock.delete();
    expect((await git(root, ['branch', '--show-current'])).trim(), 'main');
    expect(await File('$root/topic.md').exists(), isFalse);
    expect(await git(root, ['show', ':a.md']), 'index');
    expect(await File('$root/a.md').readAsString(), 'working');
    expect(await pending.readAsBytes(), [0, 255, 37]);
    expect(await git(root, ['rev-parse', 'refs/stash']), older);
    expect(await git(root, ['branch', '--list', 'topic/docs']), isEmpty);
    final ignored = File('$root/topic.md');
    await File('$root/.git/info/exclude')
        .writeAsString('\ntopic.md\n', mode: FileMode.append);
    await ignored.writeAsString('private local copy');
    await expectLater(
      service.switchBranch(target, from),
      throwsA(isA<AppError>()),
    );
    expect(await ignored.readAsString(), 'private local copy');
    expect((await git(root, ['branch', '--show-current'])).trim(), 'main');
    await ignored.delete();
    await service.switchBranch(target, from);
    expect(await git(root, ['show', ':a.md']), 'index');
    expect(await File('$root/a.md').readAsString(), 'working');
    expect(await pending.readAsBytes(), [0, 255, 37]);
    expect(await git(root, ['rev-parse', 'refs/stash']), older);
    await git(root, [
      'restore',
      '--source=HEAD',
      '--staged',
      '--worktree',
      'a.md',
    ]);
    await pending.delete();
    expect(
      (await git(root, ['branch', '--show-current'])).trim(),
      'topic/docs',
    );
    expect(
      (await git(root, ['rev-parse', '--abbrev-ref', '@{u}'])).trim(),
      'origin/topic/docs',
    );
    await topic.writeAsString('second');
    await git(seed.path, ['commit', '-am', 'advance topic']);
    await git(seed.path, ['push', origin.path, 'topic/docs']);
    await File('$root/a.md').writeAsString('local during pull');
    expect(
      await RemoteRepositoryService(store).pull(const RemoteAccess()),
      PullOutcome.fastForwarded,
    );
    expect(await File('$root/a.md').readAsString(), 'local during pull');
    expect(await git(root, ['rev-parse', 'refs/stash']), older);
    await git(root, ['restore', 'a.md']);
    expect(await File('$root/topic.md').readAsString(), 'second');
    final main = (await service.listBranches()).singleWhere(
      (b) => b.name == 'main' && b.remote == null,
    );
    await expectLater(
      service.switchBranch(main, from),
      throwsA(failure(AppErrorCode.branchSelectionChanged)),
    );
    await service.switchBranch(
      main,
      await service.execute(RepositoryCommand.status),
    );
    expect(await File('$root/topic.md').exists(), isFalse);
    expect(await git(root, ['status', '--porcelain']), isEmpty);
  });
  check(
    'branch patch preserves a destination edit in the same document',
    () async {
      final lines = List.generate(24, (i) => 'line $i');
      final base = lines.join('\n');
      final file = File('${seed.path}/a.md');
      await file.writeAsString(base);
      await git(seed.path, ['commit', '-am', 'shared baseline']);
      await git(seed.path, ['switch', '-c', 'other']);
      final destination = base.replaceFirst('line 0', 'destination edit');
      await file.writeAsString(destination);
      await git(seed.path, ['commit', '-am', 'first line']);
      await git(seed.path, ['switch', 'main']);
      final edited = base.replaceFirst('line 23', 'working edit');
      await file.writeAsString(edited);
      final service = RepositoryService(DocumentStore(seed, WorkspaceQueue()));
      final branch = (await service.listBranches()).singleWhere(
        (b) => b.name == 'other',
      );
      await service.switchBranch(
        branch,
        await service.execute(RepositoryCommand.status),
      );
      expect(await git(seed.path, ['show', ':a.md']), destination);
      expect(
        await file.readAsString(),
        destination.replaceFirst('line 23', 'working edit'),
      );
      expect(await git(seed.path, ['stash', 'list']), isEmpty);
    },
  );
  for (final untracked in [false, true]) {
    check(
      'branch patch conflict preserves the ${untracked ? "untracked" : "tracked"} version in the identified stash',
      () async {
        final filename = untracked ? 'new.txt' : 'a.md';
        final file = File('${seed.path}/$filename');
        await git(seed.path, ['switch', '-c', 'other']);
        await file.writeAsString('destination');
        await git(seed.path, ['add', filename]);
        await git(seed.path, ['commit', '-m', 'destination']);
        await git(seed.path, ['switch', 'main']);
        await file.writeAsString('local copy');
        final service = RepositoryService(
          DocumentStore(seed, WorkspaceQueue()),
        );
        final other = (await service.listBranches()).singleWhere(
          (branch) => branch.name == 'other',
        );
        final snapshot = await service.execute(RepositoryCommand.status);
        await expectLater(
          service.switchBranch(other, snapshot),
          throwsA(isA<BranchStashRecovery>()),
        );
        expect(
          (await git(seed.path, ['branch', '--show-current'])).trim(),
          'other',
        );
        expect(await git(seed.path, ['show', 'HEAD:$filename']), 'destination');
        expect(
          await git(seed.path, [
            'show',
            '${untracked ? "refs/stash^3" : "refs/stash"}:$filename',
          ]),
          'local copy',
        );
      },
    );
  }
  check(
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
      expect(await remote.pull(const RemoteAccess()), PullOutcome.upToDate);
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
  check(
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
  check(
    'SSH clone/pull accepts pinned host and rejects a changed fingerprint',
    () async {
      final process = await Process.start('python', [
        p.join(appRoot, 'test/support/ssh_server.py'),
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
      final endpoint = 'ssh://git@127.0.0.1:${info['port']}/repository.git';
      await RemoteRepositoryService.testConnection(endpoint, access);
      await remote.clone(endpoint, access);
      await advance('via SSH\n');
      expect(await remote.pull(access), PullOutcome.fastForwarded);
      expect(await File('${root.path}/a.md').readAsString(), 'via SSH\n');
      await File('${root.path}/a.md').writeAsString('SSH push\n');
      await git(root.path, ['add', 'a.md']);
      await git(root.path, ['commit', '-m', 'SSH push']);
      expect(
        await remote.push(await remote.preparePush(), access),
        PushOutcome.pushed,
      );
      expect(await git(origin.path, ['show', 'main:a.md']), 'SSH push\n');
      final wrongKey = RemoteAccess(
        username: 'git',
        publicKey: await File('${temporary.path}/wrong.pub').readAsString(),
        privateKey: await File('${temporary.path}/wrong.pem').readAsString(),
        hostFingerprint: access.hostFingerprint,
      );
      await expectLater(
        remote.pull(wrongKey),
        throwsA(failure(AppErrorCode.remoteAuthenticationFailed)),
      );
      expect(await remote.pull(access), PullOutcome.upToDate);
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
      await expectLater(
        RemoteRepositoryService.testConnection(endpoint, bad),
        throwsA(failure(AppErrorCode.serverVerificationFailed)),
      );
      expect(await git(root.path, ['status', '--porcelain=v1']), isEmpty);
      await git(root.path, ['fsck', '--full']);
    },
    skip: !File(p.join(appRoot, 'build/test-tools/paramiko/__init__.py'))
        .existsSync(),
  );
  check('interrupted fast-forward retains journal and safely resumes after ref lock clears', () async {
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

  check('remote settings save, switch and reject stale branch or endpoint selections', () async {
    var requests = 0;
    final server = await http(observe: (_) => requests++);
    addTearDown(() => server.close(force: true));
    final url = 'http://127.0.0.1:${server.port}/origin.git';
    const access = RemoteAccess();
    await RemoteRepositoryService.testConnection(url, access);
    expect(requests, 1);
    final remote = RemoteRepositoryService(
      DocumentStore(seed, WorkspaceQueue()),
    );
    final fresh = await remote.settings();
    expect(fresh.branch, 'main');
    expect(fresh.current, isNull);
    expect(fresh.remotes, isEmpty);
    final lock = await File('${seed.path}/.git/config.lock').create();
    await expectLater(
      remote.saveSettings(fresh, name: 'origin', url: url),
      throwsA(failure(AppErrorCode.gitFailed)),
    );
    await lock.delete();
    expect((await remote.settings()).remotes, isEmpty);
    await remote.saveSettings(fresh, name: 'origin', url: url);
    final first = await remote.settings();
    expect(first.current, 'origin');
    expect(first.remotes.single.pushUrl, url);
    expect(first.remotes.single.separatePushUrl, isFalse);
    expect(await remote.pull(access, expected: first), PullOutcome.upToDate);
    await git(seed.path, ['remote', 'add', 'other', url]);
    await git(seed.path, ['update-ref', 'refs/remotes/other/main', 'HEAD']);
    Future<int?> reopenedCount() async =>
        (await RepositoryService(DocumentStore(seed, WorkspaceQueue()))
                .execute(RepositoryCommand.status))
            .unpushedCount;
    expect(await reopenedCount(), 0);
    final both = await remote.settings();
    final previous = await remote.preparePush();
    await remote.saveSettings(both, name: 'other', url: url);
    final switched = await remote.settings();
    expect(switched.current, 'other');
    expect(await reopenedCount(), isNull);
    expect((await remote.preparePush()).remote, 'other');
    final before = requests;
    await expectLater(
      remote.pull(access, expected: both),
      throwsA(failure(AppErrorCode.remoteSettingsChanged)),
    );
    await expectLater(
      remote.push(previous, access),
      throwsA(failure(AppErrorCode.pushPlanChanged)),
    );
    await expectLater(
      remote.saveSettings(both, name: 'origin', url: url),
      throwsA(failure(AppErrorCode.remoteSettingsChanged)),
    );
    expect(requests, before);
    expect(await remote.pull(access, expected: switched), PullOutcome.upToDate);
    expect(await reopenedCount(), 0);
    await remote.saveSettings(
      switched,
      name: 'other',
      url: url,
      pushUrl: '$url-publish',
    );
    await remote.saveSettings(
      await remote.settings(),
      name: 'other',
      url: '$url-edited',
    );
    final updated = await remote.settings();
    final other = updated.remotes.singleWhere((r) => r.name == 'other');
    expect(other.separatePushUrl, isTrue);
    expect(other.pushUrl, '$url-publish');
    expect(await remote.upstreamUrl(), '$url-edited');
    expect((await remote.preparePush()).url, '$url-publish');
    expect(await reopenedCount(), isNull);
    await remote.saveSettings(updated, name: 'other', url: url, pushUrl: '');
    expect((await remote.preparePush()).url, url);
    expect(await reopenedCount(), isNull);
    final same = await remote.settings();
    await git(seed.path, ['switch', '-c', 'feature']);
    await expectLater(
      remote.saveSettings(same, name: 'origin', url: url),
      throwsA(failure(AppErrorCode.remoteSettingsChanged)),
    );
    await git(seed.path, [
      'remote',
      'set-url',
      'other',
      'https://user:secret@example.invalid/repo',
    ]);
    expect(
      (await remote.settings()).remotes
          .singleWhere((r) => r.name == 'other')
          .url,
      isEmpty,
    );
  });

  check(
    'changed URL does not pull a stale tracker or follow a cached count link',
    () async {
      final server = await http();
      addTearDown(() => server.close(force: true));
      final url = 'http://127.0.0.1:${server.port}/origin.git';
      final root = await Directory('${temporary.path}/changed').create();
      final remote = RemoteRepositoryService(
        DocumentStore(root, WorkspaceQueue()),
      );
      const access = RemoteAccess();
      await remote.clone(url, access);
      final initial = await remote.preparePush();
      await advance('other-client\n');
      await git(root.path, ['fetch', 'origin']);
      final other = Directory('${temporary.path}/other.git');
      await git(seed.path, ['clone', '--bare', seed.path, other.path]);
      await git(other.path, ['branch', '-m', 'main', 'different']);
      final otherUrl = 'http://127.0.0.1:${server.port}/other.git';
      await remote.saveSettings(
        await remote.settings(),
        name: 'origin',
        url: otherUrl,
      );
      await expectLater(
        remote.pull(access),
        throwsA(failure(AppErrorCode.missingUpstream)),
      );
      expect(
        (await git(root.path, ['rev-parse', 'HEAD'])).trim(),
        initial.commit,
      );
      expect(await File('${root.path}/a.md').readAsString(), 'initial\n');
      final gitDir = Directory('${root.path}/.git');
      final cache = await gitDir
          .list()
          .where((f) => p.basename(f.path).startsWith('starmd-push-'))
          .single;
      expect(
        (await File(cache.path).readAsString()),
        isNot(contains(otherUrl)),
      );
      await cache.delete();
      final outside = await Directory('${temporary.path}/outside').create();
      if (Platform.isWindows) {
        final result = await Process.run(
          'pwsh',
          [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'New-Item -ItemType Junction -Path $env:STARMDS_LINK -Target $env:STARMDS_TARGET',
          ],
          environment: {
            'STARMDS_LINK': cache.path,
            'STARMDS_TARGET': outside.path,
          },
        );
        expect(result.exitCode, 0, reason: result.stderr as String);
      } else {
        await Link(cache.path).create(outside.path);
      }
      final preview = await remote.previewPush(
        await remote.preparePush(),
        access,
      );
      expect(preview.remoteCommit, isNull);
      expect(await outside.list().isEmpty, isTrue);
      expect(await Link(cache.path).exists(), isTrue);
      final status = await RepositoryService(remote.store)
          .execute(RepositoryCommand.status);
      expect(status.unpushedCount, isNull);
    },
  );

  check('push count follows the current branch and local tracking ref without network access', () async {
    var requests = 0;
    final server = await http(observe: (_) => requests++);
    addTearDown(() => server.close(force: true));
    final path = seed.path;
    final repository = RepositoryService(DocumentStore(seed, WorkspaceQueue()));
    Future<int?> count() async =>
        (await repository.execute(RepositoryCommand.status)).unpushedCount;
    expect(await count(), isNull);
    await git(path, [
      'remote',
      'add',
      'publish',
      'http://127.0.0.1:${server.port}/origin.git',
    ]);
    await git(path, ['config', 'branch.main.remote', 'publish']);
    await git(path, ['config', 'branch.main.merge', 'refs/heads/release/docs']);
    expect(await count(), isNull);
    const tracking = 'refs/remotes/publish/release/docs';
    await git(path, ['update-ref', tracking, 'HEAD']);
    await git(path, ['branch', 'no-tracker']);
    await File('$path/a.md').writeAsString('change\n');
    final stage = await repository.execute(
      RepositoryCommand.stage,
      path: 'a.md',
    );
    expect(stage.unpushedCount, 0);
    final result = await repository.execute(
      RepositoryCommand.commit,
      name: 'Synthetic',
      email: 'test@example.invalid',
      message: 'first local',
      reviewed: stage,
    );
    expect(result.unpushedCount, 1);
    await git(path, ['commit', '--allow-empty', '-m', 'second local']);
    expect(await count(), 2);
    final catalog = await repository.branchCatalog();
    await repository.switchBranch(
      catalog.branches.singleWhere((b) => b.name == 'no-tracker'),
      catalog,
    );
    expect(await count(), isNull);
    await git(path, ['switch', '--detach', 'main']);
    expect(await count(), isNull);
    await git(path, ['switch', 'main']);
    expect(await count(), 2);
    await git(path, ['update-ref', tracking, 'HEAD~1']);
    expect(await count(), 1);
    await git(path, ['update-ref', tracking, 'HEAD']);
    expect(await count(), 0);
    // A broken tracking ref must not make a successful commit look failed.
    await git(path, ['update-ref', tracking, 'HEAD:a.md']);
    await File('$path/a.md').writeAsString('another change\n');
    await repository.execute(RepositoryCommand.stage, path: 'a.md');
    final committed = await repository.execute(
      RepositoryCommand.commit,
      name: 'Synthetic',
      email: 'test@example.invalid',
      message: 'local only',
    );
    expect(committed.unpushedCount, isNull);
    expect(await git(path, ['show', 'HEAD:a.md']), 'another change\n');
    expect(requests, 0);
    final empty = await Directory('${temporary.path}/unborn').create();
    final unborn = RepositoryService(DocumentStore(empty, WorkspaceQueue()));
    expect(
      (await unborn.execute(RepositoryCommand.init)).unpushedCount,
      isNull,
    );
    final emptyRemote = RemoteRepositoryService(unborn.store);
    await emptyRemote.saveSettings(
      await emptyRemote.settings(),
      name: 'origin',
      url: 'http://127.0.0.1:${server.port}/origin.git',
    );
    expect((await emptyRemote.settings()).current, 'origin');
    expect(requests, 0);
  });

  check('push preview follows the full merge graph and compares committed trees only', () async {
    final server = await http();
    addTearDown(() => server.close(force: true));
    final root = await Directory('${temporary.path}/review').create();
    final remote = RemoteRepositoryService(
      DocumentStore(root, WorkspaceQueue()),
    );
    const access = RemoteAccess();
    await remote.clone('http://127.0.0.1:${server.port}/origin.git', access);
    final initial = await remote.preparePush();
    expect((await remote.previewPush(initial, access)).commits, isEmpty);
    final path = root.path;
    await git(path, ['switch', '-c', 'topic']);
    await File('$path/data.bin').writeAsBytes([0, 255, 128]);
    await git(path, ['add', 'data.bin']);
    await git(path, ['commit', '-m', 'binary']);
    await git(path, ['switch', 'main']);
    final file = File('$path/a.md');
    await file.writeAsString('committed\nsecond\n');
    await git(path, ['rm', 'lf.md']);
    await git(path, ['add', 'a.md']);
    await git(path, ['commit', '-m', 'edit', '-m', 'body']);
    await git(path, ['merge', '--no-ff', 'topic', '-m', 'merged']);
    await git(path, ['commit', '--allow-empty', '-m', 'empty']);
    await file.writeAsString('staged\n');
    await git(path, ['add', 'a.md']);
    await file.writeAsString('working\n');
    await File('$path/untracked.md').writeAsString('untracked');
    final status = await git(path, ['status', '--porcelain=v1']);
    final plan = await remote.preparePush();
    final preview = await remote.previewPush(plan, access);
    expect(preview.remoteCommit, initial.commit);
    final repository = RepositoryService(remote.store);
    Future<int?> count() async =>
        (await repository.execute(RepositoryCommand.status)).unpushedCount;
    expect(await count(), 4);
    final expected = (await git(path, [
      'rev-list',
      '${initial.commit}..HEAD',
    ])).trim().split(RegExp(r'\s+'));
    expect(preview.commits.map((c) => c.oid), unorderedEquals(expected));
    final first = preview.commits.first;
    expect(first.title, 'empty');
    expect(first.oid, plan.commit);
    expect(first.files, isEmpty);
    final seconds = int.parse(
      (await git(path, ['show', '-s', '--format=%ct', 'HEAD'])).trim(),
    );
    expect(first.time.millisecondsSinceEpoch, seconds * 1000);
    final merge = preview.commits[1];
    expect(merge.title, 'merged');
    expect(merge.files.keys, ['data.bin']);
    expect(merge.files['data.bin']!.binary, isTrue);
    final edit = preview.commits.singleWhere((c) => c.title == 'edit');
    expect(edit.files.keys, ['a.md', 'lf.md']);
    expect(edit.files['lf.md']!.kind, FileChangeKind.deleted);
    final change = edit.files['a.md']!;
    expect(change.kind, FileChangeKind.modified);
    expect(change.additions, 2);
    expect(change.deletions, 1);
    expect(change.lines.map((l) => l.text), ['initial', 'committed', 'second']);
    expect(
      await remote.push(plan, access, reviewed: preview),
      PushOutcome.pushed,
    );
    expect(
      await git(origin.path, ['show', 'main:a.md']),
      'committed\nsecond\n',
    );
    expect(await git(path, ['status', '--porcelain=v1']), status);
    expect(await git(path, ['show', ':a.md']), 'staged\n');
    expect(await file.readAsString(), 'working\n');
    expect(await count(), 0);
    // Even if another client leaves the local tracker stale, a review
    // compares the actual remote tip, without silently fetching or writing.
    await git(path, ['update-ref', 'refs/remotes/origin/main', initial.commit]);
    expect(await count(), 4);
    expect((await remote.previewPush(plan, access)).commits, isEmpty);
    expect(
      (await git(path, ['rev-parse', '@{upstream}'])).trim(),
      initial.commit,
    );
    expect(await count(), 0);
    await git(path, ['commit', '-m', 'after review']);
    expect(await count(), 1);
    await git(path, [
      'remote',
      'set-url',
      'origin',
      'http://127.0.0.1:${server.port}/changed.git',
    ]);
    expect(await count(), isNull);
    expect(await count(), isNull);
  });

  check('a failed post-push readback keeps the reviewed count until a successful preview', () async {
    var received = false;
    var failReadback = true;
    final server = await startGitHttpServer(
      root: temporary,
      backend: backend,
      unavailable: (uri) {
        if (uri.path.endsWith('/git-receive-pack')) received = true;
        return failReadback && received && uri.path.endsWith('/info/refs');
      },
    );
    addTearDown(() => server.close(force: true));
    final destination = await Directory('${temporary.path}/client').create();
    final store = DocumentStore(destination, WorkspaceQueue());
    final remote = RemoteRepositoryService(store);
    const access = RemoteAccess();
    await remote.clone('http://127.0.0.1:${server.port}/origin.git', access);
    await git(destination.path, ['commit', '--allow-empty', '-m', 'one']);
    final plan = await remote.preparePush();
    final preview = await remote.previewPush(plan, access);
    Future<int?> count() async =>
        (await RepositoryService(store).execute(RepositoryCommand.status))
            .unpushedCount;
    expect(await count(), 1);
    await expectLater(
      remote.push(plan, access, reviewed: preview),
      throwsA(failure(AppErrorCode.pushVerificationFailed)),
    );
    expect((await git(origin.path, ['rev-parse', 'main'])).trim(), plan.commit);
    expect(await count(), 1);
    failReadback = false;
    expect((await remote.previewPush(plan, access)).commits, isEmpty);
    expect(await count(), 0);
  });

  check('new push target includes the root and a concurrent creation invalidates confirmation', () async {
    final server = await http();
    addTearDown(() => server.close(force: true));
    final path = seed.path;
    await git(path, [
      'remote',
      'add',
      'publish',
      'http://127.0.0.1:${server.port}/origin.git',
    ]);
    await git(path, ['config', 'branch.main.remote', 'publish']);
    await git(path, ['config', 'branch.main.merge', 'refs/heads/topic/docs']);
    final remote = RemoteRepositoryService(
      DocumentStore(seed, WorkspaceQueue()),
    );
    const access = RemoteAccess();
    final old = await remote.preparePush();
    final root = await remote.previewPush(old, access);
    expect(root.remoteCommit, isNull);
    expect(root.commits.single.files['a.md']!.kind, FileChangeKind.added);
    expect(root.commits.single.files['a.md']!.lines.single.text, 'initial');
    await git(path, ['commit', '--allow-empty', '-m', 'new']);
    final plan = await remote.preparePush();
    expect(plan.remote, 'publish');
    expect(
      (await RepositoryService(remote.store).execute(RepositoryCommand.status))
          .unpushedCount,
      2,
    );
    expect(plan.targetRef, 'refs/heads/topic/docs');
    await expectLater(
      remote.push(old, access, reviewed: root),
      throwsA(failure(AppErrorCode.pushPlanChanged)),
    );
    await expectLater(
      remote.push(plan, access, reviewed: root),
      throwsA(failure(AppErrorCode.pushPlanChanged)),
    );
    final preview = await remote.previewPush(plan, access);
    expect(preview.commits, hasLength(2));
    await git(origin.path, ['branch', 'topic/docs', 'main']);
    await expectLater(
      remote.push(plan, access, reviewed: preview),
      throwsA(failure(AppErrorCode.pushPlanChanged)),
    );
    expect(
      (await git(origin.path, ['rev-parse', 'topic/docs'])).trim(),
      old.commit,
    );
    final refreshed = await remote.previewPush(plan, access);
    expect(refreshed.commits.single.oid, plan.commit);
    expect(
      await remote.push(plan, access, reviewed: refreshed),
      PushOutcome.pushed,
    );
    expect(
      (await git(origin.path, ['rev-parse', 'topic/docs'])).trim(),
      plan.commit,
    );
    expect((await git(origin.path, ['rev-parse', 'main'])).trim(), old.commit);
    expect((await git(path, ['rev-parse', '@{upstream}'])).trim(), plan.commit);
    final snapshot = await RepositoryService(remote.store)
        .execute(RepositoryCommand.status);
    expect(snapshot.unpushedCount, 0);
  });

  check('two clients push, pull, reject divergence and preserve changed confirmation', () async {
    final server = await http();
    addTearDown(() => server.close(force: true));
    final url = 'http://127.0.0.1:${server.port}/origin.git';
    final first = await Directory('${temporary.path}/first').create();
    final second = await Directory('${temporary.path}/second').create();
    final a = RemoteRepositoryService(DocumentStore(first, WorkspaceQueue()));
    final b = RemoteRepositoryService(DocumentStore(second, WorkspaceQueue()));
    await a.clone(url, const RemoteAccess());
    await b.clone(url, const RemoteAccess());
    expect(
      await a.push(await a.preparePush(), const RemoteAccess()),
      PushOutcome.upToDate,
    );
    final stale = await a.preparePush();
    Future<void> commit(Directory root, String text) async {
      await File('${root.path}/a.md').writeAsString(text);
      await git(root.path, ['add', 'a.md']);
      await git(root.path, ['commit', '-m', 'synthetic']);
    }

    await commit(first, 'A\n');
    await expectLater(
      a.push(stale, const RemoteAccess()),
      throwsA(failure(AppErrorCode.pushPlanChanged)),
    );
    final plan = await a.preparePush();
    expect(plan.targetRef, 'refs/heads/main');
    final reviewed = await a.previewPush(plan, const RemoteAccess());
    final hook = File('${origin.path}/hooks/pre-receive');
    await hook.writeAsString('#!/bin/sh\nexit 1\n');
    if (!Platform.isWindows) {
      final chmod = await Process.run('chmod', ['u+x', hook.path]);
      expect(chmod.exitCode, 0, reason: chmod.stderr as String);
    }
    await expectLater(
      a.push(plan, const RemoteAccess(), reviewed: reviewed),
      throwsA(failure(AppErrorCode.pushRejected)),
    );
    expect(
      (await RepositoryService(a.store).execute(RepositoryCommand.status))
          .unpushedCount,
      1,
    );
    expect(
      (await git(origin.path, ['rev-parse', 'main'])).trim(),
      stale.commit,
    );
    await hook.delete();
    expect(await a.push(plan, const RemoteAccess()), PushOutcome.pushed);
    expect((await git(origin.path, ['rev-parse', 'main'])).trim(), plan.commit);
    expect(await b.pull(const RemoteAccess()), PullOutcome.fastForwarded);
    await commit(second, 'B\n');
    final beforeRemoteChange = await a.previewPush(plan, const RemoteAccess());
    await b.push(await b.preparePush(), const RemoteAccess());
    await expectLater(
      a.push(plan, const RemoteAccess(), reviewed: beforeRemoteChange),
      throwsA(failure(AppErrorCode.pushPlanChanged)),
    );
    await commit(first, 'local C\n');
    final before = await git(first.path, ['rev-parse', 'HEAD']);
    await expectLater(
      a.previewPush(await a.preparePush(), const RemoteAccess()),
      throwsA(failure(AppErrorCode.pushNonFastForward)),
    );
    await expectLater(
      a.push(await a.preparePush(), const RemoteAccess()),
      throwsA(failure(AppErrorCode.pushNonFastForward)),
    );
    expect(await git(first.path, ['rev-parse', 'HEAD']), before);
    expect(await File('${first.path}/a.md').readAsString(), 'local C\n');
    expect(await git(origin.path, ['show', 'main:a.md']), 'B\n');
    await expectLater(
      a.pull(const RemoteAccess()),
      throwsA(failure(AppErrorCode.branchesDiverged)),
    );
    final diverged = await RepositoryService(a.store)
        .execute(RepositoryCommand.status);
    expect(diverged.unpushedCount, 1);
    expect(await git(first.path, ['rev-parse', 'HEAD']), before);
    final merge = MergeRepository(
      a.store,
      MergeDraftStore(File('${temporary.path}/merge-draft.json')),
    );
    await merge.start(await merge.plan());
    final doc = await merge.open((await merge.files()).single);
    for (var i = 0; i < doc.session.blocks.length; i++) {
      if (doc.session.blocks[i].conflict) {
        doc.session.resolve(i, Resolution.oursFirst);
      }
    }
    await merge.apply(doc);
    final merged = await merge.commit(
      await merge.commitPlan(),
      'Synthetic',
      'test@example.invalid',
      'merged divergence',
    );
    await a.push(await a.preparePush(), const RemoteAccess());
    expect(await b.pull(const RemoteAccess()), PullOutcome.fastForwarded);
    expect((await git(origin.path, ['rev-parse', 'main'])).trim(), merged);
    expect(
      await File('${second.path}/a.md').readAsString(),
      doc.session.finish(),
    );
    await git(origin.path, ['fsck', '--full']);
  });

  check('separate push URL is confirmed and a changed destination cannot reuse approval', () async {
    final server = await http();
    addTearDown(() => server.close(force: true));
    final publish = Directory('${temporary.path}/publish.git');
    await git(seed.path, ['clone', '--bare', seed.path, publish.path]);
    await git(publish.path, ['config', 'http.receivepack', 'true']);
    final root = await Directory('${temporary.path}/split-client').create();
    final remote = RemoteRepositoryService(
      DocumentStore(root, WorkspaceQueue()),
    );
    final fetchUrl = 'http://127.0.0.1:${server.port}/origin.git';
    final publishUrl = 'http://127.0.0.1:${server.port}/publish.git';
    await remote.clone(fetchUrl, const RemoteAccess());
    await File('${root.path}/a.md').writeAsString('publish only\n');
    await git(root.path, ['add', '.']);
    await git(root.path, ['commit', '-m', 'publish']);
    final old = await remote.preparePush();
    await git(root.path, ['remote', 'set-url', '--push', 'origin', publishUrl]);
    final snapshot = await RepositoryService(remote.store)
        .execute(RepositoryCommand.status);
    expect(snapshot.unpushedCount, isNull);
    await advance('fetch-only\n');
    await git(root.path, ['fetch', 'origin']);
    final tracking = await git(root.path, ['rev-parse', '@{upstream}']);
    await expectLater(
      remote.push(old, const RemoteAccess()),
      throwsA(failure(AppErrorCode.pushPlanChanged)),
    );
    final plan = await remote.preparePush();
    expect(plan.url, publishUrl);
    final preview = await remote.previewPush(plan, const RemoteAccess());
    expect(preview.commits.single.oid, old.commit);
    Future<int?> count() async =>
        (await RepositoryService(DocumentStore(root, WorkspaceQueue()))
                .execute(RepositoryCommand.status))
            .unpushedCount;
    expect(await count(), 1);
    expect(
      await remote.push(plan, const RemoteAccess(), reviewed: preview),
      PushOutcome.pushed,
    );
    expect(await git(origin.path, ['show', 'main:a.md']), 'fetch-only\n');
    expect(await git(publish.path, ['show', 'main:a.md']), 'publish only\n');
    expect(await git(root.path, ['rev-parse', '@{upstream}']), tracking);
    expect(await count(), 0);
    await git(root.path, ['commit', '--allow-empty', '-m', 'next']);
    expect(await count(), 1);
    await git(root.path, ['remote', 'set-url', '--push', 'origin', fetchUrl]);
    expect(await count(), isNull);
    expect(await remote.upstreamUrl(), fetchUrl);
  });

  check('redirects are refused and cancelled imports leave the local workspace intact', () async {
    var reached = 0;
    final destination = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    destination.listen((request) async {
      reached++;
      await request.response.close();
    });
    final redirect = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    redirect.listen((request) async {
      request.response.statusCode = HttpStatus.temporaryRedirect;
      request.response.headers.set(
        'location',
        'http://127.0.0.1:${destination.port}/other.git',
      );
      await request.response.close();
    });
    addTearDown(() async {
      await redirect.close(force: true);
      await destination.close(force: true);
    });
    final root = await Directory('${temporary.path}/local').create();
    await File('${root.path}/keep.md').writeAsString('keep');
    final manager = WorkspaceManager(DocumentStore(root, WorkspaceQueue()));
    await manager.load();
    await expectLater(
      manager.importRepository(
        'http://127.0.0.1:${redirect.port}/origin.git',
        const RemoteAccess(),
      ),
      throwsA(failure(AppErrorCode.remoteRedirectRejected)),
    );
    expect(reached, 0);
    final cancel = await RemoteCancellation.create();
    addTearDown(cancel.dispose);
    await cancel.request();
    await expectLater(
      manager.importRepository(
        'http://127.0.0.1:${redirect.port}/origin.git',
        const RemoteAccess(),
        cancellation: cancel,
      ),
      throwsA(failure(AppErrorCode.operationCancelled)),
    );
    expect(manager.activeId, 'local');
    expect(manager.entries, hasLength(1));
    expect(await File('${root.path}/keep.md').readAsString(), 'keep');
    expect(
      await manager.managed.list().where((f) => f is Directory).toList(),
      isEmpty,
    );
  });

  check('in-flight cancellation waits for a safe transfer boundary and retry succeeds', () async {
    final arrived = Completer<void>();
    final release = Completer<void>();
    final server = await http(
      observe: (_) {
        if (!arrived.isCompleted) arrived.complete();
      },
      waitUntil: release.future,
    );
    addTearDown(() => server.close(force: true));
    final root = await Directory('${temporary.path}/cancel-local').create();
    final manager = WorkspaceManager(DocumentStore(root, WorkspaceQueue()));
    await manager.load();
    final token = await RemoteCancellation.create();
    addTearDown(token.dispose);
    final url = 'http://127.0.0.1:${server.port}/origin.git';
    final operation = manager.importRepository(
      url,
      const RemoteAccess(),
      cancellation: token,
    );
    final cancelled = expectLater(
      operation,
      throwsA(failure(AppErrorCode.operationCancelled)),
    );
    await arrived.future.timeout(const Duration(seconds: 10));
    await token.request();
    release.complete();
    await cancelled;
    expect(manager.activeId, 'local');
    expect(manager.entries, hasLength(1));
    final imported = await manager.importRepository(url, const RemoteAccess());
    expect(
      await File('${imported.root.path}/a.md').readAsString(),
      'initial\n',
    );
    expect(await RemoteRepositoryService(imported).upstreamUrl(), url);
  });
}
