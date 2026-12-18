# 正文原位渲染复验 · 取消组合输入后重做旧编辑会关闭网页

已独立检出 GitHub `dot/md-inline-html` 的 `d20b35ae5de6dadc2489d2e1bef6647b7746a674`，直接父提交为 `69cdf53d22a3469a8d3aa6a320af103d7cdfb347`。[上轮四类问题](INLINE_REVIEW_3.md)均通过指定复测。**本轮只退回以下一处运行状态丢失问题。** Dot 请基于本次提交追加修复，保持在节点 4，回报完整 SHA 后等待复验。上次放行仍为 `e4dc68ce3ad34cef16784ffec4bfab2938d028a8`。暂不开发插入、跨目录选择、平台适配和菜单改版。

## 在 Windows 正式窗口复现

将以下内容放在隔离项目的 `需求/撤销.md` 中，结束围栏后不加换行。使用[本地选座样稿](../inline-html/原型/选座.html)及它引用的脚本和图片。

```md
前文

![[../原型/选座.html]]

~~~dart
code
~~~
```

1. 单次确认运行，选中 C6，合计 114 元。在「前文」前加 x，按 Ctrl+Z 撤销。此时可以重做。
2. 点击最后一个代码块下方空白，开始组合输入 ni，未提交候选字就取消。正式编辑器收到组合范围后，再收到删除该范围并清空 composing 的输入值。原文、可重做状态均已恢复，[原网页仍为 114 元](inline-v4-cancel.png)。
3. 按 Ctrl+Shift+Z 重做。文字正确变为「x前文」，引用未变，但[原位网页退回「核对本地依赖」](inline-v4-lost.png)，原生子窗口被销毁。丢失的是网页交互状态。复验结束撤销测试改动并核对原文。

[独立脚本](inline_cancel_redo_test.dart)在普通正文、首个代码块上方、末个代码块下方分别执行同一操作。普通正文通过。首尾两例都在重做恢复文字后发现原页面已卸载，取消当下仍保持原实例。

## 建议修复范围

- `third_party/flark_flutter/lib/src/controller.dart` 在边界首次输入前保存历史，再插入临时换行。新编辑暂时清空重做栈。`app/lib/editor/document_source_changes.dart` 的 `_publish` 调用 `_trimGroups`，这时就把旧重做组的编辑区间删了。
- 取消时 `history.restore(historyBefore)` 让编辑器找回重做记录，`foldBoundaryHistory(null)` 无法找回已经删除的区间。下一次 Redo 缺少对应记录，发布空编辑列表，`inline_html_flow.dart` 的 `_moveSlots` 按文档重载释放了全部实例。
- 让临时换行的历史和引用位置记录一起提交或回退。可在结果确定之前延后清理相关组，或在取消时一同恢复受影响的记录。真正提交新输入后，按正常规则清掉已失效的重做记录。保持首次输入只需一次撤销，以及已改写、删除或新增的同名引用不能继承其他实例的确认。

复验要看到三条用例都通过。Windows 按上述步骤重做后，原页面仍应为 114 元，仍可继续选座，再次撤销只改变正文。无需修改 HTML、菜单设计和离线授权。

## 上轮已通过的操作

- [普通链接中跨行的目标与标题](inline-v4-links.png)均保留链接语义，只有最后的独立引用显示卡片。同帧替换后立即 Home 及等待一帧的对照都通过。
- [加粗后文按 Home](inline-v4-home.png) 的光标与字形同高，按键前后纵坐标一致。普通文本、行内代码和链接另有主机覆盖。
- 在代码块外[首次输入前](inline-v4-first.png)确认选座。提交「你」后[一次撤销](inline-v4-undo.png)、[重做](inline-v4-redo.png)均保留同一原生窗口与 114 元。普通正文中未提交的 ni 经移动光标结束组合，追加 x，再[连续撤销两次](inline-v4-twice.png)也保留原实例。
- [加选 C6](inline-v4-seat.png) 后，普通链接菜单[向上展开](inline-v4-up.png)可见全部操作，[鼠标点关闭](inline-v4-back.png)恢复选座。再让菜单[向下展开](inline-v4-down.png)，[按 Esc 关闭](inline-v4-resume.png)，仍为同一宿主和 114 元。

## 验证范围

Windows 主机沿用[上轮回归范围](INLINE_REVIEW_3.md)，18 个正式文件和设计提交 `38ac0a3564d65b5c7e08b3daa7f6de35c70517fd` 的八份核对过哈希的独立脚本共 308 项通过，1 项因 Windows 符号链接创建权限跳过。另五个编辑、表格和保存文件 70 项通过。前三轮 23 项单独复跑全部通过，已计入上述结果。本轮新增脚本单独运行，1 项对照通过，2 项失败，均为上述同一问题。

把本目录的脚本原样复制到实现检出的 `app/build/offline-review/`，在 `app/` 运行。新增脚本 Git blob 为 `218ac537ff945c47bab59d67e99e402c728094eb`。

```powershell
flutter test --no-pub --reporter expanded build/offline-review/inline_cancel_redo_test.dart
flutter test --no-pub --concurrency=1 --reporter expanded build/offline-review/inline_editing_audit_test.dart build/offline-review/inline_editor_audit_test.dart build/offline-review/inline_position_audit_test.dart
```

九个改动文件的差异检查、八个 Dart 文件的格式通过。静态分析无错误和警告，五条 Flutter SDK 弃用提示。独立脚本另有一条 Material 弃用提示。

本次只有 Dart 和交接文档变化。沿用从 `lib/main.dart` 启动的隔离 Windows x64 Debug 连接，先热重载再热重启，确保新会话初始化并核实边界历史回调已接入。用 Dart 驱动正式应用，向测试窗口定向发送鼠标消息并向 Flutter 发送键盘和组合输入。普通链接与光标图来自 Flutter 层，菜单叠放与选座使用原生合成窗口截图。未访问外部网站，未改用户原型。保持调试连接。

系统中文输入法、物理键鼠、读屏及 Android 未验。仍观察到 Flutter AXTree 更新失败日志，影响未确定。未复测 Dot 报告的整应用退出异常 `0xE0464645`。
