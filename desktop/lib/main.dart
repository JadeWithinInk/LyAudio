import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';

import 'controller.dart';
import 'pages.dart';
import 'mobile/app.dart';
import 'mobile/controller.dart';
import 'runtime.dart';
import 'steel.dart';

void main() {
  if (Platform.isAndroid) {
    runApp(PhoneApp(desk: PhoneDesk(NativeMobileHost())));
  } else {
    runApp(LyAudioApp(controller: DeskController(WindowsRuntime())));
  }
}

class LyAudioApp extends StatefulWidget {
  const LyAudioApp({super.key, required this.controller});
  final DeskController controller;
  @override
  State<LyAudioApp> createState() => _LyAudioAppState();
}

class _LyAudioAppState extends State<LyAudioApp> {
  late final AppLifecycleListener lifecycle;
  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        await widget.controller.shutdown();
        return AppExitResponse.exit;
      },
    );
    unawaited(widget.controller.initialize());
  }

  @override
  void dispose() {
    lifecycle.dispose();
    unawaited(widget.controller.shutdown());
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => ListenableBuilder(
    listenable: widget.controller,
    builder: (c, child) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'LyAudio',
        theme: Steel(widget.controller.light).theme(),
        home: DeskHome(controller: widget.controller),
      );
    },
  );
}

class DeskHome extends StatefulWidget {
  const DeskHome({super.key, required this.controller});
  final DeskController controller;
  @override
  State<DeskHome> createState() => _DeskHomeState();
}

class _DeskHomeState extends State<DeskHome> {
  int page = 0;
  static const labels = ['手机麦克风', '电脑声音', '设置'];
  static const icons = [
    Icons.mic_none_rounded,
    Icons.speaker_outlined,
    Icons.tune_rounded,
  ];

  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    final desk = widget.controller;
    final statuses = [
      routeStatus(desk, RouteKind.microphone, s),
      routeStatus(desk, RouteKind.computer, s),
      null,
    ];
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (c, size) {
            final narrow = size.maxWidth < 940, tiny = size.maxWidth < 540;
            final refreshButton = IconButton(
              tooltip: '刷新设备',
              onPressed: desk.refreshing ? null : desk.refresh,
              icon: desk.refreshing
                  ? SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: s.cyan,
                      ),
                    )
                  : const Icon(Icons.refresh_rounded, size: 20),
            );
            final content = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (desk.discoveryError.isNotEmpty)
                  Text(desk.discoveryError, style: TextStyle(color: s.warn)),
                if (desk.notice.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(desk.notice, style: TextStyle(color: s.warn)),
                  ),
                Expanded(
                  child: PageFade(
                    child: SingleChildScrollView(
                      key: PageStorageKey('view-$page'),
                      child: page == 2
                          ? SettingsPage(desk: desk)
                          : AudioPage(
                              desk: desk,
                              route: page == 0
                                  ? RouteKind.microphone
                                  : RouteKind.computer,
                            ),
                    ),
                  ),
                ),
              ],
            );
            if (tiny) {
              return Column(
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: content,
                    ),
                  ),
                  Material(
                    color: s.mid,
                    child: Row(
                      children: [
                        Expanded(
                          child: NavigationBar(
                            height: 62,
                            backgroundColor: s.mid,
                            selectedIndex: page,
                            onDestinationSelected: (i) =>
                                setState(() => page = i),
                            destinations: [
                              for (int i = 0; i < labels.length; i++)
                                NavigationDestination(
                                  icon: _StatusIcon(icons[i], statuses[i]),
                                  label: labels[i],
                                  tooltip: _statusLabel(labels[i], statuses[i]),
                                ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: refreshButton,
                        ),
                      ],
                    ),
                  ),
                ],
              );
            }
            return Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: narrow
                        ? QingSteel.sizeSidebarWRail
                        : QingSteel.sizeSidebarW,
                    child: NavigationPane(
                      rail: narrow,
                      selected: page,
                      onSelect: (i) => setState(() => page = i),
                      host: desk.host,
                      labels: labels,
                      icons: icons,
                      statuses: statuses,
                      refreshButton: refreshButton,
                    ),
                  ),
                  const SizedBox(width: 20),
                  Expanded(child: content),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

