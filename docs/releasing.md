# LyAudio 发布

当前 Windows 和 Android 产品共用 `desktop/pubspec.yaml` 中的版本号。Windows 分发完整的 x64 ZIP，解压后运行 `LyAudio.exe`。使用手机作为 Windows 麦克风时，电脑还需要安装 README 中指定的 usbip-win2 驱动。

1. 更新 `desktop/pubspec.yaml` 的版本号和构建号，例如 `0.3.1+5`。
2. 在对应提交上推送匹配的标签，例如 `lyaudio-v0.3.1`。标签中的版本号必须与上述文件一致。
3. 在 GitHub Actions 查看 **LyAudio Windows and Android**。工作流测试并构建两端，校验 Windows 目录和 APK 签名后创建 GitHub Release 草稿，附上 `LyAudio-Windows-x64-<版本>.zip`、Android APK 和 `SHA256SUMS.txt`。草稿说明包含下载指引和自上个版本以来自动生成的 PR 列表。
4. 检查草稿资产，补充面向用户的更新说明后发布。

**LyAudio Windows and Android** 也会在产品代码合入 `main` 后运行，提前发现发布构建问题，并预热 PR 和标签构建使用的 Flutter、Gradle 和 Cargo 缓存。Flutter SDK 和 Gradle 缓存只由 `main` 写入，其他分支只读。Windows 的耗时主要在解压，因此直接下载 SDK 并只解压桌面构建所需的部分，仅缓存编译后的 Flutter 工具。需要预验安装包时，可从该运行或手动运行的 Artifacts 下载 ZIP 和 APK，分支产物保留 7 天，标签产物保留 30 天。

PR 和发布共用 `.github/workflows/checks.yml`，并行运行三个作业：

- `rust`：Rust 格式和 Windows 原生音频测试。
- `flutter`：Dart 格式、静态分析和 Flutter 测试。
- `android-protocol`：用 JDK 17 运行协议和发现用例，在 `desktop/android` 下可通过 `./gradlew --project-dir protocol-tests test` 单独运行。如果 `app/src/test*` 下有 Android 专属单测，再运行 `:app:testDebugUnitTest`。

**PR checks** 另外用 actionlint 和 ShellCheck 检查工作流与发布脚本。发布工作流同时进行双端打包和产物校验，并通过 `:app:testReleaseUnitTest` 对发布变体运行单测；检查和打包全部通过后才创建 Release 草稿。

Flutter 版本在 `.github/actions/setup-flutter/action.yml` 中统一设置。升级时同时更新其中 Windows 压缩包的 SHA-256。升级后如果 Flutter 默认的 NDK 版本有变，同步更新 `release.yml` 中的 `NDK_VERSION`；不同步时构建仍会成功，只是会多下载一次 NDK。

## Android 签名

在仓库 Actions secrets 中配置以下值后，工作流用正式密钥重新签名 APK，输出 `LyAudio-Android-<版本>.apk`，并核对证书 SHA-256 指纹为 `F833035966DD83024AA58DC7A09304EF4ABC35519152E9C82A8906B303ACBACF`，指纹不符时构建失败。

| Secret | 内容 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | 正式 keystore 文件的 Base64，例如 `base64 -w0 release.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | keystore 密码 |
| `ANDROID_KEY_ALIAS` | 签名密钥别名 |
| `ANDROID_KEY_PASSWORD` | 密钥密码，与 keystore 密码相同时可不配置 |

未配置时 APK 保留 Gradle 开发签名，文件名为 `LyAudio-Android-<版本>-dev-signed.apk`，工作流给出警告。开发签名的 APK 不能覆盖安装正式版。每次运行都会用临时密钥自检签名脚本 `scripts/sign-android-apk.sh`。
