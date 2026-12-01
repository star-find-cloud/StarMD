import 'package:flutter/material.dart';

/// Bundled messages for the merge probe. Unrecognised locales use English.
class MergeStrings {
  const MergeStrings(this.language);
  final String language;

  static MergeStrings of(BuildContext context) => MergeStrings(
    Localizations.maybeLocaleOf(context)?.languageCode == 'zh' ? 'zh' : 'en',
  );

  bool get _en => language == 'en';
  String get ours => _en ? 'Ours' : '我方';
  String get result => _en ? 'Result' : '结果';
  String get theirs => _en ? 'Theirs' : '对方';
  String get base => _en ? 'Common ancestor' : '共同祖先';
  String get missing => _en ? 'File does not exist' : '文件不存在';
  String get empty => _en ? 'Empty content' : '空内容';
  String get manual => _en ? 'Confirm block' : '确认本块';
  String get reset => _en ? 'Reset block' : '重置本块';
  String get undo => _en ? 'Undo' : '撤销';
  String get redo => _en ? 'Redo' : '重做';
  String get previous => _en ? 'Previous conflict' : '上一处冲突';
  String get next => _en ? 'Next conflict' : '下一处冲突';
  String get preview => _en ? 'View full result' : '查看完整结果';
  String get oursFirst => _en ? 'Ours first' : '我方在前';
  String get theirsFirst => _en ? 'Theirs first' : '对方在前';

  String progress(BuildContext context, int active, int total, int unresolved) {
    final format = MaterialLocalizations.of(context).formatDecimal;
    final a = format(active), t = format(total), u = format(unresolved);
    if (_en) {
      final unit = unresolved == 1 ? 'conflict' : 'conflicts';
      return 'Conflict $a / $t · $u unresolved $unit';
    }
    return '冲突 $a / $t · 待解决 $u';
  }
}
