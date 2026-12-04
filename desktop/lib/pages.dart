import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'controller.dart';
import 'runtime.dart';
import 'steel.dart';

String _sessionStatus(Session state, bool unavailable) => switch (state.phase) {
  Phase.starting => '正在启动',
  Phase.stopping => '正在停止',
  Phase.listening => state.peers.isEmpty ? '等待连接' : '已连接',
  Phase.idle => unavailable ? '不可用' : '已停止',
};

Future<void> _copyHostAddress(BuildContext c, String address) async {
  await Clipboard.setData(ClipboardData(text: address));
  if (c.mounted) {
    ScaffoldMessenger.of(c).showSnackBar(
      const SnackBar(content: Text('已复制主机地址'), duration: Duration(seconds: 1)),
    );
  }
}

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
    final port = mic ? 65529 : desk.port;
    final warning = external
        ? '先停止原接收器，再刷新设备。'
        : !state.busy && desk.host != null
        ? unavailable
        : null;
    final status = Tooltip(
      message: state.peers.join('\n'),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.circle,
            size: 9,
            color: external || warning != null
                ? s.warn
                : connected
                ? s.ok
                : state.busy
                ? s.cyan
                : s.outline,
          ),
          const SizedBox(width: 8),
          Text(
            external ? '外部接收器' : _sessionStatus(state, warning != null),
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
    final address = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (desk.address.isEmpty)
          Text('暂无连接地址', style: TextStyle(color: s.muted))
        else ...[
          Flexible(
            child: SelectableText(
              '${desk.address}:$port',
              maxLines: 1,
              style: mono(c, size: 15),
            ),
          ),
          IconButton(
            tooltip: '复制主机地址',
            icon: const Icon(Icons.copy_outlined, size: 17),
            onPressed: () => _copyHostAddress(c, desk.address),
          ),
        ],
      ],
    );
    final action = external
        ? OutlinedButton.icon(
            onPressed: desk.refreshing ? null : desk.refresh,
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text('重新检测'),
          )
        : FilledButton.icon(
            style: FilledButton.styleFrom(
              minimumSize: const Size(124, QingSteel.sizeCtlH),
              textStyle: Theme.of(c).textTheme.labelLarge
                  ?.copyWith(fontSize: 13, fontWeight: FontWeight.w600),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(QingSteel.radiusMd),
              ),
            ),
            onPressed:
                state.phase == Phase.stopping ||
                    (!state.busy && unavailable != null)
                ? null
                : () => state.busy ? desk.stop(route) : desk.start(route),
            icon: Icon(
              state.busy ? Icons.stop_rounded : Icons.play_arrow_rounded,
              size: 18,
            ),
            label: Text('${state.busy ? '停止' : '开始'}${mic ? '接收' : '发送'}'),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SteelCard(
          inset: 16,
          child: LayoutBuilder(
            builder: (context, bounds) => bounds.maxWidth >= 480
                ? Row(
                    children: [
                      status,
                      Container(
                        width: 1,
                        height: 22,
                        color: s.line,
                        margin: const EdgeInsets.symmetric(horizontal: 16),
                      ),
                      Expanded(child: address),
                      action,
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [status, const Spacer(), action]),
                      const SizedBox(height: 4),
                      address,
                    ],
                  ),
          ),
        ),
        if (warning != null || state.error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (warning != null)
                  Text(warning, style: TextStyle(color: s.warn, fontSize: 13)),
                if (state.error.isNotEmpty)
                  SelectableText(
                    state.error,
                    style: TextStyle(color: s.fault, fontSize: 13),
                  ),
              ],
            ),
          ),
        _AudioRoute(route: route, state: state),
        if (mic)
          _MicrophoneProcessing(desk: desk)
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Divider(height: 1),
                const SizedBox(height: 8),
                _EndpointPicker(desk: desk, label: '播放设备'),
                if (desk.host?.endpointError case final String error
                    when error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      error,
                      style: TextStyle(color: s.warn, fontSize: 13),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _AudioRoute extends StatelessWidget {
  const _AudioRoute({required this.route, required this.state});
  final RouteKind route;
  final Session state;

  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    final linked = state.peers.isNotEmpty;
    final color = linked ? s.cyan : s.outline;
    Widget node(IconData icon, String text) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 54, color: s.cyan),
        const SizedBox(height: 10),
        Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ],
    );
    final mic = route == RouteKind.microphone;
    final source = mic
        ? node(Icons.phone_android_rounded, '手机')
        : node(Icons.desktop_windows_outlined, '电脑播放设备');
    final target = mic
        ? node(Icons.mic_none_rounded, 'LyAudio Microphone')
        : node(Icons.phone_android_rounded, '手机扬声器');
    final meter = mic ? _InputMeter(state: state) : null;
    Widget arrow({double? width}) => Padding(
      padding: const EdgeInsets.only(bottom: 27),
      child: SizedBox(
        width: width,
        child: Row(
          children: [
            Expanded(child: Divider(height: 1, thickness: 1, color: color)),
            Icon(Icons.arrow_forward_rounded, size: 16, color: color),
          ],
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, bounds) => bounds.maxWidth >= 650
          ? Padding(
              padding: const EdgeInsets.fromLTRB(26, 120, 26, 106),
              child: Row(
                children: [
                  SizedBox(width: mic ? 86 : 142, child: source),
                  if (meter != null) ...[
                    arrow(width: 56),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 27),
                        child: meter,
                      ),
                    ),
                    arrow(width: 56),
                  ] else
                    Expanded(child: arrow()),
                  SizedBox(width: mic ? 164 : 142, child: target),
                ],
              ),
            )
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 28),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(child: source),
                      arrow(width: 56),
                      Expanded(child: target),
                    ],
                  ),
                  if (meter != null) ...[const SizedBox(height: 18), meter],
                ],
              ),
            ),
    );
  }
}

