import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../steel.dart';
import 'controller.dart';
import 'targets.dart';

class PhoneApp extends StatefulWidget {
  const PhoneApp({super.key, required this.desk});
  final PhoneDesk desk;
  @override
  State<PhoneApp> createState() => _PhoneAppState();
}

class _PhoneAppState extends State<PhoneApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(widget.desk.initialize());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(widget.desk.refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.desk.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => ListenableBuilder(
    listenable: widget.desk,
    builder: (c, _) => MaterialApp(
      title: 'LyAudio',
      debugShowCheckedModeBanner: false,
      theme: Steel(widget.desk.light).theme(),
      builder: (context, child) {
        final steel = Steel.of(context);
        final icons = steel.light ? Brightness.dark : Brightness.light;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: icons,
            systemNavigationBarColor: steel.low,
            systemNavigationBarIconBrightness: icons,
            systemNavigationBarContrastEnforced: false,
          ),
          child: child!,
        );
      },
      home: PhoneHome(desk: widget.desk),
    ),
  );
}

class PhoneHome extends StatefulWidget {
  const PhoneHome({super.key, required this.desk});
  final PhoneDesk desk;
  @override
  State<PhoneHome> createState() => _PhoneHomeState();
}

class _PhoneHomeState extends State<PhoneHome> {
  int tab = 0;
  static const names = ['手机麦克风', '电脑声音', '设置'];
  static const icons = [
    Icons.mic_none_rounded,
    Icons.speaker_outlined,
    Icons.tune_rounded,
  ];
  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c), desk = widget.desk;
    final wide = MediaQuery.sizeOf(c).width >= 700;
    final route = tab < PhoneRoute.values.length
        ? PhoneRoute.values[tab]
        : null;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 6, 12, 8),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: s.cyan,
                  borderRadius: BorderRadius.circular(QingSteel.radiusSm),
                ),
                child: Icon(
                  Icons.graphic_eq_rounded,
                  size: 20,
                  color: s.onCyan,
                ),
              ),
              const SizedBox(width: 9),
              Text(
                'LyAudio',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: s.ink,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '刷新服务和局域网电脑',
                onPressed: desk.pending || desk.scanning ? null : desk.refresh,
                icon: const Icon(Icons.refresh_rounded, size: 19),
              ),
            ],
          ),
        ),
        Expanded(
          child: PageFade(
            child: ListView(
              key: PageStorageKey('phone-tab-$tab'),
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 16),
              children: [
                if (route == null) ...[
                  if (desk.preferencesError.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        desk.preferencesError,
                        style: TextStyle(color: s.warn),
                      ),
                    ),
                  _PhoneSettings(desk: desk),
                ] else
                  _PhoneRoutePanel(desk: desk, route: route),
              ],
            ),
          ),
        ),
        if (route != null)
          _PhoneAction(key: ValueKey(route), desk: desk, route: route),
      ],
    );
    final content = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: body,
      ),
    );
    return Scaffold(
      body: SafeArea(
        bottom: wide,
        child: wide
            ? Row(
                children: [
                  NavigationRail(
                    selectedIndex: tab,
                    labelType: NavigationRailLabelType.all,
                    onDestinationSelected: (i) => setState(() => tab = i),
                    destinations: [
                      for (var i = 0; i < names.length; i++)
                        NavigationRailDestination(
                          icon: Icon(icons[i]),
                          label: Text(names[i]),
                        ),
                    ],
                  ),
                  Expanded(child: content),
                ],
              )
            : content,
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: tab,
              height: 66,
              onDestinationSelected: (i) => setState(() => tab = i),
              destinations: [
                for (var i = 0; i < names.length; i++)
                  NavigationDestination(icon: Icon(icons[i]), label: names[i]),
              ],
            ),
    );
  }
}

