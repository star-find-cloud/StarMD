# 节点 6：StarMD 原生 Git 工具

固定 OpenCode v2.5.0 `e6b216fd824d02493c7696e0dd012ddead3e6135`。普通工具按 `packages/core/src/tool/runtime.ts` 与 `session/runner/step.ts` 的注册、授权和结果边界运行。上游 `packages/core/src/plugin/vcs/git.ts` 的独立 Git 命令行适配器及 `snapshot.ts` 的整仓快照不移植。

- 入口 `app/lib/ai/git_tools/opencode_git_tools.dart` 直接注册 `git_status`、`git_diff`、`git_stage`、`git_unstage`、`git_commit`、`git_branches`、`git_switch_branch`、`git_create_branch`。调用现有 `RepositoryService`、`RepositoryBranches`、`withStashedChanges` 和同一 `DocumentStore.queue`，不启动 Git、Shell、终端或其他进程。远端收发、合并和初始化仍不属于这些聊天工具；列表可以读取实际缓存的远端跟踪引用，不进行网络请求。
- 暂存和取消暂存只处理明确路径；已有方括号文件名在 libgit2 pathspec 里会匹配其他文件的缺陷已用真实 Index 复现并修复。提交使用当前授权的 Index 快照和明确提供或 Git 已配置的身份。工作树修改不自动写入暂存区；排队时改变了 HEAD 或 Index 便拒绝过时提交。权限明确拒绝的文件不输出 diff，改名的两个路径必须同时可读；路径与 Git 仓库元数据都不能逃离所选工作区。
- 切分支复用已有保存保护、自动贮藏、暂存与工作树恢复。内部预检只识别需要访问的路径，不向模型返回未授权的内容；在同一队列及 native worker 内检查现有授权、源和目标引用以及新增路径。失败不做强推或重置。贮藏恢复冲突保留原始 OID，让模型先检查当前分支、不要盲重试。
- 仅有普通工具授权机制，无 Git 专用聊天窗口或审批；既有项目策略设为询问时，一次授权覆盖该操作与具体路径。分支编辑器保护由既有应用生命周期传入。独立 Git 页现有流程保留。聊天撤回只恢复相关文件，保持 HEAD、分支引用、Index、贮藏及远端跟踪引用。

### 首轮验收整改

- 取消暂存直接恢复或移除一个字面 Index 条目，不交给目录或通配 pathspec。删除的目录不是一个文件路径；恢复单个文件也不得移除其它 Index 条目。
- Diff 在读取补丁前使用普通工具授权及现有逐文件读权限；范围内的询问不当作允许，明确拒绝的文件不进入整仓补丁结果。
- 不区分大小写的 Index 优先采用 Git 记录中的原始拼写，按实际路径核对授权；补丁筛选仍精确比较原始路径，不合并仅大小写不同的多个候选。
- 对明确断言 LF 字节的测试仓库固定 `core.autocrlf=false`，不改变生产仓库配置。

### 第二轮验收整改

- 状态只向模型返回已获普通 `git_status` 授权的变更路径；明确拒绝的路径省略，须询问的路径与工作区合并提交一次普通权限请求。
- 指定 `index` 或 `worktree` 的 Diff 只为该侧的变更路径申请读取；未指定侧时才核对两侧。已通过的原生索引、大小写及换行修复不变。

## 复跑

在 `app/` 用现有 Flutter SDK 跑 `test/opencode_git_tools_integration_test.dart`、`test/opencode_native_repository_service_test.dart` 与 `test/opencode_native_branch_plan_test.dart`。夹具用同一套 libgit2 创建一次性仓库，并独立核对磁盘、Git 对象、Index、引用和 stash；对话采用真实注册器、权限、运行器、SQLite 及文件恢复，不连真实模型和远端。还在子测试进程无法使用 Git CLI 的环境中重复跑了会话集成测试：测试预检能确认 `git --version` 不可用，除此以外无 Git CLI 调用。Flutter 自身启动的 SDK 检查不属于应用运行路径。原 Git 状态与 OpenCode 流式／文件撤回测试可联合回归。本阶段未接管正式聊天界面，独立 Git 页的交互不改；Windows Debug、三方独立会审由监督会话验收，Android 实机未验证。