String _statusLabel(String label, RouteStatus? status) =>
    status == null || status.quiet ? label : '$label · ${status.text}';

class _StatusIcon extends StatelessWidget {
  const _StatusIcon(this.icon, this.status, {this.color});
  final IconData icon;
  final RouteStatus? status;
  final Color? color;

  @override
  Widget build(BuildContext c) => Badge(
    isLabelVisible: status != null && !status!.quiet,
    backgroundColor: status?.color,
    smallSize: 8,
    child: Icon(icon, size: 20, color: color),
  );
}

class NavigationPane extends StatelessWidget {
  const NavigationPane({
    super.key,
    required this.rail,
    required this.selected,
    required this.onSelect,
    required this.host,
    required this.labels,
    required this.icons,
    required this.statuses,
    required this.refreshButton,
  });
  final bool rail;
  final int selected;
  final void Function(int) onSelect;
  final HostInfo? host;
  final List<String> labels;
  final List<IconData> icons;
  final List<RouteStatus?> statuses;
  final Widget refreshButton;

  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    return Material(
      color: s.low,
      borderRadius: BorderRadius.circular(QingSteel.radiusXl),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: rail ? 8 : 12, vertical: 22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.only(left: rail ? 0 : 8),
              child: Row(
                mainAxisAlignment: rail
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: s.cyan,
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(
                      Icons.graphic_eq_rounded,
                      color: s.onCyan,
                      size: 24,
                    ),
                  ),
                  if (!rail) ...[
                    const SizedBox(width: 11),
                    Flexible(
                      child: Text(
                        'LyAudio',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: s.ink,
                          fontWeight: FontWeight.w700,
                          fontSize: 20,
                          letterSpacing: .3,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 36),
            for (int i = 0; i < labels.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Tooltip(
                  message: rail ? _statusLabel(labels[i], statuses[i]) : '',
                  child: Semantics(
                    selected: selected == i,
                    button: true,
                    label: rail ? _statusLabel(labels[i], statuses[i]) : null,
                    child: Material(
                      color: selected == i ? s.selected : Colors.transparent,
                      borderRadius: BorderRadius.circular(QingSteel.radiusFull),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(
                          QingSteel.radiusFull,
                        ),
                        onTap: () => onSelect(i),
                        child: SizedBox(
                          height: QingSteel.sizeRowH,
                          child: Row(
                            mainAxisAlignment: rail
                                ? MainAxisAlignment.center
                                : MainAxisAlignment.start,
                            children: [
                              if (!rail) const SizedBox(width: 16),
                              _StatusIcon(
                                icons[i],
                                rail ? statuses[i] : null,
                                color: selected == i ? s.onSelected : s.muted,
                              ),
                              if (!rail) ...[
                                const SizedBox(width: 12),
                                Text(
                                  labels[i],
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: selected == i
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    color: selected == i
                                        ? s.onSelected
                                        : s.muted,
                                  ),
                                ),
                                if (statuses[i] case final RouteStatus status
                                    when !status.quiet) ...[
                                  const Spacer(),
                                  Tooltip(
                                    message: status.text,
                                    child: StatusDot(
                                      status.color,
                                      live: status.live,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                ],
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            const Spacer(),
            Row(
              mainAxisAlignment: rail
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.end,
              children: [
                if (!rail && host != null)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 10),
                      child: Row(
                        children: [
                          Icon(
                            Icons.desktop_windows_outlined,
                            size: 16,
                            color: s.outline,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              host!.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: mono(c, size: 12, color: s.muted),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                refreshButton,
              ],
            ),
          ],
        ),
      ),
    );
  }
}
