import '../core/errors/app_error.dart';
import 'ai_scope.dart';
import 'audit_checkpoint_store.dart';
import 'reference_audit.dart';
import 'semantic_audit.dart';

/// Checkpoint for one explicitly attached snapshot. When [autoContinue] is true
/// and [maxSteps] is provided (defaulting to [SemanticAudit.maxRequests]), a
/// single user action advances through multiple segments while revalidating
/// scope and cancellation before every segment.
class DocumentAudit {
  DocumentAudit({
    required this.local,
    this.autoContinue = false,
    this.maxSteps,
    this.checkpointStore,
  });
  final bool local;
  final bool autoContinue;
  final int? maxSteps;
  final AuditCheckpointStore? checkpointStore;
  AiDocumentSnapshot? _source;
  ReferenceAudit? references;
  SemanticAudit? semantic;
  bool invalid = false;
  bool get stalled => semantic?.noProgress == true;
  bool get complete => references?.complete ?? semantic?.complete ?? false;
  bool get canContinue =>
      !invalid &&
      !complete &&
      !stalled &&
      (local ? references?.exhausted != true : semantic?.canContinue ?? true);

  int get stepBudget =>
      autoContinue ? (maxSteps ?? SemanticAudit.maxRequests) : 1;

  void bind(AiDocumentSnapshot snapshot) {
    final previous = _source;
    if (previous != null) {
      previous.validateMemory(snapshot.controller);
      if (previous.start != snapshot.start ||
          previous.end != snapshot.end ||
          previous.path != snapshot.path) {
        throw const AppError(AppErrorCode.aiContextChanged);
      }
    }
    _source ??= snapshot;
  }

  Future<void> validateBaseline(
    Future<void> Function(AiDocumentSnapshot) validate,
  ) async {
    final source = _source;
    if (source != null) await validate(source);
  }
}
