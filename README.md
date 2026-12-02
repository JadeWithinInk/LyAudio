# LyAudio

LyAudio 通过局域网连接 Android 手机与 Windows。Android 和 Windows 共用 Flutter 界面。手机可以充当 Windows 的录音设备，也可以播放电脑指定扬声器的声音。界面沿用[青钢 Qing Steel](https://github.com/liangyuR/qing-steel) 的深浅配色、圆角表面和等宽读数。

## Windows 桌面端

在 Windows x64 上准备 Flutter 3.47.8、Visual Studio C++ 桌面开发工具（含 CMake）、Rust 1.88 或更高版本，以及 vcpkg。设置 `VCPKG_ROOT` 指向 vcpkg 目录后，在仓库根目录运行：

```powershell
.\scripts\build-windows-desktop.ps1
.\desktop\build\windows\x64\runner\Release\LyAudio.exe
```

构建目录内含 Flutter 运行库、`LyAudioMic.exe`、`lyaudio_aec.dll` 和 `as-cmd.exe`。移动程序时请保留整个目录。使用手机麦克风需要先安装[已签名的 usbip-win2 0.9.8.1](https://github.com/vadimgrn/usbip-win2/releases/tag/v.0.9.8.1)。

- **手机麦克风**　打开 Windows 端并启动接收，在自动选中该电脑的 LyAudio 安卓端打开「手机麦克风」并点「开始发送」。连接后可以在桌面查看输入电平，在 Windows 或通话软件中选择 **LyAudio Microphone**。如旧版接收器正在使用，先结束旧接收会话，再刷新桌面端。
- **电脑声音**　选择系统默认输出或指定扬声器，启动发送。在手机端选中该电脑，打开「电脑声音」并点「开始收听」。
- **设置**　可以更换网卡、调整电脑声音端口和切换深浅主题。使用同一受信任网络，默认手机麦克风端口是 TCP 65529，电脑声音端口是 65530。

手机靠近外放音响时，在 Windows「手机麦克风」页选择实际发声的参考设备。回声消除使用该设备的播放参考，默认开启。需要压低风扇等背景声时，可另外打开「AI 语音降噪」。两项都在电脑本地处理，已有 Android 客户端可以直接使用。[回声消除方案与测试](docs/speaker-echo-cancellation.md)

## Android 手机端

在同一局域网内打开 Windows 和 Android 的 LyAudio。打开 Windows 端后，它会自动选择局域网网卡。手机会自动搜索并选中唯一发现的电脑；找到多台时优先使用上次选过的电脑，也可点列表切换。手机麦克风与电脑声音都使用这个目标。局域网发现使用 UDP 65527，兼容旧版声音发送端的发现使用 UDP 65528。若路由器隔离设备或防火墙拦截广播，可以手动填写 Windows 显示的 IPv4 地址。手机首次发送麦克风时需要授予录音权限。Android 通过前台服务管理活动连接，一次运行一个方向，可在应用内停止或切换。

在配置了 Android SDK 的 Flutter 开发环境中运行以下命令。APK 输出到 `desktop/build/app/outputs/flutter-apk/app-release.apk`，当前使用开发签名，供本地安装测试。

```powershell
cd desktop
flutter build apk --release
```

本地双端联调在 Android 15 模拟器和 Windows 11 上运行。模拟器经过录音授权后向 Windows 发送麦克风数据，切回桌面再打开应用时仍保持连接。反向测试将 997 Hz 测试音送入 Windows 指定的虚拟播放端点，Android 解码并写入 AudioTrack，显示约 −24.1 dBFS。模拟器的宿主麦克风和扬声器在测试时关闭。

### 共享主题

两端从同一份 [Qing Steel tokens.json](https://github.com/liangyuR/qing-steel/blob/5287bd998022483ba87e2002df9126efea0baecb/tokens.json) 生成 Flutter 常量，共用品牌色、深浅表面、状态色、字体栈、圆角和控件尺寸。生成结果随源码提交，应用启动和正常构建均可离线取用主题。更新上游版本时调整 `scripts/sync-qing-steel.py` 的提交号并重新生成。

```powershell
python scripts/sync-qing-steel.py --check
cd desktop
flutter analyze
flutter test
```

## Windows 虚拟麦克风原型

Windows 接收器在本机模拟一只 USB Audio Class 2 麦克风。USB/IP 只连接本机回环地址；手机使用独立的局域网连接。Windows 通过官方发布的 usbip-win2 传输驱动和系统自带 USB 音频驱动提供录音输入。原型的设备产品名为 **LyAudio Microphone**。

### 构建与测试

在安装了 Rust 和 Visual C++ 构建工具的 Windows 电脑上运行：

```powershell
cargo test --locked --manifest-path windows-virtual-mic/Cargo.toml
cargo build --release --locked --manifest-path windows-virtual-mic/Cargo.toml
```

在安装了 usbip-win2 的测试机上，一次运行一种模式：

```powershell
.\windows-virtual-mic\target\release\LyAudioMic.exe tone --attach
```

在录音软件中选择名称包含 **LyAudio Microphone** 的输入，应能录到 1 kHz 测试音。按 Ctrl+C 后可启动手机接收模式。把下面的示例 IP 替换为电脑当前的局域网 IPv4 地址：

```powershell
.\windows-virtual-mic\target\release\LyAudioMic.exe phone --bind 192.168.8.224:65529 --attach
```

手机端使用 [Audio Share v0.4.0](https://github.com/liangyuR/audio-share/releases/tag/v0.4.0)，主机填同一个 IPv4 地址，点「将麦克风声音发送到电脑」。接收器使用 v0.4.0 的 ASMIC001 握手和 48 kHz 单声道 PCM。这个协议没有身份验证，仅用于受信任的测试局域网。使用原型前请确认旧接收器已释放 TCP 65529。

### 验证范围

[Windows 自动验证](https://github.com/liangyuR/LyAudio/actions/workflows/virtual-mic.yml) 在临时 Windows runner 内安装固定版本驱动，并从操作系统的录音端点录回合成音频。本机 Windows 麦克风测试通过，手机原声和 Windows 端录音经试听正常，用户也验证了腾讯视频。黑盒语音的试麦回放仍有兼容性疑问，长时间运行尚待验证。原型使用共享的 [开发测试标识 1209:0001](https://pid.codes/1209/0001/)，仅供内部测试。正式分发前需要替换为产品有权使用的 USB 标识。

Windows Server 2025 的[首次端到端验证](https://github.com/liangyuR/LyAudio/actions/runs/46919826842)枚举到 `Microphone (LyAudio Microphone)`。WASAPI 从该设备录回 1 kHz 测试音；模拟手机的两次 TCP 会话分别录回 660 Hz 和 1230 Hz，断开后的静音检查均通过。整个重连测试使用同一个已打开的录音流。

## 来源

项目保留 [Audio Share](https://github.com/mkckr0/audio-share) 和 [Audio Share Plus](https://github.com/noormdgolam/audio-share/tree/plus) 的提交历史与 [Apache-2.0 许可证](LICENSE)。[原 fork 使用说明](README.upstream.md) 对应旧应用和旧协议。Windows 原型使用 [usbip-audio](https://github.com/network-audio/usbip-audio)（MIT）和 [usbip-win2 的官方驱动包](https://github.com/vadimgrn/usbip-win2/releases/tag/v.0.9.8.1)（BSD-2-Clause）。
