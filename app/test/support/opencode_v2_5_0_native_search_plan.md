# 节点 5：搜索后端整改方案

状态：核实源码、现有工具链及构建路线。未添加生产 FFI 依赖、提交工作流、触发外部构建或编译 Windows/Android 制品。当前 Dart 匹配器不能作为正式等价实现或永久默认降级；已通过的建库、写入、恢复不因本方案重开。

## 方案

推荐复用 OpenCode v2.5.0 固定的 ripgrep 16.0.0 Rust 库，通过 Dart FFI 在应用进程内执行匹配，**不移植或执行 rg 二进制，不调用 Shell 或 Git CLI，不增加应用用户审批**。上游 tag 提交是 669cb4c755db20b26c3af3d923c042ae224c7496；按 [Cargo.toml](https://raw.githubusercontent.com/BurntSushi/ripgrep/16.0.0/Cargo.toml) 和 [Cargo.lock](https://raw.githubusercontent.com/BurntSushi/ripgrep/16.0.0/Cargo.lock) 固定 Rust 1.96、edition 2024、grep-regex 0.1.15、grep-matcher 0.1.10、grep-searcher 0.1.18、regex 1.13.2、regex-automata 0.4.19、regex-syntax 0.8.12、ignore 0.4.35、globset 0.4.22 及传递依赖和校验和。

- **实际内容匹配**：从 [固定 matcher 构建分支](https://raw.githubusercontent.com/BurntSushi/ripgrep/16.0.0/crates/core/flags/hiargs.rs) 提取 StarMD 参数相关的默认选项，用原来的 grep-regex 与 grep-searcher 处理可读取的文件字节流，保留原始/转码坐标、BOM、大小写和 literal、终止符、目录与显式单文件的二进制区别。不要假定每一行独立转成 Dart String 后匹配能保留锚点或模式语义。
- **权限和目录枚举**仍归 Dart。Rust 不接受本机文件名、目录、URI 或环境，不打开任何文件。Dart 只为一个已经授权且校验实际路径的候选提供受控读回调；返回的行、偏移和范围由 Dart 校验并复用已有输出。调用与读回调放在所属 worker isolate。取消让本次数据提供者和结果回调停止；返回前等待实际 I/O 和 native 持有资源释放，不用取消信号假装已退出。单次原生编译或匹配不能等同于上游子进程的强制终止；用恶劣但合法的模式和大输入测试取消时延，不在仍运行时释放 FFI 指针或假报 30 秒硬停止。
- **glob 和忽略**：原版 globset、ignore 的规则构建器只用已经授权的模式文本；禁止让原生 walker 自行探查工作区或主目录。普通目录的 .gitignore 不等于有 Git 工作树；.ignore/.rgignore 仍生效；仅在授权项目边界判断工作树、嵌套根和祖先规则，禁止借 gitdir、链接或全局配置越权。用 [GitignoreBuilder](https://docs.rs/ignore/0.4.35/ignore/gitignore/struct.GitignoreBuilder.html) 按授权路径和来源匹配，保留用户范围与 Git 元数据保留。
- **最小 C ABI**：版本查询、构建/释放 matcher、查询单文件、构建/释放 ignore 规则、匹配候选。参数使用长度明确的 UTF-8/字节数组、显式状态和原始范围；错误区分模式不合法、后端不可用、I/O 失败及取消，不给未经验证的平台暗中换回子集。句柄有唯一所有者，Rust panic 不跨 FFI，buffer 由分配方释放。
- **可达与不可达**：中文属性、POSIX 类、复杂字符集、扩展模式和原生合法转义用固定引擎覆盖，不按复现表达式分别补丁。未授权的主目录全局忽略、其他机器和用户未授予的 Android SAF 树仍不接；Android 单文档 URI 不变成可遍历项目。平台能力独立验收，不将 Windows 结果推成 Android 实测。

## 构建路线（计划命令，尚未执行）

当前指定 Dot Cloud 没有 rustc/cargo、Android NDK 或 MSVC；StarMD 当前也没有已配置工作流。优先使用获准的隔离 GitHub hosted runner，构建工具仅存在于远程构建器，不装用户本机，不动 master，不升级当前 Flutter/SQLite，不在应用运行或首次搜索时下载。

1. 在获准分支实现一个小型 cdylib bridge，使用精确版本和锁文件并比对上游依赖图。独立 CI 从固定源构建并记录 Rust、链接器/NDK 版本、目标三元组、ABI 版本、源码 SHA 和各二进制 SHA-256，先跑合约和拒绝越权的测试。发布应用前保留许可和可重复构建证据。
2. Linux x64：Ubuntu runner 运行 cargo +1.96.0 test --locked，再运行 cargo +1.96.0 build --locked --lib --target x86_64-unknown-linux-gnu。用产生的 libstarmd_search.so 在指定 Dot Cloud 独立验收，不从 runner 镜像推断最老 glibc 兼容性。
3. Windows x64：windows-2025/MSVC runner 运行 cargo +1.96.0 test --locked 和 cargo +1.96.0 build --locked --lib --target x86_64-pc-windows-msvc。检查 DLL 的位数、ABI、导出和依赖；通过现有 CMake bundle 安装已验哈希的库，从应用受控路径加载，不搜索 CWD/PATH。详见 [Flutter/Dart FFI](https://docs.flutter.dev/interop/bind-native-code)。监督方用实际 Windows Debug 复验，不需要改系统 SQLite。
4. Android 只编 ARM64 库：Ubuntu 构建器的现有 NDK r29 候选为 29.0.14206865，按 StarMD 实际 minSdk 选择对应 aarch64-linux-android<API>-clang；将其设置为 CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER，再运行 cargo +1.96.0 build --locked --lib --target aarch64-linux-android。核对 ELF、依赖与 PT_LOAD 对齐；未来 Android 打包获准时，已核对的 libstarmd_search.so 走 [Gradle 的 jniLibs ABI 路径](https://developer.android.com/studio/projects/gradle-external-native-builds#jniLibs)。本节点不构建 Flutter APK，不启模拟器或连设备。[NDK 交叉链接说明](https://developer.android.com/ndk/guides/other_build_systems)。
5. 如获准用 Actions，只在指定开发分支且搜索桥相关文件变化时触发；标准隔离 runner，最小 contents: read 权限，不用个人 secrets，不发 release/包。一个全新的 workflow_dispatch 不能在不改默认分支的情况下假定可用，参见 [GitHub 的默认分支条件](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#workflow_dispatch)。可用获准的开发分支 push 触发，或由用户提供已有获准的隔离构建器。普通 Git 推送权限并不证明 Workflows 写入/Actions 运行/制品读取权限；发现限制就报告，不绕过，也不改 master。

## 复验

- 固定 tag 的 rg 16.0.0 仅作为独立测试 oracle，不随应用分发。用同一临时普通目录和 Git 工作树、实际读权限、同一参数矩阵比对文件集合、限制、偏移/编码/行结束、错误和取消：包括中文 Han、POSIX 类、合法转义、扩展正则、类运算、CRLF/空行、无 Git 的 .gitignore、嵌套根。本机 15.2 可辅助对照，不冒充固定版本。
- 分开证明 Linux 的真实 so、Windows Debug 的真实 DLL、Android ARM64 的构建和适配边界；当前未获准 Android 设备验证，不能申报在手机可用。证明无 git.exe/rg.exe/Shell 运行依赖，未授权目录不能被引擎自行打开。已有写入/断流/撤回和 SQLite 验收不回退。
- 外部构建和将新 native 依赖随应用分发需要开发者授权。本方案不等于原生引擎已有制品，更不等于节点 5 放行。
