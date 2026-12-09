import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../ui/prototype_widgets.dart';

class LinkMenu extends StatelessWidget {
  const LinkMenu({
    super.key,
    required this.actions,
    required this.strings,
    required this.open,
  });
  final live.FlarkLinkActions actions;
  final Strings strings;
  final ValueChanged<String>? open;

  @override
  Widget build(BuildContext context) => Theme(
    data: panelTheme(context),
    child: Material(
      color: Colors.white,
      elevation: 6,
      borderRadius: BorderRadius.circular(10),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              actions.resource.destination,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            Wrap(
              children: [
                TextButton(
                  onPressed: open == null
                      ? null
                      : () {
                          actions.dismiss();
                          open!(actions.resource.destination);
                        },
                  child: Text(strings.get('linkOpen')),
                ),
                TextButton(
                  onPressed: actions.edit,
                  child: Text(strings.get('linkEdit')),
                ),
                TextButton(
                  onPressed: actions.remove,
                  child: Text(strings.get('linkRemove')),
                ),
                IconButton(
                  tooltip: strings.get('linkClose'),
                  onPressed: actions.dismiss,
                  icon: const Icon(Icons.close, size: 18),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class LinkDialog extends StatefulWidget {
  const LinkDialog({
    super.key,
    required this.session,
    required this.strings,
    required this.open,
  });
  final live.FlarkResourceSession session;
  final Strings strings;
  final ValueChanged<String>? open;
  @override
  State<LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<LinkDialog> {
  live.FlarkResourceSession get session => widget.session;
  Strings get s => widget.strings;
  late final label = TextEditingController(text: session.label);
  late final address = TextEditingController(text: session.destination);
  late final title = TextEditingController(text: session.title);
  String? error;

  void submit({bool remove = false}) {
    if (remove
        ? session.remove()
        : session.save(
            destination: address.text,
            label: label.text,
            title: title.text,
          )) {
      Navigator.pop(context);
    } else {
      setState(
        () => error = s.get(
          !remove && address.text.trim().isEmpty
              ? 'linkMissing'
              : 'linkEditFailed',
        ),
      );
    }
  }

  @override
  void dispose() {
    label.dispose();
    address.dispose();
    title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      s.get(
        session.image
            ? 'editImageTitle'
            : session.resource == null
            ? 'linkInsertTitle'
            : 'linkEditTitle',
      ),
    ),
    scrollable: true,
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: label,
            decoration: InputDecoration(
              labelText: s.get(session.image ? 'imageDescription' : 'linkText'),
            ),
          ),
          TextField(
            controller: address,
            autofocus: true,
            keyboardType: TextInputType.url,
            autocorrect: false,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            decoration: InputDecoration(
              labelText: s.get('linkAddress'),
              errorText: error,
              errorMaxLines: 3,
            ),
            onSubmitted: (_) => submit(),
          ),
          TextField(
            controller: title,
            decoration: InputDecoration(labelText: s.get('linkOptionalTitle')),
            onSubmitted: (_) => submit(),
          ),
        ],
      ),
    ),
    actions: [
      if (!session.image && widget.open != null && session.resource != null)
        TextButton(
          onPressed: () {
            if (!session.active) return;
            Navigator.pop(context);
            widget.open!(address.text.trim());
          },
          child: Text(s.get('linkOpen')),
        ),
      if (session.resource != null)
        TextButton(
          onPressed: () => submit(remove: true),
          child: Text(
            s.get(session.image ? 'removeImageAction' : 'linkRemove'),
          ),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(s.get('cancel')),
      ),
      FilledButton(onPressed: submit, child: Text(s.get('save'))),
    ],
  );
}
