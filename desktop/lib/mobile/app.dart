import 'dart:async';
import 'dart:math' as math;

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
    final body = ListView(
      key: PageStorageKey('phone-tab-$tab'),
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
      children: [
        Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: s.cyan,
                borderRadius: BorderRadius.circular(QingSteel.radiusSm),
              ),
              child: Icon(Icons.graphic_eq_rounded, size: 20, color: s.onCyan),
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
        const SizedBox(height: 12),
        Text(
          names[tab],
          style: const TextStyle(
            fontSize: 26,
            height: 1.32,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 16),
        if (desk.commandError.isNotEmpty ||
            desk.preferencesError.isNotEmpty) ...[
          _Feedback(desk: desk),
          const SizedBox(height: 12),
        ],
        if (tab == 2)
          _PhoneSettings(desk: desk)
        else
          _PhoneRoutePanel(desk: desk, route: PhoneRoute.values[tab]),
      ],
    );
    return Scaffold(
      body: SafeArea(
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
                  Expanded(child: body),
                ],
              )
            : body,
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

class _Feedback extends StatelessWidget {
  const _Feedback({required this.desk});
  final PhoneDesk desk;
  @override
  Widget build(BuildContext c) => SteelCard(
    inset: 14,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final error in [
          desk.commandError,
          desk.preferencesError,
        ].where((e) => e.isNotEmpty))
          Text(error, style: TextStyle(fontSize: 13, color: Steel.of(c).warn)),
        if (desk.permissionDenied)
          TextButton.icon(
            onPressed: desk.openPermissions,
            icon: const Icon(Icons.open_in_new_rounded, size: 15),
            label: const Text('打开应用设置'),
          ),
      ],
    ),
  );
}

