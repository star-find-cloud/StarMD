# OpenCode v2.5.0 主循环、模型请求与流式执行

上游固定为 `anomalyco/opencode` 的 `e6b216fd824d02493c7696e0dd012ddead3e6135`，许可见 `app/assets/opencode_session/LICENSE.opencode`。本节点从三方通过的会话版本 `f673dac6fc4fd4c3db324ce74f07cbc9525ad0ed` 开始；这里验证模块与真实协议边界，不切换 StarMD 的生产聊天入口。

## 第一轮复验后的整改

初版 `628cf44952500623aa36ede822fb4399004874b9` 的 112 项交付测试在 Windows 通过，独立补充复现仍发现五类差异，第三节点没有通过。下面的改动只回应这些问题，不改变纯文本长度续写的逻辑步数，也不把可返回给模型的普通工具异常改成停止整轮。

- **Responses 终态恢复。** `packages/ai/src/protocols/open-responses.ts` 中的 `resolveItem`、`onResponseFinish` 和 `utils/tool-stream.ts` 的 `finishAll`。相同输出索引关联 item 及已缓冲参数；输出没有 item ID 时可用本地 item 身份，模型的 call ID 不伪造。正常 `response.completed` 可补齐已跟踪调用，无须强制每个 item 附 status 或最终响应附 output。明确未完成、错误 JSON、未确认的断流均不触发调用。重复身份的具体边界见下面的第二轮补交。
- **用量分账。** `packages/ai/src/protocols/{openai-chat,open-responses}.ts` 和 `packages/core/src/session/usage.ts:8–19`。缓存和推理从规范化后的总输入/总输出中拆出，不重复计入净输入和可见输出；原提供方字段仍以原生元数据保留。回归用输入 14、缓存 5、输出 7、推理 2，断言分别记录 9、5、5、2，另覆盖 Chat 单列推理的计数格式。
- **机器不可达和连接拒绝。** `packages/core/src/model-retry.ts:38–88` 单独预算 DNS 失败、断网和无路由。Dart 在传输边界把系统错误码映射成相同的机器可读原因；不读取异常文案。源头分别为 Linux libc `netdb.h` 和 `asm-generic/errno.h`、[Winsock 系统错误码](https://learn.microsoft.com/en-us/windows/win32/winsock/windows-sockets-error-codes-2)、[Darwin errno](https://github.com/apple/darwin-xnu/blob/main/bsd/sys/errno.h) 与 [netdb.h](https://raw.githubusercontent.com/apple-oss-distributions/Libinfo/main/lookup.subproj/netdb.h)、[Android bionic netdb.h](https://raw.githubusercontent.com/aosp-mirror/platform_bionic/master/libc/include/netdb.h)。注入 socket 层错误和测试时钟，真实运行传输映射、主循环及持久事件，验证不可达继续到一小时窗口、单次间隔不超过 30 秒；服务器拒绝仍然只发起 11 次，二者预算互不消耗。不实测设备或真实断网。
- **Steer 与择轮。** `packages/core/src/session/runner/llm.ts:201–245` 和 `packages/core/test/session-runner.test.ts:5165–5185`。上下文准备中取消追加输入 S，不会让待下一轮的 B 在当前请求提前下发。对照原测试检查三次请求里的用户消息顺序。
- **停止与终态。** `packages/core/src/session/runner/step.ts:119–128,449–505`。允许协作停止的工具等至多五秒再触发适配器关闭；未等待停止信号的工具、会话关停以及同批明确中断可直接强制关闭。只有适配器确认其 I/O 与副作用确实结束，或原操作已完成，才释放运行权。验证同批停止、已停止工具的迟到结果不回填、超时关闭及无适配器时不提前释放。Dart 不能强杀任意 Future：不提供可确认关闭路径、又拒不结束的代码仍会占用运行权；不把五秒超时当作文件写入已经停止。

## 第二轮补交：Responses 条目身份和文字

- **条目身份不是 call ID。** `packages/ai/src/protocols/open-responses.ts:981–1013` 优先用已登记的输出索引，再用 wire item ID，最后才为明确可识别的条目分配本地 ID。不按共享 `call_id` 合并不同条目或折叠输入；同项终态数组回放与独立完成事件的区别见下一节。不同条目的重复调用交给既有发布器拒绝，见 `packages/core/src/session/runner/publish-stream-event.ts:313–340,510–525` 及 `packages/core/test/session-step-duplicate-tool-id.test.ts`。本机 HTTPS 联测用两个 item 各自引用 `a.md` 与 `b.md`：第一项发送了参数但尚未确认时，两项都不能执行；第一项已经确认时，只能执行 `a.md`，步骤仍因第二项重复而失败。不改变已结算调用在正常重试中的历史复用。
- **终态关闭而不重写直播文字。** 源码 `packages/ai/src/protocols/open-responses.ts:1261–1283,1379–1432` 与 `utils/lifecycle.ts:68–101` 区分明确的 `output_item.done` 与响应结尾。只有前者可提供权威全文。`response.completed` 和 `response.incomplete` 通用终态只关闭已有文字部件，最终数组不能把已经流出的 STREAMED 改成 TERMINAL。用真实 HTTPS 核对直播与重开 SQLite 后文字，两种终态及显式 done 的对照均覆盖。四个负向场景在父提交 `858e3977` 可复现。

## 第三轮补交：明确空正文与同项重复完成

- **空字符串存在，不等于没有正文。** `packages/ai/src/protocols/open-responses.ts:1261–1283`、`utils/lifecycle.ts:68–101` 和 `packages/ai/test/provider/open-responses-finals.test.ts:21–88`。当已流出 Draft，显式 done 的有效空 text 或 refusal 将其更新为空字符串。没有有效正文仍保留 Draft；没有流式正文且最终为空时不创建空文本块。HTTPS 连到实际运行器，重开 SQLite 核对存储值。
- **独立的两次 done 不等于终态重复列出。** `packages/ai/src/protocols/open-responses.ts:1286–1336,1379–1398`、`utils/tool-stream.ts:212–219`。已结算的 pending item 已被移除，第二次独立 done 仍送往发布器，由重复输入规则写入失败终态。最终数组只恢复仍为 pending 的调用，不重新派发已经完成的调用。对照相同 item ID、缺 ID 或同 output slot 更换 ID 的三组重复事件，以及一次 done 后仅在终态数组列出的正向样本。前者都只有一次工具执行、无额外模型请求；后者继续正常会话。两种空字符串和三种重复 done 在父提交 `483724ea` 实跑为失败。

## 第四轮补交：只有 added 登记输出位置

- **完成事件不占用输出位置。** `packages/ai/src/protocols/open-responses.ts:981–1013,1286–1336,1514–1537`。已有 `output_item.added` 登记时，沿用该位置的 item ID；没有登记时，每次独立 `output_item.done` 保留自己的 wire item ID，缺 ID 时分别生成。回放核对工具输入的 call ID、重开 SQLite 后的 item ID，以及下一次 HTTPS 请求中的 `function_call.id`，防止身份串线。不同 item 的相同 call ID 仍由已有发布器拒绝，最终响应数组不重复执行已结算工具。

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

第四轮补交 Dot Linux：上面 158 项全部通过（含 16 项主循环、29 项模型传输、4 项 socket 结果注入与真实重试用例、18 项 HTTPS/SQLite 联测及已有会话与传输回归）。在父提交 `b06f07c7` 上，两个同槽联测确实误用第一条 ID，异槽和无槽对照通过；修复后四项均通过。依赖锁、格式、定向静态分析和 Git 空白检查通过。Linux 主机沿用第二节点测试中的系统 SQLite 动态库；不改变生产加载。

此阶段只启用 StarMD 现有 Chat Completions 与 Responses 的 HTTPS 路径。未实现上游会话 WebSocket 续传、媒体附件或原生压缩窗口。不调用真实模型账号、未验实际文件恢复、移动端、生产入口或上游 Bun。Windows Debug 由原监督会话独立验收。
