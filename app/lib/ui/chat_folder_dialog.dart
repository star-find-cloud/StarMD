import 'package:flutter/material.dart';

import '../l10n/strings.dart';

class ChatFolderDialog extends StatefulWidget {
  const ChatFolderDialog({
    super.key,
    required this.directories,
    required this.selected,
    this.onBrowse,
    this.parentPicker = false,
    this.rootLabel,
  });

  final List<String> directories;
  final String? selected;
  final VoidCallback? onBrowse;
  final bool parentPicker;
  final String? rootLabel;

  @override
  State<ChatFolderDialog> createState() => _ChatFolderDialogState();
}

class _ChatFolderDialogState extends State<ChatFolderDialog> {
  final children = <String, List<String>>{};
  final expanded = <String>{''};

  @override
  void initState() {
    super.initState();
    for (final path in widget.directories) {
      final slash = path.lastIndexOf('/');
      final parent = slash < 0 ? '' : path.substring(0, slash);
      (children[parent] ??= []).add(path);
    }
    var parent = widget.selected ?? '';
    while (parent.contains('/')) {
      parent = parent.substring(0, parent.lastIndexOf('/'));
      expanded.add(parent);
    }
  }

  Iterable<(String, int)> visible(String path, int depth) sync* {
    yield (path, depth);
    if (expanded.contains(path)) {
      for (final child in children[path] ?? const <String>[]) {
        yield* visible(child, depth + 1);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    final rows = visible('', 0).toList();
    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      title: Text(
        s.get(widget.parentPicker ? 'chatParentFolder' : 'chatFolder'),
      ),
      content: SizedBox(
        width: 480,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: rows.length + (widget.parentPicker ? 0 : 1),
          itemBuilder: (context, index) {
            if (!widget.parentPicker && index == 0) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(s.get('chatFolderNote')),
              );
            }
            final (path, depth) = rows[widget.parentPicker ? index : index - 1];
            final name = path.isEmpty
                ? widget.rootLabel ?? s.get('workspaceRoot')
                : path.split('/').last;
            final open = expanded.contains(path);
            return Padding(
              key: ValueKey(path),
              padding: EdgeInsetsDirectional.only(
                start: depth.clamp(0, 5) * 12.0,
              ),
              child: Row(
                children: [
                  if (children.containsKey(path))
                    IconButton(
                      tooltip: s
                          .get(open ? 'chatCollapseFolder' : 'chatExpandFolder')
                          .replaceAll('{folder}', name),
                      icon: Icon(
                        open ? Icons.expand_more : Icons.chevron_right,
                      ),
                      onPressed: () => setState(() {
                        if (open) {
                          expanded.remove(path);
                        } else {
                          expanded.add(path);
                        }
                      }),
                    )
                  else
                    const SizedBox(width: 48),
                  Expanded(
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      selected: path == widget.selected,
                      leading: Icon(
                        open
                            ? Icons.folder_open_outlined
                            : Icons.folder_outlined,
                      ),
                      title: Text(name),
                      onTap: () => Navigator.pop(context, path),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        if (widget.onBrowse != null)
          TextButton(
            onPressed: widget.onBrowse,
            child: Text(s.get('openWorkspace')),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
      ],
    );
  }
}