class _PhoneRoutePanel extends StatelessWidget {
  const _PhoneRoutePanel({required this.desk, required this.route});
  final PhoneDesk desk;
  final PhoneRoute route;
  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    final mic = route == PhoneRoute.microphone, current = desk.route == route;
    final phase = current ? desk.phase : PhonePhase.idle;
    final running = current && desk.streaming;
    final other = !current && desk.streaming;
    final address = running ? desk.peer : desk.address;
    final port = running
        ? desk.peerPort
        : mic
        ? 65529
        : desk.port;
    final status = !desk.ready
        ? '检测中'
        : switch (phase) {
            PhonePhase.active => '已连接',
            PhonePhase.connecting => '连接中',
            PhonePhase.error => '连接失败',
            PhonePhase.idle => '未连接',
          };
    final label = running
        ? (mic ? '停止发送' : '停止收听')
        : other
        ? (mic ? '切换为发送麦克风' : '切换为收听电脑')
        : (mic ? '开始发送' : '开始收听');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SteelCard(
          large: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      mic ? '发送麦克风' : '收听电脑声音',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Pill(
                    status,
                    phase == PhonePhase.active
                        ? s.ok
                        : phase == PhonePhase.error
                        ? s.warn
                        : phase == PhonePhase.connecting
                        ? s.cyan
                        : s.outline,
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: s.mid,
                  borderRadius: BorderRadius.circular(QingSteel.radiusMd),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: _Node(
                        icon: mic
                            ? Icons.phone_android_rounded
                            : Icons.desktop_windows_outlined,
                        label: mic ? '本机麦克风' : '电脑输出',
                      ),
                    ),
                    Icon(
                      Icons.arrow_forward_rounded,
                      color: s.outline,
                      size: 20,
                    ),
                    Expanded(
                      child: _Node(
                        icon: mic
                            ? Icons.desktop_windows_outlined
                            : Icons.volume_up_outlined,
                        label: mic ? '电脑输入' : '本机播放',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(switch ((phase, mic)) {
                (PhonePhase.active, true) => '在电脑的通话软件里选择 LyAudio Microphone。',
                (PhonePhase.active, false) => '播放音量可用手机音量键调节。',
                (_, true) => '在电脑上启动手机麦克风接收，再从这里发送。',
                (_, false) => '在电脑上开启声音发送，然后连接收听。',
              }, style: TextStyle(fontSize: 13, height: 1.5, color: s.muted)),
              if (other)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '切换后将停止当前的${desk.route.label}。',
                    style: TextStyle(fontSize: 12, color: s.warn),
                  ),
                ),
              if (current &&
                  desk.message.isNotEmpty &&
                  phase == PhonePhase.error)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SelectableText(
                    desk.message,
                    style: TextStyle(color: s.warn, fontSize: 13),
                  ),
                ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: !desk.ready || desk.pending || desk.resolvingStart
                    ? null
                    : () async {
                        if (running) {
                          await desk.stop();
                          return;
                        }
                        if (!await desk.start(route) && c.mounted) {
                          if (await chooseComputer(c, desk) && c.mounted) {
                            await desk.start(route);
                          }
                        }
                      },
                icon: Icon(
                  running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                  size: 18,
                ),
                label: Text(
                  desk.resolvingStart && desk.scanning
                      ? '正在查找电脑…'
                      : desk.pending
                      ? '请稍候…'
                      : label,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        SteelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Heading('目标电脑', icon: Icons.lan_outlined),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          address.isNotEmpty
                              ? address
                              : desk.scanning
                              ? '正在搜索局域网…'
                              : desk.candidates.isEmpty
                              ? '未发现电脑'
                              : '请选择电脑',
                          style: address.isEmpty
                              ? TextStyle(color: s.muted, fontSize: 14)
                              : mono(c, size: 20, weight: FontWeight.w600),
                        ),
                        if (address.isNotEmpty)
                          Text(
                            '$port',
                            style: mono(c, size: 12, color: s.muted),
                          ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed:
                        desk.streaming || desk.pending || desk.resolvingStart
                        ? null
                        : () => chooseComputer(c, desk),
                    child: const Text('选择电脑'),
                  ),
                ],
              ),
              if (!desk.streaming &&
                  !desk.scanning &&
                  address.isEmpty &&
                  desk.candidates.length > 1)
                for (final pc in desk.candidates)
                  Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      leading: const Icon(
                        Icons.desktop_windows_outlined,
                        size: 18,
                      ),
                      title: Text(pc.host, style: mono(c)),
                      subtitle: Text('播放端口 ${pc.port}'),
                      onTap: desk.resolvingStart
                          ? null
                          : () => desk.target(pc.host, pc.port),
                    ),
                  ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _Meter(desk: desk, route: route),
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
      Icon(icon, color: Steel.of(c).cyan, size: 25),
      const SizedBox(height: 6),
      Text(
        label,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 12),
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
    final s = Steel.of(c);
    return SteelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Heading(
            route == PhoneRoute.microphone ? '输入电平' : '播放电平',
            icon: Icons.equalizer_rounded,
          ),
          const SizedBox(height: 10),
          ValueListenableBuilder<double?>(
            valueListenable: desk.peak,
            builder: (c, value, _) {
              final peak =
                  desk.route == route && desk.phase == PhonePhase.active
                  ? value
                  : null;
              final db = peak == null || peak == 0
                  ? double.negativeInfinity
                  : 20 * math.log(peak) / math.ln10;
              final n = ((db.clamp(-60, 0) + 60) / 60 * 28).round();
              final number = peak == null
                  ? '—'
                  : db.isFinite
                  ? db.toStringAsFixed(1)
                  : '−∞';
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$number dBFS',
                    style: mono(c, size: 20, weight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      for (int i = 0; i < 28; i++)
                        Expanded(
                          child: Container(
                            height: 12,
                            margin: const EdgeInsets.only(right: 2),
                            decoration: BoxDecoration(
                              color: i >= n
                                  ? s.high
                                  : i >= 26
                                  ? s.ng
                                  : i >= 22
                                  ? s.warn
                                  : s.cyan,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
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

class _PhoneSettings extends StatelessWidget {
  const _PhoneSettings({required this.desk});
  final PhoneDesk desk;
  @override
  Widget build(BuildContext c) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SteelCard(
        large: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Heading('局域网连接', icon: Icons.lan_outlined),
            const SizedBox(height: 10),
            DataRowItem(
              '电脑地址',
              desk.address.isEmpty ? '尚未选择' : desk.address,
              numeric: desk.address.isNotEmpty,
            ),
            DataRowItem('电脑声音端口', '${desk.port}', numeric: true),
            const DataRowItem('手机麦克风端口', '65529', numeric: true),
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: desk.streaming || desk.pending
                  ? null
                  : () => chooseComputer(c, desk),
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: const Text('编辑连接'),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      SteelCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Heading('外观', icon: Icons.palette_outlined),
            const SizedBox(height: 12),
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
