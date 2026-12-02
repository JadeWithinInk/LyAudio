import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum PhoneRoute {
  microphone('microphone', '手机麦克风'),
  computer('computer', '电脑声音');

  const PhoneRoute(this.wire, this.label);
  final String wire, label;
}

enum PhonePhase { idle, connecting, active, error }

class TargetPc {
  const TargetPc(this.host, this.port);
  final String host;
  final int port;
}

abstract interface class MobileHost {
  Stream<dynamic> get events;
  Future<dynamic> invoke(String method, [Map<String, dynamic>? values]);
}

class NativeMobileHost implements MobileHost {
  static const channel = MethodChannel('io.github.liangyur.lyaudio/control');
  static const eventChannel = EventChannel('io.github.liangyur.lyaudio/events');
  @override
  Stream<dynamic> get events => eventChannel.receiveBroadcastStream();
  @override
  Future<dynamic> invoke(String method, [Map<String, dynamic>? values]) =>
      channel.invokeMethod<dynamic>(method, values);
}

class PhoneDesk extends ChangeNotifier {
  PhoneDesk(this.host);
  final MobileHost host;
  final peak = ValueNotifier<double?>(null);
  PhoneRoute route = PhoneRoute.microphone;
  PhonePhase phase = PhonePhase.idle;
  String peer = '',
      address = '',
      message = '',
      commandError = '',
      preferencesError = '';
  int peerPort = 65529, port = 65530;
  bool light = false, permissionDenied = false, pending = false, ready = false;
  bool get streaming =>
      phase == PhonePhase.active || phase == PhonePhase.connecting;
  StreamSubscription<dynamic>? _subscription;
  bool _disposed = false;
  int _stateEpoch = 0;
  Future<void> _save = Future.value();
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> initialize() async {
    _subscription = host.events.listen(
      _consume,
      onError: (Object error) {
        commandError = _describe(error);
        ready = false;
        _changed();
      },
    );
    try {
      final prefs = await host.invoke('loadPreferences');
      if (_disposed) return;
      if (prefs is Map) {
        if (prefs['host'] is String && validHost(prefs['host'])) {
          address = prefs['host'];
        }
        if (prefs['port'] is int && validPort(prefs['port'])) {
          port = prefs['port'];
        }
        light = prefs['lightTheme'] == true;
      }
    } catch (e) {
      preferencesError = '偏好读取失败：${_describe(e)}';
    }
    await sync();
  }

  static bool validPort(int value) =>
      value > 0 && value <= 65535 && value != 65528 && value != 65529;
  static bool validHost(String text) {
    final value = text.trim();
    if (value.isEmpty || value.length > 253) return false;
    final ip = InternetAddress.tryParse(value);
    if (ip != null) {
      return ip.type == InternetAddressType.IPv4 &&
          ip.address != '0.0.0.0' &&
          ip.address != '255.255.255.255';
    }
    if (RegExp(r'^[0-9.]+$').hasMatch(value)) return false;
    return value
        .split('.')
        .every(
          (s) =>
              RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$')
                  .hasMatch(s),
        );
  }

  Future<void> sync() async {
    if (_disposed) return;
    final epoch = _stateEpoch;
    try {
      final state = await host.invoke('snapshot');
      if (_disposed) return;
      if (epoch == _stateEpoch) {
        if (state is! Map || !_state(state)) {
          throw const FormatException('无法读取音频服务状态。');
        }
      }
      ready = true;
    } catch (e) {
      if (!_disposed && epoch == _stateEpoch) {
        commandError = _describe(e);
        ready = false;
      }
    }
    _changed();
  }

  void _consume(dynamic data) {
    if (_disposed || data is! Map) return;
    if (data['event'] == 'level') {
      final level = data['peak'];
      if (data['route'] == route.wire &&
          phase == PhonePhase.active &&
          level is num &&
          level.isFinite) {
        peak.value = level.clamp(0, 1).toDouble();
      }
      return;
    }
    if (data['event'] == 'state' && _state(data)) {
      _stateEpoch++;
      ready = true;
      _changed();
    }
  }

  bool _state(Map data) {
    final nextRoute = PhoneRoute.values
        .where((r) => r.wire == data['route'])
        .firstOrNull;
    final nextPhase = PhonePhase.values
        .where((p) => p.name == data['state'])
        .firstOrNull;
    if (nextRoute == null || nextPhase == null) return false;
    if (nextRoute != route || nextPhase != PhonePhase.active) peak.value = null;
    route = nextRoute;
    phase = nextPhase;
    peer = data['host'] is String ? data['host'] : '';
    peerPort = data['port'] is int
        ? data['port']
        : nextRoute == PhoneRoute.microphone
        ? 65529
        : port;
    message = data['message'] is String ? data['message'] : '';
    if (phase == PhonePhase.active) permissionDenied = false;
    return true;
  }

  Future<void> _preferences(Map<String, dynamic> values) {
    _save = _save
        .then((_) => host.invoke('savePreferences', values))
        .then<void>((_) {
          preferencesError = '';
        })
        .catchError((Object e) {
          preferencesError = '偏好保存失败：${_describe(e)}';
        })
        .whenComplete(_changed);
    return _save;
  }

  Future<void> target(String next, int playPort) async {
    if (!validHost(next) || !validPort(playPort)) {
      throw const FormatException('请输入电脑的有效主机地址和播放端口。');
    }
    address = next.trim();
    port = playPort;
    _changed();
    await _preferences({'host': address, 'port': port});
  }

  Future<void> theme(bool value) {
    light = value;
    _changed();
    return _preferences({'lightTheme': value});
  }

  Future<List<TargetPc>> discover() async {
    final result = await host.invoke('discover');
    if (result is! List) throw const FormatException('无法读取发现结果。');
    final seen = <String>{};
    final matches = <TargetPc>[];
    for (final e in result.whereType<Map>()) {
      final ip = e['host'], port = e['port'];
      if (ip is String &&
          validHost(ip) &&
          port is int &&
          validPort(port) &&
          seen.add('$ip:$port')) {
        matches.add(TargetPc(ip, port));
      }
    }
    return matches;
  }

  Future<void> start(PhoneRoute next) async {
    if (pending ||
        !ready ||
        !validHost(address) ||
        (streaming && route == next)) {
      return;
    }
    await _command('start', {
      'route': next.wire,
      'host': address,
      'port': next == PhoneRoute.microphone ? 65529 : port,
    });
  }

  Future<void> stop() async {
    if (pending || !streaming) return;
    await _command('stop', null);
  }

  Future<void> _command(String method, Map<String, dynamic>? values) async {
    pending = true;
    commandError = '';
    permissionDenied = false;
    _changed();
    try {
      await host.invoke(method, values);
      await sync();
    } on PlatformException catch (e) {
      permissionDenied = e.code == 'permission_denied';
      commandError = permissionDenied ? '需要麦克风权限才能将声音发送到电脑。' : _describe(e);
    } catch (e) {
      commandError = _describe(e);
    } finally {
      pending = false;
      _changed();
    }
  }

  Future<void> openPermissions() async {
    try {
      await host.invoke('openAppSettings');
    } catch (e) {
      commandError = _describe(e);
      _changed();
    }
  }

  static String _describe(Object e) =>
      e is PlatformException ? (e.message ?? e.code) : e.toString();
  @override
  void dispose() {
    _disposed = true;
    _subscription?.cancel();
    peak.dispose();
    super.dispose();
  }
}
