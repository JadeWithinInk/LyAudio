import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../steel.dart';
import 'controller.dart';

Future<bool> chooseComputer(BuildContext context, PhoneDesk desk) async {
  final target = await showDialog<TargetPc>(
    context: context,
    builder: (_) => _TargetDialog(desk: desk),
  );
  if (target == null) return false;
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
  bool searching = false, searched = false;
  String searchError = '';
  List<TargetPc> targets = [];
  @override
  void dispose() {
    address.dispose();
    port.dispose();
    super.dispose();
  }

  Future<void> scan() async {
    if (searching) return;
    FocusScope.of(context).unfocus();
    setState(() {
      searching = true;
      searched = false;
      searchError = '';
      targets = [];
    });
    try {
      final found = await widget.desk.discover();
      if (mounted) setState(() => targets = found);
    } catch (e) {
      if (mounted) {
        setState(
          () => searchError = e is PlatformException
              ? (e.message ?? e.code)
              : '$e',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          searching = false;
          searched = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext c) {
    final s = Steel.of(c);
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      title: const Text('选择电脑'),
      content: SizedBox(
        width: 370,
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton.icon(
                onPressed: searching ? null : scan,
                icon: searching
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.radar_rounded, size: 18),
                label: Text(searching ? '正在搜索…' : '搜索局域网'),
              ),
              if (searched && targets.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    searchError.isNotEmpty
                        ? searchError
                        : '未发现电脑。可开启电脑声音发送服务后重试，或手动填写地址。',
                    style: TextStyle(
                      color: searchError.isEmpty ? s.muted : s.warn,
                      fontSize: 12,
                    ),
                  ),
                ),
              for (final t in targets)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.desktop_windows_outlined),
                  title: Text(t.host, style: mono(c)),
                  subtitle: Text('播放端口 ${t.port}'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(c, t),
                ),
              const SizedBox(height: 12),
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
                validator: (v) =>
                    PhoneDesk.validHost(v ?? '') ? null : '请输入有效的 IPv4 地址或主机名。',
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
                    : '请输入有效播放端口。',
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
        FilledButton(
          onPressed: () {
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
    );
  }
}