class _MicrophoneProcessing extends StatelessWidget {
  const _MicrophoneProcessing({required this.desk});
  final DeskController desk;

  @override
  Widget build(BuildContext context) {
    final steel = Steel.of(context);
    final devices = {
      'default': '跟随系统默认播放设备',
      for (final e in desk.host?.endpoints ?? const <Endpoint>[]) e.id: e.name,
    };
    const backends = {
      AecBackend.sonora: 'Sonora（双参考）',
      AecBackend.speex: 'Speex（单参考）',
    };
    const strengths = {
      DenoiseStrength.standard: '标准',
      DenoiseStrength.strong: '强',
    };
    final status = switch (desk.echoState) {
      EchoState.active => ('正在消除回声', steel.ok),
      EchoState.waiting => ('等待播放参考信号', steel.cyan),
      EchoState.bypass => ('回声消除已旁路', steel.warn),
      null => null,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 1),
          const SizedBox(height: 8),
          Row(
            children: [
              const Expanded(
                child: Heading('回声消除', icon: Icons.spatial_audio_off_outlined),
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
            Padding(
              padding: const EdgeInsets.only(left: 27),
              child: ChoiceField<AecBackend>(
                label: '回声消除算法',
                current: backends[desk.aecBackend]!,
                selected: desk.aecBackend,
                options: backends,
                onPicked: desk.canConfigureMicrophone
                    ? (backend) => desk.configure(backend: backend)
                    : null,
                inline: true,
              ),
            ),
            if (desk.canConfigureMicrophone)
              Padding(
                padding: const EdgeInsets.only(left: 27),
                child: ChoiceField<String>(
                  label: '参考音响',
                  current: devices[desk.echoReference] ?? '原参考音响不可用',
                  selected: desk.echoReference,
                  options: devices,
                  onPicked: (v) => desk.configure(referenceDevice: v),
                  inline: true,
                ),
              ),
            if (status != null) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(27, 0, 0, 8),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  children: [
                    Text(status.$1, style: TextStyle(color: status.$2)),
                    if (desk.echoMessage.isNotEmpty &&
                        desk.echoMessage != status.$1)
                      Text(
                        desk.echoMessage,
                        style: TextStyle(color: steel.muted),
                      ),
                  ],
                ),
              ),
            ],
          ],
          const SizedBox(height: 8),
          const Divider(height: 1),
          const SizedBox(height: 8),
          Row(
            children: [
              const Expanded(child: Heading('AI 语音降噪', icon: Icons.graphic_eq)),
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
          if (desk.aiDenoise)
            Padding(
              padding: const EdgeInsets.only(left: 27),
              child: ChoiceField<DenoiseStrength>(
                label: '降噪强度',
                current: strengths[desk.denoiseStrength]!,
                selected: desk.denoiseStrength,
                options: strengths,
                onPicked: desk.canConfigureMicrophone
                    ? (strength) => desk.configure(strength: strength)
                    : null,
                inline: true,
              ),
            ),
        ],
      ),
    );
  }
}

