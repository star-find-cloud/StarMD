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
    final introLines = preceding.split('\n');
    final before = introLines.last;
    final after = index < lines.length ? lines[index] : '';
    // Only an explicit lead-in such as "请选择：" disambiguates two lists.
    // "Which of the above?" may refer back, so keep ambiguous groups as prose.
    final asksBeforeList = _asksForChoice(before);
    final asksAfterList =
        _asksForChoice(after) &&
        !(_listIntro.hasMatch(_promptText(after)) &&
            _listItem.hasMatch(
              lines
                  .skip(index + 1)
                  .firstWhere(
                    (line) => line.trim().isNotEmpty,
                    orElse: () => '',
                  ),
            ));
    if (asksBeforeList || asksAfterList) {
      if ((asksBeforeList && _asksForReview(before, preceding: introLines)) ||
          (asksAfterList && _asksForReview(after))) {
        return null;
      }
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

String _promptText(String line) =>
    _plainText(line.trim()).replaceFirst(RegExp(r'^#{1,6}\s+'), '');

bool _asksForChoice(String line) =>
    !_nonProseLine.hasMatch(line) && _choiceIntent.hasMatch(_promptText(line));

bool _asksForReview(String prompt, {List<String> preceding = const []}) {
  // "Should I save?" may be on its own line before "Please choose:".
  // Only use the adjacent question, not the rest of the explanation.
  var question = _promptText(prompt);
  if (_listIntro.hasMatch(question)) {
    final previous = preceding.reversed
        .skip(1)
        .firstWhere((line) => line.trim().isNotEmpty, orElse: () => '');
    question = _promptText(previous);
    if (!_decisionIntro.hasMatch(question)) return false;
  }
  return _reviewAction.hasMatch(question.replaceFirst(_decisionIntro, ''));
}

List<String>? _validateOptions(List<String> candidates) {
  if (candidates.length < 2 || candidates.length > 5) return null;

  final options = <String>[];
  final keys = <String>{};
  for (final candidate in candidates) {
    final option = _plainText(candidate).trim();
    if (option.isEmpty ||
        option.length > 180 ||
        _unsafeOption.hasMatch(option) ||
        _reviewAction.hasMatch(option)) {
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
final _listIntro = RegExp(
  r'^(?:请选择|(?:please )?(?:choose|pick|select)(?: one| an? option)?)\s*[:：.]?$',
  caseSensitive: false,
);
final _decisionIntro = RegExp(
  r'^(?:请选择[：:]?\s*(?:是否|要不要)?|(?:请确认|请问)?(?:是否|要不要)|'
  r'should I |do you want (?:me )?to |(?:please )?(?:choose|select) (?:whether to |whether I should )?)'
  r'\s*(?:需要|要)?',
  caseSensitive: false,
);
// A chat selection only sends text. Keep requests for approval or access
// in the original reply, leaving the real review and permission controls intact.
final _reviewAction = RegExp(
  r'^(?:(?:是的?|同意|好的?|可以|确认)[，,：:。]\s*)?'
  r'(?:请|先|仅|只|直接|立即|现在|同意|确认|允许|继续|暂不|不|\s)*'
  r'(?:(?:授权|保存|写入)(?!方式|机制|原理|流程|位置|范围|说明|策略|按钮)|'
  r'批准|驳回|扩[大展](?:授权|权限)|授予|允许(?:访问|读写|读取)|'
  r'落盘|应用到草稿|(?:应用|接受|采纳|确认)(?:这份|该|此)?(?:修改|更改|提案|补丁)|'
  r'确认执行|提交到\s*Git)'
  r'|^(?:确认|同意|允许|拒绝)(?:[。！!]|（推荐）)?$'
  r'|^(?:(?:yes|ok|sure)[,.:]\s*)?(?:(?:please|just|only|confirm|do not)\s+)*'
  r'(?:approve|reject|authori[sz]e|(?:grant|expand|allow|extend) (?:\w+ )?(?:access|permissions?)|'
  r'save(?!\s+(?:space|time|words)\b)|write (?:to|the file)|'
  r'(?:accept|apply) (?:to |the |these |this )?(?:draft|changes?|edits?|proposal|patch)|commit)\b'
  r'|^(?:confirm|accept|apply|allow|deny)[.!]?$',
  caseSensitive: false,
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
