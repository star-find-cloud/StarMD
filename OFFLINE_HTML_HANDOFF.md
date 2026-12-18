# 项目内 HTML 离线运行

## 正式入口

从 Windows Debug 的 `app/lib/main.dart` 打开包含选座样例的临时项目。在文件树或文件名搜索选中 `原型/选座.html`，先进入只读的 HTML 依赖页。点击「离线运行」，读完项目内依赖的信任提示后再确认。取消后仍停留在依赖页，不创建浏览器。运行页返回后重新打开，需要重新确认，交互状态重新初始化。没有接入 Markdown 正文、插入弹窗或新版菜单。

样例来自 GitHub 设计提交 `cc1da92bf3d93b3eab0296408d4e8dc605574dce` 的 `prototype/inline-html/原型/`，包括 HTML、`scripts/seats.js` 和 SVG。复制到临时项目即可，不要合入设计分支。Windows 可用 `flutter run -d windows --debug --no-pub --dart-define=STARMDS_DEBUG_WORKSPACE=<隔离目录的绝对路径>`，不打开用户日常工作区。

验收时确认初始 C4、C5 为 76 元，加 C6 为 114 元，再点一次回到 76 元；重选 C6、确认、返回改选应仍是三座、114 元。检查同目录与跨目录的 CSS、图片和从 CSS 位置引用的图片。关闭后，复查资源文件、原文与编辑状态未被改动。

## 节点 3 复验

- 保持正式入口，首次确认与关闭后重开都检查原生画面、选座和价格变化。不要借助私有窗口类显示内容；Dart/Flutter 的 ready 回调、收到资源请求或仅截 Flutter 图层不能代替原生验证。
- 页面清单显示后，以及信任弹窗打开后，分别把隔离样例里的 a.js 声明替换成 b.js。第一次尝试只刷新；重新核对后再次确认才运行。宿主将已核对的入口字节交给浏览器，不在导航时重新读一份未核对的入口。依赖文件仍按请求在当前授权项目内校验读取。
- 不存在的父目录和不存在的文件都显示缺失；已有非目录父组件、链接及越界仍不允许。仅内嵌允许的图片应无外链提示；数据脚本仍不允许。
- 用受控、无真实网络目标的样例核对连接阻断提示。Windows 订阅浏览器自身的 CSP 审计事件，只把强制阻止的 URL 类事件转换为通用提示，不把地址给 UI，不开启网页消息或放宽连接策略。

## 边界

- 每次运行拥有独立的虚拟地址，宿主拦截请求，只读取已授权项目中的 HTML 入口及受支持的 JS、CSS 和图片。资源仍由浏览器按引用者位置解析，不把项目根路径交给浏览器，也不开监听端口。项目切换失效或退出后不再读取。
- 浏览器直接使用本地响应，不执行外部导航、弹窗、下载、宿主消息或危险权限。Android 在原生 WebView 禁止网络、文件和内容访问；Windows WebView2 使用独立的私有浏览环境、请求及导航拦截、阻断联网的浏览环境参数，并关闭网页到原生的消息和宿主对象。HTML 响应额外施加沙箱和内容策略，不开放连接、框架、子进程或表单提交；仅为离线预览把原页面 CSP 内的本地资源源表达式从 `file:` 映射到该虚拟地址，不修改磁盘原文。
- 测试若需设置站外资源，使用保留的 `.invalid` 站名，不能访问真实外站。检查缺失、项目范围外与无法解析等提示，回到依赖页后检查原件。Windows Debug 要重点核对原生运行、实际资源拦截、关闭再开和内存，不能以 Linux 脚本结果替代。

## 主机验证

```sh
cd app
flutter pub get --offline --enforce-lockfile
flutter test --no-pub --reporter expanded test/{offline_html_session,workspace_resource_ui,workspace_references,workspace_browser,workspace_browser_ui,editor_html_preview,windows_document_workspace,linked_documents,workspace_isolation,nav_protection}_test.dart
```

主机资源层验证读取原版选座页、独立脚本与 SVG；独立 JS 主机样例验证取消、计算、确认和返回改选，不算原生 UI 验收。以注释填充的大页测试已覆盖约 2、8、24 MiB。两轮 Linux 测试进程的全程峰值约 322–388 MiB，含测试框架、造数、解码与输出，不是页面净增内存或手机结论。24 MiB 样例已从响应末尾读到预期文本，处理约 1.26–1.76 秒。响应按需加载，单个响应仍整页保有字节；大页样例未包含复杂 DOM 或大型贴图，不用它推断原生渲染器内存。

本轮不构建 Android，也不使用模拟器、真机、读屏或 Computer Use。Windows 与 Android 的行为和平台覆盖须分别记录。
