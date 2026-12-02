# 手机麦克风的音响回声消除

## 目标与使用方式

手机放在电脑音响附近时，听筒、会议和录音软件应收到使用者的声音，同时降低音响播放内容回到麦克风的音量。在 Windows 的「手机麦克风」页启用「消除电脑音响回声」，参考设备选择正在外放的音响。默认跟随系统播放设备。改用耳机时可以关闭此项。切换设置后重新启动接收即可。

## 信号路径

```text
电脑应用 → Windows 混音 → 选定的播放设备 → 音响 → 房间 → 手机麦克风
                         │                            │
                         └→ WASAPI 回环参考             └→ 局域网 PCM
                                  │                           │
                                  └→ 延迟对齐 → 自适应回声滤波 ←┘
                                                       │
                                                LyAudio Microphone
                                                       │
                                                   通话或录音软件
```

在 Windows 接收端处理，可以直接取得正在外放的数字参考，同时兼容原有 Android 麦克风协议。手机自带的通话回声消除通常以手机自己的播放路径为参考。此场景的播放源位于电脑，桌面接收端可以在同一个进程中比较参考和手机回传，省去将参考再发送给手机的传输与同步。

## 分帧、会话与故障

- 手机仍以 48 kHz、单声道、16 位小端 PCM 发送。接收端跨 TCP 分片拼出 480 个样本，再交给滤波器。这样每帧为 10 ms，分帧额外等待最多约一帧。
- 参考来自所选渲染端点的 WASAPI 共享模式回环。参考处理和采集绑定手机会话，手机断开后释放设备与滤波状态。播放短暂停顿时，继续推进零样本并最多保留约 900 ms 的参考历史，让仍在回传的句尾和反射声完成处理。参考信号只在电脑内存中处理。
- 从最近约 720 ms 的播放参考中搜索与手机录音匹配的片段。取得稳定匹配后，用亚采样插值跟踪两台设备的时钟偏差，再由 SpeexDSP 的 120 ms 自适应滤波器估计音响直达声和房间反射。等待匹配和设备不可用时传送原声。独立的近端语音无需等待音响发声。
- 界面区分等待参考、正在处理和旁路。加载模块失败时原声仍可用。输入电平取自送入虚拟麦克风的处理后 PCM。

## 适用边界

选择实际发声的播放端点。如果会议软件使用独立的通讯设备，需要在参考设备中选中它。同时从多台未同步设备外放、音响削波或手机自动增益剧烈变化会降低消除效果。受保护内容和独占播放可能无法通过 Windows 共享模式回环取得。实体房间、不同音量及手机型号的听感需要单独验证。

## 合成信号验证

Windows x64 的 Release 测试用独立生成的两个声音代表音响和用户，模拟五条回声路径。双讲指标以已知的干净近端信号为基准，能检出误伤人声的情况。

| 场景 | 结果 |
| --- | --- |
| 只有音响，约 152 ms 延迟 | 回声能量降低 37.0 dB |
| 延迟从约 152 ms 跳到 232 ms | 重新对齐后回声能量降低 34.7 dB |
| 音响和用户同时说话 | 相对干净近端的误差降低 8.5 dB，近端投影增益 0.97 |
| 手机与电脑相差 100 ppm | 回声能量降低 11.1 dB |
| 参考中断 350 ms 后恢复，时钟偏差持续 | 重新对齐后回声能量降低 11.8 dB |

另通过 Windows 的 Steam Streaming Speakers 虚拟播放端点连续播放两段信号，用 WASAPI 采集真实回环。模拟手机回传延迟 200 ms，两轮均包含 200 ms 和 280 ms 的停顿，停顿期间到达的延迟句尾在两轮中分别衰减 40.5 dB 和 40.8 dB。停止播放后近端逐样本直通，再次播放时处理自动恢复。

## 复现入口

```powershell
.\scripts\build-windows-desktop.ps1
cargo test --locked --manifest-path windows-virtual-mic/Cargo.toml
python scripts/test-speaker-echo.py desktop/build/windows/x64/runner/Release --speaker "Steam Streaming Speakers"
```

要复现上表，可在可调用 CMake 的开发者 PowerShell 中执行下列命令。先运行上面的 Windows 构建脚本生成并配置构建目录。

```powershell
cmake -S server-core -B server-core/out/windows-build -DBUILD_TESTING=ON
cmake --build server-core/out/windows-build --config Release --target echo-filter-test lyaudio_aec
ctest --test-dir server-core/out/windows-build -C Release -R "echo-filter|aec-reference" -V
```

设备回环测试脚本需要 NumPy、sounddevice 和一个明确指定的测试播放端点。它将合成参考播放到该端点，再模拟手机发送含延迟直达声、反射声和独立近端声的 PCM，通过已打包的接收器比较开关前后的输出。测试不会挂载 USB 设备，也不采集真实麦克风。

参考文档：[WASAPI 回环录音](https://learn.microsoft.com/en-us/windows/win32/coreaudio/loopback-recording) · [SpeexDSP 回声消除](https://www.speex.org/docs/manual/speex-manual/node7.html#SECTION00740000000000000000)。
