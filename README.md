# LyAudio

LyAudio 是面向 Android、Windows 和 macOS 设计的局域网音频项目。当前原型验证手机麦克风在 Windows 中作为独立录音设备使用。Flutter 界面和桌面安装程序属于后续阶段。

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

[Windows 自动验证](https://github.com/liangyuR/LyAudio/actions/workflows/virtual-mic.yml) 在临时 Windows runner 内安装固定版本驱动，并从操作系统的录音端点录回合成音频。手机采集音质、目标 Windows 11 机器上的实际显示名称、会议软件兼容性和长时间使用需在真机上验证。原型使用共享的 [开发测试标识 1209:0001](https://pid.codes/1209/0001/)，仅供内部测试。正式分发前需要替换为产品有权使用的 USB 标识。

Windows Server 2025 的[首次端到端验证](https://github.com/liangyuR/LyAudio/actions/runs/46919826842)枚举到 `Microphone (LyAudio Microphone)`。WASAPI 从该设备录回 1 kHz 测试音；模拟手机的两次 TCP 会话分别录回 660 Hz 和 1230 Hz，断开后的静音检查均通过。整个重连测试使用同一个已打开的录音流。

## 来源

项目保留 [Audio Share](https://github.com/mkckr0/audio-share) 和 [Audio Share Plus](https://github.com/noormdgolam/audio-share/tree/plus) 的提交历史与 [Apache-2.0 许可证](LICENSE)。[原 fork 使用说明](README.upstream.md) 对应旧应用和旧协议。Windows 原型使用 [usbip-audio](https://github.com/network-audio/usbip-audio)（MIT）和 [usbip-win2 的官方驱动包](https://github.com/vadimgrn/usbip-win2/releases/tag/v.0.9.8.1)（BSD-2-Clause）。
