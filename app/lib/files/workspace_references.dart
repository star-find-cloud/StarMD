import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:html/parser.dart' as html;
import 'package:markdown/markdown.dart' as md;
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'document_store.dart';
import 'workspace_browser.dart';

enum WorkspaceResourceKind {
  html,
  script;

  static WorkspaceResourceKind? of(String path) =>
      switch (p.posix.extension(path).toLowerCase()) {
        '.html' => html,
        '.js' => script,
        _ => null,
      };
}

enum ReferenceStatus { local, missing, outsideProject, external, unreadable }

/// A path is navigable only for a verified, ordinary file in this project.
class WorkspaceReference {
  const WorkspaceReference(this.status, {this.label, this.path});
  final ReferenceStatus status;
  final String? label;
  final String? path;
}

typedef HtmlInspection = ({Uint8List bytes, List<WorkspaceReference> links});

typedef ScriptUsers = ({
  List<String> pages,
  bool incomplete,
  List<String> unreadableDirectories,
  List<String> unreadablePages,
  List<String> unparseablePages,
});

/// Inspect reference declarations without creating a document/editor session
/// or invoking a WebView. Paths are checked against the active project again
/// on every open, rather than granting access based on the browser index.
final class WorkspaceReferences {
  const WorkspaceReferences(this.browser, {this.parseHtml = _parseHtmlAsync});

  final Future<Set<String>> Function(String, {required bool scriptsOnly})
  parseHtml;

  final WorkspaceBrowser browser;
  DocumentStore get _store => browser.store;

  bool visiblePath(String relative) =>
      DocumentStore.validRelativePath(relative) &&
      !(browser.excludeDirectory?.call(
            p.joinAll([_store.root.absolute.path, ...relative.split('/')]),
          ) ??
          false);

  Future<WorkspaceReference> resolve(
    String from,
    String reference, {
    WorkspaceResourceKind? kind,
  }) async {
    final uri = Uri.tryParse(reference.trim());
    if (uri == null) {
      return const WorkspaceReference(ReferenceStatus.outsideProject);
    }
    // No scheme, authority, local drive or remote URL is used as a file name.
    // Don't render URLs containing credentials or unrelated query parameters.
    if (uri.hasScheme || uri.hasAuthority) {
      return const WorkspaceReference(ReferenceStatus.external);
    }
    if (!visiblePath(from) ||
        uri.path.isEmpty ||
        uri.path.startsWith('/') ||
        reference.contains('\\')) {
      return const WorkspaceReference(ReferenceStatus.outsideProject);
    }
    final parts = from.split('/')..removeLast();
    final List<String> segments;
    try {
      segments = uri.pathSegments;
    } on FormatException {
      return const WorkspaceReference(ReferenceStatus.outsideProject);
    }
    for (final segment in segments) {
      if (segment == '.') continue;
      if (segment == '..') {
        if (parts.isEmpty) {
          return const WorkspaceReference(ReferenceStatus.outsideProject);
        }
        parts.removeLast();
      } else {
        if (segment.contains('/') ||
            !DocumentStore.validRelativePath(segment)) {
          return const WorkspaceReference(ReferenceStatus.outsideProject);
        }
        parts.add(segment);
      }
    }
    final target = parts.join('/');
    final label = segments.join('/');
    if (!visiblePath(target) ||
        (kind != null && WorkspaceResourceKind.of(target) != kind)) {
      return WorkspaceReference(ReferenceStatus.outsideProject, label: label);
    }
    try {
      final file = await _store.resolveLocalReference(target);
      return switch (await FileSystemEntity.type(
        file.path,
        followLinks: false,
      )) {
        FileSystemEntityType.file => WorkspaceReference(
          ReferenceStatus.local,
          label: label,
          path: target,
        ),
        FileSystemEntityType.notFound => WorkspaceReference(
          ReferenceStatus.missing,
          label: label,
        ),
        _ => WorkspaceReference(ReferenceStatus.outsideProject, label: label),
      };
    } on AppError {
      return WorkspaceReference(ReferenceStatus.outsideProject, label: label);
    } on FileSystemException {
      return WorkspaceReference(ReferenceStatus.unreadable, label: label);
    }
  }

