import 'heading_index.dart';

/// Bounded local list in source order, independent of model numbering.
class HeadingChoices {
  HeadingChoices(this.path, this.version, List<HeadingCandidate> matches)
    : items = List.unmodifiable(matches.take(5)),
      more = matches.length > 5;

  final String path, version;
  final List<HeadingCandidate> items;
  final bool more;

  static final _ordinal = RegExp(
    r'^(?:请)?(?:选择|选|用|改|修改|就是|按)?(?:第)?([0-9]{1,6}|[一二三四五六七八九十①②③④⑤])(?:个|项|处|条|种|号)?(?:$|[.。，,！!、\s]|的|就|那|改)',
  );
  static final _line = RegExp(r'^(?:请)?(?:选|选择|按|改)?第?([0-9]{1,8})行');
  static int? ordinal(String text) {
    final value = _ordinal.firstMatch(text.trim())?.group(1);
    if (value == null) return null;
    return int.tryParse(value) ?? ('一二三四五六七八九十①②③④⑤'.indexOf(value) % 10) + 1;
  }

  bool _parent(HeadingCandidate h, String text) => h.parents.any(
    (p) =>
        text.contains('$p下的${h.title}') ||
        text.contains('$p › ${h.title}') ||
        text.contains('$p/${h.title}'),
  );

  bool refersTo(String text) =>
      ordinal(text) != null ||
      _line.hasMatch(text.trim()) ||
      items.any((h) => _parent(h, text));

  HeadingCandidate? resolve(String text) {
    final number = ordinal(text);
    if (number != null) {
      return number > 0 && number <= items.length ? items[number - 1] : null;
    }
    final line = _line.firstMatch(text.trim())?.group(1);
    final matches = items.where(
      (h) =>
          line != null ? h.line == int.parse(line) : !more && _parent(h, text),
    );
    return matches.length == 1 ? matches.single : null;
  }
}
