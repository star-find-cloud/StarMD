# StarMD 开发交接

2026-12-03 · 工作区 `E:\starMD` · 分支 `master` · 最近功能提交 `7c10e0d`

目前可以在 OPPO 上选择已有 Markdown、直接编辑、保存回原件，并在重启后重新打开。Windows 原生文件选择器已完成实际点选，见文末 W36 验收记录。桌面自动化已覆盖选择器返回路径之后的编辑和 Git 流程。

## 从哪里继续

[HTML 代码块交互预览](HTML_PREVIEW_HANDOFF.md)已在 Windows Debug 验证未保存正文、双块切换、CSS Grid、JavaScript 点击与原件字节。有条件采用独立预览窗口。正式插件构建和桌面撤销待验，详见交接中的 W37 执行记录。

正式 Flutter 工程在 `app/`。从[实施任务清单](docs/IMPLEMENTATION_TASKS.md)进入，按[开发进度](docs/IMPLEMENTATION_STATUS.md)查每项在哪个平台验过。手机界面对照 [HTML 原型](docs/ui/starmd-mobile.html)，保留黑白浅色主题、系统字体、小熊猫图标和 MD、Git、AI、我的四项导航。代码修改前按 [AGENTS.md](AGENTS.md) 读取对应规则。

| 模块 | 已实现的主要行为 | 代码入口 |
| --- | --- | --- |
| 文档 | 首页区分项目与本地目录。单文件导入后直接进入 Markdown 编辑器，支持原件保存、磁盘版本对比和草稿恢复。 | [首页与编辑器入口](app/lib/ui/home_views.dart)、[保存与恢复](app/lib/ui/recovery_views.dart) |
| Git | 普通目录只显示 Init，远端地址在初始化流程内设置。已有仓库提供暂存、提交、同步、合并和分支选择。分支菜单区分项目、本地分支与远程分支。带改动切换时先贮藏，再在目标分支重放；遇到冲突保留贮藏。右上角有离线教程。 | [工作区与 Git 操作](app/lib/ui/remote_views.dart)、[分支菜单](app/lib/ui/branch_picker.dart)、[三方合并](app/lib/merge/) |
| AI | 回复使用 SSE 流式传输并渲染 Markdown。可查看调用层系统提示词、选择文档或文件夹、切换厂商、模型和推理等级。厂商未声明的档位支持自定义。模型 ID 与指纹验证结果只在模型管理页显示。 | [聊天界面](app/lib/ui/chat_page.dart)、[工具调用](app/lib/ai/ai_tools.dart)、[模型管理](app/lib/ui/models_page.dart) |

AI 侧栏可切回同一工作区的进程内会话。新会话从空上下文开始；继续会话时，最多带入八轮已完成且仍符合模型配置及附件授权范围的历史。文档关联与聊天记录各自管理，退出应用后可从已关联文档重开原件。[会话实现](app/lib/ai/chat_session.dart) · [会话决策](docs/adr/0014-ai-conversation-scope.md)

## 最近改动：单文件导入

| 用户选择 | 再次打开与保存 | Git 范围 |
| --- | --- | --- |
| Windows 当前工作树中的文件 | 使用真实相对路径打开，保存到同一文件。 | 可以直接暂存和提交。 |
| Windows 工作树外的文件 | 按工作区记住绝对路径，从「已关联文档」打开。 | 当前仓库只管理其工作树内文件。 |
| Android 系统选择器中的文件 | 保存提供方的文档 URI 和持久授权。再次打开时从提供方读取，保存时写回该 URI。 | 单文件授权仅涵盖所选文档。 |

关联索引仅保存文件名和位置。两个目录中的同名文件可分别关联。保存前会与打开时的字节比对；若原件已被其他程序修改，编辑器会保留草稿并提供版本对比。Windows 使用同目录临时文件替换，Android 原地写回依赖提供方支持可定位、可写的文件描述符。**旧版副本缺少来源记录，用户需重新选择原件建立关联。** [关联与索引](app/lib/files/linked_documents.dart) · [Android 读写](app/android/app/src/main/kotlin/dev/starmd/app/LinkedDocumentAccess.kt) · [ADR-0019](docs/adr/0019-linked-markdown-documents.md)

## 验收证据

| 环境 | 已核对的结果 |
| --- | --- |
| Windows 主机 | 全量 300 通过、1 跳过。首次并发运行有一项 Init 界面断言失败，定向复跑 7/7 通过，降低并发后全量通过。10 个 Dart 文件格式检查通过，静态分析 0 error、0 warning、44 info。[全量日志](app/build/android-ui-acceptance/A02/host-rerun.log) · [定向日志](app/build/android-ui-acceptance/A02/focused.log) |
| Windows Debug | 通过实际编辑、暂存和本地提交界面跑通工作树内文件。测试向选择器接口注入真实文件路径。[集成日志](app/build/windows-debug-acceptance/W35/windows_git_ui_test.log) |
| OPPO PGFM10 | A02 在系统选择器中打开下载目录的测试原件，输入并保存后直接读回原件，确认工作树没有同名副本。关闭进程并从外部修改原件，冷启动后读到新正文。样本保留在手机的 `Download/StarMD-link-A02-1203.md`。此前 A01 已验证导航、Git 教程、Init 和本地提交。[A02 真机日志](app/build/android-ui-acceptance/A02/device.log) · [冷启动截图](app/build/android-ui-acceptance/A02/reopened-original.png) · [A01 Git 验收](app/build/android-ui-acceptance/A01/oppo-ui.log) |
| 模拟器与远端 | A02 未启动模拟器，未调用真实 LLM 或远端 Git 服务。受控远端测试与真实服务验收分别记录。[远端验收记录](docs/GIT_REMOTE_ACCEPTANCE.md) |