class _PhoneAction extends StatelessWidget {
  const _PhoneAction({super.key, required this.desk, required this.route});
  final PhoneDesk desk;
  final PhoneRoute route;

  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    final mic = route == PhoneRoute.microphone;
    final current = desk.route == route;
    final running = current && desk.streaming;
    final switching = !current && desk.streaming;
    final failed = current && desk.phase == PhonePhase.error;
    final permissionDenied = mic && desk.permissionDenied;
    final label = desk.resolvingStart && desk.scanning
        ? '正在查找电脑…'
        : desk.pending || desk.resolvingStart
        ? '请稍候…'
        : running
        ? (mic ? '停止发送' : '停止收听')
        : switching
        ? (mic ? '切换为发送麦克风' : '切换为收听电脑')
        : (mic ? '开始发送' : '开始收听');
    final messages = [
      if (desk.commandError.isNotEmpty && (!desk.permissionDenied || mic))
        desk.commandError,
      if (failed && desk.message.isNotEmpty) desk.message,
      if (failed && desk.detail.isEmpty) mic ? '确认电脑已开启麦克风接收。' : '确认电脑已开启声音发送。',
      if (switching) '切换后将停止当前的${desk.route.label}。',
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (messages.isNotEmpty || permissionDenied) ...[
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(c).height * .22,
              ),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final message in messages)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: SelectableText(
                          message,
                          style: TextStyle(color: s.warn, fontSize: 13),
                        ),
                      ),
                    if (failed && desk.detail.isNotEmpty)
                      _ErrorDetail(desk.detail, key: ValueKey(desk.detail)),
                    if (permissionDenied)
                      TextButton.icon(
                        onPressed: desk.openPermissions,
                        icon: const Icon(Icons.open_in_new_rounded, size: 16),
                        label: const Text('打开应用设置'),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
          ],
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: running ? s.selected : null,
              foregroundColor: running ? s.onSelected : null,
              minimumSize: const Size.fromHeight(56),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(QingSteel.radiusMd),
              ),
              textStyle: Theme.of(c).textTheme.titleMedium
                  ?.copyWith(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            onPressed: !desk.ready || desk.pending || desk.resolvingStart
                ? null
                : () async {
                    if (running) {
                      await desk.stop();
                    } else if (!await desk.start(route) && c.mounted) {
                      if (await chooseComputer(c, desk) && c.mounted) {
                        await desk.start(route);
                      }
                    }
                  },
            icon: Icon(
              running ? Icons.stop_rounded : Icons.play_arrow_rounded,
              size: 21,
            ),
            label: Text(label, textAlign: TextAlign.center),
          ),
        ],
      ),
    );
  }
}

class _ErrorDetail extends StatefulWidget {
  const _ErrorDetail(this.text, {super.key});
  final String text;
  @override
  State<_ErrorDetail> createState() => _ErrorDetailState();
}

class _ErrorDetailState extends State<_ErrorDetail> {
  bool open = false;
  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          expanded: open,
          child: TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: s.muted,
              padding: EdgeInsets.zero,
            ),
            onPressed: () => setState(() => open = !open),
            icon: Icon(
              open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              size: 18,
            ),
            label: const Text('技术详情', style: TextStyle(fontSize: 13)),
          ),
        ),
        if (open)
          SelectableText(
            widget.text,
            style: TextStyle(color: s.muted, fontSize: 12),
          ),
      ],
    );
  }
}

