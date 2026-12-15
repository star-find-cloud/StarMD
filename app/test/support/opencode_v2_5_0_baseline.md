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

## 八类上游样本与 StarMD 当前行为

表中的定位均指 StarMD 基线实现及相关现有测试。未列入上方主机执行命令的测试，只作为可复跑证据入口，不能当作本次已通过。

| 上游样本 | StarMD 当前行为或测试 | 不等价／待补验证 |
| --- | --- | --- |
| 普通对话 | `app/test/chat_session_test.dart:273–309` 将历史用户与答复带给后续请求并过滤失效范围；`chat_history_transport_test.dart:24–135` 验证真实请求和冷启历史。 | 对应的是完成轮次后的历史，不是先登记两条待发消息、再按原生注册表定义发出一次请求。 |
| 完整本地调用 | `ai_request_service_test.dart:489–538` 同批读取与编辑各有结果，`agent_run_test.dart:88–129` 覆盖同调用 ID 进入后续请求；`app/lib/ai/agent_run.dart:190,257–308` 等待整段流后逐项执行。 | 不会按上游顺序在收到 Called 后立即启动本地任务；未验证五个调用在流内并发、等待全部结算才发下一次请求。 |
| 提供方执行调用 | `model_http_transport_test.dart:310` 是 Responses 的本地 `function_call` 关联，`app/lib/ai/model_http_transport.dart:501–529` 续包保留 function_call、message、reasoning。 | 没有持久化及重放 `providerExecuted`、在同一 assistant 消息保留 hosted call/result 且不本地重做的对应证据。本地 function_call 不能充当该样本。 |
| 残缺参数 | `stream_file_recovery_test.dart:95–124,159–189` 先在第一请求写文件，后一请求收到半截 JSON 后断流，保留文本，残缺动作未执行；`stream_recovery_transport_test.dart:136–145,212–239` 提供传输层反例。 | 未验证同一请求内同时保留完整 reasoning、首个已结算结果并丢弃下一条残缺调用，再从持久记录组下一轮请求。 |
| 取消 | `agent_run_test.dart:1043–1063` 停止后不执行后续工具；`chat_session_test.dart:312–343` 过滤迟到文本；`stream_file_recovery_test.dart:127–189` 保留取消前已落盘结果。 | 未持久化上游 Started → Called → ToolFailed → StepFailed 的序列；尚无用户停止与进程关停分支的真实重放及后续请求携带工具结算。 |
| 重复截断 | `stream_recovery_transport_test.dart:109–133,212–239` 有单次截断、错误与用量用例；`agent_run.dart:190–200` 当前结束该次执行并上抛错误。 | 不具备三次连续 length、hosted／未完成工具两种续写提示、同一轮重放不清零和新输入后重置的验证。 |
| 已结算后 EOF | `stream_file_recovery_test.dart:159–189` 首请求已完成写入、次请求 EOF；总请求数仍是两次，避免因自动或手动重试重复副作用。 | 这和上游“同请求调用已结算后 EOF，等待退避后继续发请求，已结算的调用不重复”不是同一路径。格式错误修复用例不是自动续跑证据。 |
| 改名撤回与清除 | `b_context_session_test.dart:359–371` 覆盖尾轮撤回与问题回填；`app/lib/ai/chat_session.dart:1329–1337` 只移除尾轮并恢复草稿。私有备份样本只验证文件层能力。 | 没有按父轮持久记录两路径、按上游 stage/clear 恢复单次及连续轮次，也不能用手动备份当作撤回。 |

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

## 原生 Git 与当前聊天调用的差异

下表是 StarMD 现有原生入口，不是新 Agent 的工具注册结果。Git CLI 在云端用例里只造临时仓库、运行隔离 HTTP 服务或作独立比对，不是生产依赖。

