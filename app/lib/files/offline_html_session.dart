import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:html/parser.dart' as html;
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'workspace_references.dart';

enum OfflineHtmlIssue { blocked, missing, unreadable, invalidHtml }

typedef OfflineHtmlNotice = ({OfflineHtmlIssue issue, String? path});

class OfflineHtmlResponse {
  const OfflineHtmlResponse(this.status, this.type, this.bytes, this.headers);

  final int status;
  final String type;
  final Uint8List bytes;
  final Map<String, String> headers;

  Map<String, Object> toMessage() => {
    'status': status,
    'type': type,
    'bytes': bytes,
    'headers': headers,
  };
}

/// One explicit run in the current project. The native browser never receives
/// the filesystem root, OS paths, credentials, or any app action handlers.
class OfflineHtmlSession {
  OfflineHtmlSession({
    required this.references,
    required this.path,
    required this.current,
    required this.onNotice,
    this.approvedBytes,
    bool androidTransport = false,
  }) {
    final random = Random.secure();
    final key = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    entry = Uri(
      scheme: androidTransport ? 'starmd-offline' : 'https',
      host: 'preview-$key.starmd.invalid',
      pathSegments: ['project', ...path.split('/')],
    );
  }

  final WorkspaceReferences references;
  final String path;
  final bool Function() current;
  final void Function(OfflineHtmlNotice) onNotice;
  final Uint8List? approvedBytes;
  late final Uri entry;
  String get _origin => '${entry.scheme}://${entry.host}';
  bool _closed = false;
  final _reported = <OfflineHtmlNotice>{};

  static const _types = {
    '.js': 'text/javascript',
    '.mjs': 'text/javascript',
    '.css': 'text/css',
    '.png': 'image/png',
    '.apng': 'image/apng',
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.gif': 'image/gif',
    '.webp': 'image/webp',
    '.avif': 'image/avif',
    '.svg': 'image/svg+xml',
    '.ico': 'image/x-icon',
    '.bmp': 'image/bmp',
  };
  static const _headers = {
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff',
    'X-DNS-Prefetch-Control': 'off',
    'Referrer-Policy': 'no-referrer',
  };

  bool get active => !_closed && current();

  void close() => _closed = true;

  void reportBlocked() => _report(OfflineHtmlIssue.blocked);

  void _report(OfflineHtmlIssue issue, {String? path}) {
    final notice = (issue: issue, path: path);
    if (active && _reported.add(notice)) onNotice(notice);
  }

  OfflineHtmlResponse _reject(
    int status,
    OfflineHtmlIssue issue, {
    String? path,
  }) {
    _report(issue, path: path);
    return OfflineHtmlResponse(status, 'text/plain', Uint8List(0), _headers);
  }

