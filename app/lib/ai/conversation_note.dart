import 'chat_session.dart';

/// A self-contained preference or a note is a narrower operation, even while
/// the composer retains a folder or selections for subsequent questions.
class ConversationNote {
  static final _preference = RegExp(
    r'^(?:请|以后|接下来|本次|始终|默认|只|决定|约定|回答时|回复时)*'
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
  static final _todo = RegExp(
    r'^(?:(?:对话|会话)?待办(?:事项)?|todo\b|to-do\b)(?:\s*[A-Za-z0-9一二三四五六七八九十]+)?(?:\s+|[,，:：、.])\s*\S',
    caseSensitive: false,
  );
  static final _explicit = RegExp(
    r'写入|保存到|追加到|添加到|现在执行|立即执行|并(?:读取|修改|删除|执行)|[?？;；\n]|\b(?:write to|append to|save to)\b',
    caseSensitive: false,
  );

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
      if (_preference.hasMatch(compact) ||
          _style.hasMatch(compact) ||
          _english.hasMatch(value.replaceFirst(RegExp(r'[.!]$'), '')) ||
          _todo.hasMatch(value) ||
          _update(compact) ||
          RegExp(r'^(?:决定|约定|只记录|仅记录)').hasMatch(value)) {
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
    if (RegExp(r'^(?:只记录|仅记录|只记下|仅记下|只需记录)[，,:：\s]').hasMatch(note) ||
        RegExp(r'[,，\s](?:只记录|仅记录|只记下|仅记下|只需记录|只在对话中记录)$').hasMatch(note)) {
      return text;
    }
    return null;
  }
}
