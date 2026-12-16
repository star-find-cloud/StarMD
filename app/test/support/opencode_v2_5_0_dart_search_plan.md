# 节点 5：纯 Dart 搜索移植与验收

用户已确认搜索用纯 Dart 实现。本决定取代在进程内嵌入 Rust 或用 GitHub Actions 构建库的旧方案。不添加 Rust、FFI、APK 构建、GitHub Actions、运行时下载、Shell 或 rg 可执行文件依赖。OpenCode v2.5.0 的会话注册、工具权限、路径隔离和既有文件撤回均不改。

## 源码依据与边界

- OpenCode 固定提交 `e6b216fd824d02493c7696e0dd012ddead3e6135`：`packages/core/src/tool/plugin/{grep,glob}.ts` 与 `packages/core/src/ripgrep.ts` 定义参数、显式单文件、忽略项、UTF-8 字节坐标、上限与错误。语义参照该版本固定的 ripgrep 16.0.0（`669cb4c755db20b26c3af3d923c042ae224c7496`）及其锁定的 [regex 依赖](https://raw.githubusercontent.com/BurntSushi/ripgrep/16.0.0/Cargo.lock)。
- 正则沿用 Dart 的有序 Thompson 程序，不把模型表达式交给另一套正则语法或回溯引擎。类、模式、标志、Unicode 表和所有读取字符的位置与字节位置区别验证。记录仍不同的模式、编码与错误行为，不用回退实现或静默跳过。
- Unicode 表由官方 16.0.0 UCD 生成，生成器仅用于更新源码，不是应用或构建依赖。随应用资产保留 Unicode 16、ripgrep 和 regex 的许可证文本。
- 路径库参照 [GlobSet](https://raw.githubusercontent.com/BurntSushi/ripgrep/16.0.0/crates/globset/src/glob.rs)、[GitignoreBuilder](https://raw.githubusercontent.com/BurntSushi/ripgrep/16.0.0/crates/ignore/src/gitignore.rs)、[Overrides](https://raw.githubusercontent.com/BurntSushi/ripgrep/16.0.0/crates/ignore/src/overrides.rs) 与 [Ignore 树](https://raw.githubusercontent.com/BurntSushi/ripgrep/16.0.0/crates/ignore/src/dir.rs)。路径模式按 UTF-8 字节匹配；命令行对应的显式模式优先于本地忽略规则，但权限、隐藏项及 Git 元数据排除仍优先于显式模式。授权目录内的 `.git` 或 `.jj` 普通标记可启用本地 Git 忽略；不跟随链接、gitdir 指针或读取全局 Git 配置。普通无版本控制目录继续识别 `.ignore`、`.rgignore`，维持规定优先级。
- 上游在可访问的环境里也会读取 Git 内部和全局排除；本端不读取受保护的 Git 元数据或授权工作区外文件，不将 Android 单文档 URI 作为可遍历目录。非 UTF-8 原始文件名取决于 Dart `dart:io` 的路径表示，不等同于受测的原始文件**内容**字节。平台行为、取消延迟和对比规模独立验收。

## 验收

- 用相同的纯 Dart 公共工具入口运行正则、路径、编码、字节坐标、忽略规则、权限与取消测试；明确列出旧提交失败、新提交通过以及所有未验证项。需要对照时，固定版本 rg 只在主机临时作为对照证据，不随项目提交、打包、不被测试或应用运行时依赖。
- Windows Debug 与三方审查由指定监督会话正式验收同一远端提交。主机测试不当作 Windows Debug 或 Android 实测。不得以搜索修复的局部结果批准节点 6。

### 主机证据

- 用 OpenCode 所列 SHA-256 `54268ab4643c00a290a29b0086066d64b3f56236dd805ec64629a86f9bd29fd0` 核验官方 Linux x64 musl 的 ripgrep 16.0.0 压缩包。正则测试覆盖语法族、无效表达式、固定字面量与大小写、Unicode 与原始字节的交错。固定随机输入独立对照 48 行、28 个匹配行和 35 个实际匹配范围。Unicode 16.0.0 的发布表及 2,938 个简单大小写折叠映射与固定 regex-syntax 的官方源表对照。
- 另一组固定和随机生成的 238 个正则在 91 行的同一文件上与固定 rg 逐项对照，是否拒绝、匹配行号、绝对字节偏移和每个匹配范围均一致；覆盖空匹配、终止符、绝对锚点、可空重复、混合字节/Unicode 优先级及类别运算。
- 路径和忽略规则的 104 组同输入、同参数对照一致（52 个表达式、分别隐藏和不隐藏），覆盖递归重复、字节通配、普通忽略、否定、非法 glob、`.jj` 以及局部损坏规则。受限目录权限另由实际 StarMD 注册器专项测试，不以 rg 的通用权限模型当预期。
- 二进制对照复现了超过首个读块后遇到 NUL 的场景：目录搜索保留已输出的匹配行、停止读到 NUL 的这一块；显式文件搜索保留原字节并继续。文件忽略规则采用逐行严格 UTF-8，损坏行不吞掉后续可用规则，文件开始的 BOM 不当作模式的一部分。
- 当目录可枚举但当前读取规则明确禁止读取本地 `.gitignore`、`.ignore` 或 `.rgignore` 时，`glob` 不读取该规则文件，也不询问新授权。获准读取的其他规则仍生效，普通文件名照常枚举，即使其正文另被禁止读取。真实工具注册器/会话/SQLite 回归分别替换掉会隐藏不同文件的规则文本并验证这些行为，不改变 `grep` 或祖先目录的既有授权边界。
- 路径 POSIX 字符类与内容正则的语法不混用：固定 globset 定义的 12 类按 ASCII 字节扩展，共用于 `glob`、`grep.include` 和本地忽略文件。用同一组文件名验证三入口，以及组合、否定、范围端点、未知类和非 ASCII 文件名。与固定 rg 的补充对照 102 项一致，之前 104 项路径对照结果不变。
- 有 BOM 的输入在解码读取器到达文件结尾时，会把无换行的残行移到报告缓冲区起点；绝对起始锚点据此报告范围，行号和字节偏移不变。保留有换行及普通无 BOM 输入的既有范围结果，文件只含 BOM 时不生成虚假行，后续 U+FEFF 仍是正文。用固定 rg 对照 UTF-8、UTF-16LE、UTF-16BE 的显式文件输入；补充 165 项的行号、偏移、正文与匹配范围均一致。本修复只覆盖解码后残行到达文件结尾的情况，不重现任意底层 I/O 分块。
