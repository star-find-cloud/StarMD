# OpenCode v2.5.0 正式入口接管：本阶段证据

上游固定 `e6b216fd824d02493c7696e0dd012ddead3e6135`。本文件记录节点 8 的主机验证，不是 Windows Debug 或三方验收结论。

| 应用层接点 | 固定上游对照 | 当下证据 |
| --- | --- | --- |
| 正式聊天响应器使用会话、响应流和工具循环 | `session/{session,run-coordinator,execution}.ts`、`session/runner/{index,llm,step}.ts`、`session/model-request.ts` | 合成 TLS 通过真实生产响应器提交，服务端收到 core read/write/git 等注册定义；不是伪造工具结果的 UI |
| 权限与应用业务 | `tool/runtime.ts`、`tool/model-policy.ts`、`permission.ts`、`file-access.ts` | 按当前工作区与附件范围授权，分离选区、身份和过期文件依据；标题、Wiki、目录属于 StarMD 注册工具。禁止以工作树同步阻断一般聊天 |
| 按轮文件恢复与重启 | `session/revert.ts`、`session/session.ts`、`session/execution/restart.ts`；文件后端不使用上游 `snapshot.ts` | 合成 TLS 实际写入旧文件和新文件，重开后恢复；嵌套移动目录含非 Markdown 文件并按路径恢复；重启后接续同一持久轮。恢复不调用 Git |
| 子 Agent 写入归属 | `tool/plugin/subagent.ts`、`session/subagent-job.ts`、`session/subagent-completion.ts` | 正式响应器触发后台子会话写入，父轮回退文件。节点 7 的独立恢复策略继续由原回归覆盖 |
| Git 与 UI 边界 | OpenCode 工具契约；Git 原生功能使用 StarMD，**不使用**上游 `plugin/vcs/git.ts` | Git 仍是普通工具，无专用聊天审批；独立页面继续使用原本仓库服务 |
| 旧历史映射 | 上游会话边界；旧历史属于 StarMD 兼容数据 | 未提交输入保留。只还原历史收据；无旧写前依据不编造。模型身份和选区变更不能让旧工具内容越过授权 |

## 旧测试收口原则

- 旧提案解析、串行审批队列及“应用到草稿但不落盘”都是明确取消的产品行为。对应测试保留历史收据兼容，写入与撤回改用真实入口的文件证据。
- 旧 Git 专用授权按钮、工作树预检挡住无关聊天、强制全文补读、旧循环预算和人为重复阻断，不再是现行验收。保留真实撤权、同名章节选择、读取边界、标准上游的重试和完整调用行为。
- 不删除有用失败场景：写后断流、部分成功、未授权目标、外部更新、传输凭据隔离、受保护路径、真实流式错误、审计续跑及明确拒绝。逐一迁移后再用全量运行证明其状态。

## 已执行与待执行

- 云端早期相关回归 **446 通过、2 跳过**，不等于当前整仓测试绿。生产响应器针对真实写盘、重开继续、子任务归属与撤回的专项最近通过。
- 最新专项：亮色桌面、暗色窄窗真实键盘发消息，经聊天菜单撤回；文件树新建并打开文档，撤回后恢复；普通文件查询不因 Git 暂存差异而失败；保护新编辑且准确报告部分撤回；真实 TLS 测试订阅工具命名空间、凭据轮换和切换时阻止写入；文件权限撤销后重挂或重启不重放旧工具输出。工具输入和响应均从本地合成服务器发送，不调用外部模型。
- 提交候选的 52 项专项通过，覆盖正式入口、Git、文件恢复、目录、标题、Wiki 证据、协议、凭据及显式核查。更广的 OpenCode / 应用回归运行曾有 525 项通过、1 项跳过；其中本次受影响的核查 UI 用例修正主机测试的平台设置后已在候选专项中通过。
- 不能把全量主机回归写成通过。在未修改的节点 7 基线上重跑并复现了 Windows 原生通道、字体、Git HTTP 后端、Wiki 首次落盘、沙箱私有备份及部分旧 UI 启动等待等失败。未削弱生产保护来迁就主机。旧 AI 目录审批 UI 用例由正式目录和文件树测试替代。Windows Debug 与三方独立复核由监督会话针对同一正式提交进行。
- 真实订阅账户、移动端、Windows Debug 未由 Dot 执行；窄窗口不是移动端。正式提交只允许在用户授权的开发分支，监督会话独立拉取该版后验收。