  Future<OfflineHtmlResponse> respond({
    required String url,
    required String method,
    required bool document,
  }) async {
    final uri = Uri.tryParse(url);
    if (!active ||
        method != 'GET' ||
        uri == null ||
        uri.scheme != entry.scheme ||
        uri.host != entry.host ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty) {
      return _reject(403, OfflineHtmlIssue.blocked);
    }
    final List<String> segments;
    try {
      segments = uri.pathSegments;
    } on FormatException {
      return _reject(403, OfflineHtmlIssue.blocked);
    }
    if (segments.length < 2 ||
        segments.first != 'project' ||
        segments.any((value) => value.contains('/'))) {
      return _reject(403, OfflineHtmlIssue.blocked);
    }
    final relative = segments.skip(1).join('/');
    if (!references.visiblePath(relative)) {
      return _reject(403, OfflineHtmlIssue.blocked);
    }
    final type = document
        ? relative == path &&
                  !uri.hasQuery &&
                  WorkspaceResourceKind.of(relative) ==
                      WorkspaceResourceKind.html
              ? 'text/html'
              : null
        : _types[p.posix.extension(relative).toLowerCase()];
    if (type == null) {
      return _reject(403, OfflineHtmlIssue.blocked, path: relative);
    }
    try {
      final file = await references.browser.store.resolveLocalReference(
        relative,
      );
      if (!active) return _reject(403, OfflineHtmlIssue.blocked);
      final entity = await FileSystemEntity.type(file.path, followLinks: false);
      if (entity == FileSystemEntityType.notFound) {
        return _reject(404, OfflineHtmlIssue.missing, path: relative);
      }
      if (!active || entity != FileSystemEntityType.file) {
        return _reject(403, OfflineHtmlIssue.blocked, path: relative);
      }
      var bytes = document && approvedBytes != null
          ? approvedBytes!
          : await file.readAsBytes();
      if (!active) return _reject(403, OfflineHtmlIssue.blocked);
      if (document) {
        bytes = await compute(_prepareDocument, (
          bytes: bytes,
          origin: _origin,
        ));
      }
      if (!active) return _reject(403, OfflineHtmlIssue.blocked);
      return OfflineHtmlResponse(200, type, bytes, {
        ..._headers,
        'Access-Control-Allow-Origin': '*',
        if (document) 'Content-Security-Policy': _policy(_origin),
      });
    } on AppError {
      return _reject(403, OfflineHtmlIssue.blocked, path: relative);
    } on FileSystemException {
      return _reject(500, OfflineHtmlIssue.unreadable, path: relative);
    } on FormatException {
      return _reject(422, OfflineHtmlIssue.invalidHtml, path: relative);
    }
  }

  static String _policy(String origin) =>
      "sandbox allow-scripts; default-src 'none'; base-uri 'none'; "
      "frame-ancestors 'none'; form-action 'none'; connect-src 'none'; worker-src 'none'; "
      "script-src 'unsafe-inline' $origin; "
      "style-src 'unsafe-inline' $origin; img-src data: $origin";
}

// Executed before author code, with no messaging or filesystem functions.
// Keep networking unavailable even for browser APIs outside connect-src.
const _preamble = r'''
<link rel="icon" href="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7">
<script>
for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection',
                    'mozRTCPeerConnection']) {
  Object.defineProperty(window, name, {value: undefined, writable: false,
                                       configurable: false});
}
</script>''';

Uint8List _prepareDocument(({Uint8List bytes, String origin}) input) {
  var source = utf8.decode(input.bytes, allowMalformed: true);
  // An existing page may have a narrower policy for viewing under file://
  // (the approved seat-selection prototype does). Only translate that source
  // token in resource directives. The response header governs all execution.
  if (RegExp('file:', caseSensitive: false).hasMatch(source)) {
    final tree = html.parse(source);
    var changed = false;
    for (final meta in tree.querySelectorAll('meta[http-equiv][content]')) {
      if (meta.attributes['http-equiv']?.trim().toLowerCase() !=
          'content-security-policy') {
        continue;
      }
      final before = meta.attributes['content']!;
      final after = before
          .split(';')
          .map((rule) {
            final tokens = rule.trim().split(RegExp(r'\s+'));
            if (!const {
              'script-src',
              'script-src-elem',
              'style-src',
              'style-src-elem',
              'img-src',
            }.contains(tokens.first.toLowerCase())) {
              return rule;
            }
            return tokens
                .map(
                  (token) =>
                      token.toLowerCase() == 'file:' ? input.origin : token,
                )
                .join(' ');
          })
          .join(';');
      if (before != after) {
        changed = true;
        meta.attributes['content'] = after;
      }
    }
    if (changed) source = tree.outerHtml;
  }
  final doctype = RegExp(
    r'^(?:[\s\uFEFF]|<!--[\s\S]*?-->)*(?:<!doctype\b[^>]*>)?',
    caseSensitive: false,
  ).firstMatch(source)!;
  return utf8.encode(
    '${source.substring(0, doctype.end)}$_preamble${source.substring(doctype.end)}',
  );
}
