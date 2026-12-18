# Markdown 正文原位渲染 · 验收通过

**节点 4 通过。放行节点 5「插入和跨目录选择」。** 已独立检出并核对 GitHub `dot/md-inline-html` 的 `7e16fae37dfd81eb66ae8fb6037d2562f4d64091`。直接父提交为 `d20b35ae5de6dadc2489d2e1bef6647b7746a674`。本次对照[上轮报告](INLINE_REVIEW_4.md)复验取消组合输入后重做旧编辑的行为。保留前面各轮通过的结果。

Dot 在上述实现提交上继续，仅执行[交接说明第 5 节](../MD_EDITOR_HANDOFF.md#5-插入和跨目录选择)。提交后回报完整 SHA、测试、Windows 正式入口步骤、画面及未验项，等待本会话独立验收。不要合入设计分支，不开始平台专项适配或菜单改版。

## 正式窗口中的结果

用 Dart 驱动从 `lib/main.dart` 启动的 Windows x64 Debug 隔离项目。本轮只有 Dart、测试与交接说明变化，保持原连接，先热重载再热重启，核实新控制器已绑定两个边界历史回调。下列截图来自包含 WebView2 的隔离窗口，金额变化由原生网页执行本地脚本产生。

1. 重新打开上轮的文末围栏样本。[初始 C4、C5 为 76 元](inline-v5-initial.png)，[加选 C6 到 114 元](inline-v5-selected.png)。在「前文」前输入 x 后撤销。
2. 点末个代码块下方空白，输入组合串 ni 后取消。编辑器恢复原文与可重做状态，[原网页仍为 114 元](inline-v5-cancel.png)。
3. 按 Ctrl+Shift+Z，[正文恢复为「x前文」](inline-v5-body.png)。滚回下方，[选座仍为 114 元](inline-v5-redo.png)，未重新核对或启动。用定向鼠标消息[取消 C6 到 76 元](inline-v5-minus.png)，[重选 C6 到 114 元](inline-v5-plus.png)。网页仍可交互。
4. 点回正文再按 Ctrl+Z，只有 x 被撤销，[页面仍为 114 元](inline-v5-undo.png)。该文档从选座到再次撤销始终为同一原生宿主。待写盘完成，文件 SHA-256 与测试前一致。
5. 另建[首行是代码块的文档](inline-v5-leading.png)。在首块上方重复取消组合和重做，得到[同一页、114 元和恢复的 x](inline-v5-front-redo.png)。再次撤销 x 后，在同一位置真正提交「你」，旧重做分支随即失效。一次撤销同时移除「你」和临时换行，重做只恢复「你」及换行。最后再撤销，[同一网页仍为 114 元](inline-v5-commit.png)，第二份文件的 SHA-256 也恢复到原值。

## 代码与主机回归

临时换行写入前记录可能恢复的重做组。组合期间清理位置记录时保留这些组，等取消恢复历史或提交新输入后再清理。控制器释放时解绑回调。没有给同名引用共享运行状态，也没有改动 HTML 内容、菜单、授权或外部请求限制。

- 对照设计提交 `e4f8f5ca1589b5f1b264e423e553cedf1da4e9eb` 校验九份独立脚本的 Git 哈希。原样运行[取消与重做补测](inline_cancel_redo_test.dart)，普通正文、首块上方和末块下方三项全部通过。脚本 blob 为 `218ac537ff945c47bab59d67e99e402c728094eb`。
- Windows 主机 18 个正式文件与九份脚本共 311 项通过，1 项因符号链接创建权限跳过。另五个文件 71 项通过，包含新增的正常提交后丢弃旧重做分支。**共 382 项通过、1 项跳过、0 项失败。** 四轮独立测试另行串行复跑 26/26，已包含在上述通过数中。
- 五个文件差异检查通过。四个 Dart 文件格式通过，按包静态分析无错误或警告，仅测试中的 Flutter Material 导入有一条弃用提示。

将本目录脚本原样复制至实现检出的 `app/build/offline-review/`，在 `app/` 运行。下列命令使用脚本原名。

```powershell
$tests = 'inline_html_flow','mermaid_preview','editor_menu','fence_table_input','document_find_controller','document_find_matcher','workspace_resource_pagination','resource_code','offline_html_session','workspace_resource_ui','workspace_references','workspace_browser','workspace_browser_ui','editor_html_preview','windows_document_workspace','linked_documents','workspace_isolation','nav_protection' | ForEach-Object { "test/${_}_test.dart" }
$inline = 'inline_cancel_redo','inline_editing_audit','inline_editor_audit','inline_position_audit' | ForEach-Object { "build/offline-review/${_}_test.dart" }
$other = 'resource_confirmation_audit','resource_refresh_audit','offline_html_audit','workspace_references_audit','reference_resilience' | ForEach-Object { "build/offline-review/${_}_test.dart" }
flutter test --no-pub --concurrency=3 --reporter expanded @tests @inline @other
flutter test --no-pub --concurrency=1 --reporter expanded @inline
flutter test --no-pub --concurrency=2 --reporter expanded test/fence_boundary_test.dart test/live_editor_test.dart test/table_edit_test.dart test/auto_save_test.dart test/backup_save_test.dart
```

## 验收边界

本结论覆盖本地 Markdown 正文原位渲染及上轮整改。使用隔离样例和应用定向消息，组合值通过 Flutter 输入通道发送。未使用系统中文输入法、物理键鼠、读屏或 Android。未访问外部网站。仍可见 Flutter AXTree 更新失败日志，其用户影响未确认。按约定保持调试连接，Dot 另报的整应用退出异常 `0xE0464645` 本次未复测，未标记为已解决。