| 能力 | 现有原生代码与主机用例 | 聊天入口及缺口 |
| --- | --- | --- |
| 状态、Diff | `app/lib/git/repository_service.dart:82–116,280–323,378–385,428–450` 从 HEAD 对 Index、Index 对工作树分别建立差异，包括未跟踪、删除、非 Markdown；`app/test/git_file_status_test.dart:102,140,243`。 | `app/lib/ai/ai_request_service.dart:333–338` 仅在 `includeGit` 打开且存在整文件附件时取 Git 上下文；`ai_tools.dart:522–540` 只返回该上下文的状态或分页 Diff，不等同面向授权仓库调用原生工具。 |
| 暂存、取消暂存、提交 | `repository_service.dart:200–279` 操作原生 Index，按 HEAD 复原暂存条目，提交直接用 Index 的 tree，支持无父初次提交。`git_file_status_test.dart:37,61` 验证 A/B 分侧和删除路径。 | `app/lib/ai/ai_tools.dart:541–569` 暂存与提交只排入 `AiGitProposal`，没有取消暂存；`app/lib/ui/ai_actions.dart:186–268` 经聊天审阅再调用原生命令；`app/lib/ui/chat_page.dart:958–1016,1704–1718` 有专用开关、标记、审阅入口。以后接通同一 Agent 注册与授权机制，现阶段仍未退出旧流程。 |
| 本地／远端跟踪分支、贮藏恢复 | `app/lib/git/repository_branches.dart:22–63,87–150,183–298` 读 refs、创建/切换分支及复用跟踪关系；`branch_stash.dart:14–104` 保存暂存、未暂存及未跟踪内容，恢复 Index，碰撞或冲突保留 stash OID。`app/test/remote_repository_test.dart:233,271,312,424,456`。 | 现有聊天注册只包括 `git_status/git_diff/git_stage/git_commit`（`ai_tools.dart:64,335–345`），不能走普通聊天工具切分支或恢复。原生切换的既有贮藏边界不应移作聊天撤回实现。 |
| Pull、分歧、冲突 | `app/lib/git/remote_repository_service.dart:85–106,225–368` fetch 跟踪上游、比较 ahead/behind、快进及中断 journal，分歧不自动合并；`remote_repository_test.dart:312,493,667,695`。`app/lib/merge/merge_repository.dart:130–155,476–499,677–776` 另处理 Index 冲突 stage 和双亲提交；`app/test/merge_repository_test.dart` 有样本但未计入云端 36 项。 | 聊天没有 pull、合并或分支原生调用。保留独立 Git 页；无关讨论及文件撤回不能依赖 Git 状态同步。 |

**监督会话复验（提交 `2a33796b87ec980da55145fddc6a0b18925679b8`）**：独立 Windows 主机 Git／断流／传输 37 项、备份 33 项、补充探针 4 项、Windows Debug 40 项通过；这些不是 Dot Linux 的 36 项，也不是第一节点接受。无 Git CLI 探针在明确测试仓库换行规则后，通过原生状态、Diff、暂存、提交、切分支及恢复；未固定换行规则的一次运行观察到 LF 随自动转换成为 CRLF。无 CLI 证据只适用于这组探针，不扩大到两份依赖 Git CLI 夹具的整套 Git 测试，不计为移动端或新 Agent 验收。

## 子会话与父轮的归属