class _PhoneRoutePanel extends StatelessWidget {
  const _PhoneRoutePanel({required this.desk, required this.route});
  final PhoneDesk desk;
  final PhoneRoute route;

  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    final mic = route == PhoneRoute.microphone;
    final current = desk.route == route;
    final phase = current ? desk.phase : PhonePhase.idle;
    final active = phase == PhonePhase.active;
    final address = current && desk.streaming && desk.peer.isNotEmpty
        ? desk.peer
        : desk.address;
    final canChoose = !desk.streaming && !desk.pending && !desk.resolvingStart;
    final status = !desk.ready
        ? '检测中'
        : switch (phase) {
            PhonePhase.active => '已连接',
            PhonePhase.connecting => '连接中',
            PhonePhase.error => '连接失败',
            PhonePhase.idle => '未连接',
          };
    final statusColor = switch (phase) {
      PhonePhase.active => s.ok,
      PhonePhase.connecting => s.cyan,
      PhonePhase.error => s.warn,
      PhonePhase.idle => s.outline,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: s.low,
          borderRadius: BorderRadius.circular(QingSteel.radiusMd),
          clipBehavior: Clip.antiAlias,
          child: Semantics(
            container: true,
            button: true,
            enabled: canChoose,
            label: address.isEmpty ? null : '电脑',
            child: InkWell(
              onTap: canChoose ? () => chooseComputer(c, desk) : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 24),
                  child: Row(
                    children: [
                      Icon(
                        Icons.desktop_windows_outlined,
                        size: 20,
                        color: s.cyan,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          address.isNotEmpty
                              ? address
                              : desk.scanning
                              ? '正在搜索电脑…'
                              : '选择电脑',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: address.isEmpty
                              ? const TextStyle(fontSize: 14)
                              : mono(c, size: 15, weight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(width: 6),
                      StatusDot(statusColor, size: 7, live: active),
                      const SizedBox(width: 4),
                      Text(
                        status,
                        style: TextStyle(color: s.muted, fontSize: 13),
                      ),
                      if (canChoose) ...[
                        const SizedBox(width: 4),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: s.muted,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        Semantics(
          container: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 34),
            child: Row(
              children: [
                Expanded(
                  child: _Node(
                    icon: mic
                        ? Icons.mic_none_rounded
                        : Icons.desktop_windows_outlined,
                    label: mic ? '手机麦克风' : '电脑',
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: SizedBox(width: 54, child: FlowArrow(active: active)),
                ),
                Expanded(
                  child: _Node(
                    icon: mic
                        ? Icons.desktop_windows_outlined
                        : Icons.volume_up_outlined,
                    label: mic ? '电脑' : '手机扬声器',
                  ),
                ),
              ],
            ),
          ),
        ),
        if (active)
          Semantics(
            container: true,
            child: _Meter(desk: desk, route: route),
          ),
      ],
    );
  }
}

class _Node extends StatelessWidget {
  const _Node({required this.icon, required this.label});
  final IconData icon;
  final String label;
  @override
  Widget build(BuildContext c) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, color: Steel.of(c).cyan, size: 34),
      const SizedBox(height: 8),
      Text(
        label,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
    ],
  );
}

class _Meter extends StatelessWidget {
  const _Meter({required this.desk, required this.route});
  final PhoneDesk desk;
  final PhoneRoute route;
  @override
  Widget build(BuildContext c) {
    return SteelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ValueListenableBuilder<double?>(
            valueListenable: desk.peak,
            builder: (c, value, _) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          route == PhoneRoute.microphone ? '输入电平' : '播放电平',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        '${LevelMeter.readout(value)} dBFS',
                        style: mono(c, size: 15, weight: FontWeight.w600),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  LevelMeter(peak: value, segments: 28),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _PhoneSettings extends StatelessWidget {
  const _PhoneSettings({required this.desk});
  final PhoneDesk desk;
  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    final canChoose = !desk.streaming && !desk.pending && !desk.resolvingStart;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SteelCard(
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Heading('局域网连接', icon: Icons.lan_outlined),
                const SizedBox(height: 8),
                Semantics(
                  container: true,
                  button: true,
                  enabled: canChoose,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(QingSteel.radiusSm),
                    onTap: canChoose ? () => chooseComputer(c, desk) : null,
                    child: SettingsRow(
                      label: '电脑地址',
                      value: desk.address.isEmpty ? '尚未选择' : desk.address,
                      icon: Icons.chevron_right_rounded,
                      enabled: canChoose,
                    ),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  minTileHeight: 44,
                  title: const Text('电脑声音端口', style: TextStyle(fontSize: 14)),
                  trailing: Text(
                    '${desk.port}',
                    style: mono(c, size: 14, color: s.muted),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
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
                onSelectionChanged: (v) => desk.theme(v.first),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
