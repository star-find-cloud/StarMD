import 'chat_session.dart';

/// A self-contained preference or a note is a narrower operation, even while
/// the composer retains a folder or selections for subsequent questions.
class ConversationNote {
  static final _preference = RegExp(
    r'^(?:请|以后|接下来|本次|始终|默认|只|决定|约定|回答时?|回复时?)*'
    r'(?:用|使用|改用|该用|采用|请用|请使用)?(?:简体中文|繁体中文|中文|英文|英语|日文|日语|法文|法语|德语|西班牙语)'
    r'(?:简短|简洁|简单|详细|直接|简要)?(?:回答|回复|作答|输出|交流)?'
    r'(?:[,，]?(?:替代|代替|取代)(?:英文|英语|中文|简体中文|繁体中文))?$',
  );
  static final _style = RegExp(
    r'^(?:请|以后|决定|约定|始终|只)*(?:(?:简短|简洁|简单|详细|直接|简要)(?:回答|回复|作答)|保留(?:所有)?(?:命令|代码)原样)$',
  );
  static final _english = RegExp(
    r'^(?:please )?(?:always )?(?:answer|reply|respond)(?: briefly| concisely)? in (?:english|chinese|french|german|japanese|spanish)(?: only| briefly| concisely)?$',
    caseSensitive: false,
  );
  // A bare todo label followed by prose can be the subject of a request.
  // A conversation qualifier, label punctuation or an item identifier makes
  // the todo syntax explicit.
  static const _todoId = r'(?:[a-z]|[0-9]+|[一二三四五六七八九十]+)';
  static final _todo = RegExp(
    r'^(?:(?:对话|会话)待办(?:事项)?[ \t]+|'
    r'(?:(?:对话|会话)?待办(?:事项)?|to-?do\b)[ \t]*'
    '(?:$_todoId?[ \t]*(?:[,，:：、][ \t]*|[.][ \t]+)|$_todoId[ \t]+))'
    r'\S',
    caseSensitive: false,
  );
  static final _explicit = RegExp(
    r'写入|保存到|追加到|添加到|现在执行|立即执行|并(?:读取|修改|删除|执行)|'
    r'(?:创建|新建|删除|移动|重命名)(?:[^，。；;\n]{0,16})(?:文件夹|目录)|'
    r'[?？;；\n]|\b(?:write to|append to|save to)\b',
    caseSensitive: false,
  );
  static final _recordOnly = RegExp(
    r'^(?:只记录|仅记录|只记下|仅记下|只需记录)[，,:：\s]|'
    r'[,，\s](?:只记录|仅记录|只记下|仅记下|只需记录|只在对话中记录)$',
  );

  /// A fresh named-section edit replaces prior one-off lookups. Follow-ups
  /// and mixed turns containing decisions keep their normal history.
  static bool namesEditTarget(ChatRequest request) {
    if (request.audit != null ||
        request.paths.isEmpty && request.folder == null ||
        request.prompt.length > 1024) {
      return false;
    }
    final text = _stripMentions(request, request.prompt);
    return !RegExp(r'上轮|上一|之前|刚才|上述|前面|前文|刚刚|继续|该章|该节|那个|这个|此章')
            .hasMatch(text) &&
        RegExp(
          r'(?:修改|编辑|润色|改写|重写|调整|替换|删除|更新)[^，。,；;？?\n]{1,128}(?:章节|小节|一章|一节)',
        ).hasMatch(text);
  }

  /// Words that point at a section without naming it, such as "这一" or
  /// "其中两".
  static final _genericTitle = RegExp(
    r'^(?:上述|上面|前面|以下|以上|其中|最后|最新|每一?|哪一?|各|本|该|此|这一?|那一?|同一?|另一?|上|下|前|后|[一二三四五六七八九十百千几多少半]+)+$',
  );

  /// The heading a fresh named-section edit asks for, or null when it does
  /// not name one. Such a request is an ordinary edit: nothing has to be
  /// located first.
  static String? editTitle(ChatRequest request) {
    final text = _stripMentions(request, request.prompt);
    final match = RegExp(
      r'(?:修改|编辑|润色|改写|重写|调整|替换|删除|更新)\s*[「“《"]?([^，。,；;？?\n]{1,128}?)[」”》"]?\s*(?:章节|小节)',
    ).firstMatch(text);
    final title = match?[1]?.trim();
    return title == null || _genericTitle.hasMatch(title) ? null : title;
  }

