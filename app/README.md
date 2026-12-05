# StarMD 正式 Flutter 工程

Android 优先，独立于 `../poc/`。使用现有 Flutter 3.50.1 / Dart 3.14.0 与 Android 工具链，不创建演示仓库。

```powershell
flutter pub get --offline --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test integration_test
dart analyze
flutter test --no-pub
./tool/test_android.ps1
./tool/build_verified.ps1
./tool/build_verified.ps1 -BuildMode release
```

系统盘空间不足时，为当前进程设置 TEMP/TMP 指向已有的 `E:\starMD\.gradle-local\temp`。构建脚本使用已配置 SDK/JBR/Gradle 缓存及 Flutter 镜像；生成 debug 签名 APK，不能作为商店发行签名。

`-BuildMode release` 生成 AOT Release 模式 APK，并验证应用不可调试及包含 `libapp.so`；当前 release 构建仍沿用工程已有开发签名，用于设备验收，未配置商店发行证书。

设备测试使用上述脚本显式传入 Gradle 属性，并在安装前检查独立 `dev.starmd.app.integration` 应用 ID。不要直接运行普通 Flutter 设备测试命令，以免其安装生命周期影响正式文档。

Android 的 ARM64 和 x86-64 APK 随包携带 Wiki 使用的 `libsqlite3.so`。更新 `sqlite3` 依赖时，将同版本发布的 `libsqlite3.arm64.android.so` 和 `libsqlite3.x64.android.so` 分别放入 `android/app/src/main/jniLibs` 对应 ABI 目录并命名为 `libsqlite3.so`，使用该版本 Dart 包内 `lib/src/hook/asset_hashes.dart` 的 SHA-256 校验原件。当前二进制来自 [sqlite3 3.5.2](https://github.com/simolus3/sqlite3.dart/releases/tag/sqlite3-3.5.2)。

当前功能：管理工作区与切换、系统选择器导入 Markdown、HTTP(S)/SSH Clone、快进 Pull、重名保留、文件树与搜索、单一即时编辑、长按/右键插入表格/代码块/引用、Markdown 表格和围栏自动识别、围栏回车补全与代码高亮、LF/CRLF/CR 保真、显式安全保存、Init/Status/Diff、逐文件暂存和取消暂存、从当前 Index 本地提交、最多 50 条第一父提交历史。提交身份每次显式填写。

当前限制：文件重命名/删除、自动保存、杀进程草稿恢复、Push、合并与 AI 尚未交付。Git 凭据仅本次使用；SSH 需选择公私钥并核对可信 SHA256 主机指纹。HTTP 仅匿名，HTTPS 可填写用户名/令牌。不要把进程内保留草稿理解为已落盘。实际范围与待验项见 [远程验收](../docs/GIT_REMOTE_ACCEPTANCE.md)。

本机测试通过不代表设备输入法、16 KiB 原生兼容、远端认证或发布验收通过。具体结果见[正式离线验收](../docs/FORMAL_OFFLINE_ACCEPTANCE.md)。
