# OpenCode v2.5.0：工具注册与权限（第四节点）

固定上游为 `anomalyco/opencode` 的 `e6b216fd824d02493c7696e0dd012ddead3e6135`；许可见 `app/assets/opencode_session/LICENSE.opencode`。基于第三节点已验收的 `1c266bbf58fbd16be5369fd3bdb2bf31ba376bbf`。本节点把真实注册、授权和取消接入阶段运行器，不将旧聊天入口与新核心双跑。

| 边界 | 固定源码与行为 |
| --- | --- |
| 注册和模型策略 | `core/src/tool.ts:619–642,690–749`、`tool/model-policy.ts:7–38`。每次从同一个快照提供模型定义和实际执行，按模型选择 `patch` 或 `edit`、`write`；按规则隐藏全面禁止的工具，不因一个路径拒绝隐藏其他允许路径。StarMD 不装 Shell、Code Mode、其别名或插件宿主，不沿用依赖 Shell 的 `glob`、`grep` 隐藏规则。 |
| 解码、修复和结果 | `core/src/tool/runtime.ts:49–97,131–205,362–380`、`plugin/internal.ts` 和 `plugin/tool-input-repair.ts:132–325`。仅在定义支持时修复有效 JSON 字符串、嵌套对象、数值、布尔、数组与可选占位；修复后先解码，再用不可变调用参数作权限判定，随后执行同一份已验证输入。不把格式损坏或未完成的流式输入送给执行器。`runner/publish-stream-event.ts:33,519–526,598–616` 把已确认的非对象值投影为 `{value: …}`，解码仍收到原值。验证已声明的结构化输出并保留显示内容和元数据；输出未提供显示内容时转为文本，不在会话中写第二份结果。未知工具、输入错误及纠正意见按正常工具结果回送。 |
| 权限、撤权和私有存储 | `core/src/permission.ts:248–284,325–378,392–450`、`permission/policy.ts:69–195`、`permission/saved.ts`。最后匹配的配置决定 allow/ask/deny；保存的 allow 只解决 ask，不覆盖 deny。一次授权、待确认项和选区授权不落库；仅显式工作区长期授权按 opaque 工作区键保存，事务完成才放行，撤权失败时不谎报成功。版本 1 到 2 只新增权限表，不改原消息、待发输入和运行权。 |
| 仅选区与实际范围 | `core/src/file-access.ts:379–435` 的目标身份原则，叠加 StarMD 的已确认选区约束。可信应用适配器提供规范目标和当前选区版本，用半开 UTF-16 范围核对权限；不接受模型指定的授权，不把选区扩大为整文件、相邻文件或目录。范围失效时拒绝待决旧请求。文件阶段仍须在真实 I/O 前复核对象与范围，本节点不会打开、写入或恢复真实文档。 |
| 拒绝、反馈与停止 | `core/src/session/model-request.ts:620–635`、`to-session-error.ts`、`runner/step.ts:203–245,352–418,449–505`、`core/test/session-permission-decline.test.ts:190–209`。策略拒绝和带反馈拒绝可回给模型；无反馈的人为拒绝作为 user interruption 收尾，取消同批调用，不再发请求。权限等待不为之后的底层调用增加协作停止时间。等模拟工具的真实本机 socket 确认关闭后才释放运行权；不可强制终止任意 Dart Future 的已知限制仍在。 |

## 复跑范围

从 `app/` 使用现有锁定 Flutter/Dart：

```sh
flutter pub get --offline --enforce-lockfile
flutter analyze --no-pub --fatal-infos lib/ai/session test/opencode_session*test.dart \
  test/support/opencode_session_responses_fixture.dart
flutter test --no-pub --reporter expanded test/opencode_session*test.dart \
  test/legacy_chat_archive_test.dart test/chat_history_store_test.dart \
  test/chat_history_codec_test.dart test/model_http_transport_test.dart \
  test/stream_recovery_transport_test.dart test/ag09_selection_and_proposal_recovery_test.dart
```

HTTPS 联验使用本机 TLS、已绑定的工具快照、阶段 runner、可重开的 SQLite 和下一次协议请求。覆盖字符串化根参数修复、越界与撤销、模型工具可见性、反馈、无反馈拒绝及同批真实资源关闭、等待期间停止和持久授权撤回。

初版 `395d5131` 的 192 项交付测试全部通过，但监督方补测确认 6 类阻塞，初版没有通过验收。

### 初版复验后的整改

- **紧贴实际调用复核授权。** 已验证的参数和一次性授权随该调用传递；注册器最后一次等待结束后，在同一个同步分派点重查取消、实际目标权限/选区、适用规则、当前持久授权或服务关闭，不再发起审批。持久授权已撤且当前规则仍为询问时不可沿用；真正的一次性答复可通过当前询问状态，但不能覆盖新拒绝或失效的物理范围。
- **按工具名过滤明确禁用项。** `core/src/tool.ts:634–641,875–894,918–926`。未声明单独权限名时，使用工具有效名判断全部禁用；不因此给原本没有请求授权的工具加询问。空有效名不注册。同一动作从快照到执行若变为全面拒绝，也不能调用。
- **匹配使用目标平台规则。** `core/src/permission/policy.ts` 与 `core/src/util/wildcard.ts`。Windows 文件资源、盘符、UNC、动作和非路径资源遵循对应大小写行为；命名的 Unix 工作区路径保持区分大小写。显式 allow 名单仍只有 `artifact_publish`，不新增发布工具。
- **拒绝归属与关闭分开记录。** `core/src/permission.ts:325–378,392–450`、`runner/step.ts:352–418`。有纠正反馈仍以模型可用错误返回。权限服务关闭和会话授权清理各有自己的原因，不当成用户答复。同批待答请求的归属见下一轮复验。
- **合法整数不在 Dart 边界变型。** `tool/runtime.ts` 的解码在权限和处理器之前运行；符合安全整数范围的完整数值（包括 `7.0`、`1.1e1`）给 Dart 适配器同一个 `int`，不把非整数舍入。保存的协议输入仍为原值。
- **暂停仍活跃的同批工具。** `runner/step.ts:201–233,352–418`、`core/test/session-runner.test.ts:6021–6044`。未声明的结构化输出是适配器缺陷，已完成的调用不重做；正在运行的同批调用确实结束后才释放执行权。普通工具错误不停止其他调用；孤立缺陷保留模型恢复机会。

