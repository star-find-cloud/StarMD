# 节点 7：压缩、重启恢复与子 Agent

固定源码 OpenCode v2.5.0 `e6b216fd824d02493c7696e0dd012ddead3e6135`。本节点验证 Dart 核心与私有 SQLite，不接管 StarMD 正式聊天界面，不接触 Git 状态、不引入终端或外部任务执行器。

| 上游 | StarMD |
|---|---|
| `session/compaction.ts`、`session/runner/llm.ts`、`session/model-request.ts` | 自动、手动、模型上下文溢出触发文本归纳；保留最近原始消息组和调用／结果配对，检查预算，失败不替换有效历史。独立持久化检查点，不改写原始轮次或备份 |
| `session/execution/restart.ts`、`session/run-coordinator.ts` | 仅在前一个运行时确定已经结束时恢复持久化归属。先登记本轮重启次数，再唤醒原会话。不重复提交已完成工具调用，也不直接重放未完成写入。写盘边界检查只报告当前指纹所支持的事实，权限已变则不返回路径 |
| `tool/plugin/subagent.ts`、`session/subagent-job.ts`、`session/subagent-completion.ts`、`session/subagent-depth.ts` | 使用现有运行器与普通权限执行应用内子会话。SQLite 保存父子关系、发起调用与归属父轮，后台结果与任务完成同一库事务落盘。只有当前父会话可继续同一子会话；子任务不能突破祖先权限，深度默认一层 |
| `session/revert.ts` 与 StarMD 按轮文件日志 | 子任务实际写入记到发起的父轮，先取消并等待该轮子任务停止，再按现有路径备份逻辑恢复。路径权限、较新手动编辑、文件身份和部分恢复规则不放宽。压缩与重启不丢弃撤回依据 |

## 已知边界

- 当前客户端接入的是上游文本归纳路径，不把供应方专有缓存压缩接口伪装成支持。
- 同一子会话的后续委派可在运行中提交，按其独立父轮归属入队，前一轮结算后处理，不抢占已在执行的子轮。一个子会话不同父轮的物理改动不会混写到同一个撤回记录。
- App 启动/退出的恢复编排与正式聊天入口接管由节点 8 集成；本节点以真实 Dart 运行器、工具注册、SQLite、一次性文件和模拟模型流验证。不宣称 Windows Debug／Android 实机在云端通过。

在 `app/` 可复跑 `test/opencode_subagent_integration_test.dart`、会话压缩、重启及仓库现有 OpenCode 回归。验收必须额外检查暂停／恢复、真实文件变更、完整与未完成工具调用以及跨轮撤回。
