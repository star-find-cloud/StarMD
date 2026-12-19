# Markdown 编辑器第 8 节：正式入口联合回归

## 基线与范围

- 实现分支：GitHub star-find-cloud/StarMD 的 dot/md-inline-html。基于节点 7 已通过的提交 6348336dd85da9b2ad0cfeb145ee046ac55be58e。
- 依据只读设计提交 [8e4e8863376d6a87922ec9fb8895fe2ef5a41398](https://github.com/star-find-cloud/StarMD/blob/8e4e8863376d6a87922ec9fb8895fe2ef5a41398/prototype/MD_EDITOR_HANDOFF.md#8-正式入口联合回归)。不合并设计分支和主线，不发布。
- 驱动调用正式 app 入口。新建、引用选择器、依赖确认、菜单和保存走实际应用路径；Dart 注入事件，不操作用户桌面或改写系统剪贴板。Android 仅做主机主题、长按和宽屏返回检查。

## Windows Debug 复跑

从已准备好 Flutter 依赖、Windows x64 Debug 工具链和 NuGet 的**隔离实现检出**执行：

    pwsh -File app/tool/html_preview/run_joint_windows_debug.ps1 -DesignRepository <本地只读设计检出>

Flutter 不在 PATH 时加 -Flutter <flutter.bat 的绝对路径>。脚本创建新隔离夹具及保护标记；固定设计的选座样稿由本地 Git 归档复制。未传设计检出时仍运行合成的本地联合夹具，不执行设计样稿附加项。检查控制台的 Evidence 路径、夹具内 joint-result.txt、PNG 及进程退出信息。只有 PASS WINDOWS JOINT EDITOR FLOW 代表整个 Dart 驱动流程达标；关窗退出另行核对。

## Windows 主机回归复跑

用 git archive 把设计提交 8e4e8863376d6a87922ec9fb8895fe2ef5a41398 的 prototype/acceptance/ 下 24 份 Dart 脚本和 platform_probe.cjs 放入实现检出的 app/build/offline-review/。使用 git hash-object 与 git rev-parse <设计提交>:<原路径> 核对内容。用实现 Git 仓库之外的临时目录作为 TEMP/TMP。进入 app/：

    $name = 'offline_html_viewport html_reference_edit html_reference_picker fence_boundary live_editor table_edit auto_save backup_save inline_html_flow mermaid_preview editor_menu fence_table_input document_find_controller document_find_matcher workspace_resource_pagination resource_code offline_html_session workspace_resource_ui workspace_references workspace_browser workspace_browser_ui editor_html_preview windows_document_workspace linked_documents workspace_isolation nav_protection document_find_panel document_find_workspace editor_boundaries editor_interactions editor_find_highlighting insert_block' -split ' '
    $formal = @($name | ForEach-Object { "test/$_" + '_test.dart' })
    $audits = @(Get-ChildItem build/offline-review -Filter '*_test.dart' | ForEach-Object FullName)
    flutter test --no-pub --concurrency=3 --reporter expanded $formal $audits
    node build/offline-review/platform_probe.cjs

上述目录只放固定的 24 份验收脚本，不混入本地探索脚本。测试分工：

| 覆盖 | 代表性用例 |
| --- | --- |
| 静默自动保存定时、失败、外部冲突和清理/备份异常 | auto_save_audit_test.dart、auto_save_test.dart、backup_save_test.dart |
| 单文件授权、项目外路径、确认期间文件变化、外部请求界限 | workspace_references_*、reference_resilience_test.dart、resource_confirmation_audit_test.dart、offline_html_audit_test.dart、offline_html_session_test.dart |
| 分页、原文复制、源码依赖分组与刷新 | resource_refresh_audit_test.dart、workspace_resource_pagination_test.dart、workspace_resource_ui_test.dart |
| 引用前后正文、输入法事件及撤销、重做、重新打开 | fence_*、inline_*、insert_*、editor_boundaries_test.dart |
| 窗口与查找焦点、Android 主题、长按及返回 | platform_entry_test.dart、platform_return_test.dart、platform_resume_test.dart、menu_interaction_test.dart、menu_followup_test.dart |
| 查找替换、普通 Markdown、表格、Mermaid、文件树及工作区隔离 | document_find_*、live_editor_test.dart、table_edit_test.dart、mermaid_preview_test.dart、workspace_browser*、windows_document_workspace_test.dart |

## 本次执行

主机：32 份正式测试和 24 份原样独立脚本，580 项通过，1 项因 Windows 缺少符号链接创建权限跳过，0 失败；布局探针 6 项通过。实窗结果与未验证项另见本次交接。

正式 Windows x64 Debug 的 lib/main.dart 构建成功。独立 Dart 驱动调用同一正式入口，整个流程输出 PASS WINDOWS JOINT EDITOR FLOW：

1. 在文件页通过新建流程创建空白 Markdown；由右键菜单插入 Dart 围栏。上下正文均可输入并撤销，光标移动未改动正文或写盘。
2. 确认隔离配置开启自动保存，两次编辑各自等待写盘并核对字节，未显示成功通知；手动 Ctrl+S 显示成功确认。BOM 和 CRLF 保持。
3. 从文件树查看真实 JS 源码和语法颜色，对脚本发起反查，再打开引用页的依赖详情；这些操作未启动 HTML。跨目录选择同名页先取消，再插入预期相对标记，确认前无 WebView2。
4. 本地作者 CSS 的原色及灰度滤镜在 WebView2 的实际计算样式中符合预期。夹具脚本模拟一次 DOM 点选，计数从 2 到 3；窗口缩窄、展开再返回后，页面仍报告原加载标识和计数 3，宿主窗口未变。右键菜单关闭与查找往返保留该 WebView2。附加使用固定设计的原选座页面和本地资源从正文内确认运行。
5. 前后正文编辑、重复引用各自确认、缺失引用更换、移除、撤销重做均通过。不改原 HTML/JS 文件或重启另一处运行实例。离开文档释放实例；重建正式应用后重开保存结果，字节保持并再次需要确认。以上证据中的截图记录 Flutter 图层，原生行为另外由 WebView2 宿主和 DOM 标记核对。第二处引用未同时运行做双实例的物理交互对照。

## 未决项和边界

- 通过记录写出后向隔离窗口发送正常关闭消息，进程仍以 0xE0464645 结束；不能认定退出问题已解决。新建文件、菜单及编辑阶段仍观察到 Flutter 的 Failed to update ui::AXTree 日志，读屏影响未验证。本节记录，不修改关闭流程或无障碍实现。
- 无真实外站访问。损坏/越界路径、单文件授权、确认期间文件变化、外部请求阻断、保存失败、冲突及备份清理异常，在上面的独立/正式主机回归核查，不把它们算作实窗重复实测。
- Android 未构建、未上真机或模拟器；真实 WebView、系统方向、手势、软键盘、物理键鼠、系统输入法、读屏和 Release/Profile 未测试。没有主线合并、打包或发布。

## 首轮退回后的限定整改

- HTML 引用卡片的「更多」入口使用卡片主题的次前景。浮层、菜单动作、禁用行为和 HTML 作者样式保持原样。验收覆盖正式浅色及深色主题的待核对、已核对和运行中三种状态；主机断言至少 3∶1，打开后取消不重启网页。
- 联合驱动每次从当前文件树按稳定键重新定位，滚动和异步布局后重新获取元素，再做命中检查。已经展开的目录不折叠；重开、逐字节核对和恢复确认断言仍在。
- 启动器会保留输出，明确报告 Flutter 工具退出码；报告缺失、不完整、包含 FAIL，或工具失败都返回非零。正常报告才可能返回 0。独立返回值回归可从实现根目录运行：

      pwsh -NoProfile -File <设计检出>/prototype/acceptance/joint_launcher_check.ps1

  使用设计提交 347bb16498bc9e30b5b429207b2a3d9fe420883b 的对应脚本核对。Windows 关窗进程的观测结果和无障碍日志另行记录，没有放宽联合检查的通过条件。
