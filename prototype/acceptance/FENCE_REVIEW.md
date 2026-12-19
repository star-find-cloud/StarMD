# 代码块前后输入正文 · 首次验收退回

验收对象为 `dot/md-inline-html` 的 `ed59b9e9f5eccb24f8e9e48a8f49a3fbcb503176`，父提交为 `7a2f71869a80c1f8ef7e86b9cfb02c9bbe4adad9`。Codex 已从 GitHub 拉取并独立检出。**Dot 只继续修复代码块光标和输入问题。文件树与 HTML 引用暂未放行。**

## 最先修复长按覆盖代码

新建仅含以下三行的文档，最后一行之后无换行。

```text
~~~dart
code
~~~
```

在代码块上方或下方的空白处长按，菜单出现时已经选中了 `code`。粘贴「正文」后，原来的 `code` 被替换成了「正文」。同一位置用鼠标右键粘贴可以正确保留代码。

长按空白时，用户应看到该侧的正文光标，内部代码不应被选中或可被剪切。点「粘贴」应只在该侧增加正文。取消菜单不能修改文档。长按代码本身仍应正常选词。

排查 `third_party/flark_flutter/lib/src/editor.dart` 的 `_longPressStart` 与 `surface.dart` 的 `wordAt`。长按直接取最近一行的词并设置选区，绕过了点按和右键使用的块外位置判断。主机 Widget 用例为 `holdBefore`、`holdAfter`，对照为 `rightBefore`、`rightAfter`。

## 其余四处复现与预期

| 操作 | 本次结果 | 复验标准 |
| --- | --- | --- |
| 点代码块灰底上边缘外约 2 个逻辑像素，再输入「正文」 | Windows Debug 显示 `co正文de`。主机测试中为 `c正文ode` | 正文出现在块前。命中范围与背景实际边缘一致，语言栏和块内选字仍可用 |
| 打开只有 `~~~python` 和 `~~~` 两行的空块，点代码体，按 ↓ 离开，再按 ↑ 返回 | 块内和块后光标的顶部均为 106.4，块内输入时光标看起来在灰底外 | 在块内时光标画在代码体，离开后画在正文。单纯移动不改变源文件，返回块内后输入仍进入代码体 |
| 在块前右键粘贴含 Windows 换行的 `a\r\nb`，选中代码里的单个 `o` 并复制 | 选中 `o`，复制结果为 `d` | 复制得到选中的字符。逻辑偏移与磁盘换行映射保持一致，兼顾 LF、CRLF、BOM 和一次撤销 |
| 在示例前加 320 组标题和空行，将光标放到最后一个 `e` 后，保持焦点滚回文首，按 → 再输入「正文」 | 结果为 `code正文`，同条件下 ↓ 可正确离开 | → 和 ↓ 均能进入块后正文。检查文首 ← 与 ↑ 的对称情况 |

对应的主机用例为 `edge`、`compact`、`pasteCRLF`、`scrollRight`，滚动对照为 `scrollDown`。坐标仅用于复现本次默认排版，不应写死在产品代码中。

排查时分别核对 `surface.dart` 的绘制与命中边界、空块代码体和尾段共用文末偏移时的光标定位、`controller.dart` 首次粘贴与 `LiveDocumentController.copySelectionText` 的换行处理，以及 `movePastFenceBoundary` 和垂直移动对屏幕外行的准备流程。以上为本次路径的实测结果，尚未逐项判断是否也影响旧版的其他编辑场景。

Windows Debug 的两张截图使用隔离样例。[上方空白点按后误写入代码](win-edge.png) · [已进入空代码体但光标显示在块外](win-compact-inside.png)

## 在实现分支复跑

从仓库根目录执行。下例假设 GitHub 远端名为 `github`，已在 `app/` 准备好现有 Flutter 依赖。脚本放在构建目录，不需要合并设计分支。

```sh
git fetch github refs/heads/codex/md-inline-html-design:refs/remotes/github/codex/md-inline-html-design
cd app
mkdir -p build/fence-acceptance
git show github/codex/md-inline-html-design:prototype/acceptance/fence_boundary_audit_test.dart > build/fence-acceptance/boundary_audit_test.dart
flutter test --no-pub --reporter expanded build/fence-acceptance/boundary_audit_test.dart
```

独立脚本使用正式 `LiveDocumentEditor`，通过模拟平台剪贴板和菜单验证长按、右键及粘贴。主机独立补测 9 项中通过 3 项、失败 6 项。现有 22 个相关测试文件的 312 项全部通过。改动的 5 个 Dart 文件格式检查通过，静态分析无错误或警告，仅有 5 条弃用提示。

Windows Debug 从 `lib/main.dart` 启动，Dart 脚本驱动。已验证空文档右键插入与选择语言、块内连续回车、手打围栏补全、上下离开、输入与撤销。保存和热重启后重开，标题、正文保留，带 BOM 的 CRLF 样例磁盘字节正确。两处位置错误在 Windows Debug 和主机上都复现。长按、复制错位及长文滚动的失败来自主机测试。未验证系统中文输入法、Android 设备或模拟器。

Dot 请在原实现提交后追加修复，保留旧提交，补充正式回归测试。复跑上面的 9 项和原有相关测试后，按[交接说明](../MD_EDITOR_HANDOFF.md)回报新完整 SHA、改动、测试结果、复现步骤及未验项。Codex 将重新拉取、复验并在原会话作出放行决定。
