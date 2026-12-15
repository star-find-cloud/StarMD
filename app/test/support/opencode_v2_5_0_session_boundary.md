# OpenCode v2.5.0 会话、持久化与撤回边界

沿用第一节点通过的基线 `701a6e6aa4c374079e2a325d8e4c1809795d82e9`。上游固定为 `anomalyco/opencode` 的 `e6b216fd824d02493c7696e0dd012ddead3e6135`。这是 Dart 会话模块的阶段交付，不启用第二套生产聊天链路。OpenCode MIT 原文见 `app/assets/opencode_session/LICENSE.opencode`。

## 同版复验整改

首次送审的 `1d1e3ad2cb8fa8af414bb930a566d350e4a729b1` 在独立 Windows 环境通过 44 项主机测试和 Debug 的跨进程正常关闭重开，但三方会审未通过。以下补丁只修正第二节点发现的行为差异。

| 整改 | 固定源码 | Dart 回归证据 |
| --- | --- | --- |
| 重复创建返回原会话 | `packages/core/src/session.ts:310–357` | 同 ID 同版库重开后返回首次工作区身份，不改原内容、不追加创建事件。 |
| 提交后唤醒 | `packages/core/src/session/session.ts:158–205`、`session/synthetic.ts:24–48`（同 `packages/core/src/`） | 普通、重复和合成输入经会话 API 正常提交后自动唤醒已绑定的执行器；`resume: false` 和已有撤回时的合成通知按上游分支处理。 |
| 中断后窄范围续跑 | `packages/core/src/session/execution.ts:200–216` | 中断确认不等待清理；`resume: true` 只启动 steering drain，下一轮 queue 保持待处理。此阶段 inbox 不实现控制项，未宣称覆盖上游 control 分支。 |
| 跨连接清理时保留新唤醒 | `packages/core/src/session/run-coordinator.ts:122–128,146–175` | 清理中收到的另一连接新唤醒保留发起方，前一个 owner 结算后由仍存活的连接启动后继；同一数据库同一 isolate，不宣称跨进程所有权。 |
| 步骤结束后的事件与投影一致 | `packages/core/src/session/message-updater.ts:276–305` | 先 Failed 后 Ended 时更新结束时间、结束原因、用量及文件依据，原错误保留；之后的迟到 Failed 不覆盖结束结果。 |
| 异步撤回不改较新的边界 | `packages/core/src/session/session.ts:174–202,337–349`、`packages/core/src/session/revert.ts:61–80` | 新输入只提交准备开始时看到且仍未更换的 Staged 事件，旧清除不会清掉后来暂存（即使目标消息 ID 相同）。准备成功后先单独持久化撤回，再尝试入队。注入 SQLite 入队失败与准备期间另一会话抢占 ID，两例重开后撤回仍已提交、旧通知已删除，且拒绝的新输入未入队；未执行文件回滚。 |

## 源码与实现

