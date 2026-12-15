# OpenCode v2.5.0 行为样本与移动依赖

StarMD 基线 `38fb3f493d990d52456419c13cbaa55ac52c4e7f`。对照 anomalyco/opencode `v2.5.0`，提交 `e6b216fd824d02493c7696e0dd012ddead3e6135`。本页记录实施前的现有行为、固定上游样本与平台缺口。不接管生产聊天；无三方会审或平台验收结论。

## 已执行的 Linux 主机样本

在 `app/` 使用已配置的 Flutter 3.50.1 / Dart 3.14 工具链和现有依赖：

```sh
flutter test --no-pub --reporter expanded \
  test/git_file_status_test.dart test/remote_repository_test.dart \
  test/stream_file_recovery_test.dart test/stream_recovery_transport_test.dart
```

**36 通过，1 跳过。** SSH 用例缺少测试用 Paramiko（`remote_repository_test.dart` 的 skip 条件）；无真实远端操作。另对三份改动的测试做过格式和静态分析检查。复用既有样本：

- `git_file_status_test.dart`：原生暂存 A，工作树改为 B，再原生提交。HEAD 和 Index 保存 A，工作树仍是 B，只有未暂存差异。Git CLI 只作隔离夹具和独立断言，不进入生产路径。
- `remote_repository_test.dart`：隔离的双客户端对照分歧拒绝、确认状态与更新。原 POSIX 夹具写出的 pre-receive hook 不可执行，未进入分歧断言；仅给 POSIX 测试 hook 增加执行权限后重跑通过。
- `stream_file_recovery_test.dart`：第一批完整调用实际创建 `maps/north.md`；第二批输出 `North` 后断流或取消。即便第二批 JSON 完整但缺流结束，也不再写；新增变体在断流时携带尚未闭合的 `{"path":"maps/south` 及用量报文，断言只创建第一份、无额外请求重放、保留文本和后续输入。另覆盖取消与刷新、取消与写前交错。它锁定的是 **StarMD 旧实现**，不是对上游流中调度或按轮撤回的验收。
- `stream_recovery_transport_test.dart`：复用 Chat Completions 与 Responses 的无结束 EOF、Content-Length 缺口、残缺 JSON 与完成但非法 JSON、截断后未见正文后缀、完成包裹中的不完整调用样本；不引入模拟执行核心。

备份基线在新增残缺参数变体前另跑过以下命令：**16 通过，17 失败，1 跳过；备份可用性未验证。**

```sh
flutter test --no-pub --reporter expanded test/document_backups_test.dart \
  test/stream_file_recovery_test.dart test/stream_recovery_transport_test.dart
```

失败集中在 `app/lib/files/document_backups.dart:361–375` 的 `_privateFolder`：从备份目录逐级检查祖先发现 `.git` 即返回 `invalidPath`。当次测试云端 `/tmp/.git` 和 `/workspace/.git` 存在，但两处 `git rev-parse --git-dir` 均不认为是仓库。`app/test/support/isolated_workspace.dart:14–20` 在 `Directory.systemTemp` 下建隔离夹具；移动到仍有该祖先标记的目录不能解除失败。复验时用祖先无 `.git` 的普通临时位置（Linux 通过 `TMPDIR` 指定，Windows 检查 `TEMP` 的实际位置），保持原隔离检查，不能移除环境标记或忽略失败。既有备份测试可验证编辑备份保留、失败写入、迁移与隔离，不覆盖将来按轮状态和手动备份轮换的组合。

## 固定上游行为样本（读源码，未运行）

上游根目录声明 Bun 1.4.4；当前云端无 Bun、上游依赖未装。以下从原始包运行，不从仓库根跑、不安装或替换现有 SDK。在已具备依赖的隔离环境中：

```sh
git rev-parse HEAD # e6b216fd824d02493c7696e0dd012ddead3e6135
cd packages/core
bun run test test/session-runner.test.ts test/session-runner-tool-events.test.ts \
  test/session-step.test.ts test/session-revert.test.ts \
  test/tool-search.test.ts test/tool-search-target-environment.test.ts \
  test/ripgrep.test.ts
```

