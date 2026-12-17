import 'strings.dart';

extension DocumentFindStrings on Strings {
  String get findQuery => zh ? '在文档中查找' : 'Find in document';
  String get findClose => zh ? '退出查找' : 'Exit find';
  String get findClear => zh ? '清空查找内容' : 'Clear search';
  String get findCase => zh ? '区分大小写' : 'Match case';
  String get findRegex => zh ? '正则表达式' : 'Regular expression';
  String get findPrevious => zh ? '上一处' : 'Previous match';
  String get findNext => zh ? '下一处' : 'Next match';
  String get findReplace => zh ? '替换' : 'Replace';
  String get findFold => zh ? '收起替换' : 'Collapse replace';
  String get findDeleteOne => zh ? '删除本处' : 'Delete';
  String get findDeleteAll => zh ? '全部删除' : 'Delete all';
  String get findAll => zh ? '全部' : 'All';
  String get findReplaceAll => zh ? '全部替换' : 'Replace all';
  String get findReplacement => zh ? '替换为' : 'Replace with';
  String get findUndo => zh ? '撤销替换' : 'Undo replacement';
  String get findResults => zh ? '查找结果' : 'Find results';
  String get findCloseResults => zh ? '关闭结果' : 'Close results';
  String get findWorking => zh ? '匹配中' : 'Searching';
  String get findNoResults => zh ? '无结果' : 'No matches';
  String findLine(String line) => zh ? '第 $line 行' : 'Line $line';
  String get findInvalidPattern =>
      zh ? '正则表达式有误。' : 'Invalid regular expression.';
  String get findTimeout =>
      zh ? '匹配超时，请简化表达式。' : 'Search timed out. Simplify the expression.';
  String get findTooManyMatches =>
      zh ? '匹配结果太多，请缩小范围。' : 'Too many matches. Narrow your search.';
  String get findUnavailable => zh ? '当前无法完成查找。' : 'Search is unavailable.';
  String get findSkippedEmpty =>
      zh ? '已略过零宽匹配。' : 'Skipped zero-width matches.';
  String get findDocumentChanged =>
      zh ? '文档已改变，请重新查找。' : 'The document changed. Search again.';
  String get findStructure => zh
      ? '替换会改变 Markdown 结构。'
      : 'Replacement would change the Markdown structure.';
  String get findGrapheme =>
      zh ? '匹配只有字符的一部分。' : 'The match covers only part of a character.';
  String get findTooLarge =>
      zh ? '替换结果超过文档大小上限。' : 'Replacement exceeds the document size limit.';
  String findApplied(int count) => zh
      ? '已替换 $count 处。'
      : 'Replaced $count ${count == 1 ? 'match' : 'matches'}.';
  String get findUndone => zh ? '已撤销替换。' : 'Replacement undone.';
  String get findComposing =>
      zh ? '请先完成输入法输入。' : 'Finish composing text first.';
  String get findDeleted => zh ? '（删除）' : '(delete)';
}
