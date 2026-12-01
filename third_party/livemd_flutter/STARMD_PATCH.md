# StarMD Android 输入法补丁

基于 pub.dev livemd_flutter 0.6.0，保留上游 LICENSE 和全部 lib 源码。

修改 live_markdown_editor.dart 与 document_markdown_editing_controller.dart 中三处输入控件的 enableSuggestions 为 true，保留 autocorrect 为 false。Flutter 3.50.1 的 TextInputPlugin.inputTypeFromTextInputType 在 enableSuggestions 为 false 时添加 TYPE_TEXT_VARIATION_VISIBLE_PASSWORD，导致文档输入被部分 OEM 识别为密码输入。用户在 OPPO Find X6 / ColorOS 16.0.5 报告安全键盘。

上游组件尚无公开参数控制此设置，因此使用项目内 path 依赖维护最小补丁。升级上游时检查这三处输入配置和 editor_test.dart 的输入通道回归。真实 OPPO 的键盘选择仍需安装修复包复验。
