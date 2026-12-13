/// Extracts a visible clarification prompt and 2–5 directly sendable options.
///
/// The question omits the options. It is empty for a single A-or-B sentence.
/// The returned options are plain text and cannot be modified.
({String question, List<String> options})? clarificationChoices(
  String response,
) {
  if (response.length > 4000 || _unsafeResponse.hasMatch(response)) return null;

  final question = response
      .replaceFirst(RegExp(r'^(?:[ \t]*\r?\n)+'), '')
      .trimRight();
  final lines = question.split(RegExp(r'\r?\n'));
  ({String question, List<String> options})? result;
  for (var index = 0; index < lines.length; index++) {
    final first = _listItem.firstMatch(lines[index]);
    if (first == null) continue;

    final start = index;
    final options = <String>[];
    var singleLevel = true;
    while (index < lines.length) {
      final item = _listItem.firstMatch(lines[index]);
      if (item == null) break;
      singleLevel = singleLevel && item.group(1) == first.group(1);
      options.add(item.group(3)!);
      index++;
      while (index < lines.length && lines[index].trim().isEmpty) {
        index++;
      }
    }

    final preceding = lines.take(start).join('\n').trimRight();
    final following = lines.skip(index).join('\n');
    final asksAfterList = _asksForChoice(following.split('\n').first);
    if (_asksForChoice(preceding.split('\n').last) || asksAfterList) {
      final hasContinuation =
          following.isNotEmpty &&
          !asksAfterList &&
          (lines[index - 1].trim().isNotEmpty ||
              _nonProseLine.hasMatch(following));
      final validated = _validateOptions(options);
      if (!singleLevel ||
          hasContinuation ||
          validated == null ||
          result != null) {
        return null;
      }
      result = (
        question: [
          preceding,
          following,
        ].where((part) => part.isNotEmpty).join('\n\n'),
        options: validated,
      );
    }
    index--;
  }
  if (result != null) return result;

  // Inline alternatives are only recognized as a single, explicit question.
  final inline =
      _chineseAlternatives.firstMatch(question) ??
      _englishAlternatives.firstMatch(question);
  if (inline == null) return null;
  final first = inline.group(1)!;
  final second = inline.group(2)!;
  if (_alternativeSeparator.hasMatch(first) ||
      _alternativeSeparator.hasMatch(second)) {
    return null;
  }
  final options = _validateOptions([first, second]);
  return options == null ? null : (question: '', options: options);
}

bool _asksForChoice(String line) =>
    !_nonProseLine.hasMatch(line) &&
    _choiceIntent.hasMatch(
      _plainText(line.trim()).replaceFirst(RegExp(r'^#{1,6}\s+'), ''),
    );

List<String>? _validateOptions(List<String> candidates) {
  if (candidates.length < 2 || candidates.length > 5) return null;

  final options = <String>[];
  final keys = <String>{};
  for (final candidate in candidates) {
    final option = _plainText(candidate).trim();
    if (option.isEmpty ||
        option.length > 180 ||
        _unsafeOption.hasMatch(option)) {
      return null;
    }
    final key = option.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (!keys.add(key)) return null;
    options.add(option);
  }
  return List.unmodifiable(options);
}

String _plainText(String source) => source.replaceAllMapped(
  _inlineMarkup,
  (match) => match.group(1) ?? match.group(2) ?? match.group(3)!,
);

final _unsafeResponse = RegExp(
  r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F\p{Cf}\u034F\uFE00-\uFE0F\u{E0100}-\u{E01EF}]'
  r'|\r(?!\n)|<!--|^ {0,3}(?:`{3,}|~{3,}|</?[a-zA-Z])',
  multiLine: true,
  unicode: true,
);
final _unsafeOption = RegExp(
  r'[\t`<>]|\[[^\]]*\]\s*[(\[]|&(?:#\w+|[A-Za-z]+);|^\[[ xX]\]\s|^>',
);
final _listItem = RegExp(
  r'^( {0,3})([-*+]\s+|\d{1,2}[.)．](?:\s+|(?=[^\x00-\x7F]))|\d{1,2}、\s*)(\S.*)$',
);
final _nonProseLine = RegExp(r'^(?: {0,3}>| {4}|\t)');
final _inlineMarkup = RegExp(
  r'`([^`]+)`|\*\*([^*]+)\*\*|(?<!\S)\*([^*]+)\*(?!\w)',
);
final _choiceIntent = RegExp(
  r'^(?:[^。！？?\n]{0,32}(?:哪(?:个|种|一项|一种|里)|怎么处理|如何创建)[^。！？?\n]{0,24}[？?]$'
  r'|请选择|请从[^。！？?\n]{0,20}选|请(?:先)?确认[^。！？?\n]{0,24}(?:方案|方式|选项)'
  r'|(?:choose|pick|select)(?: one| an? option)?[.:]$'
  r'|please (?:choose|pick|select)\b|let me know (?:which|what option)\b'
  r'|(?:(?:which|what) (?:options?|approach|way)|(?:which|what) (?:would|do) you'
  r' (?:prefer|choose|pick|select|like|want)|(?:would|do) you prefer|would you rather)\b[^?]*[?:]$)',
  caseSensitive: false,
);
final _chineseAlternatives = RegExp(
  r'^(?:(?:请(?:先)?确认|请问)\s*[：:]?\s*'
  r'(?:[你您](?:是想(?:要)?|想(?:要)?|希望|倾向于|要|是))?'
  r'|[你您](?:是想(?:要)?|想(?:要)?|希望|倾向于|要|是)|请选择)\s*'
  r'([^。！？?\n]+?)[，,；;]?\s*还是\s*([^。！？?\n]+)[？?]$',
);
final _englishAlternatives = RegExp(
  r'^(?:would you (?:rather|prefer)|do you (?:want|prefer)|should I)\s+'
  r'([^!?\n]+?)[,;]?\s+or\s+([^!?\n]+)[?]$',
  caseSensitive: false,
);
final _alternativeSeparator = RegExp(r'还是|\bor\b', caseSensitive: false);
