# 手机麦克风的音响回声消除与 AI 降噪

## 目标与使用方式

在 Windows 的「手机麦克风」页启用「消除电脑音响回声」，参考音响选择游戏、语音聊天实际使用的播放设备。默认的 Sonora 双参考使用同一端点的左右声道，Speex 使用单声道参考。比较两种算法时，先停止接收，在「设置」的「声音处理」里切换算法后重新启动；保持参考音响、音量、手机位置和 AI 降噪开关一致。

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

Windows 接收端可以直接取得正在外放的数字参考。手机自带的通话回声消除通常以手机自己的播放路径为参考。此场景的播放源位于电脑，桌面接收端可以在同一个进程中比较参考和手机回传，省去将参考再发送给手机的传输与同步。

## 分帧、会话与故障

- 手机仍以 48 kHz、单声道、16 位小端 PCM 发送。接收端跨 TCP 分片拼出 480 个样本，再交给滤波器。这样每帧为 10 ms，分帧额外等待最多约一帧。
- Rust 接收器与电脑声音发送器共用 WASAPI 回环采集。Sonora 请求 48 kHz、16 位立体声参考，保留左右顺序，使用 AEC3 内部延迟估计和 8 个延迟搜索滤波器。手机输入和虚拟麦克风输出都为单声道。参考处理绑定手机会话，播放短暂停顿时继续补零，连续无信号约 900 ms 后清除状态。
- 选择 Speex 时，接收器请求 48 kHz、16 位单声道参考，在约 720 ms 的候选延迟范围内搜索匹配，使用亚采样插值跟踪时钟偏差，再由 SpeexDSP 的 120 ms 滤波器估计直达声和反射。
- 界面区分等待参考、正在处理和旁路。参考设备不可用时传递原声，并定期重新打开设备。输入电平取自送入虚拟麦克风的处理后 PCM。

## 适用边界

选择实际发声的播放端点。如果会议软件使用独立的通讯设备，需要在参考设备中选中它。同时从多台未同步设备外放、音响削波或手机自动增益剧烈变化会降低消除效果。受保护内容和独占播放可能无法通过 Windows 共享模式回环取得。实体房间、不同音量及手机型号的听感需要单独验证。

## AI 降噪与神经网络回声消除

电脑音响也可能正在播放另一个人的讲话。两个人的声音都符合语音模型对「人声」的判断；区分谁来自电脑，需要知道电脑当时播放了什么。主流实现中可以看到三种具体做法。

