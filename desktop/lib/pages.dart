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

String _sessionHint(DeskController desk, RouteKind route) {
  final mic = route == RouteKind.microphone;
  final state = desk.session(route);
  final page = mic ? '手机麦克风' : '电脑声音';
  final button = mic ? '开始发送' : '开始收听';
  final name = desk.host?.name ?? '这台电脑';
  return switch (state.phase) {
    Phase.starting || Phase.stopping => '请稍候',
    Phase.idle => '点「${mic ? '开始接收' : '开始发送'}」后，用手机连接这台电脑',
    Phase.listening when state.peers.isNotEmpty =>
      mic ? '在录音或通话软件中选择 LyAudio Microphone' : '手机已连接到这台电脑',
    Phase.listening when desk.discoveryError.isNotEmpty =>
      '在手机上打开 LyAudio 的「$page」，填写下方地址，再点「$button」',
    Phase.listening => '在手机上打开 LyAudio 的「$page」，选择「$name」，再点「$button」',
  };
}

Future<void> _copyHostAddress(BuildContext c, String address) async {
  await Clipboard.setData(ClipboardData(text: address));
  if (c.mounted) {
    ScaffoldMessenger.of(c).showSnackBar(
      const SnackBar(
        content: Text('已复制主机地址'),
        duration: Duration(seconds: 1),
        width: 240,
      ),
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
    if (mic && desk.needsUsbip) return _DriverSetup(desk: desk);
    final state = desk.session(route);
    final s = Steel.of(c);
    final unavailable = desk.unavailable(route);
    final external = mic && desk.externalMic;
    final connected = state.peers.isNotEmpty;
    final waiting = state.phase == Phase.listening && !connected;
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
          StatusDot(
            external || warning != null
                ? s.warn
                : connected
                ? s.ok
                : state.busy
                ? s.cyan
                : s.outline,
            live: connected && !external && warning == null,
          ),
          const SizedBox(width: 6),
          Text(
            external ? '外部接收器' : _sessionStatus(state, warning != null),
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
    final hint = Text(
      warning ?? (desk.host == null ? '正在检测本机环境' : _sessionHint(desk, route)),
      style: TextStyle(
        color: warning != null
            ? s.warn
            : waiting
            ? s.ink
            : s.muted,
        fontSize: 13,
      ),
    );
    final address = Wrap(
      spacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          waiting ? '手机找不到这台电脑？手动填写' : '手动连接地址',
          style: TextStyle(color: s.muted, fontSize: 12),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SelectableText(
                '${desk.address}:$port',
                maxLines: 1,
                style: mono(c, size: 12, color: s.muted),
              ),
            ),
            IconButton(
              tooltip: '复制主机地址',
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              padding: EdgeInsets.zero,
              icon: const Icon(Icons.copy_outlined, size: 15),
              onPressed: () => _copyHostAddress(c, desk.address),
            ),
          ],
        ),
      ],
    );
    final details = [
      const SizedBox(height: 6),
      hint,
      if (desk.address.isNotEmpty) ...[const SizedBox(height: 2), address],
    ];
    final action = external
        ? OutlinedButton.icon(
            onPressed: desk.refreshing ? null : desk.refresh,
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text('重新检测'),
          )
        : FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: state.busy ? s.selected : null,
              foregroundColor: state.busy ? s.onSelected : null,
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
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [status, ...details],
                        ),
                      ),
                      const SizedBox(width: 16),
                      action,
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [status, const Spacer(), action]),
                      ...details,
                    ],
                  ),
          ),
        ),
        if (state.error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: SelectableText(
              state.error,
              style: TextStyle(color: s.fault, fontSize: 13),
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

class _DriverSetup extends StatelessWidget {
  const _DriverSetup({required this.desk});
  final DeskController desk;

  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c), host = desk.host!;
    Widget row(String name, bool ready, String help) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Row(
        children: [
          Icon(
            ready ? Icons.check_circle_rounded : Icons.error_rounded,
            size: 20,
            color: ready ? s.ok : s.warn,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (!ready)
                  Text(help, style: TextStyle(color: s.muted, fontSize: 12)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text(
            ready ? '已就绪' : '未找到',
            style: TextStyle(color: ready ? s.ok : s.warn, fontSize: 13),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '先安装虚拟麦克风驱动',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                '安装后，Windows 才能把手机识别为麦克风',
                style: TextStyle(color: s.muted, fontSize: 13),
              ),
            ],
          ),
        ),
        SteelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              row('麦克风接收引擎', host.mic, '程序文件不完整，请重新解压整个 LyAudio 目录'),
              const Divider(height: 1),
              row('USB/IP 客户端', host.usbClient, '包含在 usbip-win2 安装包中'),
              const Divider(height: 1),
              row('虚拟总线驱动', host.driver, '包含在 usbip-win2 安装包中'),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton.icon(
                    onPressed: desk.openDriverPage,
                    icon: const Icon(Icons.open_in_new_rounded, size: 17),
                    label: const Text('打开下载页'),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(52, QingSteel.sizeCtlH),
                    ),
                    onPressed: desk.refreshing ? null : desk.refresh,
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: Text(desk.refreshing ? '正在检测' : '重新检测'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                '下载并运行 $usbipInstaller，装好后点「重新检测」。',
                style: TextStyle(color: s.muted, fontSize: 13),
              ),
            ],
          ),
        ),
        if (desk.mic.error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: SelectableText(
              desk.mic.error,
              style: TextStyle(color: s.fault, fontSize: 13),
            ),
          ),
        if (desk.unavailable(RouteKind.computer) == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(
              '「电脑声音」不需要这个驱动，现在就能使用。',
              style: TextStyle(color: s.muted, fontSize: 13),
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
        child: FlowArrow(active: linked),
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
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Pill(status.$1, status.$2),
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
          const label = Text('输入电平', style: TextStyle(fontSize: 14));
          final readout = Text(
            '${LevelMeter.readout(peak)} dBFS',
            style: mono(c, size: 14),
          );
          final scale = LevelMeter(peak: peak, segments: 22, height: 13);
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
