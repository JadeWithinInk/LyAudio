# Windows 音频子进程接口

Windows 发布包中的两个音频引擎均从 `windows-virtual-mic` 的 Cargo 工程构建。手机输入运行 `LyAudioMic.exe`，电脑声音运行 `LyAudioSender.exe`。发送器使用 WASAPI 回环采集，局域网设备发现由 Flutter 桌面端响应 UDP 65527。参考采集和电脑声音发送共用 Rust WASAPI 实现。麦克风进程内的 Rust 代码负责参考对齐和会话状态，通过静态链接调用 SpeexDSP 的 C 自适应滤波内核。其余历史发送器源码仅供查阅。

桌面端按音频方向选择子进程。手机麦克风和电脑声音可以独立启动和停止。两个引擎都支持下列命令。

| 命令 | 约定 |
| --- | --- |
| `devices` | 列出活动的 Windows 播放设备并退出。标准输出是 UTF-8 JSON 数组，每项含字符串 `id`、`name` 和布尔值 `isDefault`。空列表为 `[]`。 |
| `start --bind <IPv4:端口> --events-json --stop-on-stdin-close` | 启动一个会话，标准输出每行一条 JSON 事件。桌面端关闭该进程的标准输入来结束会话，等待进程退出后再释放会话。 |

手机麦克风在 `start` 时挂载虚拟麦克风，可附带 `--aec-device <id或default>` 和 `--ai-denoise`。电脑声音可通过 `--endpoint <id或default>` 选择播放设备。桌面端用同一份播放设备列表选择采集源和回声参考。

| 事件 | 含义 |
| --- | --- |
| `ready` | 音频引擎可用。手机麦克风已经挂载，电脑声音已启动采集及监听。 |
| `connected`、`disconnected` | `peer` 保存客户端的 `IPv4:端口`，用于区分同一 IP 的多个连接。 |
| `level`、`aec` | 手机麦克风附加事件，分别报告峰值和回声消除状态。 |

正常会话的 `ready.address` 是实际监听的 IPv4 地址及端口。麦克风诊断使用 `tone` 产生 1 kHz 测试信号；`start` 和 `tone` 均可显式加 `--no-attach` 仅启动本机 USB/IP 服务，此时 `ready.usbPort` 给出测试客户端连接的回环端口。引擎以非零退出码表示失败，诊断信息可以通过标准错误或 `error` 事件返回。退出码是最终的会话结束信号。
