import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../steel.dart';
import 'controller.dart';

Future<bool> chooseComputer(BuildContext context, PhoneDesk desk) async {
  final target = await showDialog<TargetPc>(
    context: context,
    builder: (_) => _TargetDialog(desk: desk),
  );
  if (target == null || desk.streaming || desk.pending) return false;
  await desk.target(target.host, target.port);
  return true;
}

class _TargetDialog extends StatefulWidget {
  const _TargetDialog({required this.desk});
  final PhoneDesk desk;
  @override
  State<_TargetDialog> createState() => _TargetDialogState();
}

class _TargetDialogState extends State<_TargetDialog> {
  late final address = TextEditingController(text: widget.desk.address);
  late final port = TextEditingController(text: widget.desk.port.toString());
  final form = GlobalKey<FormState>();
  bool manual = false;

  @override
  void dispose() {
    address.dispose();
    port.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final desk = widget.desk;
    final s = Steel.of(context);
    return ListenableBuilder(
      listenable: desk,
      builder: (c, _) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        title: Text(manual ? '手动填写' : '选择电脑'),
        content: SizedBox(
          width: 370,
          child: manual
              ? Form(
                  key: form,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextFormField(
                        controller: address,
                        decoration: const InputDecoration(
                          labelText: '电脑地址',
                          hintText: '局域网 IP 或主机名',
                        ),
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.next,
                        validator: (v) => PhoneDesk.validHost(v ?? '')
                            ? null
                            : '请输入有效的 IPv4 地址或主机名。',
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: port,
                        decoration: const InputDecoration(
                          labelText: '电脑声音端口',
                          helperText: '手机麦克风固定使用 65529。',
                        ),
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(5),
                        ],
                        validator: (v) =>
                            PhoneDesk.validPort(int.tryParse(v ?? '') ?? 0)
                            ? null
                            : '请输入有效播放端口（65527、65529 已保留）。',
                      ),
                    ],
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final t in desk.candidates)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.desktop_windows_outlined),
                        title: Text(t.host, style: mono(c)),
                        subtitle: Text('播放端口 ${t.port}'),
                        trailing: Icon(
                          t.host == desk.address && t.port == desk.port
                              ? Icons.check_rounded
                              : Icons.chevron_right,
                        ),
                        onTap: desk.streaming || desk.pending
                            ? null
                            : () => Navigator.pop(c, t),
                      ),
                    if (desk.candidates.isEmpty && !desk.scanning)
                      Text(
                        desk.discoveryError.isEmpty
                            ? '未发现电脑。请确认电脑和手机在同一局域网，并已打开 LyAudio。'
                            : desk.discoveryError,
                        style: TextStyle(
                          color: desk.discoveryError.isEmpty ? s.muted : s.warn,
                          fontSize: 13,
                        ),
                      ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: desk.scanning || desk.streaming || desk.pending
                          ? null
                          : desk.discover,
                      icon: desk.scanning
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.radar_rounded, size: 18),
                      label: Text(desk.scanning ? '正在搜索…' : '重新搜索'),
                    ),
                    TextButton(
                      onPressed: desk.streaming || desk.pending
                          ? null
                          : () => setState(() => manual = true),
                      child: const Text('手动填写'),
                    ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () =>
                manual ? setState(() => manual = false) : Navigator.pop(c),
            child: Text(manual ? '返回列表' : '取消'),
          ),
          if (manual)
            FilledButton(
              onPressed: desk.streaming || desk.pending
                  ? null
                  : () {
                      if (form.currentState?.validate() == true) {
                        Navigator.pop(
                          c,
                          TargetPc(address.text.trim(), int.parse(port.text)),
                        );
                      }
                    },
              child: const Text('保存'),
            ),
        ],
      ),
    );
  }
}
