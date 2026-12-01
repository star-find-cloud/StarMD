import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:livemd_flutter/livemd_flutter.dart';

/// Strict UTF-8 boundary. Dart's decoder consumes a leading BOM.
class MarkdownSnapshot {
  MarkdownSnapshot.fromBytes(List<int> bytes)
    : text = utf8.decode(bytes),
      hasBom =
          bytes.length >= 3 &&
          bytes[0] == 0xef &&
          bytes[1] == 0xbb &&
          bytes[2] == 0xbf;

  final String text;
  final bool hasBom;

  Uint8List encode(String source) => Uint8List.fromList([
    if (hasBom) ...[0xef, 0xbb, 0xbf],
    ...utf8.encode(source),
  ]);
}

enum ProbeMode { live, source, read }

/// Keep exact table source on the live editing surface. The 0.6.0 cell
/// projection rewrites whitespace before notifying its public controller.
class _SourceTableParser extends MarkdownBlockParser {
  const _SourceTableParser();

  @override
  List<MarkdownBlock> parse(String source) {
    final blocks = super.parse(source);
    if (!blocks.any((block) => block.type == MarkdownBlockType.table)) {
      return blocks;
    }
    return [
      for (final block in blocks)
        if (block.type == MarkdownBlockType.table)
          MarkdownBlock(
            type: MarkdownBlockType.paragraph,
            sourceStart: block.sourceStart,
            sourceEnd: block.sourceEnd,
            source: block.source,
          )
        else
          block,
    ];
  }
}

const _modeNames = {
  'en': {
    ProbeMode.live: 'Live',
    ProbeMode.source: 'Source',
    ProbeMode.read: 'Read',
  },
  'zh': {ProbeMode.live: '原位', ProbeMode.source: '源码', ProbeMode.read: '阅读'},
};

// Local placeholder for this offline probe: never hand a document URL to a
// NetworkImage or interpret it as an unrestricted filesystem path.
final _placeholder = MemoryImage(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGBgAAAABQABpfZFQAAAAABJRU5ErkJggg==',
  ),
);

class EditorProbePage extends StatefulWidget {
  const EditorProbePage({super.key, this.controller, this.fileName});

  /// Caller retains ownership. Mount a fresh page for a different document.
  final LiveMarkdownController? controller;

  /// The original display name, including the file extension when present.
  final String? fileName;

  @override
  State<EditorProbePage> createState() => _EditorProbePageState();
}

class _EditorProbePageState extends State<EditorProbePage> {
  late final document =
      widget.controller ??
      LiveMarkdownController(
        text: '# Markdown\n\n**StarMD** · 原位输入 📝\n\n- [ ] item',
      );
  late final source = TextEditingController()..addListener(_updateDocument);
  var mode = ProbeMode.live;

  void _updateDocument() {
    if (mode == ProbeMode.source) document.setValue(source.value);
  }

  void _switch(ProbeMode next) {
    if (next == mode) return;
    if (next == ProbeMode.source) source.value = document.value;
    setState(() => mode = next);
  }

  @override
  void dispose() {
    source.dispose();
    if (widget.controller == null) document.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final labels =
        _modeNames[Localizations.localeOf(context).languageCode] ??
        _modeNames['en']!;
    return Scaffold(
      appBar: widget.fileName == null
          ? null
          : AppBar(
              title: Text(widget.fileName!, overflow: TextOverflow.ellipsis),
            ),
      body: SafeArea(
        child: Column(
          children: [
            SegmentedButton<ProbeMode>(
              segments: [
                for (final m in ProbeMode.values)
                  ButtonSegment(
                    value: m,
                    label: Text(labels[m]!, key: ValueKey(m)),
                  ),
              ],
              selected: {mode},
              onSelectionChanged: (selected) => _switch(selected.single),
            ),
            Expanded(
              child: switch (mode) {
                ProbeMode.live => LiveMarkdownEditor(
                  controller: document,
                  parser: const _SourceTableParser(),
                  imageResolver: (_) => _placeholder,
                ),
                ProbeMode.source => TextField(
                  controller: source,
                  expands: true,
                  minLines: null,
                  maxLines: null,
                ),
                ProbeMode.read => SingleChildScrollView(
                  child: MarkdownBody(
                    data: document.text,
                    imageBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
                ),
              },
            ),
          ],
        ),
      ),
    );
  }
}
