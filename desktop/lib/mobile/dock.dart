import 'package:flutter/material.dart';

import '../steel.dart';
import 'controller.dart';
import 'targets.dart';

const phoneTabs = [
  (name: '手机麦克风', icon: Icons.mic_none_rounded),
  (name: '电脑声音', icon: Icons.volume_up_outlined),
  (name: '设置', icon: Icons.tune_rounded),
];

class PhoneAction {
  const PhoneAction._(this.label, this.icon, this.running, this.onPressed);
  final String label;
  final IconData icon;
  final bool running;
  final VoidCallback? onPressed;

  static PhoneAction? of(
    BuildContext context,
    PhoneDesk desk,
    PhoneRoute? tab,
  ) {
    final route = tab ?? (desk.streaming ? desk.route : null);
    if (route == null) return null;
    final mic = route == PhoneRoute.microphone;
    final running = desk.streaming && desk.route == route;
    final switching = desk.streaming && !running;
    final busy = desk.pending || desk.resolvingStart;
    return PhoneAction._(
      desk.resolvingStart && desk.scanning
          ? '正在查找…'
          : busy
          ? '请稍候…'
          : running
          ? (mic ? '停止发送' : '停止收听')
          : switching
          ? (mic ? '切换发送' : '切换收听')
          : (mic ? '开始发送' : '开始收听'),
      running
          ? Icons.stop_rounded
          : switching
          ? Icons.swap_horiz_rounded
          : Icons.play_arrow_rounded,
      running,
      !desk.ready || busy
          ? null
          : () async {
              if (running) {
                await desk.stop();
              } else if (!await desk.start(route) && context.mounted) {
                if (await chooseComputer(context, desk) && context.mounted) {
                  await desk.start(route);
                }
              }
            },
    );
  }
}

class PhoneActionButton extends StatelessWidget {
  const PhoneActionButton(this.action, {super.key, this.height = 48});
  final PhoneAction action;
  final double height;

  static const fontSize = 15.0, iconSize = 20.0, gap = 8.0, inset = 14.0;

  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    return FilledButton(
      style: FilledButton.styleFrom(
        backgroundColor: action.running ? s.selected : null,
        foregroundColor: action.running ? s.onSelected : null,
        minimumSize: Size.fromHeight(height),
        padding: const EdgeInsets.symmetric(horizontal: inset),
        shape: const StadiumBorder(),
        textStyle: Theme.of(context).textTheme.titleMedium
            ?.copyWith(fontSize: fontSize, fontWeight: FontWeight.w700),
      ),
      onPressed: action.onPressed,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(action.icon, size: iconSize),
          const SizedBox(width: gap),
          Flexible(child: Text(action.label, textAlign: TextAlign.center)),
        ],
      ),
    );
  }
}

class PhoneDock extends StatelessWidget {
  const PhoneDock({
    super.key,
    required this.tab,
    required this.onTab,
    required this.action,
  });
  final int tab;
  final ValueChanged<int> onTab;
  final PhoneAction? action;

  static const _tabSize = 48.0, _inset = 8.0, _longestLabel = 5;

  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    final action = this.action;
    final tabs = [
      for (final (i, item) in phoneTabs.indexed)
        IconButton(
          isSelected: i == tab,
          tooltip: item.name,
          onPressed: () => onTab(i),
          style: IconButton.styleFrom(
            fixedSize: const Size.square(_tabSize),
            iconSize: 22,
            foregroundColor: i == tab ? s.cyan : s.muted,
            backgroundColor: i == tab
                ? (s.light ? s.high2 : s.line)
                : Colors.transparent,
          ),
          icon: Icon(item.icon),
        ),
    ];
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.symmetric(horizontal: 16),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Align(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: LayoutBuilder(
              builder: (context, box) {
                final label =
                    MediaQuery.textScalerOf(context)
                            .scale(PhoneActionButton.fontSize) *
                        _longestLabel +
                    PhoneActionButton.iconSize +
                    PhoneActionButton.gap +
                    PhoneActionButton.inset * 2;
                final stacked =
                    action != null &&
                    label > box.maxWidth - tabs.length * _tabSize - _inset * 3;
                return Material(
                  color: s.light ? s.palette.surfaceLowest : s.high,
                  elevation: 6,
                  shadowColor: Colors.black,
                  borderRadius: BorderRadius.circular(32),
                  child: Padding(
                    padding: const EdgeInsets.all(_inset),
                    child: stacked
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceEvenly,
                                children: tabs,
                              ),
                              const SizedBox(height: _inset),
                              PhoneActionButton(action),
                            ],
                          )
                        : Row(
                            mainAxisSize: action == null
                                ? MainAxisSize.min
                                : MainAxisSize.max,
                            children: [
                              ...tabs,
                              if (action != null) ...[
                                const SizedBox(width: _inset),
                                Expanded(child: PhoneActionButton(action)),
                              ],
                            ],
                          ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