  Future<String> readSource(String path) async {
    if (WorkspaceResourceKind.of(path) == null || !visiblePath(path)) {
      throw const AppError(AppErrorCode.linkUnavailable);
    }
    try {
      final file = await _store.resolve(path, markdownOnly: false);
      return await const Utf8Decoder(allowMalformed: true)
          .bind(file.openRead())
          .join();
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  }

  Future<List<WorkspaceReference>> markdownReferences(
    String path,
    String source,
  ) async {
    if (!source.contains('![[')) return const [];
    final blocks = md.Document(
      blockSyntaxes: [_LocalHtmlBlock()],
      extensionSet: md.ExtensionSet.gitHubFlavored,
    ).parseLines(const LineSplitter().convert(source));
    final references = <String>{
      for (final block in blocks)
        if (block is md.Element && block.tag == _LocalHtmlBlock.tag)
          if (block.attributes['path'] case final reference?
              when WorkspaceResourceKind.of(
                    Uri.tryParse(reference)?.path ?? '',
                  ) ==
                  WorkspaceResourceKind.html)
            reference,
    };
    return [
      for (final reference in references)
        await resolve(path, reference, kind: WorkspaceResourceKind.html),
    ];
  }

  Future<List<WorkspaceReference>> htmlDependencies(String path) async =>
      (await inspectHtml(path)).links;

  Future<({Uint8List bytes, String text})> readHtmlSource(String path) async {
    if (WorkspaceResourceKind.of(path) != WorkspaceResourceKind.html ||
        !visiblePath(path)) {
      throw const AppError(AppErrorCode.linkUnavailable);
    }
    try {
      final file = await _store.resolve(path, markdownOnly: false);
      final bytes = await file.readAsBytes();
      return (bytes: bytes, text: utf8.decode(bytes, allowMalformed: true));
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    }
  }

  Future<HtmlInspection> inspectHtml(
    String path, {
    ({Uint8List bytes, String text})? source,
  }) async {
    final snapshot = source ?? await readHtmlSource(path);
    return (
      bytes: snapshot.bytes,
      links: [
        for (final reference in await _parseSource(
          snapshot.text,
          scriptsOnly: false,
        ))
          await resolve(path, reference),
      ],
    );
  }

  Future<Set<String>> _parseSource(
    String source, {
    required bool scriptsOnly,
  }) async {
    try {
      return await parseHtml(source, scriptsOnly: scriptsOnly);
    } on FormatException {
      throw const AppError(AppErrorCode.htmlDependenciesUnparseable);
    }
  }

  /// Reverse lookup is requested only by the script viewer. Enumeration and
  /// parsing are separate from the filename search, which reads no file text.
  Future<ScriptUsers> scriptUsers(
    String path, {
    required bool Function() current,
  }) async {
    var enumerationFailed = false;
    try {
      await browser.discover();
    } on AppError {
      enumerationFailed = true;
    }
    final unreadableDirectories = browser.unreadableDirectories.toList()
      ..sort();
    final unreadablePages = <String>[];
    final unparseablePages = <String>[];
    final pages = <String>[];
    ScriptUsers result({bool cancelled = false}) => (
      pages: pages,
      incomplete:
          cancelled ||
          enumerationFailed ||
          unreadableDirectories.isNotEmpty ||
          unreadablePages.isNotEmpty ||
          unparseablePages.isNotEmpty,
      unreadableDirectories: unreadableDirectories,
      unreadablePages: unreadablePages,
      unparseablePages: unparseablePages,
    );

    final candidates =
        browser.resourceFiles
            .where(
              (p) => WorkspaceResourceKind.of(p) == WorkspaceResourceKind.html,
            )
            .toList()
          ..sort();
    for (final candidate in candidates) {
      if (!current()) return result(cancelled: true);
      try {
        final source = await readSource(candidate);
        if (!current()) return result(cancelled: true);
        final targets = await _parseSource(source, scriptsOnly: true);
        if (!current()) return result(cancelled: true);
        var unreadable = false;
        var matched = false;
        for (final reference in targets) {
          final target = await resolve(
            candidate,
            reference,
            kind: WorkspaceResourceKind.script,
          );
          if (!current()) return result(cancelled: true);
          unreadable |= target.status == ReferenceStatus.unreadable;
          final targetPath = target.path;
          if (targetPath != null &&
              (Platform.isWindows
                  ? p.windows.equals(targetPath, path)
                  : targetPath == path)) {
            pages.add(candidate);
            matched = true;
            break;
          }
        }
        if (unreadable && !matched) unreadablePages.add(candidate);
      } on AppError catch (error) {
        if (error.code == AppErrorCode.htmlDependenciesUnparseable) {
          unparseablePages.add(candidate);
        } else {
          unreadablePages.add(candidate);
        }
      }
    }
    return result(cancelled: !current());
  }
}

Future<Set<String>> _parseHtmlAsync(
  String source, {
  required bool scriptsOnly,
}) => compute(scriptsOnly ? _htmlScripts : _htmlDependencies, source);

Set<String> _htmlDependencies(String source) => _htmlTargets(source);
Set<String> _htmlScripts(String source) =>
    _htmlTargets(source, scriptsOnly: true);

// Both inspectors use exactly the same static script declarations. Parsing
// runs off the UI isolate and returns only paths, not the temporary DOM.
Set<String> _htmlTargets(String source, {bool scriptsOnly = false}) {
  final document = html.parse(source);
  final targets = <String>{};
  void add(String? value, {bool image = false}) {
    if (value == null || value.trim().isEmpty) return;
    // The offline CSP already allows data URLs for images only. An embedded
    // image is not a file dependency, but a data script is still external.
    if (image && _embeddedImage.hasMatch(value.trim())) return;
    targets.add(value);
  }

  for (final node in document.querySelectorAll(
    scriptsOnly
        ? 'script[src], link[href]'
        : 'script[src], link[href], img[src], source[src], audio[src], '
              'video[src], video[poster], track[src], iframe[src]',
  )) {
    if (node.localName == 'link') {
      final rel = (node.attributes['rel'] ?? '').toLowerCase().split(
        RegExp(r'\s+'),
      );
      final preload = rel.contains('preload');
      final script =
          rel.contains('modulepreload') ||
          (preload && node.attributes['as']?.trim().toLowerCase() == 'script');
      if (script ||
          (!scriptsOnly &&
              (preload ||
                  rel.any(
                    const {'stylesheet', 'icon', 'manifest'}.contains,
                  )))) {
        add(
          node.attributes['href'],
          image:
              !script &&
              (rel.contains('icon') ||
                  (preload &&
                      node.attributes['as']?.trim().toLowerCase() == 'image')),
        );
      }
    } else {
      add(node.attributes['src'], image: node.localName == 'img');
      if (node.localName == 'video') {
        add(node.attributes['poster'], image: true);
      }
    }
  }
  return targets;
}

final _embeddedImage = RegExp(
  r'^data:image/(?:png|apng|jpeg|gif|webp|avif|svg\+xml|x-icon|vnd\.microsoft\.icon|bmp)(?:[;,])',
  caseSensitive: false,
);

class _LocalHtmlBlock extends md.BlockSyntax {
  static const tag = 'starmd-local-html';
  static final _block = RegExp(r'^ {0,3}!\[\[([^\[\]]+)\]\][ \t]*$');

  @override
  RegExp get pattern => _block;

  @override
  md.Node parse(md.BlockParser parser) {
    final reference = pattern.firstMatch(parser.current.content)![1]!.trim();
    parser.advance();
    return md.Element.empty(tag)..attributes['path'] = reference;
  }
}
