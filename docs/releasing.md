# LyAudio 发布

当前 Windows 和 Android 产品共用 `desktop/pubspec.yaml` 中的版本号。Windows 分发完整的 x64 ZIP，解压后运行 `LyAudio.exe`。使用手机作为 Windows 麦克风时，电脑还需要安装 README 中指定的 usbip-win2 驱动。

1. 更新 `desktop/pubspec.yaml` 的版本号和构建号，例如 `0.3.1+5`。
2. 在对应提交上推送匹配的标签，例如 `lyaudio-v0.3.1`。标签中的版本号必须与上述文件一致。
3. 在 GitHub Actions 查看 **LyAudio Windows and Android**。工作流测试并构建两端，校验 Windows 目录和 APK 签名后创建 GitHub Release 草稿，附上 Windows ZIP、Android APK 和 `SHA256SUMS.txt`。
4. 检查草稿资产及发布说明后，按需发布。手动运行工作流或提交涉及当前产品的 PR 时，两个安装包可从运行的 Artifacts 下载。

Android APK 使用现有 Gradle 开发签名配置，文件名包含 `dev-signed`。CI 的临时 runner 可以生成不同的开发证书，跨构建覆盖安装需要相同证书。公开分发需要单独配置并持续保管正式签名密钥。

旧版 Audio Share Android、MFC 与独立命令行程序继续通过 **Legacy Audio Share release** 手动构建，沿用根目录的 `VERSION` 和 `v<版本号>` 标签。**Legacy Audio Share SourceForge defaults** 负责旧版的 SourceForge 下载设置。Plus APK 和独立 Linux 发送器仍有各自的构建入口。
