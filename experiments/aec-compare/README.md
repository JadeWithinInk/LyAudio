# Sonora 与 LyAudio Speex 回声消除对照

最初的单声道对比基于 `b28dd4f`。离线驱动的 `speex` 和 `sonora-stereo` 分别复用产品中的 SpeexDSP 1.2.1 和 Sonora 0.3.0 双声道实现。下面的三种单声道配置接收相同的 48 kHz PCM16，每 10 ms 先送播放参考，再送麦克风帧。Sonora 开启 AEC3，使用内部延迟估计。`sonora-wide` 仅将 `delay.num_filters` 从 5 调到 8，所有场景沿用同一参数。三组均关闭独立降噪和自动增益。[Sonora 项目](https://github.com/dignifiedquire/sonora)

## 对比结果

Windows x64，Core i9-13900K，Rust 1.99.1，Release。下表的中文实验以同一名 Windows 慧慧语音朗读两段不同文本，在数字域叠加五条回声路径。各行的 dB 数字越大越好。

| 场景与指标 | Speex | Sonora 默认 | Sonora 扩大搜索 |
|---|---:|---:|---:|
| 中文远端单讲，152 ms 固定延迟，ERLE | 21.44 | 60.88 | 60.88 |
| 中文远端单讲，176.78 ms 延迟，0 ppm 对照，ERLE | 21.17 | 61.67 | 61.67 |
| 同一输入，改为 100 ppm 时钟偏差，ERLE | 10.31 | 52.46 | 52.46 |
| 中文远端单讲，600 ms 固定延迟，ERLE | 25.44 | 3.87 | 61.68 |
| 中文延迟由 152 跳至 232 ms，前 200 ms / 稳定后 ERLE | 0.14 / 21.06 | 9.04 / 60.69 | 9.04 / 60.73 |
| 中文双讲，相对干净近端的波形误差改善 | 9.43 | −1.48 | −1.48 |
| 同一双讲窗口，相对干净近端的幅度谱误差改善 | 14.13 | 0.58 | 0.58 |
| 静音两秒后恢复双讲，模拟产品 900 ms 过期，首 190 ms 幅度谱误差改善 | 0.00 | −9.29 | −9.29 |
| 相同停顿，持续给内核喂零并保留状态，首 190 ms 幅度谱误差改善 | 8.65 | 5.18 | 5.18 |
| 微软公开实录，固定设备远端单讲，活跃窗麦克风总能量衰减 | 0.12 | 25.44 | 25.44 |
| 微软公开实录，移动设备远端单讲，活跃窗麦克风总能量衰减 | 0.00 | 5.08 | 4.77 |

**取舍。** 扩大搜索解决了这组 600 ms 回放中 Sonora 默认配置的失配。Sonora 在两条真实远端单讲录音中也取得更大的衰减。对可评价本地人声的中文双讲，Speex 更接近干净近端，尤其是静音过期后的句首。固定种子的宽带合成信号还显示音源会改变排序：152 ms 单讲为 Speex 36.70 dB、Sonora 29.60 dB；100 ppm 漂移为 9.26 与 19.10 dB。Windows 接收器现在默认选择下文的 Sonora 双参考，并提供 Speex 选项，便于用同一游戏片段对比。

**时延与耗时。** 用独立近端探针，在 300–4500 Hz 频段估计固定输出延迟，Speex 为 0 样点，两种 Sonora 均为 430 样点（8.96 ms）。在只有本地人声的中文窗口，Speex 逐样本直通，Sonora 输出 RMS 改变 −0.33 dB。校正固定时延后仍会有滤波相位差，因此同时列出波形与幅度谱指标。18 秒中文通话中，每个 10 ms 帧处理播放与麦克风两路的 P99 分别为 0.534、0.056、0.073 ms。该耗时是本机一次回放的墙钟时间，网络、设备、文件读写和评分均在计时范围之外。

## 评分方法

- 远端单讲 ERLE 为输入与输出能量比的 10 倍常用对数。双讲波形误差改善用处理前后相对干净近端的平方误差之比。幅度谱误差使用 20 ms Hann 窗、10 ms 步进，对短时幅度谱作相同计算。双讲的 0 dB 对应原始混合录音，负数表示相应误差增大。
- 每个后端的输出延迟独立校准一次并用于全部合成评分窗口。模拟产品过期策略时，精确数字静音满 900 ms 即清除状态并直通，直通窗口按零延迟计分。输入按固定节拍回放，未经过手机网络、WASAPI 或虚拟麦克风驱动。
- 真实录音取自固定版本的微软 ICASSP 2022 测试集，每个场景一条。原始播放参考与麦克风录音保留各自起点。单讲在后半段取 200 ms 窗，保留播放功率距最高窗不超过 20 dB 的部分。用于选窗的声学延迟仅参与评分。固定和移动录音各有 12.0 和 9.6 秒活跃音频，麦克风能量含环境底噪。双讲取最后 12 秒供试听，缺少干净近端轨，未给出保真度分数。[微软 AEC Challenge 测试集](https://github.com/microsoft/AEC-Challenge/tree/8f861f0f8ffca26a3d1d16f17f2594ea89abe7ac/datasets/test_set_icassp2022)

## 在仓库根目录复现

原型需要 Rust 1.91 或以上、项目的 Windows C 编译环境，以及带 NumPy、SciPy 的 Python。`--zh-tts` 使用本机安装的 Windows 中文 SAPI 桌面语音，也可以用 `--near-wav` 和 `--far-wav` 指定自己的干净语音源。

```powershell
cargo build --locked --release --manifest-path experiments/aec-compare/Cargo.toml
$driver = 'experiments/aec-compare/target/release/aec-compare.exe'
$out = 'windows-virtual-mic/target/aec-audit'
python scripts/compare-aec.py $driver --output "$out/synthetic"
python scripts/compare-aec.py $driver --output "$out/chinese" --zh-tts --save-wav
python experiments/aec-compare/real-pairs.py $driver --output "$out/real"
```

前两条 Python 命令各自产生 `results.json`，含输入哈希、校准延迟、计分窗口、近端增益及每帧耗时分位数。`--save-wav` 额外保存相同音量标尺的 WAV，中文 `call` 中第 5 至 10 秒为双讲。真实录音脚本下载并校验六个源 WAV，生成 `metrics.json` 和各场景的 `listen-*.wav`。

## 游戏外放与本地键鼠

用 24 秒立体声混音模拟游戏外放。音乐、带方向的音效、英文角色对白和中文队友语音同时送入左右音响，两个音响到手机的延迟与反射路径不同。麦克风端再叠加独立的中文近端语音，以及分别来自两位采集者的键盘、鼠标实录。说话活跃窗内，本地人声能量比音响回声高 2.2 dB、比键鼠声高 17.4 dB。声学路径为模拟值，素材、电平及路径固定。[ESC-50 来源与许可](https://github.com/karolpiczak/ESC-50/tree/33c8ce9eb2cf0b1c2f8bcf322eb349b6be34dbb6)

三组都使用产品的 `--ai-denoise`（nnnoiseless，80% 模型输出与 20% 对齐原声混合）。两种 Sonora 使用相同的扩大搜索配置，立体声版本接收独立 L/R 参考，另外两组只取得 (L+R)/2。手机输入始终为同一份单声道音频。

| 测量（dB） | Speex 单参考 | Sonora 单参考 | Sonora 左右参考 |
|---|---:|---:|---:|
| 只有游戏外放，回声衰减 | 14.1 | 21.2 | 50.4 |
| 外放、近端讲话和键鼠并存，近端语音幅度谱误差改善 | 11.9 | 3.6 | 3.9 |
| 只有键盘声，活跃窗能量衰减 | 12.0 | 12.0 | 12.0 |
| 只有鼠标声，活跃窗能量衰减 | 12.7 | 12.7 | 12.7 |

关闭降噪后，三组的游戏单讲回声衰减分别为 11.9、21.0 和 37.4 dB。打开降噪时，键盘和鼠标最响峰值仍分别只降低 11.1、10.9 dB。键鼠独响通过同一个降噪器，AEC 在无参考时旁路。键鼠活跃窗为源峰值超过其最大峰值 10% 的 10 ms 帧。语音评分使用干净本地语音峰值功率以下 20 dB 以内的 20 ms 窗，补偿单次独立探针测得的处理延迟；全部配置收到相同评分窗。

另以相同的外放和讲话，分别加入和移除键鼠声进行成对回放。对 Speex 加降噪，两次输出在说话期间的差异能量相对输入差异只减少 2.1 dB。这个指标同时包含模型因键鼠声改变而引起的语音和回声处理变化，不能直接换算成单独按键的响度。更强的静音期抑制和讲话期间的人声保留需要分开验收。

关闭外放、保持近端讲话，用相同办法单独加入键盘或鼠标声，只计近端讲话和点击均活跃的时段。打开降噪后，键盘与语音重叠的 0.42 秒内差异能量减少 3.4 dB，鼠标与语音重叠的 0.26 秒内减少 4.3 dB。这是四条公开噪声录音在这一种电平、时序下的结果。

```powershell
python experiments/aec-compare/desk_noises.py --output "$out/desk-noises"
python experiments/aec-compare/game-desk.py $driver --noises "$out/desk-noises" --output "$out/game-desk"
```

需要本机中、英文 Windows SAPI 桌面语音。脚本会输出六组结果（含关闭降噪对照），并保存时间对齐、同一音量标尺的七秒试听文件。`input.wav` 是手机混合输入，`near.wav` 是干净的本地人声，`speakers.wav` 是外放参考，`speex-ns.wav` 和 `sonora-stereo-ns.wav` 是两种开启降噪的输出。
