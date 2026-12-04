import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'controller.dart';
import 'runtime.dart';
import 'steel.dart';

class AudioPage extends StatelessWidget {
  const AudioPage({super.key, required this.desk, required this.route});
  final DeskController desk;
  final RouteKind route;

  @override
  Widget build(BuildContext c) {
    final mic = route == RouteKind.microphone;
    final state = desk.session(route);
    final s = Steel.of(c);
    final unavailable = desk.unavailable(route);
    final external = mic && desk.externalMic;
    final connected = state.peers.isNotEmpty;
    final label = switch (state.phase) {
      Phase.starting => '正在启动',
      Phase.stopping => '正在停止',
      Phase.listening => connected ? '已连接' : '等待连接',
      Phase.idle =>
        external
            ? '外部接收器'
            : unavailable != null && desk.host != null
            ? '不可用'
            : '已停止',
    };
    final main = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SteelCard(
          large: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    mic ? '接收手机声音' : '发送电脑声音',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 18,
                    ),
                  ),
                  Pill(
                    label,
                    connected
                        ? s.ok
                        : state.busy
                        ? s.cyan
                        : external || unavailable != null
                        ? s.warn
                        : s.outline,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                mic ? '让局域网内的手机成为 Windows 麦克风。' : '将所选输出设备的声音串流到手机。',
                style: TextStyle(fontSize: 14, color: s.muted, height: 1.6),
              ),
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: s.mid,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      connected ? Icons.link_rounded : Icons.link_off_rounded,
                      color: connected ? s.ok : s.outline,
                      size: 19,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        connected
                            ? state.peers.join('\n')
                            : external
                            ? '连接由其他接收器管理'
                            : state.phase == Phase.listening
                            ? '等待手机连接'
                            : '未连接手机',
                        style: connected
                            ? mono(c)
                            : TextStyle(color: s.muted, fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (unavailable != null &&
                  !state.busy &&
                  !external &&
                  desk.host != null) ...[
                Text(
                  unavailable,
                  style: TextStyle(color: s.warn, fontSize: 13),
                ),
                const SizedBox(height: 8),
              ],
              if (external) ...[
                Text(
                  '如需用此窗口控制手机麦克风，请先停止原接收器，再刷新设备。',
                  style: TextStyle(color: s.muted, fontSize: 12, height: 1.5),
                ),
                const SizedBox(height: 10),
              ],
              if (state.error.isNotEmpty) ...[
                SelectableText(
                  state.error,
                  style: TextStyle(color: s.fault, fontSize: 13),
                ),
                const SizedBox(height: 10),
              ],
              if (external)
                OutlinedButton.icon(
                  onPressed: desk.refreshing ? null : desk.refresh,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('重新检测'),
                )
              else
                FilledButton.icon(
                  onPressed:
                      state.phase == Phase.stopping ||
                          (!state.busy && unavailable != null)
                      ? null
                      : () => state.busy ? desk.stop(route) : desk.start(route),
                  icon: Icon(
                    state.busy ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    size: 18,
                  ),
                  label: Text(
                    state.busy
                        ? (mic ? '停止接收' : '停止发送')
                        : (mic ? '开始接收' : '开始发送'),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (mic) ...[
          LevelCard(state: state),
          const SizedBox(height: 16),
          EchoCard(desk: desk),
          const SizedBox(height: 16),
          SteelCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Heading('AI 语音降噪', icon: Icons.graphic_eq),
                    ),
                    Semantics(
                      label: 'AI 语音降噪',
                      child: Switch(
                        value: desk.aiDenoise,
                        onChanged: desk.canConfigureMicrophone
                            ? (value) => desk.configure(denoise: value)
                            : null,
                      ),
                    ),
                  ],
                ),
                Text(
                  '使用电脑 CPU 降低手机麦克风的背景噪声。',
                  style: TextStyle(color: s.muted),
                ),
              ],
            ),
          ),
        ] else
          SteelCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Heading('播放设备', icon: Icons.speaker_outlined),
                const SizedBox(height: 14),
                EndpointPicker(desk: desk),
                if (desk.host?.endpointError.isNotEmpty == true)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      desk.host!.endpointError,
                      style: TextStyle(color: s.warn, fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
    final side = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SteelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Heading('连接地址', icon: Icons.lan_outlined),
              const SizedBox(height: 14),
              SelectableText(
                desk.address.isEmpty ? '—' : desk.address,
                style: mono(c, size: 23, weight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              DataRowItem(
                '端口',
                mic ? '65529 / TCP' : '${desk.port} / TCP · UDP',
                numeric: true,
              ),
              DataRowItem(
                '网卡',
                desk.host?.adapters
                        .where((a) => a.address == desk.address)
                        .firstOrNull
                        ?.name ??
                    '—',
              ),
              if (desk.address.isNotEmpty)
                Align(
                  alignment: Alignment.centerRight,
                  child: IconButton(
                    tooltip: '复制主机地址',
                    icon: const Icon(Icons.copy_outlined, size: 16),
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: desk.address),
                      );
                      if (c.mounted) {
                        ScaffoldMessenger.of(c).showSnackBar(
                          const SnackBar(
                            content: Text('已复制主机地址'),
                            duration: Duration(seconds: 1),
                          ),
                        );
                      }
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SteelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Heading('音频路由', icon: Icons.route_outlined),
              const SizedBox(height: 16),
              RouteNode(
                mic
                    ? Icons.phone_android_rounded
                    : Icons.desktop_windows_outlined,
                mic ? '手机麦克风' : '电脑播放设备',
              ),
              Padding(
                padding: const EdgeInsets.only(left: 10, top: 2, bottom: 2),
                child: Icon(Icons.south_rounded, size: 16, color: s.outline),
              ),
              RouteNode(
                mic ? Icons.mic_none_rounded : Icons.phone_android_rounded,
                mic ? 'LyAudio Microphone' : '手机扬声器',
              ),
              if (mic) ...[
                const SizedBox(height: 12),
                Text(
                  '在会议软件的输入设备中选择 LyAudio Microphone。',
                  style: TextStyle(fontSize: 12, height: 1.55, color: s.muted),
                ),
              ],
            ],
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (c, b) {
        if (b.maxWidth >= 710) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 15, child: main),
              const SizedBox(width: 16),
              Expanded(flex: 10, child: side),
            ],
          );
        }
        return Column(children: [main, const SizedBox(height: 16), side]);
      },
    );
  }
}

