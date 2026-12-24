import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'controller.dart';
import 'runtime.dart';
import 'steel.dart';

typedef RouteStatus = ({String text, Color color, bool live, bool quiet});

String? _routeWarning(DeskController desk, RouteKind route) {
  if (route == RouteKind.microphone && desk.externalMic) {
    return '先停止原接收器，再刷新设备。';
  }
  return desk.session(route).busy || desk.host == null
      ? null
      : desk.unavailable(route);
}

RouteStatus routeStatus(DeskController desk, RouteKind route, Steel s) {
  RouteStatus status(
    String text,
    Color color, {
    bool live = false,
    bool quiet = false,
  }) => (text: text, color: color, live: live, quiet: quiet);
  if (route == RouteKind.microphone && desk.externalMic) {
    return status('外部接收器', s.warn);
  }
  if (_routeWarning(desk, route) != null) return status('不可用', s.warn);
  final state = desk.session(route);
  return switch (state.phase) {
    Phase.starting => status('正在启动', s.cyan),
    Phase.stopping => status('正在停止', s.cyan),
    Phase.listening when state.peers.isNotEmpty => status(
      '已连接',
      s.ok,
      live: true,
    ),
    Phase.listening => status('等待连接', s.cyan),
    Phase.idle when state.error.isNotEmpty => status('出错', s.fault),
    Phase.idle => status('已停止', s.outline, quiet: true),
  };
}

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

String _phoneLabel(Session state) {
  if (state.peers.isEmpty) return '手机（未连接）';
  final addresses = {
    for (final peer in state.peers) peer.replaceFirst(RegExp(r':\d+$'), ''),
  };
  return '手机 ${addresses.join('、')}';
}