以下路径均相对上游 `packages/core/`：

| 场景与测试锚点 | 输入与应观察的行为 |
| --- | --- |
| 普通对话，`test/session-runner.test.ts:1550` | 先登记 First，再继续 Second；模型只收到一次请求，两条 user 内容按顺序，工具定义来自注册表。 |
| 完整本地调用，`test/session-runner.test.ts:5054`；`src/session/runner/step.ts:147–180` | 模型发送 5 个完整 echo 调用后暂不结束。每个 Called 事件发布后立即执行；5 个同时运行。即使模型已结束也等待工具结算，续发第二次请求才发生。 |
| 提供方调用，`test/session-runner.test.ts:5004`、`test/session-runner-tool-events.test.ts:155` | `hosted-search` 带 `providerExecuted` 的 call 与 result 不在本地重做；持久化后重放仍在 assistant 内容内保留同 ID 的 call/result 和该提供方状态，不生成单独的 tool 角色。 |
| 残缺输入，`test/session-runner.test.ts:6488` | 完整 reasoning、第一条完整调用、第二条仅开始并发来半段 JSON，然后中断。下一次请求保留闭合内容、第一条工具结果或中断结算，不含第二条未成形的调用。 |
| 取消，`test/session-runner.test.ts:6353,6398`；`src/session/runner/step.ts:119–129,183–200` | 用户取消阻塞中的本地工具，持久事件顺序是 Started → Called → Tool Failed → Step Failed；重放仍可见，下次请求带已结算的工具结果。不带工具的阻塞流只记录 Step 中断；用户停止与关闭环境的处理不同。 |
| 重复输出截断，`test/session-runner.test.ts:7285`；`src/session/runner/llm.ts:428–458` | hosted 已结算与未完成的本地工具分别连发三次 length；均不执行本地工具；第三次报 output-limit。hosted 分支留下两条续写提示，未完成分支没有。重放不重置连续计数；有新用户输入才重开本样本的计数。 |
| 已结算后断流，`test/session-runner.test.ts:7524` | 完整 `call-before-close` 执行并结算，流报 incomplete-stream。测试时钟推进 2400 ms 后再请求，该调用只执行一次，下一次请求从同一 call/result 继续。与当前 StarMD 的不自动重试样本不是同一语义。 |
| 改名撤回与清除暂存撤回，`test/session-revert.test.ts:55`；`src/session/revert.ts:22–114` | 原文件改名后再改不相关文件。stage 恢复旧路径及原字节、删除新路径；clear 恢复改名后的新路径并清除 staged 状态。两次都保留不相关的新编辑。上游使用 Git snapshot（`src/snapshot.ts:145–159,212–228`）；只移植事件与可观察行为，用 StarMD 的按路径私有文件备份适配，不移植 Git 快照实现、不改索引或提交。 |

## Android 授权与搜索

