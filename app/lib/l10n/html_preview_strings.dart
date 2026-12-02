import 'strings.dart';

extension HtmlPreviewStrings on Strings {
  String get runHtmlPreview => zh ? '运行预览' : 'Run preview';
  String get htmlPreviewTitle => zh ? 'HTML 预览' : 'HTML preview';
  String get androidHtmlPreviewUnavailable => zh
      ? '无法打开 HTML 预览。请检查系统 WebView。'
      : 'Could not open the HTML preview. Check the system WebView.';
  String get htmlPreviewUnavailable => zh
      ? '无法打开 HTML 预览。请检查 WebView2 运行时。'
      : 'Could not open the HTML preview. Check the WebView2 Runtime.';
}