class EchoCard extends StatelessWidget {
  const EchoCard({super.key, required this.desk});
  final DeskController desk;

  @override
  Widget build(BuildContext context) {
    final steel = Steel.of(context);
    final devices = {
      'default': '跟随系统默认播放设备',
      for (final e in desk.host?.endpoints ?? const <Endpoint>[]) e.id: e.name,
    };
    final status = switch (desk.echoState) {
      EchoState.active => ('正在消除回声', steel.ok),
      EchoState.waiting => ('等待播放参考信号', steel.cyan),
      EchoState.bypass => ('回声消除已旁路', steel.warn),
      null => null,
    };
    return SteelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Heading(
                  '消除电脑音响回声',
                  icon: Icons.spatial_audio_off_outlined,
                ),
              ),
              Semantics(
                label: '消除电脑音响回声',
                child: Switch(
                  value: desk.echoCancellation,
                  onChanged: desk.canConfigureMicrophone
                      ? (v) => desk.configure(cancelEcho: v)
                      : null,
                ),
              ),
            ],
          ),
          if (desk.echoCancellation) ...[
            const SizedBox(height: 8),
            ChoiceField<String>(
              label: '参考音响（实际播放声音的设备）',
              current: devices[desk.echoReference] ?? '原参考音响不可用',
              options: devices,
              onPicked: desk.canConfigureMicrophone
                  ? (v) => desk.configure(referenceDevice: v)
                  : null,
            ),
            if (status != null) ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: Pill(status.$1, status.$2),
              ),
              if (desk.echoMessage.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    desk.echoMessage,
                    style: TextStyle(color: steel.muted, fontSize: 12),
                  ),
                ),
            ],
          ],
        ],
      ),
    );
  }
}

class RouteNode extends StatelessWidget {
  const RouteNode(this.icon, this.label, {super.key});
  final IconData icon;
  final String label;
  @override
  Widget build(BuildContext c) => Row(
    children: [
      Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: Steel.of(c).mid,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(icon, size: 19, color: Steel.of(c).cyan),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Text(
          label,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
        ),
      ),
    ],
  );
}