String? _processingLock(DeskController desk) => desk.canConfigureMicrophone
    ? null
    : desk.externalMic
    ? '外部接收器运行时不能更改。'
    : '停止接收后可更改。';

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
    final warning = _routeWarning(desk, route);
    final current = routeStatus(desk, route, s);
    final status = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        StatusDot(current.color, live: current.live),
        const SizedBox(width: 6),
        Text(
          current.text,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ],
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
        const SizedBox(height: QingSteel.sizePanelGap),
        _AudioRoute(route: route, state: state),
        const SizedBox(height: QingSteel.sizePanelGap),
        if (mic)
          _MicrophoneProcessing(desk: desk)
        else
          SteelCard(
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _EndpointPicker(desk: desk),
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
    final mic = route == RouteKind.microphone;
    final phone = (Icons.phone_android_rounded, _phoneLabel(state));
    final (source, target) = mic
        ? (phone, (Icons.mic_none_rounded, 'LyAudio Microphone'))
        : ((Icons.desktop_windows_outlined, '电脑播放设备'), phone);
    Widget end(String caption, (IconData, String) node, {bool last = false}) =>
        Column(
          crossAxisAlignment: last
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(node.$1, size: 16, color: s.cyan),
                const SizedBox(width: 6),
                Text(caption, style: TextStyle(color: s.muted, fontSize: 12)),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              node.$2,
              textAlign: last ? TextAlign.end : TextAlign.start,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ],
        );
    return SteelCard(
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: end('来自', source)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: SizedBox(
                  width: 56,
                  child: FlowArrow(active: state.peers.isNotEmpty),
                ),
              ),
              Expanded(child: end('输出到', target, last: true)),
            ],
          ),
          if (mic) ...[const SizedBox(height: 20), _InputMeter(state: state)],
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
    return ValueListenableBuilder<double?>(
      valueListenable: state.peak,
      builder: (c, peak, _) => Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text('输入电平', style: TextStyle(color: s.muted, fontSize: 13)),
              const Spacer(),
              Text.rich(
                TextSpan(
                  text: LevelMeter.readout(peak),
                  style: mono(
                    c,
                    size: 26,
                    weight: FontWeight.w600,
                    color: peak == null ? s.muted : s.ink,
                  ),
                  children: [
                    TextSpan(
                      text: ' dBFS',
                      style: mono(c, size: 12, color: s.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LevelMeter(peak: peak, segments: 40, height: 28),
        ],
      ),
    );
  }
}

class _MicrophoneProcessing extends StatelessWidget {
  const _MicrophoneProcessing({required this.desk});
  final DeskController desk;

  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    final editable = desk.canConfigureMicrophone;
    final devices = {
      'default': '跟随系统默认播放设备',
      for (final e in desk.host?.endpoints ?? const <Endpoint>[]) e.id: e.name,
    };
    const strengths = {
      DenoiseStrength.standard: '标准',
      DenoiseStrength.strong: '强',
    };
    final (echoText, echoColor) = switch (desk.echoState) {
      EchoState.active => ('正在消除回声', s.ok),
      EchoState.waiting => ('等待播放参考信号', s.cyan),
      EchoState.bypass => ('回声消除已旁路', s.warn),
      null => ('手机靠近音响时，消除录进去的电脑声音', s.muted),
    };
    final detail = desk.echoMessage;
    Widget toggle({
      required String title,
      required String semantics,
      required String subtitle,
      required Color color,
      required bool value,
      required void Function(bool) onChanged,
    }) => Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(subtitle, style: TextStyle(color: color, fontSize: 13)),
            ],
          ),
        ),
        const SizedBox(width: 16),
        Semantics(
          label: semantics,
          child: Switch(value: value, onChanged: editable ? onChanged : null),
        ),
      ],
    );
    return SteelCard(
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            toggle(
              title: '回声消除',
              semantics: '消除电脑音响回声',
              subtitle: detail.isEmpty || detail == echoText
                  ? echoText
                  : '$echoText · $detail',
              color: echoColor,
              value: desk.echoCancellation,
              onChanged: (v) => desk.configure(cancelEcho: v),
            ),
            if (desk.echoCancellation)
              ChoiceField<String>(
                label: '参考音响',
                current: devices[desk.echoReference] ?? '原参考音响不可用',
                selected: desk.echoReference,
                options: devices,
                onPicked: editable
                    ? (v) => desk.configure(referenceDevice: v)
                    : null,
                inline: true,
              ),
            const Divider(height: 25),
            toggle(
              title: 'AI 语音降噪',
              semantics: 'AI 语音降噪',
              subtitle: '压低键盘和鼠标声',
              color: s.muted,
              value: desk.aiDenoise,
              onChanged: (v) => desk.configure(denoise: v),
            ),
            if (desk.aiDenoise)
              ChoiceField<DenoiseStrength>(
                label: '降噪强度',
                current: strengths[desk.denoiseStrength]!,
                selected: desk.denoiseStrength,
                options: strengths,
                onPicked: editable
                    ? (strength) => desk.configure(strength: strength)
                    : null,
                inline: true,
              ),
            if (_processingLock(desk) case final String note)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: _LockNote(note),
              ),
          ],
        ),
      ),
    );
  }
}

class _LockNote extends StatelessWidget {
  const _LockNote(this.text);
  final String text;

  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    return Row(
      children: [
        Icon(Icons.lock_outline_rounded, size: 14, color: s.muted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(text, style: TextStyle(color: s.muted, fontSize: 12)),
        ),
      ],
    );
  }
}

class _EndpointPicker extends StatelessWidget {
  const _EndpointPicker({required this.desk});
  final DeskController desk;
  @override
  Widget build(BuildContext c) {
    final options = {
      'default': '跟随系统默认设备',
      for (final e in desk.host?.endpoints ?? <Endpoint>[]) e.id: e.name,
    };
    return ChoiceField<String>(
      label: '播放设备',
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
    const backends = {
      AecBackend.sonora: 'Sonora（双参考）',
      AecBackend.speex: 'Speex（单参考）',
    };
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
                const Heading('网络', icon: Icons.lan_outlined),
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
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        SteelCard(
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Heading('声音处理', icon: Icons.graphic_eq),
                const SizedBox(height: 10),
                ChoiceField<AecBackend>(
                  label: '回声消除算法',
                  current: backends[desk.aecBackend]!,
                  selected: desk.aecBackend,
                  options: backends,
                  onPicked: desk.canConfigureMicrophone
                      ? (backend) => desk.configure(backend: backend)
                      : null,
                  inline: true,
                ),
                Text(
                  '默认使用 Sonora。回声消除效果不理想时，可以换成 Speex 对比。',
                  style: TextStyle(color: s.muted, fontSize: 12),
                ),
                if (_processingLock(desk) case final String note)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: _LockNote(note),
                  ),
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
