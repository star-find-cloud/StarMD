# StarMD 编码规则

开始修改前，按下表读取任务涉及的规则。一次改动涉及多项时合并适用。例如“保存失败后提示重新加载”同时涉及编辑器、错误码与本地化。

| 改动场景 | 必读规则 |
| --- | --- |
| 调整页面、文档会话、合并会话或平台适配器的职责 | [客户端架构](docs/ARCHITECTURE.md) |
| 编写 Dart API、Flutter 页面、控制器、异步交互或响应式布局 | [Dart 与 Flutter](.rule/flutter.md) |
| 定义状态、操作类型、需要持久化或跨边界传输的枚举 | [枚举](.rule/enum.md) |
| 增加业务失败原因、封装平台或 Git 错误 | [错误码](.rule/errorcode.md) |
| 增加按钮、错误提示、无障碍说明或带数量的文案 | [国际化](.rule/i18n.md) |
| 记录日志、诊断原生调用、在输入或滚动回调埋点 | [日志](.rule/log.md) |
| 引入本地元数据库、修改表结构、DAO 或迁移 | [SQL 与元数据](.rule/sql.md) |
| 修改 Markdown 控制器、输入法、位置映射或保存逻辑 | [编辑与保存](.rule/editor.md) |
| 调用原生 Git、刷新状态、暂存、提交或同步 | [仓库操作](.rule/git.md) |
| 提取冲突版本、修改三方算法、Result 编辑、对齐或恢复会话 | [三方合并](.rule/merge.md) |

## 规则、设计与进度

- 当前阶段仅使用 Windows Debug。在 `app/` 从 `lib/main.dart` 执行 `flutter run -d windows --debug --no-pub`，保持调试会话连接，后续 Dart 界面改动优先热重载。禁止启动或使用模拟器验证，禁止使用任何真机验证（包括 USB OPPO），不执行 Android 构建/设备脚本、Profile、Release 或其他平台构建。主机格式检查、静态分析、单元/Widget 测试及 Windows Debug 集成测试允许执行；窄屏主机测试不记作手机验收。用户已确认启动模拟器会导致主机卡死。本轮先制定 [Windows Debug 执行计划](docs/WINDOWS_DEBUG_TASK_PLAN.md)，收到用户明确确认后才开始计划中的实现（2026-12-02 最新约束，取代此前可在指令后使用 OPPO 的阶段安排；后续改变平台限制须用户另行明确说明）。

- 使用开发者已配置的工具链。若候选组件要求更高的 Flutter 或 Dart 版本，先报告现有版本、最低要求、受影响的实验和建议升级目标，由开发者决定是否升级现有 SDK。未经确认，不另装 SDK，也不通过更改项目路径切换工具链。
- [产品计划](flutter_markdown_git_product_plan.md)定义功能和验收范围。[实施任务清单](docs/IMPLEMENTATION_TASKS.md)记录当前手机界面决策和实施顺序。[架构文档](docs/ARCHITECTURE.md)说明模块协作。具体编码约束在本目录索引的 `.rule/` 文件维护。
- 影响数据所有权、核心交互或持久化兼容性的设计，先查[已有 ADR](docs/adr/)。确需改变时记录取舍、迁移与验证方式。候选包名和文档内的接口示例均不代表已经选型。
- 实现需要由开发者决策时，按[实施任务清单](docs/IMPLEMENTATION_TASKS.md#长任务执行约定)登记到[决策备忘录](docs/DECISION_MEMO.md)，跳过受影响模块并继续后续可独立完成的任务。待开发者明确决策后，再恢复对应实现与验收。
- 实验范围和证据写入[进度文档](docs/IMPLEMENTATION_STATUS.md)。P0 实验与正式产品按阶段交付。实现阶段运行受影响的格式检查、静态分析和测试，并分开记录主机、模拟器、真机结果。