class LevelCard extends StatelessWidget {
  const LevelCard({super.key, required this.state});
  final Session state;
  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    return SteelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Heading('输入电平', icon: Icons.equalizer_rounded),
          const SizedBox(height: 16),
          ValueListenableBuilder<double?>(
            valueListenable: state.peak,
            builder: (c, peak, _) {
              final db = peak == null || peak == 0
                  ? double.negativeInfinity
                  : 20 * math.log(peak) / math.ln10;
              final n = ((db.clamp(-60, 0) + 60) / 60 * 36).round();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        peak == null
                            ? '—'
                            : db.isFinite
                            ? db.toStringAsFixed(1)
                            : '−∞',
                        style: mono(c, size: 28, weight: FontWeight.w600),
                      ),
                      const SizedBox(width: 8),
                      Text('dBFS', style: mono(c, size: 12, color: s.muted)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ExcludeSemantics(
                    child: Row(
                      children: [
                        for (int i = 0; i < 36; i++)
                          Expanded(
                            child: Container(
                              margin: const EdgeInsets.only(right: 2),
                              height: 15,
                              decoration: BoxDecoration(
                                color: i >= n
                                    ? s.high
                                    : i >= 34
                                    ? s.ng
                                    : i >= 29
                                    ? s.warn
                                    : s.cyan,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      for (final v in ['−60', '−40', '−20', '0 dBFS'])
                        Text(v, style: mono(c, size: 10, color: s.muted)),
                    ],
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class EndpointPicker extends StatelessWidget {
  const EndpointPicker({super.key, required this.desk});
  final DeskController desk;
  @override
  Widget build(BuildContext c) {
    final options = {
      'default': '跟随系统默认设备',
      for (final e in desk.host?.endpoints ?? <Endpoint>[]) e.id: e.name,
    };
    return ChoiceField<String>(
      label: '要串流的音频设备',
      current: options[desk.endpoint] ?? '原设备不可用',
      options: options,
      onPicked: desk.computer.busy ? null : (s) => desk.configure(device: s),
    );
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.desk});
  final DeskController desk;

  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c), host = desk.host;
    final addresses = {
      '': '自动选择局域网',
      for (final a in host?.adapters ?? <Adapter>[])
        a.address: '${a.address}  ·  ${a.name}',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SteelCard(
          large: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Heading('网络与设备', icon: Icons.lan_outlined),
              const SizedBox(height: 16),
              ChoiceField<String>(
                label: '监听网卡',
                current: desk.preferredAddress == null
                    ? '自动选择局域网 · ${desk.address.isEmpty ? '等待网络' : desk.address}'
                    : addresses[desk.preferredAddress] ??
                          '原网卡不可用 · ${desk.address}',
                options: addresses,
                onPicked: desk.mic.busy || desk.computer.busy
                    ? null
                    : (ip) => desk.configure(ip: ip),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  const Expanded(child: Text('电脑声音端口')),
                  Text('${desk.port}', style: mono(c)),
                  IconButton(
                    tooltip: '修改电脑声音端口',
                    onPressed: desk.computer.busy ? null : () => changePort(c),
                    icon: const Icon(Icons.edit_outlined, size: 16),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              EndpointPicker(desk: desk),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SteelCard(
          child: Row(
            children: [
              const Expanded(
                child: Heading('外观', icon: Icons.palette_outlined),
              ),
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: false, label: Text('深色')),
                  ButtonSegment(value: true, label: Text('浅色')),
                ],
                selected: {desk.light},
                onSelectionChanged: (v) => desk.configure(lightTheme: v.first),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SteelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Heading('运行环境', icon: Icons.memory_outlined),
              const SizedBox(height: 12),
              for (final entry in {
                '麦克风接收引擎': host?.mic,
                '电脑声音发送引擎': host?.server,
                'USB/IP 客户端': host?.usbClient,
                '虚拟总线驱动': host?.driver,
              }.entries)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          entry.key,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      Text(
                        entry.value == null
                            ? '检测中'
                            : entry.value!
                            ? '已就绪'
                            : '未找到',
                        style: TextStyle(
                          color: entry.value == null
                              ? s.muted
                              : entry.value!
                              ? s.ok
                              : s.warn,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> changePort(BuildContext c) async {
    var value = desk.port.toString();
    final result = await showDialog<int>(
      context: c,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final port = int.tryParse(value);
          final valid = port != null && DeskController.validPort(port);
          return AlertDialog(
            title: const Text('电脑声音端口'),
            content: TextFormField(
              initialValue: value,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(5),
              ],
              onChanged: (s) => update(() => value = s),
              decoration: InputDecoration(
                labelText: 'TCP / UDP',
                helperText: '范围 1–65535，65527、65529 已保留。',
                errorText: valid ? null : '请输入可用端口。',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: valid ? () => Navigator.pop(context, port) : null,
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );
    if (result != null) desk.configure(serverPort: result);
  }
}