| 方案 | 推理时可见的信号 | 用途 |
| --- | --- | --- |
| OBS 的 RNNoise 降噪 | 一路麦克风 | 从语音中压低风扇等背景噪声。OBS 将 RNNoise 列为默认降噪方法。[OBS 文档](https://obsproject.com/kb/noise-suppression-filter) |
| WebRTC AEC3 的神经残余回声估计 | 播放参考与线性消除后的信号等 | 模型估计各频段剩余的回声比例，供后续抑制器计算增益。该接口接受外部模型。[WebRTC 实现](https://webrtc.googlesource.com/src.git/+/38832759832dd97162ff3c261c184bf8ce8186f3/modules/audio_processing/aec3/neural_residual_echo_estimator/neural_residual_echo_estimator_impl.h) |
| DTLN-aec | 麦克风与外放参考两路信号 | 通过双输入网络识别回声。原作者提供三个规模的预训练模型，以及远端单讲、近端单讲和双讲样例。[DTLN-aec 项目](https://github.com/breizhn/DTLN-aec) |

LyAudio 在 Windows 上先用实际外放参考消除回声，再按用户选择打开「AI 语音降噪」。后一级采用带内置模型的 Rust RNNoise 移植，在 CPU 上逐帧推理。它能单独运行；电脑正在播放人声时则应同时打开回声消除。手机沿用原有 PCM 协议，无需下载模型。为了便于比较音色，回声消除默认开，AI 降噪默认关。[nnnoiseless 项目](https://github.com/jneem/nnnoiseless)

后续若引入双输入神经模型，应让它与现有方案使用同一份对齐后的电脑播放参考。应重点比较音响削波、人声与会议对端同时发声、弱近端以及语音开头和结尾，并记录近端损伤与额外延迟。微软 AEC Challenge 同时使用单讲和双讲场景、主观听感及词准确率评价模型。[AEC Challenge](https://github.com/microsoft/AEC-Challenge)

## Speex 基线与降噪验证

Windows x64 的 Release 测试用独立生成的两个声音代表音响和用户，模拟五条回声路径。双讲指标以已知的干净近端信号为基准，能检出误伤人声的情况。

| 场景 | 结果 |
| --- | --- |
| 只有音响，约 152 ms 延迟 | 回声能量降低 37.0 dB |
| 延迟从约 152 ms 跳到 232 ms | 重新对齐后回声能量降低 34.7 dB |
| 音响和用户同时说话 | 相对干净近端的误差降低 8.5 dB，近端投影增益 0.97 |
| 手机与电脑相差 100 ppm | 回声能量降低 11.1 dB |
| 参考中断 350 ms 后恢复，时钟偏差持续 | 重新对齐后回声能量降低 11.8 dB |

此前在 C++ 参考采集实现上，通过 Windows 的 Steam Streaming Speakers 虚拟播放端点连续播放两段信号，用 WASAPI 采集真实回环。模拟手机回传延迟 200 ms，两轮均包含 200 ms 和 280 ms 的停顿，停顿期间到达的延迟句尾在两轮中分别衰减 40.5 dB 和 40.8 dB。停止播放后近端逐样本直通，再次播放时处理自动恢复。

电脑端以 48 kHz 单声道、每帧 10 ms 运行 nnnoiseless 0.5.2 内置模型，权重源自 Xiph RNNoise v0.1。「标准」模式混入 20% 与模型输出对齐的原信号，以保留较轻的语音。「强」模式直接使用同一模型的输出，两种强度都增加约 10 ms 延迟。旧配置里已开启降噪的用户继续使用标准模式。命令行用 `--ai-denoise` 启用标准模式，或用 `--strong-denoise` 启用强模式。[模型原始权重](https://github.com/xiph/rnnoise/blob/v0.1/src/rnn_data.c)

| 虚拟麦克风 USB/IP 输出实测 | 英语 Zira | 中文 Huihui |
| --- | --- | --- |
| 纯风噪衰减 | 13.5 dB | 13.7 dB |
| 近端语音混入背景声，开关前后信噪比 | 4.0 → 8.0 dB | 4.0 → 9.7 dB |
| 纯人声投影增益变化 | −0.65 dB | −0.06 dB |
| AI 增加的样点延迟 | 10 ms | 10 ms |

测试使用 Windows 离线合成语音与固定种子的噪声。手机协议发送相同 PCM，再从虚拟麦克风 USB/IP 端点读回波形。关闭两项处理时，输出与原始输入逐样本一致。

两种降噪强度还用真人讲话、键盘和鼠标录音及模拟游戏混音做了成品回放。在 33 个手机协议会话中，关闭、标准和强档各自的 8,784,000 个 USB/IP 回读样点均与对应参考一致。键盘独响时，标准和强档分别衰减 11.9 和 19.5 dB；鼠标独响为 12.0 和 18.7 dB。对同一句话加入键盘声后，两次输出之间的差异分别减少 3.1 和 2.9 dB。两档测得的降噪延迟同为 10 ms。这些结果来自录音回放，未包含实体手机、扬声器和房间的传播效果。

双讲回环测试让同一个合成音色朗读两段不同的文字，分别作为音响和手机前的人声，同时加入背景风噪。以九秒近端语音为基准，原始输入的尺度不变信号失真比（SI-SDR）为 −5.64 dB，只开回声消除为 1.79 dB，再开启 AI 降噪为 2.13 dB，近端相关系数从 0.433 升到 0.801。修复前，滤波器会在停顿中丢掉已经匹配的延迟。回归用例中停顿两秒后，下一句开头 190 ms 的双讲误差改善由 0.03 dB 升至 17.88 dB。

## 复现入口

Sonora AEC3 与当前 Speex 后端的离线对比覆盖了中文双讲、长延迟、时钟漂移以及微软真实设备录音。[原型、实测结果与复现方法](../experiments/aec-compare/README.md)

```powershell
.\scripts\build-windows-desktop.ps1
cargo test --locked --manifest-path windows-virtual-mic/Cargo.toml
python scripts/test-speaker-echo.py desktop/build/windows/x64/runner/Release --speaker "Steam Streaming Speakers"
python scripts/test-speaker-echo.py desktop/build/windows/x64/runner/Release --speaker "Steam Streaming Speakers" --pauses
```

对相同输入逐帧回放，Rust 对齐实现及静态 SpeexDSP 1.2.1 内核与原 C++ 实现的 4,330 帧处理状态和 2,078,400 个输出样点完全一致。复现合成回声、双讲和时钟偏差的指标：

```powershell
cargo test --release --locked --manifest-path windows-virtual-mic/Cargo.toml --lib echo_filter::tests -- --nocapture
```

AI 测试使用 NumPy、SciPy 和 Windows 离线语音。可分别运行独立降噪和双人讲话用例。

```powershell
python scripts/test_ai_denoise.py desktop/build/windows/x64/runner/Release/LyAudioMic.exe --language zh
python scripts/test_ai_denoise.py desktop/build/windows/x64/runner/Release/LyAudioMic.exe --language zh --strong
python scripts/test-speaker-echo.py desktop/build/windows/x64/runner/Release --speaker "Steam Streaming Speakers" --backend speex --speech-with-ai --sample-dir desktop/build/ai-speech-comparison
```

设备回环测试脚本需要 NumPy、sounddevice 和一个明确指定的测试播放端点。它将合成参考播放到该端点，再模拟手机发送含延迟直达声、反射声和独立近端声的 PCM，通过已打包的接收器比较开关前后的输出。暂停用例（`--pauses`）在同一手机会话中播放两轮信号，经 TCP 输入模拟回声，从本机 USB/IP 读回处理后的样本。每轮检查 200 ms、280 ms 短暂停顿中的延迟回声，将播放流关闭 1.6 秒以检查近端原声逐样点直通，然后验证下一轮的回声消除恢复。脚本使用免驱动诊断模式。

参考文档：[WASAPI 回环录音](https://learn.microsoft.com/en-us/windows/win32/coreaudio/loopback-recording) · [SpeexDSP 回声消除](https://www.speex.org/docs/manual/speex-manual/node7.html#SECTION00740000000000000000)。
