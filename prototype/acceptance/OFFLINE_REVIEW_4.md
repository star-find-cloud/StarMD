# 本地 HTML 与 JS 离线运行、文件查看界面 · 验收通过

**通过节点 3，放行 Markdown 正文原位渲染（节点 4）。** Dot 继续使用 GitHub `dot/md-inline-html`，基线为 `e4dc68ce3ad34cef16784ffec4bfab2938d028a8`。下一次只提交[正文原位渲染及其测试](../MD_EDITOR_HANDOFF.md#4-markdown-正文原位渲染)，回报完整 SHA 后等独立验收。此次通过的范围为文件查看与单次离线运行，正文内交互尚待实现。

已从 GitHub 拉取并独立检出该版本。直接父提交为 `587d6f82b1103cd6b34d0460709e919b449e7a16`，包含之前放行的 `d818d03636b314229d982003058c7adf2f395c1f`。本轮差异仅涉及资源查看页、对应界面测试和实现交接。对照本地 master 从共同基线新增的两笔提交，重叠文件为 app/pubspec.yaml，本地修改版本号，协作分支新增依赖。未合并分支。

## 上轮三处问题已解决

| 操作 | 本次结果 |
| --- | --- |
| 延迟完成旧的运行前检查，在此期间返回、刷新并重开详情 | 已显示 new.css 后释放旧检查，仍保留新详情。另测内容完全相同、用户关闭后重开，旧请求也不会再确认、显示过期提示或启动运行。 |
| 先看[旧依赖](win-pass-old.png)，关闭侧栏，在外部将 old.css 改为 new.css，保留脚本引用，再点「查找引用」 | 从[查询列表](win-pass-list.png)进入后直接看到[新依赖](win-pass-new.png)，未额外点击刷新。移除脚本引用后也不再返回旧命中。详情返回仍复用原列表。 |
| 窄窗显示[原文 A](win-pass-before.png)，在外部改为 B，点击「本地依赖」和「离线运行」 | 旧确认被拦截，[更新后的源码和面板内提示](win-pass-notice.png)同时可见。再次点击运行，出现[本次确认](win-pass-trust.png)，确认后[实际呈现 B](win-pass-narrow.png)。 |

审查了运行检查与界面回调。确认前后均核对有效请求、当前详情和快照，检查完成时还核对面板与路由。返回、关闭、重新查找会使原检查失效。独立静态复核与主机会话结论一致。

## Windows 正式入口

从 app/lib/main.dart 的 Windows x64 Debug 调试会话热重载本次 Dart 变更，使用隔离项目。通过 Dart 脚本从文件名搜索进入，核对 Flutter 面板与原生视图截图，未干预浏览器子窗口的可见性。

- 在选座页取消运行后留在源码。重新确认后，[C4、C5 共 76 元](win-pass-first.png)，[加 C6 后 114 元](win-pass-plus.png)，[取消回 76 元](win-pass-minus.png)。再选 C6，[确认三座](win-pass-confirm.png)后[返回改选仍为 114 元](win-pass-back.png)。
- [关闭运行页](win-pass-closed.png)后宿主中只剩 Flutter 视图。重新确认后[新会话从 76 元开始](win-pass-again.png)。原文件使用灰度滤镜，隔离项目中只改 CSS 的[彩色对照页](win-pass-color.png)按自己的样式显示并可选座。
- 保留测试地址 sample.invalid 的请求出现[页面拦截和应用提示](win-pass-csp.png)，[缺目录时提示文件缺失](win-pass-missing.png)。没有访问真实外站，未做网络抓包。临时修改的两个测试文件已还原。

## 主机测试与限制

[上轮命令及五份脚本](OFFLINE_REVIEW_3.md#主机验证与复跑)连同十二份正式测试，以 `--no-pub --concurrency=2 --reporter expanded` 运行。五份脚本与设计提交 `d5548fa7f447f96a4ec4c618d7694a8b29f83654` 的内容逐一比对。95 项通过，1 项因 Windows 符号链接权限跳过。另跑[关闭面板时的延迟检查](close_check_audit_test.dart)四项全过，分别覆盖宽窄布局与单次确认前后。复跑时将新脚本复制至实现分支 app/build/offline-review/，从 app/ 执行下列命令。

```powershell
flutter test --no-pub --reporter expanded build/offline-review/close_check_audit_test.dart
```

两个改动 Dart 文件格式和 git diff --check 通过，分析无错误或警告，有两处 Material 弃用提示。未构建或实测 Android。窄屏为主机 Widget 及 Windows 窗口。调试连接仍保留，Dot 报告的整应用退出异常 `0xE0464645` 本轮未复核，原因未定。关闭和重开单个运行页已单独验证。