复验补交 Dot Linux：218 项全部通过（23 项权限、10 项注册器、19 项实际 HTTPS/SQLite 联验及先前回归）。在隔离导出的 `395d5131` 上，新增联验中的 11 项实跑失败、7 项对照通过；同一批次的 19 项联验包括另补的 Windows 策略注入用例，在修正版全部通过。平台策略注入不是 Windows Debug。本轮离线依赖锁、格式、静态分析、Git 空白检查通过。

### 第二轮复验后的三处整改

- **同批待答才批量拒绝。** `core/src/permission.ts:392–424`。先结算被点选的调用，同一会话、同一消息的其他仍在等待的调用收到相同的无反馈拒绝；已开始实际执行的调用不属于权限请求批次，只能按真实完成或中断结算。已发布的明确拒绝不因后续同批停止而消失。带反馈和关闭语义保持不变。
- **在流结束后汇合同批工具。** `core/src/session/runner/step.ts:186–230,352–418`。流还开着时，适配器缺陷不提前关掉正常工具；流关闭后，对此前或汇合期间发生的缺陷停止仍活跃的同批调用并等待资源确实关闭。HTTPS 两个到达顺序均可在 EOF 前完成正常工具，再进入下一次请求；另有流结束后迟发缺陷仍关真实本地 socket 的对照。调用普通错误保留原继续行为。
- **安全整数比较上下界，不取绝对值。** `core/src/plugin/tool-input-repair.ts:149–152`、`core/src/tool/runtime.ts:284–295`。Dart 原生最小 `int64` 的 `abs()` 会溢出。用有符号界限拒绝该值，保留正负安全边界、合法的小数字面整数和指数整数，不增加新的限制。

Dot Linux 最新复跑 222/222（23 权限、11 注册器、22 真 HTTPS/SQLite 联验及先前回归）。隔离导出的 `a740c290` 上，待答拒绝、正常工具先到达的开流场景、最小整数这三项联验均复现失败，其他 19 项通过；修复后 22 项均通过。格式、静态分析、依赖锁和 Git 空白检查通过，Windows Debug 由监督会话独立复验。

### 第三轮复验后的异常终态结算

对照 `core/src/session/runner/step.ts:186–230,352–370,449–472`：权限服务答复、工具停止信号与会话终态分开。模型流结束且同批工具汇合之前，只收集拒绝和异常结果，不提前写入 `tool.failed`。汇合后先按调用顺序写入明确拒绝；未结算调用若实际中断，按 `aborted` 优先于内部缺陷；孤立缺陷没有中断，仍以 `unknown` 正常回送并允许模型续聊。正常工具结果和普通工具错误仍可在流打开时立即记录，实际关闭资源前不释放运行权。

Dot Linux 复跑 223/223，23 项真实 HTTPS/SQLite 联验包含重开后比较事件顺序、两种工具到达顺序、流结束后迟发缺陷和真实 socket 关闭。精确父版本 `c473037d` 的专项回放复现 4 项顺序/类型问题，正常工具错误对照通过；修正后这些场景均通过。依赖锁、格式、静态分析和 Git 空白检查通过。

### 工作区服务重载与原轮次续跑

对照 `core/src/session/runner/step.ts:412–416`、`runner/llm.ts:105–112,243–244`、`session/execution.ts:146–150` 及 `core/test/session-step.test.ts:642–722`。后继服务安装并能被现有选择器选中后，用 `close(reloading: true)` 关闭旧授权服务。旧待答请求和旧授权凭据立即失效；按既有流结束、工具汇合、持久结算顺序将受影响调用记为中止。下一步在同一执行权下用后继服务和已结算历史继续，不重发用户输入或把旧调用再执行一次。不增加服务管理器；未安装后继服务的普通关闭、会话权限清理、用户拒绝和整个运行器停机仍沿用原行为。

Dot Linux 226/226，其中 25 个权限用例、24 个真实 HTTPS/SQLite 联验。真实重载联验记录一次已成功的旧工具、一个中止的旧等待和一次后继授权；重开确认一条用户输入、一次执行开始和一次执行成功，无失败或用户停止终态。精确 `0de82b4e` 隔离副本用当时唯一的 `close()` API 重现没有后继授权请求。依赖锁、格式、静态分析和 Git 空白检查通过。

本次不接正式 `ai_scope.dart` / `ai_tools.dart` 或应用聊天入口；阶段路径不调用旧权限逻辑，生产清理在正式接管时联验。不移植外部扩展平台、远端机器策略或全通用 JSON Schema 引擎。未验真实文档读写/搜索/恢复、原生 Git、真实模型账号、移动端、Windows Debug 或完整上游 Bun 套件。
