import 'package:flutter/material.dart';

import '../steel.dart';
import 'controller.dart';
import 'route_panel.dart';
import 'targets.dart';

class PhoneSettings extends StatelessWidget {
  const PhoneSettings({super.key, required this.desk});
  final PhoneDesk desk;
  @override
  Widget build(BuildContext context) {
    final canEdit = !desk.streaming && !desk.pending && !desk.resolvingStart;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (desk.preferencesError.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              desk.preferencesError,
              style: TextStyle(color: Steel.of(context).warn),
            ),
          ),
        PhoneCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Heading('连接', icon: Icons.lan_outlined),
              const SizedBox(height: 4),
              Semantics(
                container: true,
                button: true,
                enabled: canEdit,
                child: InkWell(
                  borderRadius: BorderRadius.circular(QingSteel.radiusSm),
                  onTap: canEdit
                      ? () => showDialog<void>(
                          context: context,
                          builder: (_) => _PortDialog(desk: desk),
                        )
                      : null,
                  child: SettingsRow(
                    label: '电脑声音端口',
                    value: '${desk.port}',
                    icon: Icons.chevron_right_rounded,
                    enabled: canEdit,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        PhoneCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Heading('外观', icon: Icons.palette_outlined),
              const SizedBox(height: 14),
              SegmentedButton<ThemeMode>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: ThemeMode.system, label: Text('跟随系统')),
                  ButtonSegment(value: ThemeMode.dark, label: Text('深色')),
                  ButtonSegment(value: ThemeMode.light, label: Text('浅色')),
                ],
                selected: {desk.themeMode},
                onSelectionChanged: (v) => desk.theme(v.first),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PortDialog extends StatefulWidget {
  const _PortDialog({required this.desk});
  final PhoneDesk desk;
  @override
  State<_PortDialog> createState() => _PortDialogState();
}

class _PortDialogState extends State<_PortDialog> {
  late final port = TextEditingController(text: '${widget.desk.port}');
  final form = GlobalKey<FormState>();

  @override
  void dispose() {
    port.dispose();
    super.dispose();
  }

  void _save() {
    if (form.currentState?.validate() != true) return;
    widget.desk.setPort(int.parse(port.text));
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('电脑声音端口'),
    content: Form(
      key: form,
      child: PortField(controller: port, onSubmitted: _save, autofocus: true),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _save, child: const Text('保存')),
    ],
  );
}
