import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../steel.dart';
import 'controller.dart';
import 'dock.dart';
import 'route_panel.dart';
import 'settings.dart';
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
      theme: Steel(true).theme(),
      darkTheme: Steel(false).theme(),
      themeMode: widget.desk.themeMode,
      builder: (context, child) {
        final steel = Steel.of(context);
        final icons = steel.light ? Brightness.dark : Brightness.light;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: icons,
            systemNavigationBarColor: steel.surface,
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

  void _select(int next) => setState(() => tab = next);

  Future<void> _refresh() async {
    final desk = widget.desk;
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    await desk.refresh();
    if (!mounted || !desk.ready || desk.streaming || desk.pending) return;
    final found = desk.candidates;
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 4),
        persist: false,
        content: Text(
          desk.discoveryError.isNotEmpty
              ? desk.discoveryError
              : switch (found.length) {
                  0 => '没有找到电脑',
                  1 => '已找到 ${found.single.host}',
                  final n => '找到 $n 台电脑',
                },
        ),
        action: found.length == 1
            ? null
            : SnackBarAction(
                label: found.isEmpty ? '手动填写' : '选择',
                onPressed: () {
                  if (mounted) {
                    chooseComputer(context, desk, manual: found.isEmpty);
                  }
                },
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext c) {
    final desk = widget.desk;
    final wide = MediaQuery.sizeOf(c).width >= 700;
    final route = tab < PhoneRoute.values.length
        ? PhoneRoute.values[tab]
        : null;
    final action = PhoneAction.of(c, desk, route);
    final page = Column(
      children: [
        _Header(
          title: phoneTabs[tab].name,
          refresh: route == null
              ? null
              : _RefreshButton(desk: desk, onPressed: _refresh),
        ),
        Expanded(
          child: PageFade(
            child: _Page(
              key: ValueKey(tab),
              centered: route != null,
              child: route == null
                  ? PhoneSettings(desk: desk)
                  : PhoneRoutePanel(desk: desk, route: route),
            ),
          ),
        ),
        if (wide && action != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: PhoneActionButton(action, height: 56),
          ),
      ],
    );
    return Scaffold(
      extendBody: true,
      body: SafeArea(
        bottom: wide,
        child: wide
            ? Row(
                children: [
                  NavigationRail(
                    selectedIndex: tab,
                    labelType: NavigationRailLabelType.all,
                    onDestinationSelected: _select,
                    destinations: [
                      for (final item in phoneTabs)
                        NavigationRailDestination(
                          icon: Icon(item.icon),
                          label: Text(item.name),
                        ),
                    ],
                  ),
                  Expanded(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 600),
                        child: page,
                      ),
                    ),
                  ),
                ],
              )
            : page,
      ),
      bottomNavigationBar: wide
          ? null
          : PhoneDock(tab: tab, onTab: _select, action: action),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.title, required this.refresh});
  final String title;
  final Widget? refresh;
  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 10, 4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: s.cyan,
                borderRadius: BorderRadius.circular(QingSteel.radiusSm),
              ),
              child: Icon(Icons.graphic_eq_rounded, size: 21, color: s.onCyan),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: s.ink,
                  ),
                ),
              ),
            ),
            ?refresh,
          ],
        ),
      ),
    );
  }
}

class _RefreshButton extends StatelessWidget {
  const _RefreshButton({required this.desk, required this.onPressed});
  final PhoneDesk desk;
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: desk.scanning ? '正在搜索电脑' : '重新搜索电脑',
    onPressed: desk.pending || desk.scanning || desk.streaming
        ? null
        : onPressed,
    icon: desk.scanning
        ? const SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.refresh_rounded, size: 22),
  );
}

class _Page extends StatelessWidget {
  const _Page({super.key, required this.child, required this.centered});
  final Widget child;
  final bool centered;
  @override
  Widget build(BuildContext context) {
    final padding = EdgeInsets.fromLTRB(
      16,
      8,
      16,
      16 + MediaQuery.paddingOf(context).bottom,
    );
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: padding,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (box.maxHeight - padding.vertical).clamp(
              0,
              double.infinity,
            ),
          ),
          child: Align(
            alignment: centered ? Alignment.center : Alignment.topCenter,
            child: child,
          ),
        ),
      ),
    );
  }
}
