# Android 编辑器 profile 对照

从组合宿主目录运行，使用已有 Flutter SDK 与授权的 Android 真机。

```powershell
flutter drive --profile --no-pub -d KFHEAI65A6KF5PEM --driver=test_driver/editor_profile_driver.dart --target=integration_test/editor_profile_test.dart
```

本机 Flutter 3.50.1 的 `flutter test` 不支持 `--profile`。此处采用 SDK integration_test 提供的 integrationDriver，通过 `flutter drive` 启动设备上的测试入口。设备 ID 按 `adb devices -l` 的实际输出替换。

宿主驱动会将设备 reportData 写到 `build/profile-results/editor_profile_results.json`。退出码决定完整套件是否通过。失败时也保存此前完成的测量，缺失项目仍属未完成。单组超时 10 分钟，驱动总等待 65 分钟。

共六组，分别是 livemd 和 Flark 的 10 KiB 密集文档、100 KiB 密集文档、100 KiB 中文段落。每组统一在标题正文起点 UTF-16 偏移 3 输入，每次输入后校验全文与已绘制文字。一次预热后计量 20 次。Flark 显式放宽公开原位阈值，保持 rendered 模式。

inputToPumpP95Ms 记录合成输入通道投递至 Widget pump 的耗时。caseBuildP95Ms 和 caseRasterP95Ms 来自整项测试的 FrameTiming，包含初始化及光标动画帧，帧计数为零时对应统计值为 null。RSS 为当前进程的采样值，maxObservedRssBytes 是采样期间观察到的最大值。物理键盘、输入法候选窗和屏幕实际呈现延迟需独立测量。
