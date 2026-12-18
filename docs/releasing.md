# LyAudio 发布

当前 Windows 和 Android 产品共用 `desktop/pubspec.yaml` 中的版本号。Windows 分发完整的 x64 ZIP，解压后运行 `LyAudio.exe`。使用手机作为 Windows 麦克风时，电脑还需要安装 README 中指定的 usbip-win2 驱动。

1. 更新 `desktop/pubspec.yaml` 的版本号和构建号，例如 `0.3.1+5`。
2. 在对应提交上推送匹配的标签，例如 `lyaudio-v0.3.1`。标签中的版本号必须与上述文件一致。
3. 在 GitHub Actions 查看 **LyAudio Windows and Android**。工作流测试并构建两端，校验 Windows 目录和 APK 签名后创建 GitHub Release 草稿，附上 `LyAudio-Windows-x64-<版本>.zip`、Android APK 和 `SHA256SUMS.txt`。草稿说明包含下载指引和自上个版本以来自动生成的 PR 列表。
4. 检查草稿资产，补充面向用户的更新说明后发布。

**LyAudio Windows and Android** 也会在产品代码合入 `main` 后运行，提前发现发布构建问题，并为 PR 和标签构建预热 Flutter、Gradle 和 Cargo 缓存。需要预验安装包时，可从该运行或手动运行的 Artifacts 下载 ZIP 和 APK，分支产物保留 7 天，标签产物保留 30 天。

产品 PR 运行 **PR checks**，并行检查 Rust 和 Dart 格式、运行 Windows 原生音频测试、Flutter 测试和 Android JVM 单测。协议和发现用例使用 JDK 17，在 `desktop/android` 下可通过 `./gradlew --project-dir protocol-tests test` 单独运行。如果 `app/src/test*` 下有 Android 专属单测，PR 改为通过 `:app:testDebugUnitTest` 一起运行两类用例。发布工作流执行完整双端编译、静态分析、打包及产物校验，并通过 `:app:testReleaseUnitTest` 对发布变体运行单测。

## Android 签名

在仓库 Actions secrets 中配置以下值后，工作流用正式密钥重新签名 APK，输出 `LyAudio-Android-<版本>.apk`，并核对证书 SHA-256 指纹为 `F833035966DD83024AA58DC7A09304EF4ABC35519152E9C82A8906B303ACBACF`，指纹不符时构建失败。

| Secret | 内容 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | 正式 keystore 文件的 Base64，例如 `base64 -w0 release.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | keystore 密码 |
| `ANDROID_KEY_ALIAS` | 签名密钥别名 |
| `ANDROID_KEY_PASSWORD` | 密钥密码，与 keystore 密码相同时可不配置 |

未配置时 APK 保留 Gradle 开发签名，文件名为 `LyAudio-Android-<版本>-dev-signed.apk`，工作流给出警告。开发签名的 APK 不能覆盖安装正式版。每次运行都会用临时密钥自检签名脚本 `scripts/sign-android-apk.sh`。
