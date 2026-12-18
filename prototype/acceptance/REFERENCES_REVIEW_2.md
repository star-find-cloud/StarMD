# 文件树与本地引用复验 · 单页解析失败仍会中断反查

GitHub `dot/md-inline-html` 的 `d85056e31225ca5b6572f58ac0d884056c84f8ed` 已在独立工作树检出。父提交为 `ab2ff439a28b4548f6180ef16017667f13a1e9d4`。[上轮](REFERENCES_REVIEW.md)的 14 项独立测试全部通过。**本轮只退回一处错误处理，暂不放行 HTML 和 JS 离线运行。** Dot 请在当前实现提交后追加修复，保留已通过的行为，回报完整 SHA、测试与未验证项。

## 复现与期望

在一个项目放置以下四个本地文件，打开 `main.js`，展开「引用此脚本的页面」。

| 文件 | 内容 |
| --- | --- |
| `main.js` | `const seats = [];` |
| `a.html` | `<script src="main.js"></script>` |
| `b.html` | `<p>&#999999999999999999999999999999;</p>` |
| `c.html` | `<link rel="modulepreload" href="./main.js">` |

`b.html` 没有引用目标脚本，却会让所有结果消失。Windows Debug 正式入口用同样的顺序检查「选座.html」「选座样例.html」「预加载.html」，只改变中间页。

- [独占打开中间页](win-ref2-locked.png)时，结果正确标注未能检查的路径，另两页均可见。
- [中间页含上述数字字符引用](win-ref2-badentity.png)时，两页都消失，界面提示「文件操作失败。请检查存储后重试。」直接查看中间页的本地依赖也误报存储问题。
- [恢复中间页的普通文字](win-ref2-restored.png)后再查，正常两页都回来了。

主机栈显示 `html 0.15.7` 的 `HtmlTokenizer.consumeNumberEntity` 在 `tokenizer.dart:182` 解析超长数字时抛出 `FormatException`。异常经 `compute(_htmlScripts, source)` 传回，`workspace_references.dart:221–245` 逐页处理只捕获 `AppError`。整次反查失败后，`workspace_resource_page.dart` 的 `result` 将其映射到存储错误。

请把已复现的格式异常限制在相应页面。能正确容错解析时保留有效声明。无法解析时，反查应继续检查后续页面，保留已有命中，标明结果不完整及未检查的相对路径。即使只有这一个页面也不能报告确定无引用。直接查看时应准确说明页面无法解析。保留真正的存储失败提示，不要捕获并吞掉所有异常，不改原文或授权。

## 复验记录

- 离线锁文件、格式和差异检查通过。8 个改动文件静态分析无错误或警告，仅 3 条 Flutter 弃用提示。
- Windows 主机原 13 个文件和原版独立脚本合跑 120 通过，2 项按平台条件跳过，涉及文件符号链接权限与 POSIX 权限位。单独再跑原脚本 14/14 通过，计数不重复。目录菜单测试等前一批释放动态库后单独通过。
- Windows Debug 保持 `lib/main.dart` 调试连接，Dart 脚本核对了预加载与普通脚本两页反查、目录显示开关、2,097,153 字节页面、独占文件和[真实显示名与权限提示](win-ref2-single.png)。单文件通过测试脚本注册隔离文档，主机另用模拟的 `content://` 提供方。未验 Android 真机、模拟器、构建及读屏。未运行样例脚本或访问样例外部地址。
- [新增脚本](reference_resilience_test.dart)的 5 项中，两项容量验证通过，涉及同一问题的三个用例未通过。两种尺寸都读到了 JS 末尾的多字节文字，以及 HTML 末尾的脚本声明。

| 每个样例文件大小 | 读取 JS | HTML 依赖 | 单页面反查 | 测试进程累计峰值驻留内存 |
| --- | ---: | ---: | ---: | ---: |
| 8 MiB | 26 ms | 129 ms | 128 ms | 502 MiB |
| 24 MiB | 51 ms | 384 ms | 352 ms | 997 MiB |

这些数值来自单轮 Windows 主机 Flutter 测试，使用注释填充。进程峰值包含测试框架、造数与前面用例，不能用作单次解析净增内存或手机容量结论。分块解码后仍拼接全文，解析时仍需单页 DOM。后续运行环境验收要留意大页面的内存表现。本轮不要求另加上限。

## 在实现分支复跑

核对 `github` 指向 `star-find-cloud/StarMD` 后，从仓库根目录使用 Bash 读取两份独立脚本。不要合入设计分支。

```sh
git fetch github refs/heads/codex/md-inline-html-design:refs/remotes/github/codex/md-inline-html-design
mkdir -p app/build/ref-acceptance
for name in workspace_references_audit_test reference_resilience_test
do
  git show "github/codex/md-inline-html-design:prototype/acceptance/$name.dart" > "app/build/ref-acceptance/$name.dart"
done
cd app
flutter test --no-pub --reporter expanded build/ref-acceptance/{workspace_references_audit,reference_resilience}_test.dart
flutter test --no-pub --concurrency=3 --reporter expanded test/{workspace_references,workspace_resource_ui,workspace_browser,workspace_browser_ui,workspace_isolation,file_management,windows_document_workspace,linked_documents,document_workspace_layout,editor_html_preview,partial_workspace,nav_protection,opencode_workspace_file_tools}_test.dart
flutter test --no-pub --reporter expanded test/file_management_ui_test.dart --plain-name 'browse, create and move documents in the workspace directory tree'
```