class _InputMeter extends StatelessWidget {
  const _InputMeter({required this.state});
  final Session state;

  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      decoration: BoxDecoration(
        color: s.mid,
        border: Border.all(color: s.line),
        borderRadius: BorderRadius.circular(QingSteel.radiusMd),
      ),
      child: ValueListenableBuilder<double?>(
        valueListenable: state.peak,
        builder: (c, peak, _) {
          const segments = 22;
          final db = peak == null || peak == 0
              ? double.negativeInfinity
              : 20 * math.log(peak) / math.ln10;
          final filled = ((db.clamp(-60, 0) + 60) / 60 * segments).round();
          final value = peak == null
              ? '—'
              : db.isFinite
              ? db.toStringAsFixed(1)
              : '−∞';
          const label = Text('输入电平', style: TextStyle(fontSize: 14));
          final readout = Text('$value dBFS', style: mono(c, size: 14));
          final scale = ExcludeSemantics(
            child: Row(
              children: [
                for (var i = 0; i < segments; i++)
                  Expanded(
                    child: Container(
                      margin: EdgeInsets.only(right: i == segments - 1 ? 0 : 2),
                      height: 13,
                      decoration: BoxDecoration(
                        color: i >= filled
                            ? s.high
                            : i == segments - 1
                            ? s.ng
                            : i >= segments - 4
                            ? s.warn
                            : s.cyan,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
              ],
            ),
          );
          return LayoutBuilder(
            builder: (context, bounds) => bounds.maxWidth >= 300
                ? Row(
                    children: [
                      label,
                      const SizedBox(width: 12),
                      Expanded(child: scale),
                      const SizedBox(width: 12),
                      readout,
                    ],
                  )
                : Column(
                    children: [
                      Row(children: [label, const Spacer(), readout]),
                      const SizedBox(height: 10),
                      scale,
                    ],
                  ),
          );
        },
      ),
    );
  }
}

class _EndpointPicker extends StatelessWidget {
  const _EndpointPicker({required this.desk, this.label = '串流音频设备'});
  final DeskController desk;
  final String label;
  @override
  Widget build(BuildContext c) {
    final options = {
      'default': '跟随系统默认设备',
      for (final e in desk.host?.endpoints ?? <Endpoint>[]) e.id: e.name,
    };
    return ChoiceField<String>(
      label: label,
      current: options[desk.endpoint] ?? '原设备不可用',
      selected: desk.endpoint,
      options: options,
      onPicked: desk.computer.busy ? null : (s) => desk.configure(device: s),
      inline: true,
    );
  }
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.desk});
  final DeskController desk;

  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c), host = desk.host;
    final adapters = {
      for (final a in host?.adapters ?? <Adapter>[])
        if (!a.isLoopback) a.address: '${a.name} · ${a.address}',
    };
    final options = {'': '自动选择网卡', ...adapters};
    final preferred = desk.preferredAddress ?? '';
    final localOnly =
        host?.adapters.any((a) => a.address == preferred && a.isLoopback) ??
        false;
    final networkValue =
        adapters[preferred] ??
        switch (host) {
          null => '检测中',
          _ when adapters.containsKey(desk.address) =>
            '${preferred.isEmpty ? '自动' : '备用'} · ${desk.address}',
          _ when localOnly => '仅限本机',
          _ when preferred.isNotEmpty => '原网卡不可用',
          _ => '暂无可用网卡',
        };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SteelCard(
          large: true,
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Heading('网络与设备', icon: Icons.lan_outlined),
                const SizedBox(height: 10),
                ChoiceField<String>(
                  label: '局域网网卡',
                  current: networkValue,
                  selected: preferred,
                  options: options,
                  onPicked: desk.mic.busy || desk.computer.busy
                      ? null
                      : (ip) => desk.configure(ip: ip),
                  inline: true,
                ),
                InkWell(
                  borderRadius: BorderRadius.circular(QingSteel.radiusSm),
                  onTap: desk.computer.busy ? null : () => changePort(c),
                  child: SettingsRow(
                    label: '电脑声音端口',
                    value: '${desk.port}',
                    icon: Icons.edit_outlined,
                    enabled: !desk.computer.busy,
                  ),
                ),
                _EndpointPicker(desk: desk),
              ],
            ),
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