| 范围 | 固定源码（相对上游 `packages/core/src/`） | StarMD 验证点 |
| --- | --- | --- |
| 入队与投递 | `session/session.ts:169–209`、`session/inbox.ts:178,522,588–627`，`session/projector.ts:1071–1120` | `OpenCodeSessionStore` 先按消息 ID 核对 pending 或已投递消息，首次有效内容不会被重复提交覆盖。新输入先 prepare，成功后才提交暂存撤回并入队。实际投递原子删除 inbox 并插入相同 ID 的消息，使用投递事件 seq。无 ID 的重复文本仍是独立输入。 |
| 事件与事务 | `bus.ts:330–459`、`session/sql.ts:86–151` | SQLite 保存每会话事件序列、独立 inbox、消息与有序部件；事件写入和投影同事务。拒绝未知 schema，没有覆写旧记录或关闭隔离保护。 |
| 执行权与终态 | `session/execution.ts:84–90,152–193,225–236`、`session/run-coordinator.ts:63–208`、`session/store.ts:263–295` | 同一数据库同一 isolate 的同会话共用一段运行，跨会话可并行。真正调用 drain 之前先落 Started/claim。用户停止先通知，停机信号由 Dart 调用方协作处理；清理和终态持久化前不释放，清理期新消息待后继运行；迟到旧代际不能覆盖新 claim。用户停、失败和成功会持久结算；shutdown 保留恢复依据而不写 idle，不把冷启时旧 claim 当活跃运行。 |
| 消息与工具部件 | `session/message-updater.ts:42–96,220–429`、`session/projector.ts:720–781`、`session/history.ts`；事件定义见 `packages/schema/src/session-event.ts:419–479,502–520,549–596` | 按序持久化 assistant 部件，工具用 session、assistant、call ID 加当次 Started 区分。保留提供方标识、输入与终态（含子会话元数据），迟到终态不会覆盖已结算状态。直播 delta/progress 不当作已提交证据，残缺输入不是已执行。 |
| 撤回事件边界 | `session/revert.ts:22–114`、`session/projector.ts:1162–1206` | 调用方文件处理完成后才投影 staged/cleared。暂存期间隐藏历史后缀但不删除，清除可重新显示。新输入准备成功后 commit 才删除投影后缀及相应待办、重算终态；撤回边界与恢复依据是不同职责。此处测试没有声称恢复过文件。 |
| 旧历史可读 | StarMD 现有 `chat_history_store.dart`、`chat_history_codec.dart` | `LegacyChatArchive` 复用已提交 v1/v2 校验与解码，输出只读展示数据。异常中断仍保留部分文本，旧授权、工具执行、提案内容和备份依据不恢复；不迁移、不写 SQLite 或旧 JSON，不把旧聊天交给新运行器。 |

## 复跑

在 `app/`，使用项目锁定 Flutter 3.50.1 与 Dart 3.14.0：

```sh
flutter pub get --offline --enforce-lockfile
flutter analyze --no-pub lib/ai/session lib/ai/legacy_chat_archive.dart \
  test/opencode_session_assistant_test.dart test/opencode_session_execution_test.dart \
  test/opencode_session_run_coordinator_test.dart test/opencode_session_store_test.dart \
  test/legacy_chat_archive_test.dart
flutter test --no-pub --reporter expanded \
  test/opencode_session_assistant_test.dart test/opencode_session_execution_test.dart \
  test/opencode_session_run_coordinator_test.dart test/opencode_session_store_test.dart \
  test/legacy_chat_archive_test.dart test/chat_history_store_test.dart \
  test/chat_history_codec_test.dart
```

本次整改 Dot Linux 实测 **60 项通过**（44 项会话模块、4 项旧档案、12 项既有回归）。离线锁文件、格式、定向静态分析和 Git 空白检查均通过。上一提交的 Windows Debug 与独立补充探针仅归属上一提交；此增量待 Windows 独立复验。此云端仅提供系统 `libsqlite3.so.0`，复验命令进程临时向加载器提供其 `libsqlite3.so` 别名，未安装库、改项目依赖或改变生产加载配置；其他 Linux 主机按正常系统 SQLite 解析执行。没有运行固定版本的 Bun 套件。

## 本次未验

- 这里的冷启是关闭再打开实际 SQLite 连接，并验证持久状态和不会把历史 claim 当作活跃执行；不是已验证真实杀进程后的自动续跑。关停后的任务扫描、子任务通知恢复／工具重放及父轮文件归属留后续节点。
- 未绑定真实模型或工具处理器。Dart 停止是协作式，处理器仍须停 I/O 并完成自己的清理；尚未对照上游实跑首个异步 tick 之前立刻停止的 Started 时序。此版本所有权约束在同一 isolate，不承诺跨进程排他。
- 当前只交付会话阶段模块。生产聊天、旧入口退出、历史抽屉切换和 Windows/Android 平台等待后续节点验收；不宣称已实现文件撤回、完整事件重放导入、已确认工具自动恢复、真实模型传输或平台等价。
