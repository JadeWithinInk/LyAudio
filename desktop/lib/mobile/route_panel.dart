import 'package:flutter/material.dart';

import '../steel.dart';
import 'controller.dart';
import 'targets.dart';

class PhoneCard extends StatelessWidget {
  const PhoneCard({super.key, required this.child, this.minHeight = 0});
  final Widget child;
  final double minHeight;
  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    return Material(
      color: s.light ? s.palette.surfaceLowest : s.low,
      borderRadius: BorderRadius.circular(24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: double.infinity,
          minHeight: minHeight,
        ),
        child: Padding(padding: const EdgeInsets.all(18), child: child),
      ),
    );
  }
}

typedef _Status = ({String title, String text, Color dot, bool warn});

(String, String) _sentences(String message) {
  final end = message.indexOf('。');
  if (end < 0) return (message, '');
  final rest = message.substring(end + 1);
  return (
    message.substring(0, end),
    rest.endsWith('。') ? rest.substring(0, rest.length - 1) : rest,
  );
}

class PhoneRoutePanel extends StatelessWidget {
  const PhoneRoutePanel({super.key, required this.desk, required this.route});
  final PhoneDesk desk;
  final PhoneRoute route;

  bool get _mic => route == PhoneRoute.microphone;

  _Status _status(Steel s, PhonePhase phase, bool silent) {
    _Status plain(String title, String text, [Color? dot]) =>
        (title: title, text: text, dot: dot ?? s.outline, warn: false);
    _Status warn(String title, String text) =>
        (title: title, text: text, dot: s.warn, warn: true);

    if (!desk.ready) {
      return desk.commandError.isEmpty
          ? plain('正在准备', '正在读取音频服务状态')
          : warn('音频服务不可用', desk.commandError);
    }
    if (desk.streaming && desk.route != route) {
      return _mic
          ? plain('正在收听电脑声音', '切换后会停止收听，改为发送麦克风')
          : plain('正在发送手机麦克风', '切换后会停止发送，改为收听电脑');
    }
    if (_mic && desk.permissionDenied) {
      return warn('需要麦克风权限', '允许后才能将声音发送到电脑');
    }
    switch (phase) {
      case PhonePhase.active:
        return _mic
            ? plain('正在发送', '手机麦克风的声音正传到电脑', s.ok)
            : silent
            ? plain('已连接', '电脑当前没有播放声音', s.ok)
            : plain('正在收听', '电脑的声音正从手机播放', s.ok);
      case PhonePhase.connecting:
        if (desk.progress.isEmpty) return plain('正在连接', '等待电脑响应', s.cyan);
        final (reason, _) = _sentences(desk.message);
        return plain(
          '正在重连（${desk.progress}）',
          desk.retryDelay > 0 && reason.isNotEmpty
              ? '$reason，${desk.retryDelay} 秒后重试'
              : '等待电脑响应',
          s.cyan,
        );
      case PhonePhase.error:
        final (title, text) = _sentences(desk.message);
        return warn(
          title.isEmpty ? '连接失败' : title,
          text.isEmpty && desk.detail.isEmpty
              ? (_mic ? '确认电脑已开启麦克风接收' : '确认电脑已开启声音发送')
              : text,
        );
      case PhonePhase.idle:
        if (desk.address.isEmpty) {
          return desk.scanning
              ? plain('正在搜索电脑', '电脑和手机需要在同一局域网', s.cyan)
              : plain('还没有选择电脑', '电脑和手机需要在同一局域网');
        }
        return _mic
            ? plain('可以开始', '点「开始发送」，把手机麦克风的声音传到电脑')
            : plain('可以开始', '点「开始收听」，用手机播放电脑的声音');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    final phase = desk.route == route ? desk.phase : PhonePhase.idle;
    final active = phase == PhonePhase.active;
    final failed = phase == PhonePhase.error;
    return PhoneCard(
      minHeight: 312,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ComputerButton(desk: desk, route: route),
          const SizedBox(height: 28),
          _Direction(mic: _mic, active: active),
          const SizedBox(height: 22),
          ValueListenableBuilder<bool>(
            valueListenable: desk.silent,
            builder: (context, silent, _) =>
                _StatusText(_status(s, phase, silent), live: active),
          ),
          if (desk.ready && !desk.permissionDenied && desk.commandError != '')
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                desk.commandError,
                textAlign: TextAlign.center,
                style: TextStyle(color: s.warn, fontSize: 13),
              ),
            ),
          if (_mic && desk.permissionDenied && !desk.streaming)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: TextButton.icon(
                onPressed: desk.openPermissions,
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('打开应用设置'),
              ),
            ),
          if (failed && desk.detail.isNotEmpty)
            _ErrorDetail(desk.detail, key: ValueKey(desk.detail)),
          if (active) ...[
            const SizedBox(height: 20),
            _Meter(desk: desk, mic: _mic),
          ],
        ],
      ),
    );
  }
}

