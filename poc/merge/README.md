# P0 · 三方合并实验

2026-11-27 在 Windows x64，使用开发机配置的 Flutter 3.50.1、Dart 3.14.0 和 Git 2.47.1.windows.2 运行。三个测试文件共 **11 项通过**。窄屏逐块和宽屏三栏可共同操作一份有状态的 Result；实际暂存和提交的证据来自临时 Git 仓库测试。可运行页面由 P0 的 [Android 宿主](../android_probe/) 接入。

## 复现

从本目录运行，使用已有 SDK 和本机依赖缓存。

```powershell
flutter pub get --offline
dart format --output=none --set-exit-if-changed lib test
dart analyze lib test
flutter test --no-pub --reporter expanded
```

本机实际依赖解析使用已配置 SDK 下的 `dart.exe pub get --offline`，环境变量 `FLUTTER_ROOT` 指向同一 SDK。依赖见 [pubspec.lock](pubspec.lock)。分析命令退出码为 0，有三条 `flutter/material.dart` 弃用提示，分别位于页面、展示单元和 Widget 测试。PoC 沿用宿主的 Material 入口，后续由宿主统一迁移。运行 UI 可在 Android 宿主的入口菜单选择 Merge，也可向 `MergeProbePage(session: ..., path: ...)` 传入三方快照生成的会话。

## 数据流和证据

对原文保留行分隔符，分别计算 Base→Ours 和 Base→Theirs 的行级编辑脚本；按共同祖先的半开行区间分组。两侧独立修改或相同修改自动合并，不同的重叠修改交给用户。一个 stage 缺失用 null 表示。Result 保存在会话的结构化片段中，块内编辑、重置、选择顺序以及撤销与重做均修改同一会话。顺序接受双方时按所选顺序连接原片段字节；用户可在确认前调整没有末尾换行的两段。

| 测试 | 输入与实测判据 |
| --- | --- |
| [会话与算法](test/merge_session_test.dart) · 7 项 | 覆盖基线 §10.2 全部七个输入样例，以及缺失/空 blob、BOM、CRLF、无末尾换行、重复行、中文、emoji、合法标记和含 NUL 输入。250 组固定种子样本检查各侧块可精确拼回输入及单侧修改的合并结果。 |
| [真实 Git](test/real_git_test.dart) · 2 项 | 一组互不重叠修改与 `git merge-file -p` 的 stdout 按字节比较。另建分叉，读取 `git ls-files -u` / `git cat-file blob <oid>`；改变工作树以排除从标记恢复版本的可能；手工编辑、确认、写盘、暂存，检查未合并条目清零、提交父 OID 顺序、HEAD blob、干净工作树和 `git fsck --full`。 |
| [布局与组件](test/layout_test.dart) · 2 项 | 在 1100×850 视口修改多行 Result，检查下一逻辑块的三栏起始位置相等；跳到下一冲突后三栏同步移动。切换 390×760 视口续用同一会话，接受对方、撤销、重做，读取完整结果校验占位未写入。另验证 re_editor 默认控制器将混合 CRLF/LF 重组为 LF，原始会话仍保留原文。 |

## 候选依赖

| 组件 | 官方发布与维护迹象 | 许可、SDK 与平台 |
| --- | --- | --- |
| re_editor | 核查时最新稳定版与实验版均为 0.10.0（2026-07-01）；0.9.0、0.10.0 持续修复 Flutter 兼容、键盘和滚动问题。[发布记录](https://pub.dev/packages/re_editor/changelog) | MIT；分发保留版权及许可文本。包声明 Dart ≥2.17.3、<4.0.0，依赖 Flutter；pub.dev 列 Android/iOS/Windows/macOS/Linux/Web。[包与许可证](https://pub.dev/packages/re_editor) |
| diff_match_patch | 核查时最新稳定版与实验版均为 0.4.1（2021-06-03）。五年多没有新的 Pub 稳定发行，选作小范围隔离试验；后续要保留兼容性回归和替代选项。[发布记录](https://pub.dev/packages/diff_match_patch/changelog) | Apache-2.0；分发保留许可证、适用声明及变更说明。纯 Dart，声明 ≥2.12.0、<3.0.0，Pub 的 Dart 3 向后兼容规则允许本机离线解析。平台标签同上。[包与许可证](https://pub.dev/packages/diff_match_patch) · [Dart SDK 解释规则](https://dart.dev/resources/dart-3-migration#dart-3-backwards-compatibility) |

`CodeEditor` 的公开参数支持只读、换行、行号、滚动控制；`CodeLineEditingController` 提供内容与选区。本次审阅 0.10.0 的公开构造参数和控制器，未找到可在特定两行间插入任意高度纯视觉占位的接口。当前用它展示只读全文件结果；可编辑中栏按块使用 Flutter 输入控件，三个单元在同一布局行，按实际渲染位置绘制连接线并共用一个滚动视口。整篇输出始终从 MergeSession 读取。[组件文档](https://pub.dev/packages/re_editor) · [控制器 API](https://pub.dev/documentation/re_editor/latest/re_editor/CodeLineEditingController-class.html)

## 决策边界

- 可进入下一步验证的是会话驱动的逐块 UI 和结构化结果拼接。行级两方比较复用 diff_match_patch，三方区间分组由本实验实现。独立的 Git Oracle 与固定用例仅为当前试验语料提供证据。
- 当前只支持块内直接编辑。跨块连续选区、编辑后跨块锚点重算、任意行定位、逐行行号以及 Markdown 全文渲染留待 P4/P5。两侧的字符标色按字素保留相同首尾，多个不相邻细改会合并为一段高亮。
- 当前页面整体构建全部宽屏块，模型在调用线程生成；大文件、增量更新和 viewport 虚拟化仍需测量。相异行超过 55,296 的一组两方比较会保守回退为单块。二进制 NUL 被显式拦截；重命名、符号链接与类型识别应由 Git 适配器在构建文本会话前处理。
- 本目录的证据覆盖 Windows 主机 Widget 测试及标准 Git 临时仓库。Android 构建和模拟器执行由宿主分别记录；真实手势和键盘、草稿持久化、仓库指纹复核、写盘后 Index 更新失败的恢复、HTTPS 推送都需独立验收。
