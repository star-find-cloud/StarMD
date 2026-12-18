import 'dart:math' as math;

import 'package:flark/code.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart'
    show FlarkSyntaxRole, FlarkThemeData;
import 'package:flark_flutter/resource_code.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/strings.dart';
import 'prototype_widgets.dart';

/// A read-only source view. Page and visual line numbers never enter clipboard
/// contents. Only the active source page builds selectable text widgets.
class WorkspaceResourceSource extends StatefulWidget {
  const WorkspaceResourceSource({
    super.key,
    required this.source,
    required this.language,
    required this.strings,
  });

  final String source;
  final String language;
  final Strings strings;

  @override
  State<WorkspaceResourceSource> createState() =>
      _WorkspaceResourceSourceState();
}

class _WorkspaceResourceSourceState extends State<WorkspaceResourceSource> {
  static const _pageUnits = 6000;
  late final _pages = _split(widget.source);
  late Future<List<CodeToken>> _tokens = _highlight(0);
  int _page = 0;
  final _scroll = ScrollController();

  static List<({int start, int end, int firstLine, int lineCount})> _split(
    String source,
  ) {
    final pages = <({int start, int end, int firstLine, int lineCount})>[];
    var start = 0;
    var line = 1;
    do {
      var end = math.min(start + _pageUnits, source.length);
      if (end < source.length) {
        // Search only this page, not the entire file prefix. A compressed
        // single line must have the same linear cost as multiline source.
        var newline = end - 1;
        while (newline >= start && !_endsLine(source, newline)) {
          newline--;
        }
        if (newline >= start) {
          end = newline + 1;
        } else {
          final unit = source.codeUnitAt(end);
          if (unit >= 0xdc00 && unit <= 0xdfff ||
              unit == 10 && source.codeUnitAt(end - 1) == 13) {
            end--;
          }
        }
      }
      var breaks = 0;
      for (var position = start; position < end; position++) {
        if (_endsLine(source, position)) breaks++;
      }
      // A nonfinal page ending at a line break doesn't own the blank row
      // after it. At EOF, retain the empty last line when there is one.
      final continuesOnNextLine =
          end < source.length && _endsLine(source, end - 1);
      pages.add((
        start: start,
        end: end,
        firstLine: line,
        lineCount: breaks + (continuesOnNextLine ? 0 : 1),
      ));
      line += breaks;
      start = end;
    } while (start < source.length);
    return pages;
  }

  static bool _endsLine(String source, int position) {
    final unit = source.codeUnitAt(position);
    return unit == 10 ||
        unit == 13 &&
            (position + 1 == source.length ||
                source.codeUnitAt(position + 1) != 10);
  }

  Future<List<CodeToken>> _highlight(int page) {
    final part = _pages[page];
    return compute(_resourceTokens, (
      prefix: widget.source.substring(0, part.end),
      language: widget.language,
      start: part.start,
    ));
  }

  void _select(int index) {
    final tokens = _highlight(index);
    setState(() {
      _page = index;
      _tokens = tokens;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Color? _color(FlarkThemeData theme, String? kind) {
    final role = switch (codeSyntaxRole(kind)) {
      CodeSyntaxRole.keyword => FlarkSyntaxRole.keyword,
      CodeSyntaxRole.string => FlarkSyntaxRole.string,
      CodeSyntaxRole.number => FlarkSyntaxRole.number,
      CodeSyntaxRole.comment => FlarkSyntaxRole.comment,
      CodeSyntaxRole.function => FlarkSyntaxRole.function,
      CodeSyntaxRole.variable => FlarkSyntaxRole.variable,
      null => null,
    };
    return theme.syntaxColors[role];
  }

  @override
  Widget build(BuildContext context) {
    final part = _pages[_page];
    final theme = FlarkThemeData.resolve(context);
    final style = TextStyle(
      fontFamily: 'monospace',
      fontSize: 13,
      height: 1.55,
      color: context.foreground,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_pages.length > 1)
          Row(
            children: [
              IconButton(
                tooltip: widget.strings.get('previousSourcePage'),
                onPressed: _page == 0 ? null : () => _select(_page - 1),
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: Text(
                  widget.strings.sourcePage(_page + 1, _pages.length),
                ),
              ),
              IconButton(
                tooltip: widget.strings.get('nextSourcePage'),
                onPressed: _page + 1 == _pages.length
                    ? null
                    : () => _select(_page + 1),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        Expanded(
          child: SingleChildScrollView(
            controller: _scroll,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      color: context.panelColor,
                      child: Text(
                        List.generate(
                          part.lineCount,
                          (i) => '${part.firstLine + i}',
                        ).join('\n'),
                        textAlign: TextAlign.right,
                        style: style.copyWith(color: context.secondaryText),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: FutureBuilder<List<CodeToken>>(
                      key: ValueKey(_page),
                      future: _tokens,
                      builder: (context, snapshot) {
                        final spans = <TextSpan>[];
                        var offset = part.start;
                        for (final token in snapshot.data ?? <CodeToken>[]) {
                          if (token.end <= part.start) continue;
                          final start = math.max(part.start, token.start);
                          final end = math.min(part.end, token.end);
                          if (end <= start) continue;
                          if (start > offset) {
                            spans.add(
                              TextSpan(
                                text: widget.source.substring(offset, start),
                              ),
                            );
                          }
                          spans.add(
                            TextSpan(
                              text: widget.source.substring(start, end),
                              style: TextStyle(
                                color: _color(theme, token.kind),
                              ),
                            ),
                          );
                          offset = end;
                        }
                        if (offset < part.end) {
                          spans.add(
                            TextSpan(
                              text: widget.source.substring(offset, part.end),
                            ),
                          );
                        }
                        return SelectableText.rich(
                          TextSpan(children: spans),
                          key: ValueKey(('project-script-source', _page)),
                          style: style,
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

List<CodeToken> _resourceTokens(
  ({String prefix, String language, int start}) value,
) => highlightResourcePage(value.prefix, value.language, value.start);

Future<void> copyWorkspaceResourceSource(String source) =>
    Clipboard.setData(ClipboardData(text: source));