- **当前 StarMD**：`app/lib/ai/ai_tools.dart` 没有子 Agent 注册或派发。`chat_session.dart:107–118,175` 的提交标识来自内存对象，`chat_history_codec.dart:143–174` 持久化的是可见文本、工具计数、文件是否改变及旧审批记录，不含父轮、工具调用和子会话之间的关系。目录派生聊天是 UI 会话切换（`app/lib/main.dart:398`、`app/test/support/folder_mention_flow.dart:229`），既不执行子 Agent，也不能作为撤回凭据。
- **固定上游**：`packages/core/src/tool/plugin/subagent.ts:111–125,142–193` 校验复用会话的 `parentID`，创建子会话并用同一子会话 ID 标记工具进度和结算；`packages/core/src/session.ts:310–341`、`session/projector.ts:985–999` 持久化父会话 ID。`session/runner/publish-stream-event.ts:385–400,585–615`、`session/message-updater.ts:363–400` 按父会话、assistant 消息、工具调用 ID 归属，并在工具结算元数据中保留子会话 ID；仅有直播进度不能作为重启后的证据。`session/subagent-job.ts:17–43` 用子会话 ID 关联 Job 与恢复，显式取消才中断子运行，关停不释放其 claim。
- **上游测试锚点（读源、未执行）**：`packages/core/test/tool-subagent.test.ts:426–469` 核对同一个子 ID 出现在创建、父关系、进度和结算；`488–539` 两个不同调用 ID 复用同一子会话；`686–727` 拒绝其他会话的 ID；`984–1047` 区分显式取消与关停。`session-runner-tool-events.test.ts:273–287` 核对失败终态仍保留已创建子 ID，`session-execution.test.ts:1841–1918` 核对重启恢复和向父会话去重通知。
- **仍需移植与验证**：同一子会话可以由不同父轮复用；仅凭 `child.parent_id`、最后一条消息、后台完成提示或目录派生关系，不能确定某次子写入归属。文件恢复需要把每次派发或续用的子写入关联至实际父轮的具体调用，并在重启、停止和子任务恢复后验证；本节点没有实现该链路或父轮文件撤回。

## 文件恢复：可复跑的正向与边界样本

```sh
flutter test --no-pub --reporter expanded test/file_recovery_baseline_test.dart
```

从 `app/` 运行。临时目录的任何祖先都不能含 `.git`；测试只在自己的隔离工作树内创建 Git 数据，私有备份是真实工作树的同级目录。保留生产 `_privateFolder` 检查，不能删环境标记、跳过应失败的路径或使用测试替身宣称文件恢复通过。

- **普通目录**：先保留未完成编辑的精确字节，再连续覆盖 A、B、C、D；重开备份目录后，前置版本只剩 B 与 C，独立保留的未完成编辑仍可按 BOM、混合换行和尾随空格精确恢复。现有轮换不能保证连续撤回找回每个 AI 轮次的修改前状态。
- **同路径替换**：先把原始对象留在另一条路径，再写入字节相同的新对象。样本以文件系统身份比较确认它不是同一文件，并记录当前按字节条件仍会接受保存。不同字节的后续编辑仍受保护。不能据此用摘要代替可持久化的身份凭据。
- **隔离 Git 仓库**：用原生接口初始化、暂存和提交；保持另一文件的 Index 与工作树各有不同内容。覆盖「目的地原本不存在」和「目的地原本有内容」两种移动。现有重命名不覆盖目的地；通过现有恢复接口分别恢复来源和目的地，原本不存在的路径没有备份条目，需独立移除。恢复来源不自动处理目的地，经复核的手动恢复不是 AI 写前步骤。核对 HEAD、分支、Index 标识、暂存 Diff、工作树 Diff 与无关文件状态均不变。
- **本次云端实测**：静态分析和格式检查通过；用 `--name 'equal bytes do not prove file identity|private backup rejects an enclosing Git marker'` 选跑同字节替换和祖先标记拒绝，2 项通过。需要实际写入私有备份的其余 3 项未在云端运行，等待无祖先标记的独立主机复验；不计为通过。
- **边界不等于修复**：监督会话另复现写入生效后被外部程序改写，现有流程仍可能呈现不同的编辑器与磁盘内容。这是待修复的写后核对边界，不把读回单个文件当成多路径原子提交，也不把当前样本标成按轮回滚已通过。

## 交付边界

源文件、可复跑夹具、现有本机结果与差异可以独立交付。备份正向路径未取得此云端通过结果，原上游测试尚未运行；这两项随同交付列作复验。未验证 Android provider 实际授权、可写性与身份、移动搜索后端，也未执行安卓构建、模拟器、真机或 Windows 验收。后续节点仍须验证文件级写后状态、部分成功及同轮重复写、移动两路径、每轮记录与手动版本共存、父子会话归属，以及正式入口的撤回联动。主机样本不代替监督会话独立复验或三方会审。