手机已安装 **0.4.1 ARM64 Debug**。交付 APK 与手机安装包的 SHA-256 均为 `0db9ce1c196096573daaaa94c1653a0d80d2ed5b6b0b9c18cac5f2f426b59ce4`。[安装包](app/build/android-ui-acceptance/A02/StarMD-0.4.1-arm64-debug.apk) · [构建时源码清单](app/build/verified/c376c5b46e314ac4a9bba001bc8c58a2/evidence.json)

## 下一步与复测方法

1. **Windows 原生选择器复测步骤（W36 已通过）。** 在当前仓库外新建一个临时 Markdown，从首页「＋ → 本地导入」先取消一次，再选中它。应直接进入编辑器。修改后点保存，用另一编辑器打开同一绝对路径核对正文。退出 StarMD，从外部再次修改，重启并从「已关联文档」打开，应读到新内容。再选一次同一文件，列表应只有一条关联。
2. **Android 第三方云盘待验。** 具备对应提供方、测试账号和设备测试安排后，分别用可写和只读测试文档复测。核对提供方里的原件、冷启动授权及写入失败时的草稿。OPPO 下载目录的结果仅覆盖已测的本地提供方。安全输入法和跟随系统字体已由用户确认解决。
3. **远端与发行按各自条件继续。** 真实远端 Git 或 LLM 验收需要对应测试端点和授权；正式发行还需要下表 D01 的决定。设备或凭据缺失时登记为「待验」，继续独立项。

在 `E:\starMD\app` 使用现有 SDK 运行以下命令。第一条用于交互复测；启动后可保留热重载会话，在另一终端运行其余检查。Windows 迭代使用 Debug；A01/A02 是用户明确要求的 Android 真机验收，模拟器禁用。

```powershell
flutter run -d windows --debug --no-pub
flutter test --no-pub test/linked_documents_test.dart test/git_ui_test.dart
flutter test --no-pub --concurrency=2
flutter analyze --no-pub --no-fatal-infos
```

## 等待开发者的决定

| 事项 | 恢复条件 |
| --- | --- |
| D01 正式发行 | 确认分发渠道、稳定应用 ID、签名保管责任及现有安装的升级或迁移方式，再开始正式签名与发布验收。 |
| D02 聊天正文跨重启留存 | 确认沿用进程内历史，或在本机持久保存。选择持久保存后补做恢复、删除和跨工作区隔离验收。 |
| D03 ChatGPT 账号登录 | 确认沿用 OpenAI API Key，或新增官方账号登录。选择新增后再实施回调、令牌存储与刷新。 |

原文件关联已由用户明确决定。后续决定记入[决策备忘录](docs/DECISION_MEMO.md)，再恢复对应任务。

## 接手现有工作区

交接前，`LICENSE-Apache-2.0.txt` 已暂存。工作树另有 `.rule/merge.md`、`AGENTS.md`、`LICENSE.md`、`app/lib/files/platform_files.dart` 及其测试的修改，原产品计划文件显示删除，根目录 `readme.md` 尚未跟踪。接手时先用 `git status --short --branch` 和 `git diff --cached` 核对，后续每项通过验收后仅提交该项文件。

复现 A02 制品时应以构建清单为准。其中 `platform_files.dart` 的哈希对应构建时工作区里的修改，单独检出 `7c10e0d` 不能保证得到同一制品。此交接文档随源码提交；详细计划、ADR、日志及 APK 分别位于本机忽略的 `docs/` 和 `app/build/`。换机接手时需另行移交这些资料。

## Windows 原生选择器复验（2026-12-03）

- W36.1 取消原生文件选择器后首页关联数仍为零。从首页＋点「本地导入」，Windows UI Automation 显示「打开」对话框、文件名框和取消按钮。按 Esc 返回首页，导入按钮恢复可用，点击前后均无「已关联文档」，本地目录仍为原来的三份文档。

- W36.2 工作树外原件直接打开、修改和保存。选中 %TEMP%/StarMD-W36-1203-native/a/W36.md，直接进入含 W36 original A 的编辑器。输入 7，点击保存后，Vim 只读打开同一绝对路径读到 W36 original A7，本地工作树递归查找 W36.md 为 0 个。见 app/build/windows-debug-acceptance/W36/vim-readback.txt 与 original-save.txt。

- W36.3 冷启动重读、重复选择去重和同名原件区分。退出测试进程 PID 24864 后把 a/W36.md 从外部改为 W36 cold external A，重新执行 flutter run，从已关联文档读到新正文。系统选择器重选 A 后首页只有 A 一条；选择 b/W36.md 后直接显示 W36 independent B，返回可见 A、B 两条独立绝对路径。

- W36.4 工作树内原件编辑、暂存和本地提交。原生目录选择器打开临时仓库 repo，再从＋→本地导入选中 notes/W36-tree.md。编辑器追加 9 并保存，Git 页 Add 后独立 CLI 核对暂存路径及内容。StarMD Commit 后 HEAD 4131847 只含该相对路径，正文 W36 repository original9，状态条目 0。[暂存差异](app/build/windows-debug-acceptance/W36/git-index.txt) · [提交树与正文](app/build/windows-debug-acceptance/W36/git-head.txt)。