- **普通路径**：`app/android/app/src/main/kotlin/dev/starmd/app/MainActivity.kt:141` 的 workspace 根位于 `filesDir`；可走普通文件 I/O 和现有 libgit2 适配。`WorkspaceDirectoryProvider.kt:22–69,108–109` 是把应用私有目录只读提供给系统文件管理器，其设备号和 inode 核对的是私有目录，不能拿来证明外部文档身份。
- **单文档 URI**：`MainActivity.kt:158–175,197–205` 使用 `ACTION_OPEN_DOCUMENT`，持久保留实际授予的单文档读取、可选写入权限，只关联 Markdown 文件。`LinkedDocumentAccess.kt:15–76` 逐次检查同一 URI 授权；可流式读取但桥返回完整字节，现有限额 16 MiB；写现有文档要求可 seek 的 `rw` 描述符，先比对旧字节，再写入、截断和刷新，异常尝试还原。`app/lib/files/linked_documents.dart:109–176` 已有写前捕获，但成功回调后直接更新 Dart 基线，未重读验证。按轮恢复需在成功和出错后核对可读的实际内容；同 URI 或同摘要不能证明未被同内容对象替换。无当前外部树授予、枚举、新建、删除、改名或通用文档代际标识。单文档全文搜索可以只交给匹配器已授权的字节；该授权不能推出兄弟路径或项目 Git 访问。不把 URI 交给 Dart `File`、libgit2 或 POSIX 搜索。
- **无等价现成移动搜索后端**：StarMD 的 `app/lib/files/document_store.dart:228–292,560–634` 可复用路径边界，但文件树枚举仅含 Markdown、排序后返回；`app/pubspec.lock` 的间接 `glob` 包也不是 ripgrep 内容搜索。OpenCode `src/ripgrep.ts:143–208,211–240,268–324` 原样启动 rg 子进程，`src/ripgrep/release.ts:3–45` 的 16.0.0 发布表不含 Android（`binary.ts:87–100` 优先使用已有系统 rg）。现有 Linux rg 15.2.0 只作主机样本，不是移动后端；云端未发现 Rust 工具链。
- **保留搜索行为**：工具鉴权先于枚举，`glob` 默认排隐藏项且必须在截断前做，`grep` 含隐藏项，两者均排 `.git`，保留 ignore/include 规则；无匹配、非法表达式、搜索不可用不同。保留流顺序，不另行字典序或 mtime 排序。默认 100 项/行、探测多一项、30 秒（`src/tool/search.ts:8–34`、`src/filesystem.ts:68–85`）。匹配提供行号、绝对及行内字节偏移；预览围绕首匹配，最多 2000 个 UTF-16 代码单元、100 个子匹配，模型输出默认 50 KiB（`src/ripgrep.ts:21–70`、`src/tool/plugin/grep.ts:45–74`）。没有 Shell 时不能按 Full Code Mode 隐藏必要搜索工具（`src/tool/model-policy.ts:3,17–18`）。上游显式 in-location 外链样本（`test/tool-search.test.ts:376`）不覆盖 StarMD 现有的授权、禁止符号链接与保留目录边界。
- **建议适配**：保留 Dart 工具、权限、取消和结果格式；只替换底层搜索执行，优先核验进程内 ripgrep 同源 `ignore`/`globset`、`grep-regex` 和 `grep-searcher`。不使用通用 Shell 或隐藏 CLI，不把 Dart RegExp 或普通 Markdown 筛选默认为等价后端。若某平台或目标没有等价执行能力，明确报告失败而非空结果。不需要重新决定搜索与授权的产品取舍。

Linux 只读探针（从 `app/lib/files` 运行；引号、文件名及匹配数据固定）：

```sh
rg --version
rg --no-config --files '--glob=**/{document_store,linked_documents}.dart' \
  '--glob=!**/.*' '--glob=!**/.git/**' .
printf '中📝\n文needleX needle\n' | rg --no-config --json --hidden \
  --no-messages '--glob=!**/.git/**' -- needle -
printf 'needle caf\351\n' | rg --no-config --json --hidden \
  --no-messages '--glob=!**/.git/**' -- needle -
rg --no-config --json --hidden --no-messages '--glob=*.ts' \
  '--glob=!**/.git/**' -- 'class LinkedDocument ' linked_documents.dart
```

实际观察：brace glob 两份文件；Unicode 示例第 2 行，绝对偏移 8、行内子匹配 `[3,9)` 和 `[11,17)`；非 UTF-8 示例输出 `lines.bytes`；显式指定文件的 grep 即便不匹配 include 仍命中，同参数对目录搜索不命中。另验证无匹配退出 1、非法 glob `[z-a]` 与默认引擎不支持的 `(?=x)` 均退出 2。仅证实样本和差异，不证实新适配。

## 交付边界

源文件、可复跑夹具、现有本机结果与差异可以独立交付。备份正向路径未取得此云端通过结果，原上游测试尚未运行；这两项随同交付列作复验。未验证 Android provider 实际授权、可写性与身份、移动搜索后端，也未执行安卓构建、模拟器、真机或 Windows 验收。后续节点仍须验证文件级写后状态、部分成功及同轮重复写、移动两路径、每轮记录与手动版本共存、父子会话归属，以及正式入口的撤回联动。主机样本不代替监督会话独立复验或三方会审。
