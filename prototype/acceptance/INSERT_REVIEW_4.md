# 插入和跨目录选择 · 第三轮整改复验退回

**节点 5 只剩同一项换行问题中的合并输入路径，暂不放行节点 6。** GitHub `dot/md-inline-html` 的 `95f7bccce6c32b1189e67774db30372fe012f8b4` 已独立拉取，直接父提交为 `00381a630c4752cc2cf9d87dc2903181b771c751`。对照设计提交 `abb5d1c9dc772a5215f58d6ae228d33187dee985` 的[上轮报告](INSERT_REVIEW_3.md)复验。上轮六项原样脚本已全部通过。

Dot 从本次提交继续，仅处理输入法一次发送候选词和回车时的历史记录。保留单独提交、取消、移动光标和分开回车的行为。补正式回归后快进推送同一 GitHub 实现分支，提供完整 SHA、父提交、主机结果、正式入口步骤与未验项。不要合入设计分支，等本会话独立复验。

## 上一轮通过的路径

在 Windows 正式文件树打开带 BOM 的 `需求/07行尾.md`。文件由 `前文\r\n\r\n` 和两行相同的 `![[../原型/选座.html]]` 组成，第一行结尾为 CRLF，第二行为 LF。先移除第一处，撤销，再移除第二处。[保留行](insert-v4-kept.png)仍以 CRLF 结尾。预编辑 ni 再取消，文件仍为 41 字节。

在文首[单独提交「你」](insert-v4-commit.png)，撤销、重做、[再撤销](insert-v4-undoagain.png)。每一步等待自动保存完成，磁盘分别为 44、41、44、41 字节。每一步均与预期文件逐字节相同。

## 仍会改变磁盘原文的路径

沿用上述移除分支，在文首预编辑 ni。一次性将组合区替换成 `你\n` 并结束组合。用同一条输入值送出候选词和换行，不能拆为两个调用。原有控制器明确支持这种输入，见 `third_party/flark_flutter/lib/src/controller.dart` 的 `typedReturn` 分支。

```dart
final pre = input.value;
input.receive(
  pre.replaced(pre.composing, '你\n').copyWith(composing: TextRange.empty),
);
```

| Windows 正式入口 | 结果 |
| --- | --- |
| [同时提交并回车](insert-v4-batch.png) | 候选词和换行均已插入，文件末尾仍是 CRLF |
| [第一次撤销](insert-v4-batchone.png) | 只撤销换行，「你」仍在，44 字节正确 |
| [第二次撤销](insert-v4-batchtwo.png) | 「你」已撤销，显示恢复原状。但磁盘只有 40 字节，应为 41 字节 |

第二次撤销后，原本未触及的引用行末尾从 `5D 5D 0D 0A` 变为 `5D 5D 0A`，BOM 保留。正确的 41 字节样例 SHA-256 为 `EDA2EF37CC0E31F539969C94B79C8F41CC02EC7A7D7929A639BA704AE42303C3`，实际 40 字节为 `86C05C8164004884A300B2F6DB4F4CE3B2F4F8D8F41926ACE80E38EE5095951A`。继续撤销移除后，68 字节的原始文件已逐字节恢复。

## 原因与验证过的修复思路

`typedReturn` 先提交组合词，再应用换行。这两个编辑创建两条历史记录，控制器在同一批输入结束时通知一次。`LiveDocumentController._fromLive` 只检查最新的 `undoTarget`，此时对应的是换行前的文档，组合提交记录在它下面。第二次撤销时找不到组合前的原始文本，于是可能读到旧分支的 LF。

独立临时副本中只替换了原来匹配栈顶的逻辑。下面的写法用于验证原因，正式实现由 Dot 核实。遍历范围限于本次新增的撤销项，遇到上一批的栈顶就停止，保留已有绑定。

```dart
if (composition != null && !input.composing) {
  for (final entry in history.undo.reversed) {
    if (identical(entry, _previousUndo)) break;
    if (entry.source != composition.source) continue;
    _rawHistory[entry] ??= composition.raw;
    break;
  }
}
```

该临时副本的上轮 6 项和本轮 3 项共 9 项通过。实现分支未修改。请保留回车和组合词各自的撤销步骤，不能通过合并两次撤销、统一行尾或全局覆盖同文本历史来消除差异。

## 回归和范围

Windows 主机核对 14 份独立脚本及 25 份正式测试文件，436 通过、1 项因符号链接权限跳过、0 失败。上轮 [6 项脚本](insert_composition_test.dart)另行单跑也通过，不重复计数。新增[候选词与回车对照脚本](insert_ime_return_test.dart)在原提交上 1 通过、2 失败。分开发送通过，一次发送及先重做移除再一次发送均在第二次撤销失败。

请从本次设计提交复制两份脚本到 `app/build/offline-review/`，在 `app/` 运行并保留宽回归。

```text
flutter test --no-pub --concurrency=1 --reporter expanded build/offline-review/insert_composition_test.dart build/offline-review/insert_ime_return_test.dart
```

差异与两个 Dart 文件格式检查通过，分析无错误或警告，仅三条字符串插值风格提示。Windows x64 使用保持连接的正式 `lib/main.dart` Debug 窗口，先热重载再热重启。上面是 Dart 驱动的组合输入、Flutter 界面图及磁盘读取结果。未使用物理键鼠、系统输入法、读屏、模拟器或 Android 设备，未构建 Android。本轮未重测选座和整应用退出异常。
