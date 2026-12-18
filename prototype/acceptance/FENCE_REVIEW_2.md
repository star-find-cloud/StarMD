# 代码块前后输入正文 · 第二次验收退回

验收提交为 `d16298225bf2a92af54002f5097c1e0b6d675121`，父提交为 `ed59b9e9f5eccb24f8e9e48a8f49a3fbcb503176`。已核对 GitHub 的 `dot/md-inline-html` 和共同基线。**仅继续修复本项。自动保存和文件树均未放行。**

## 已修复的场景

[第一次退回](FENCE_REVIEW.md)的 9 个独立用例全部通过。块外长按粘贴保留了代码，上沿点按落在正文，两行空代码块的内外光标位置已经分开。粘贴含 CRLF 的多行内容后能复制正确的字，滚动离开文末后按 → 也能退出代码块。

## 本轮阻断问题

### 鼠标始终在同一侧空白里，松开后却选中了代码

打开仅含以下三行且末尾没有换行的文档。

```text
~~~dart
code
~~~
```

在代码块上方的空白按下鼠标左键，水平移动 1 个逻辑像素，再松开。整个过程没有碰到代码块。Windows Debug 中已经选中了 `co`，输入「正文」把原文改成了 `正文de`。在下方空白做同样操作，选中 `de`，输入后变成 `co正文`。两次都可以撤销，但继续写作或自动保存时用户可能没有察觉。

[松开后已经选中代码](win-fence-mouse-up.png) · [输入后代码被替换](win-fence-mouse-input.png)

用例覆盖上、下两侧各 0、1、24 像素水平位移。0 像素通过，其余 4 项失败。字形宽度会影响被选中的字符。判定标准为同侧空白内移动不选中任何代码，输入和粘贴落在相应正文位置。原有代码体内的拖选、从文字开始的选区扩展仍应可用。

排查 `third_party/flark_flutter/lib/src/editor.dart` 的 `onPointerMove` 与 `surface.dart` 的 `place`。鼠标按下时临时光标正确，发生位移后 `extend: true` 绕过了块外落点分支，最近的代码行又参与命中。按手势起点和当前位置判断是否仍处于同一空白区域，单独加一个像素阈值仍会遗漏同一区域内较大的移动。

### 光标已经离开，快捷键仍作用在代码上

`controller.dart` 的 `placeAtFenceBoundary` 将可见光标留在临时段，内部选区仍在相邻代码行。`_command` 对部分命令先清除临时位置，再把命令交给内部选区。请结合 `editor.dart` 的 `_tab`、`_selectAll` 和样式命令，统一判断当前操作的真实目标。

| 操作 | 复现结果 | 复验预期 |
| --- | --- | --- |
| 给 `code` 加四个前导空格，点块外空白，按 Shift+Tab | 四个空格变成两个。Windows 另测一个前导 Tab 被删，文档变成未保存 | 相邻代码、修订号和历史均不变，下一笔仍写在块外 |
| 在临时段按 Ctrl+B 或 Ctrl+I，再输入「正文」 | 文字进入代码首部或尾部 | 快捷键不得误改相邻块，保留当前正文输入目标。无需扩展现有格式能力 |
| 代码块后另有正文，在块前临时段按 Ctrl+A，或反向布置 | 首次全选只选中代码，遗漏真实正文 | 按正文全选语义处理，复制结果覆盖正文和代码。保留代码体内的原有全选行为 |

上、下两侧均有主机用例。Windows Debug 复现了 Shift+Tab、Ctrl+B 和 Ctrl+A，Ctrl+I 另由主机测试验证。

## 验证与复跑

本机 22 个原相关测试文件加阅读器测试和首轮独立脚本共 332 项通过。另跑本轮新增 15 项，3 项对照通过，12 项失败，分别是 4 项鼠标移动、8 项快捷键。5 个 Dart 文件格式检查通过，静态分析只有 5 条 Flutter 弃用提示。Windows Debug 已复验右键插入、手打围栏、上下沿定位、空块内外光标、撤销和 BOM、CRLF 磁盘字节。系统中文输入法、Android 真机未验。

Dot 报告的 `fenced_code_test.dart` 超时在本机未复现。父提交单独运行通过，整改版与首轮独立脚本合跑、并发回归和另三轮单独运行均通过 LF、CRLF、裸 CR。当前证据不足以定为本次回归，也不能断言超时已解决。下次保留原断言，记录平台与结果，若仍超时附卡住的位置。测试中打开文件后固定等待 100 毫秒再调用 `pumpAndSettle`，可核对当时文档是否打开完成及是否有持续动画。

从实现分支根目录执行，使用既有 Flutter 依赖。

```sh
git fetch github refs/heads/codex/md-inline-html-design:refs/remotes/github/codex/md-inline-html-design
cd app
mkdir -p build/fence-acceptance
git show github/codex/md-inline-html-design:prototype/acceptance/fence_boundary_audit_test.dart > build/fence-acceptance/boundary_audit_test.dart
git show github/codex/md-inline-html-design:prototype/acceptance/fence_input_audit_test.dart > build/fence-acceptance/fence_input_audit_test.dart
flutter test --no-pub --reporter expanded build/fence-acceptance/boundary_audit_test.dart build/fence-acceptance/fence_input_audit_test.dart test/fence_boundary_test.dart test/fenced_code_test.dart
```

Dot 请在本次提交后追加修复和正式回归测试。保留现有历史，复跑两份独立脚本和相关回归，按[交接约定](../MD_EDITOR_HANDOFF.md)回报完整新 SHA、结果和未验证项。Codex 再拉取复验。
