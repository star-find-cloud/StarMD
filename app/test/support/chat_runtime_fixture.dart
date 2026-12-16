import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/audit_checkpoint_store.dart';
import 'package:starmd/ai/context_budget.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/files/document_backups.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/wiki/wiki_workspace.dart';

/// The workspace-write sandbox mounts empty .git sentinels in temporary
/// parents. Production backup-directory validation is unchanged.
class FixtureChatBackups extends DocumentBackups {
  FixtureChatBackups(this.private) : super(private);
  final Directory private;
  @override
  Future<Directory> turnRecoveryDirectory(String workspaceRoot) =>
      private.create(recursive: true);
}

AiRequestService fixtureChatService({
  required ModelRegistry models,
  required DocumentStore Function() currentStore,
  required Future<LiveDocumentController> Function(String) document,
  LiveDocumentController? Function(String)? editorFor,
  ContextBudget? budget,
  AuditCheckpointStore? auditCheckpoints,
  WikiWorkspace Function(DocumentStore)? wikiWorkspace,
  ModelHttpTransport? transport,
}) {
  final service = AiRequestService(
    models: models,
    currentStore: currentStore,
    document: document,
    backups: FixtureChatBackups(
      Directory(
        p.join(
          currentStore().root.absolute.parent.path,
          '.chat-runtime-fixture',
        ),
      ),
    ),
    editorFor: editorFor ?? (_) => null,
    canAccess: (_) => true,
    hasUnsavedDocuments: () => false,
    checkout: (run) => run(),
    onChanges: (_) async {},
    reportFailure: (error, stack) => Error.throwWithStackTrace(error, stack),
    auditBudget: budget,
    auditCheckpoints: auditCheckpoints,
    wikiWorkspace: wikiWorkspace,
    transport: transport,
  );
  addTearDown(service.close);
  return service;
}
