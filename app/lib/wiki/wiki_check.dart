import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../core/errors/app_error.dart';
import 'wiki_store.dart';

enum WikiFinding {
  unchecked('unchecked'),
  single('single'),
  consistent('consistent'),
  exception('exception'),
  superseded('superseded'),
  conflict('conflict'),
  uncertain('uncertain'),
  accepted('accepted'),
  conditional('conditional'),
  disputed('disputed');

  const WikiFinding(this.code);
  final String code;
  bool get manual =>
      this == accepted || this == conditional || this == disputed;
  static WikiFinding parse(String code) =>
      values.where((v) => v.code == code).firstOrNull ??
      (throw const AppError(AppErrorCode.mergeDraftIncompatible));
}

class WikiCheck {
  const WikiCheck({
    this.sourceDigest = '',
    this.scope = '',
    this.version = '',
    this.status = WikiFinding.unchecked,
    this.topic = '',
    this.signature = '',
    this.note = '',
    this.selected = false,
  });
  final String sourceDigest, scope, version, topic, signature, note;
  final WikiFinding status;
  final bool selected;
  Map<String, Object> get json => {
    'source_digest': sourceDigest,
    'topic': topic,
    'scope': scope,
    'version': version,
    'status': status.code,
    'signature': signature,
    'note': note,
    'selected': selected,
  };
  factory WikiCheck.decode(Map<String, dynamic> data) => WikiCheck(
    sourceDigest: data['source_digest'] as String? ?? '',
    topic: data['topic'] as String? ?? '',
    scope: data['scope'] as String,
    version: data['version'] as String,
    status: WikiFinding.parse(data['status'] as String),
    signature: data['signature'] as String,
    note: data['note'] as String,
    selected: data['selected'] as bool,
  );
  WikiCheck assess(
    WikiFinding finding,
    String fingerprint,
    String reason, {
    bool chosen = false,
  }) => WikiCheck(
    sourceDigest: sourceDigest,
    topic: topic,
    scope: scope,
    version: version,
    status: finding,
    signature: fingerprint,
    note: reason,
    selected: chosen,
  );
}

class WikiClaimGroup {
  WikiClaimGroup(List<WikiRelation> rows) : rows = List.unmodifiable(rows);
  final List<WikiRelation> rows;
  static String evidenceKey(WikiRelation r) => jsonEncode([
    r.path,
    r.headingPath,
    r.digest,
    r.check?.sourceDigest ?? '',
    r.concept,
    r.facet,
    r.check?.scope ?? '',
    r.check?.version ?? '',
  ]);
  late final Set<String> duplicateAnchors = () {
    final seen = <String>{};
    return {
      for (final row in rows)
        if (!seen.add(evidenceKey(row))) evidenceKey(row),
    };
  }();
  String decisionKey(WikiRelation r) => jsonEncode([
    evidenceKey(r),
    if (duplicateAnchors.contains(evidenceKey(r))) r.claim,
  ]);
  late final signature = sha256
      .convert(
        utf8.encode(jsonEncode((rows.map(decisionKey).toList()..sort()))),
      )
      .toString();
  late final WikiFinding status = _status();
  WikiFinding _status() {
    final first = rows.first.check;
    if (first == null ||
        rows.any(
          (r) =>
              r.check?.signature != signature ||
              r.check?.status != first.status,
        )) {
      return WikiFinding.unchecked;
    }
    return first.status;
  }

  bool get crossDocument => rows.any((r) => r.path != rows.first.path);
  bool get reviewable =>
      crossDocument &&
      ![
        WikiFinding.consistent,
        WikiFinding.exception,
        WikiFinding.superseded,
      ].contains(status);
  static List<WikiClaimGroup> from(Iterable<WikiRelation> relations) {
    final grouped = <String, List<WikiRelation>>{};
    String key(String s) =>
        s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    for (final row in relations) {
      (grouped[row.check?.topic.isNotEmpty == true
                  ? row.check!.topic
                  : jsonEncode([key(row.concept), key(row.facet)])] ??=
              [])
          .add(row);
    }
    return grouped.values.map(WikiClaimGroup.new).toList();
  }
}
