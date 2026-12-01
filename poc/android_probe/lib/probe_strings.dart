import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

class ProbeStrings {
  const ProbeStrings(this.language);

  final String language;
  bool get _zh => language == 'zh';

  static const delegate = _ProbeStringsDelegate();
  static ProbeStrings of(BuildContext context) =>
      Localizations.of<ProbeStrings>(context, ProbeStrings)!;

  String get documents => _zh ? '文档' : 'Documents';
  String get listView => _zh ? '列表视图' : 'List view';
  String get cardView => _zh ? '卡片视图' : 'Card view';
  String get documentsLoading => _zh ? '正在加载文档' : 'Loading documents';
  String get documentsEmpty => _zh ? '暂无 Markdown 文档' : 'No Markdown documents';
  String get documentsLoadFailed => _zh ? '无法加载文档' : 'Could not load documents';
  String get documentEmpty => _zh ? '空文档' : 'Empty document';
  String get retry => _zh ? '重试' : 'Retry';
  String get experiments => _zh ? '实验工具' : 'Experiments';
  String get profile => _zh ? '我的' : 'Me';
  String get aiUnavailable => _zh ? 'AI 功能尚未接入' : 'AI is not connected yet';
  String get running => _zh ? '正在运行仓库验证' : 'Running repository check';
  String get failed =>
      _zh ? '仓库验证失败，请重试。' : 'Repository check failed. Try again.';
  String get result => _zh ? '验证结果' : 'Check result';
  String get mergeTitle => _zh ? '冲突合并' : 'Merge';
  String get gitTitle => _zh ? 'Git 仓库验证' : 'Git fixture';
  String get languageLabel => _zh ? '语言' : 'Language';
  String get systemLanguage => _zh ? '跟随系统' : 'System default';
}

class _ProbeStringsDelegate extends LocalizationsDelegate<ProbeStrings> {
  const _ProbeStringsDelegate();

  @override
  bool isSupported(Locale locale) =>
      const ['en', 'zh'].contains(locale.languageCode);

  @override
  Future<ProbeStrings> load(Locale locale) =>
      SynchronousFuture(ProbeStrings(locale.languageCode));

  @override
  bool shouldReload(_ProbeStringsDelegate old) => false;
}