  static bool pastLookup(String text) {
    if (text.length > 1024 ||
        RegExp(r'决定|约定|待办|要求|记住|以后|始终|代号|撤销|已完成|修改|编辑|润色|替换|改写|[；;\n]')
            .hasMatch(text)) {
      return false;
    }
    return RegExp(r'章节|小节|标题|段落|末段|最后一段').hasMatch(text) &&
        RegExp(r'原文|原句|是什么|在哪里|在哪儿|[?？]$').hasMatch(text);
  }

  static bool excludedExample(String text) {
    if (text.length > 512 ||
        RegExp(r'[。；;？?\n].+|决定|待办|改用|写入|修改|删除|读取|引用').hasMatch(text)) {
      return false;
    }
    return RegExp(
      r'(?:举例|示例|例子|样例).{0,32}(?:不采用|不采纳|不执行|仅供参考)[。.!！]?$|example only.*not adopted[.!]?$',
      caseSensitive: false,
    ).hasMatch(text);
  }

  static final _statusQuestion = RegExp(
    r'^(?:请|帮我)?(?:现在|当前|目前)?(?:还)?(?:列出|列一下|总结|汇总|查看|有哪些|剩下)?(?:本次|当前)?(?:对话|会话)?(?:的)?(?:有效的?|所有|未完成的?)?(?:决定|约定|待办事项|待办)(?:[、,，和及与](?:有效的?|未完成的?)?(?:决定|约定|待办事项|待办))*(?:还剩|有哪些|是什么|有哪几项)?[?？]?$',
  );
  static final _close = RegExp(
    r'^(?:请)?(?:(?:撤销|取消|撤回|作废)(?:保留)?(?:所有)?(?:命令|代码)原样(?:的)?(?:要求|约定|决定)?|(?:待办)?[a-zA-Z0-9一二三四五六七八九十]{1,12}(?:已完成|已办结))$',
  );

  static String _compact(String text) =>
      text.trim().replaceAll(RegExp(r'[ \t]+|[。.!！]+$'), '');

  static bool _update(String text) =>
      text.split(RegExp(r'[,，;；、]')).every(_close.hasMatch);

  static bool needsHistory(String raw) {
    final text = _compact(raw);
    return _update(text) || _statusQuestion.hasMatch(text);
  }

  /// Earlier model answers and file questions are not evidence of a decision.
  static List<String> changes(ChatRequest request) {
    final notes = <String>[];
    for (final message in request.history) {
      if (message.role != ChatRole.user) continue;
      final value = _stripMentions(request, message.text);
      if (excludedExample(value)) continue;
      final compact = _compact(value);
      final note = value.replaceFirst(RegExp(r'[。.!！]+$'), '').trim();
      if (_preference.hasMatch(compact) ||
          _style.hasMatch(compact) ||
          _english.hasMatch(value.replaceFirst(RegExp(r'[.!]$'), '')) ||
          (_todo.hasMatch(value) && !_explicit.hasMatch(note)) ||
          _update(compact) ||
          RegExp(r'^(?:决定|约定|只记录|仅记录)').hasMatch(value) ||
          _recordOnly.hasMatch(note)) {
        notes.add(value);
      }
    }
    return notes;
  }

  static String _stripMentions(ChatRequest request, String raw) {
    var text = raw.trim();
    for (final path in request.paths) {
      final token = ChatSession.referenceToken(path);
      if (text.startsWith('$token ')) {
        text = text.substring(token.length).trimLeft();
      }
    }
    return text;
  }

  static String? from(ChatRequest request) {
    if (request.audit != null || request.prompt.length > 512) return null;
    final text = _stripMentions(request, request.prompt);
    if (needsHistory(text)) return text;
    final note = text.replaceFirst(RegExp(r'[。.!！]+$'), '').trim();
    final compact = note.replaceAll(RegExp(r'[ \t]+'), '');
    if (_preference.hasMatch(compact) ||
        _style.hasMatch(compact) ||
        _english.hasMatch(note) ||
        excludedExample(note) ||
        RegExp(r'^(?:本次|当前)?代号(?:是|为|[:：])?[a-zA-Z0-9_\u4e00-\u9fff-]{1,32}$')
                .hasMatch(compact) &&
            !RegExp(r'什么|哪|多少|吗$').hasMatch(compact)) {
      return text;
    }
    if (_todo.hasMatch(note) && !_explicit.hasMatch(note)) return text;
    if (_recordOnly.hasMatch(note)) return text;
    return null;
  }
}
