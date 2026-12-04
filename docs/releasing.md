# LyAudio 发布

当前 Windows 和 Android 产品共用 `desktop/pubspec.yaml` 中的版本号。Windows 分发完整的 x64 ZIP，解压后运行 `LyAudio.exe`。使用手机作为 Windows 麦克风时，电脑还需要安装 README 中指定的 usbip-win2 驱动。

1. 更新 `desktop/pubspec.yaml` 的版本号和构建号，例如 `0.3.1+5`。
2. 在对应提交上推送匹配的标签，例如 `lyaudio-v0.3.1`。标签中的版本号必须与上述文件一致。
3. 在 GitHub Actions 查看 **LyAudio Windows and Android**。工作流测试并构建两端，校验 Windows 目录和 APK 签名后创建 GitHub Release 草稿，附上 Windows ZIP、Android APK 和 `SHA256SUMS.txt`。
4. 检查草稿资产及发布说明后，按需发布。需要预验安装包时，可手动运行该工作流，从 Artifacts 下载 ZIP 和 APK。

产品 PR 运行 **PR checks**，并行检查 Rust 和 Dart 格式、运行 Windows 原生音频测试、Flutter 测试和 Android JVM 单测。协议和发现用例使用 JDK 17，在 `desktop/android` 下可通过 `./gradlew --project-dir protocol-tests test` 单独运行。如果 `app/src/test*` 下有 Android 专属单测，PR 改为通过 `:app:testDebugUnitTest` 一起运行两类用例。发布工作流执行完整双端编译、静态分析、打包及产物校验，并通过 `:app:testReleaseUnitTest` 对发布变体运行单测。

Android APK 使用现有 Gradle 开发签名配置，文件名包含 `dev-signed`。CI 的临时 runner 可以生成不同的开发证书，跨构建覆盖安装需要相同证书。公开分发需要单独配置并持续保管正式签名密钥。
