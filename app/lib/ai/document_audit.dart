import '../core/errors/app_error.dart';
import 'ai_scope.dart';
import 'reference_audit.dart';
import 'semantic_audit.dart';

/// Session-only checkpoint for one explicitly attached snapshot.
class DocumentAudit {
  DocumentAudit({required this.local});
  final bool local;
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