| 退出或改写的旧测试 | 现行业务证据 |
| --- | --- |
| `agent_run_test`、`folder_tool_recovery_test`、`folder_map_design_test`：旧 Parser、协议修复轮数、强制终结、伪提案 | `opencode_session_runner_integration_test`、`stream_recovery_transport_test`、`stream_file_recovery_test`：真实 SSE、可见部分文本、文本伪调用不执行、已完成工具不重做、取消及按轮恢复 |
| `ai_edit_scope_test`：旧替换提案、文件及条数预算、强制定位 | `opencode_file_edit_patch_test`、`b_heading_choice_test`、`ag09_app_wiring_test`：替换原文语义、历史换行字节、明确确认章节只改目标、已失效选区不能恢复 |
| `multi_proposal_review_test`：逐文件/批量审批面板 | `opencode_app_entry_test`：正式 AI 页面多文件即时写盘、没有提案审批、按一个聊天轮撤回两份文件。原 Windows 验收入口改跑现行场景 |
| 旧 `context_budget_test` 普通聊天预算、`b_context_replay_test` 私有历史折叠 | `opencode_session_compaction_test`、`opencode_session_request_size_test` 和持久历史；独立显式审计保留预算及用量测试，保留用户对话笔记输入顺序 |
| `ai_ui_test`、`b_review_manual_test` 和旧 Windows 的 AI 审批 UI | `opencode_app_entry_test`：桌面亮色和窄窗暗色，手动自动保存设置均不挡 AI 直写，原路撤回后从正式工具再次读取恢复内容。Windows 入口改跑同一套，不把主机窄窗测试视为手机验收 |
| `ai_request_service_test`、`ai_scope_validation_test`：旧 AgentRun、隐式全文补读、Git 预检以及审批断言 | 新正式服务验证只发所需行、会话笔记无文件工具、未越工作区、工作树与索引不同也可普通读取；显式全文检查继续由 `b_reference_audit_test` 和 `b_semantic_audit_test` 覆盖；原生 Git 的局部 Diff、暂存和分支由 `opencode_git_tools_integration_test` 覆盖 |
| `b_retry_boundary_test`、`b_context_session_test`、`chat_content_consistency_test`：旧待审编辑与缓存 | 新原生路径验证只重试一次、切换凭据不能重发、草稿不变；权限撤销后重新附加不会复用旧工具输出；实际版本变化后重新读取；撤回不覆盖手工或外部更新 |
| `directory_tools_test`、`ai_directory_ui_test`、`ai_file_ui_test`、`independent_ai_directory*_test`：旧禁止写入、删除审批及已移除的工具接口 | 保留目录 API 的应用元数据隔离、旧未保存内容迁移；新测试验证授权根及路径约束、局部成功与后续操作、连续撤回二进制内容、UI 文件树与打开文档一致。原 Windows 目录入口跑正式场景 |


## Windows 首轮验收后的修订候选

- 正式响应器在父轮结束后仍逐次核对后台子 Agent 的原授权。撤销附件、再附加或重启不会恢复已撤销的任务授权。
- 文件修改后，仍然有效的聊天授权保留用户与助手的对话文本，不重放旧文件工具输出；选区和整份附件同轮按各自授权范围校验补丁。
- 原生改名、移动和删除按实际成功的路径更新引用与打开的编辑器；在索引刷新前同步，已生效的操作不应因此被错误标记成取消。原生改名在文件日志中成批记录两端；编辑器仍保护另行产生的新编辑。
- 显式语义核查恢复认证失败状态与 DeepSeek 官方已知型号的缺省上下文；用户配置和服务目录的值仍优先。普通聊天执行链不变。
- 历史重启测试用已加载的存储实例写旧收据。主机专项重跑见本次回执，Windows Debug 与三方复验仍待同版独立确认。

## 第二轮延长复验后的修订

- 同一会话实际保留仍获授权的早先问答，包括改写附件后的多轮追问和先定位标题再改写的分支。按原生会话标识去重，不把旧工具输出当成新版本文件的内容。
- 记录实际改名路径对。文件日志核实两端的撤回结果后，在列表刷新前把附件与打开的文档跟回恢复的旧路径；存在冲突或证据不足时不猜测路径。
