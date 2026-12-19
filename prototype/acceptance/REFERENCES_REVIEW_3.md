# 项目文件树与本地引用 · 验收通过

GitHub `dot/md-inline-html` 已核对提交 `d818d03636b314229d982003058c7adf2f395c1f`，父提交 `d85056e31225ca5b6572f58ac0d884056c84f8ed`。共同基线 `7a2f71869a80c1f8ef7e86b9cfb02c9bbe4adad9`。本轮只复验[上次退回的解析处理](REFERENCES_REVIEW_2.md)及其影响。**文件树和静态引用通过。Dot 从本次通过的 SHA 继续，只做[本地 HTML 与 JS 离线运行](../MD_EDITOR_HANDOFF.md#3-本地-html-与-js-的离线运行边界)。**

## Windows Debug 实际行为

保持 `lib/main.dart` 的调试连接，热重载后用 Dart 脚本操作正式界面。使用上轮原始的 `<p>&#999999999999999999999999999999;</p>`，由实际的后台 HTML 解析器处理。没有执行样例中的 JS。

| 场景 | 实测结果 |
| --- | --- |
| 在「选座.html」与「预加载.html」之间加入格式错误的「选座样例.html」，从预加载页反查脚本 | [列出异常页相对路径，并保留两个正常命中](win-ref3-users.png)。可从结果再进入选座页查看其依赖。 |
| 在同一项目查一份没有正常命中的独立脚本 | [提示查找不完整及无法解析的页面](win-ref3-zero.png)，未断言无引用。 |
| 直接打开异常页 | [提示无法解析此 HTML 页面](win-ref3-direct.png)。 |
| 对同一文件加临时独占锁后重新打开 | [保留原文件操作失败提示](win-ref3-storage.png)。释放后核对测试页 SHA-256 与检查前完全一致。 |
| 恢复合法内容，再查独立脚本 | [完整查找后正确显示没有找到引用](win-ref3-empty.png)。 |

## 代码和主机验证

- 实现仅在解析调用处将 `FormatException` 转换为页面格式错误。反查保留其他页面，单列 `unparseablePages`，读取问题仍进入 `unreadablePages`。独立读源复核通过。依赖和授权逻辑未变，未改正文。
- 13 个正式测试文件加[首轮独立脚本](workspace_references_audit_test.dart)共 123 项通过，Windows 文件符号链接权限和 POSIX 权限位两项按条件跳过。六个变更文件格式、差异检查通过，静态分析无错误和警告，2 条 Flutter 弃用提示。
- 先原样运行设计提交 `456820de5c7d2e632f2479533d31c985eb69ba79` 的第二份脚本。3 项通过，2 项仍在读取失败列表查找页面而失败。已核对该实现把页面单列为解析失败，界面也按类别展示。为验证这个区别，[更新的独立脚本](reference_resilience_test.dart)要求异常页只出现在解析失败列表，并同时核对正确提示。新增同次扫描同时有缺失文件、格式错误和两个正常命中的场景。6 项全部通过，包括 8 MiB 和 24 MiB 文件末尾的脚本声明及多字节源码。旧结果单独记录，不并入通过数。
- 24 MiB 注释填充样例的测试进程累计峰值驻留内存约 938 MiB，含框架、造数和其他测试，无法据此推断单页净开销。后续运行验收仍要关注大页面内存和资源释放。
- 未做 Android 构建、设备、模拟器或读屏验证。未验收网页运行、正文嵌入、插入面板及菜单改版。与本地主分支新增提交共同触及的 `app/pubspec.yaml` 分别改依赖和版本号，尚未合并或发布。

## 复跑

从已核对 GitHub 远端的实现分支根目录执行。两份脚本从设计分支读取，无需合入。分批运行，避免多个 Flutter 进程同时写入原生测试库。

```sh
git fetch github refs/heads/codex/md-inline-html-design:refs/remotes/github/codex/md-inline-html-design
mkdir -p app/build/ref-acceptance
for name in workspace_references_audit_test reference_resilience_test
do
  git show "github/codex/md-inline-html-design:prototype/acceptance/$name.dart" > "app/build/ref-acceptance/$name.dart"
done
cd app
flutter test --no-pub --concurrency=3 --reporter expanded test/{workspace_references,workspace_resource_ui,workspace_browser,workspace_browser_ui,workspace_isolation,file_management,windows_document_workspace,linked_documents,document_workspace_layout,editor_html_preview,partial_workspace,nav_protection,opencode_workspace_file_tools}_test.dart build/ref-acceptance/workspace_references_audit_test.dart
flutter test --no-pub --reporter expanded build/ref-acceptance/reference_resilience_test.dart
```