class _ComputerButton extends StatelessWidget {
  const _ComputerButton({required this.desk, required this.route});
  final PhoneDesk desk;
  final PhoneRoute route;
  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    final canChoose = !desk.streaming && !desk.pending && !desk.resolvingStart;
    final address =
        desk.route == route && desk.streaming && desk.peer.isNotEmpty
        ? desk.peer
        : desk.address;
    return Semantics(
      container: true,
      button: true,
      enabled: canChoose,
      label: address.isEmpty ? null : '电脑',
      child: Material(
        color: s.mid,
        borderRadius: BorderRadius.circular(QingSteel.radiusMd),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: canChoose ? () => chooseComputer(context, desk) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
            child: Row(
              children: [
                Icon(Icons.desktop_windows_outlined, size: 20, color: s.cyan),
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
                        : mono(context, size: 15, weight: FontWeight.w600),
                  ),
                ),
                if (canChoose)
                  Icon(Icons.chevron_right_rounded, size: 20, color: s.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Direction extends StatelessWidget {
  const _Direction({required this.mic, required this.active});
  final bool mic, active;
  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    Widget node(IconData icon) => AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      width: 60,
      height: 60,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: active ? s.selected : s.mid,
      ),
      child: Icon(icon, size: 28, color: active ? s.onSelected : s.muted),
    );
    return Semantics(
      container: true,
      image: true,
      label: mic ? '从手机麦克风到电脑' : '从电脑到手机扬声器',
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          node(mic ? Icons.mic_none_rounded : Icons.desktop_windows_outlined),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SizedBox(width: 66, child: FlowArrow(active: active)),
          ),
          node(mic ? Icons.desktop_windows_outlined : Icons.volume_up_outlined),
        ],
      ),
    );
  }
}

class _StatusText extends StatelessWidget {
  const _StatusText(this.status, {required this.live});
  final _Status status;
  final bool live;
  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    return Semantics(
      container: true,
      liveRegion: true,
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (!status.warn) ...[
                StatusDot(status.dot, size: 9, live: live),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  status.title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                    color: status.warn ? s.warn : s.ink,
                  ),
                ),
              ),
            ],
          ),
          if (status.text.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              status.text,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: s.muted, height: 1.5),
            ),
          ],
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
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        children: [
          Semantics(
            expanded: open,
            child: TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: s.muted),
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
      ),
    );
  }
}

class _Meter extends StatelessWidget {
  const _Meter({required this.desk, required this.mic});
  final PhoneDesk desk;
  final bool mic;
  @override
  Widget build(BuildContext context) {
    final s = Steel.of(context);
    return Semantics(
      container: true,
      child: ListenableBuilder(
        listenable: Listenable.merge([desk.peak, desk.silent]),
        builder: (context, _) => Column(
          children: [
            LevelMeter(peak: desk.peak.value, segments: 28),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    mic ? '输入电平' : '播放电平',
                    style: TextStyle(fontSize: 12, color: s.muted),
                  ),
                ),
                Text(
                  !mic && desk.silent.value
                      ? '静音'
                      : '${LevelMeter.readout(desk.peak.value)} dBFS',
                  style: mono(context, size: 12, color: s.muted),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
