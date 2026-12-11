import 'package:flutter/widgets.dart';

import 'diagnostic_log.dart';

/// Provides the app's diagnostic sink to routes that handle their own errors.
class DiagnosticScope extends InheritedWidget {
  const DiagnosticScope({super.key, required this.log, required super.child});

  final DiagnosticLog log;

  static void recordAction(
    BuildContext context,
    Object error,
    StackTrace stack,
  ) {
    context.getInheritedWidgetOfExactType<DiagnosticScope>()?.log.record(
      DiagnosticStage.action,
      error,
      stack,
    );
  }

  @override
  bool updateShouldNotify(DiagnosticScope oldWidget) => oldWidget.log != log;
}
