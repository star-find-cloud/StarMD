# OpenCode v2.5.0 主循环、模型请求与流式执行

上游固定为 `anomalyco/opencode` 的 `e6b216fd824d02493c7696e0dd012ddead3e6135`，许可见 `app/assets/opencode_session/LICENSE.opencode`。本节点从三方通过的会话版本 `f673dac6fc4fd4c3db324ce74f07cbc9525ad0ed` 开始；这里验证模块与真实协议边界，不切换 StarMD 的生产聊天入口。

## 对照范围

| 范围 | 固定源码 | 关键边界 |
| --- | --- | --- |
| 同一会话的循环与消息角色 | `packages/core/src/session/runner/{llm,to-llm-message}.ts`、`session/{context,model-request}.ts` | 使用第二节点的唯一持久会话、运行所有者和历史。区分用户、助理和工具结果，按顺序整理下一次请求。 |
| 步骤与流式并发 | `packages/core/src/session/runner/step.ts:147–230`、`publish-stream-event.ts:311–431,491–536` | 持久化调用事件后立即启动已经完整的本地调用，无需等 HTTP 响应结束。宿主提供方执行的调用只记录，未得到完成确认的参数不调用。 |
| Responses 完成边界 | `packages/ai/src/protocols/open-responses.ts:1210–1326`、`utils/responses-hosted-tools.ts:29–87` | `function_call_arguments.done` 只闭合参数缓冲，`output_item.done` 确认调用。宿主搜索的完成条目产生成对的 provider-executed 调用及结果。 |
| Chat Completions 完成边界 | `packages/ai/src/protocols/openai-chat.ts:1192–1285`、`utils/tool-stream.ts`、`packages/ai/src/route/client.ts:290–317` | 选择终态确认缓冲调用，`[DONE]` 或正常 EOF 时输出；截断、过滤、未收到终态的 EOF 或网络读错误不能确认残缺参数。 |
| HTTP 超时 | `packages/ai/src/schema/options.ts:58–85`、`packages/ai/src/route/executor.ts:184–201,261–288` | 默认等待响应头 5 分钟、等待相邻接收块 15 分钟，无默认总时限。超时与断流分型，实测本机 HTTPS 接收超时带 `Timeout`，供上游对应的重试预算使用。 |
| 断流、重试与长度续写 | `packages/core/src/model-retry.ts:10–92`、`session/runner/{step.ts:326–423,llm.ts:428–457,retry.ts}` | 已结算工具结果作为历史提供给后续请求，不因断流重发执行。三次连续长度终态触发上游停止条件。无需随工具继续时，续写提示由 `session.synthetic` 直接投影，不提升原先排队输入，不另发唤醒。 |
| 默认提示词和输出预算 | `packages/core/src/session/{system-prompt.ts,runner/prompt/system.txt,model-request.ts:64–111,475–478}` | 不注入 Shell 指令。默认提示词只在未覆盖时使用。应用未提供目录输出上限时用上游 32K 回退；有声明的上下文窗口时，使用真实待发文本与工具定义的估算留出空间，不使用旧的固定 4096。持久实测用量已记录；上一请求测量锚点与压缩窗口按后续节点联验。 |

## HTTPS 与持久化联合复放

下面的复跑组合包括本机 HTTPS 联测、新模块及旧会话和传输回归。该联测使用真实本机 TLS/SSE 与 SQLite，测试证书仅注入本次客户端，不关闭正常证书校验。两项完整调用在提供方仍保持连接时并行进入阶段运行器，一项语法已可解析但没有收到完成事件的输入未执行，提供方搜索只记录。首次缺少 Responses 终态后，第二个 HTTPS 请求带上已结算的本地结果，没有重做调用。重开 SQLite 再核对事件顺序、最终答复和成功状态。工具执行回调返回约定的合成应答，不读写真实文件，也不声称已验收文件工具。

从 `app/`：

```sh
flutter pub get --offline --enforce-lockfile
flutter analyze --no-pub lib/ai/session test/opencode_session*test.dart \
  test/support/opencode_session_responses_fixture.dart
flutter test --no-pub --reporter expanded test/opencode_session*test.dart \
  test/legacy_chat_archive_test.dart test/chat_history_store_test.dart \
  test/chat_history_codec_test.dart test/model_http_transport_test.dart \
  test/stream_recovery_transport_test.dart
```

Dot Linux：上面 112 项全部通过（含 10 项主循环、10 项新模型传输、真实本机 HTTPS 联测及已有会话/传输回归）。依赖锁、格式、定向静态分析和 Git 空白检查通过。Linux 主机沿用第二节点测试中的系统 SQLite 动态库；不改变生产加载。

此阶段只启用 StarMD 现有 Chat Completions 与 Responses 的 HTTPS 路径。未实现上游会话 WebSocket 续传、媒体附件或原生压缩窗口。不调用真实模型账号、未验实际文件恢复、移动端、生产入口或上游 Bun。Windows Debug 由原监督会话独立验收。
