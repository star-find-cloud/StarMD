import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/model_config.dart';

typedef UsageCounts = ({int requests, int input, int total, int unknown});

/// Temporary manual Windows acceptance meter. No text, identities or disk I/O.
class DebugUsage extends ValueNotifier<UsageCounts> {
  DebugUsage() : super((requests: 0, input: 0, total: 0, unknown: 0));

  static final active =
      kDebugMode &&
          Platform.isWindows &&
          const String.fromEnvironment('STARMDS_DEBUG_WORKSPACE') ==
              'E:/starMD/docs/b-evidence/manual'
      ? DebugUsage()
      : null;

  static bool covers(ModelConfig model) =>
      model.officialDeepSeekChat && model.model == 'deepseek-flash';

  // Treat in-flight calls as unknown until a terminal usage frame arrives.
  void Function(int?, int?) begin() {
    final previous = value;
    value = (
      requests: previous.requests + 1,
      input: previous.input,
      total: previous.total,
      unknown: previous.unknown + 1,
    );
    var settled = false;
    return (input, total) {
      if (settled ||
          input == null ||
          total == null ||
          input < 0 ||
          total <= 0 ||
          total < input) {
        return;
      }
      settled = true;
      final current = value;
      value = (
        requests: current.requests,
        input: current.input + input,
        total: current.total + total,
        unknown: current.unknown - 1,
      );
    };
  }
}
