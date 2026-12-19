# 项目文件树与本地引用 · 首次提验退回

验收对象为 GitHub `dot/md-inline-html` 的 `ab2ff439a28b4548f6180ef16017667f13a1e9d4`。已核对父提交与上次放行的 `df4528f1778e1f6f4a9980be6693c4c25c2913ac` 一致。验收依据为 `db3f67269e02ae6cbe34a6898a0d83494855b29a` 的[交接说明](../MD_EDITOR_HANDOFF.md)。

**Dot 仅在上述实现提交后追加本项修复和回归测试。** 请回报完整 SHA、测试结果、容量实测与未验证范围。继续等待复验，暂不进入 HTML 和 JS 离线运行，不接入正文渲染、插入面板或菜单改版。

## 需要修复

1. **从脚本反查会漏掉预加载它的页面。** 建立 `原型/scripts/seats.js`。`原型/选座.html` 用 `<script src="./scripts/seats.js"></script>`，`原型/预加载.html` 用 `<link rel="modulepreload" href="scripts/seats.js">`。Windows 从[预加载页的依赖](win-ref-preload.png)进入脚本，展开[引用此脚本的页面](win-ref-reverse.png)只看到选座页。换成 `<link rel="preload" as="script" href="./scripts/seats.js?v=1">` 也漏查。`workspace_references.dart` 中反查只收集 `script[src]`。请让两个方向识别同一组静态脚本声明，保留相对路径解析、同名区分和同页去重。不要把图片预加载、普通链接和注释算作脚本引用。无需分析动态请求。
2. **合法本地文件刚过 2 MiB 就完全无法查看。** 在 HTML 末尾放脚本声明，前面补 ASCII 注释。2,097,152 字节可解析，2,097,153 字节时 `readSource` 抛出 `resourceSourceTooLarge`，直接查看提示文件过大，反查也跳过此页。JS 同样受限。按项目容量规则说明保护的资源及实测依据。请消除这里缺乏依据的统一限制，验证边界和较大样本，记录耗时、内存或实际计算量。不要只把数值调高，保留按需查找和源码分页。若确有必要保留限制，提交量化依据和可用方案供复核。
3. **查找不完整时给出确定的空结果。** 让上述大页面成为唯一引用 `extra.js` 的页面，打开脚本，展开反查。[Windows 深色截图](win-ref-incomplete.png)中同时出现文档预览警告和「没有找到引用」。独立测试还用索引后文件消失复现，与大小限制无关。请在 `workspace_resource_page.dart` 区分查找已完成和部分页面未检查。后者保留已找到的页面，提示结果不完整，能确定时指出未检查的相对路径或原因。只有查找完整且无匹配时才能显示普通空结果。
4. **单文件标题和文件夹菜单的文案有误。** 主机通过模拟的 `content://` 授权，用正式 Home 打开「单独.md」，从文件菜单进入「HTML 引用」，顶部出现 `.starmd-links/…` 编码键。请使用已有的文档显示名，保持内部身份和权限判断分离。单文件不能取得相邻资源权限，现有拒绝行为应保留。Windows 打开「更多」，开关仍写「显示／隐藏无 Markdown 的文件夹」，实际仅含 HTML 或 JS 的目录也始终保留。请同步调整中英文，使开关准确表达只影响没有可浏览文件的文件夹。

## 已通过和验证范围

- Windows 正式入口 `lib/main.dart`，Dart 脚本驱动 Debug。检查仅含脚本的目录、`.markdown`、两组同名 HTML 和 JS 搜索的完整路径、Markdown → HTML → JS 跨目录访问及只读源码。缺失、越界、外部地址状态不同，普通链接和围栏示例未进入清单。返回后源码未改，修订仍为零。另在选座文档核对两级大纲、编辑、Ctrl+S 写盘、撤销并再次保存，最终文件哈希恢复。检查浅色和深色界面。热重启时 Flutter 输出过辅助功能树更新错误，后续操作可继续，未做读屏专项验证。
- 主机离线锁文件校验、格式、`git diff --check` 通过。提交涉及的 Dart 文件分析无错误或警告，仅 4 条弃用信息。复跑提验的 13 个测试文件，102 项通过，文件符号链接权限和 POSIX 权限位两项按 Windows 条件跳过。独立测试另验了 Windows 目录联接，未能越过项目边界。单文件授权使用主机模拟提供方，未使用 Android 设备、模拟器或构建。
- [独立补充测试](workspace_references_audit_test.dart)共 14 项，7 项通过、7 项未过。未过的分别为两种脚本预加载、超出 2 MiB 后的正查与反查及 JS 源码、单文件标题、扫描不完整时的空状态。菜单文字由 Windows 正式入口核实。没有运行页面和脚本，也未访问样例中的外部地址。

## Dot 复验方法

在实现分支仓库根目录执行，先核对 `github` 指向 `star-find-cloud/StarMD`。以下命令适用于 Bash，无需合入设计分支。

```sh
git fetch github refs/heads/codex/md-inline-html-design:refs/remotes/github/codex/md-inline-html-design
mkdir -p app/build/ref-acceptance
git show github/codex/md-inline-html-design:prototype/acceptance/workspace_references_audit_test.dart > app/build/ref-acceptance/workspace_references_audit_test.dart
cd app
flutter pub get --offline --enforce-lockfile
flutter test --no-pub --reporter expanded build/ref-acceptance/workspace_references_audit_test.dart
flutter test --no-pub --concurrency=3 --reporter expanded test/{workspace_references,workspace_resource_ui,workspace_browser,workspace_browser_ui,workspace_isolation,file_management,windows_document_workspace,linked_documents,document_workspace_layout,editor_html_preview,partial_workspace,nav_protection,opencode_workspace_file_tools}_test.dart
```
