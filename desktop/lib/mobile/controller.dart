import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../lan_discovery.dart';
import '../steel.dart' show LevelMeter;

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
  final silent = ValueNotifier<bool>(false);
  Timer? _quiet;
  static const quietAfter = Duration(seconds: 2);
  PhoneRoute route = PhoneRoute.microphone;
  PhonePhase phase = PhonePhase.idle;
  String peer = '',
      address = '',
      message = '',
      detail = '',
      progress = '',
      commandError = '',
      preferencesError = '';
  int peerPort = 65529, port = 65530, retryDelay = 0;
  ThemeMode themeMode = ThemeMode.system;
  bool permissionDenied = false, pending = false, ready = false;
  List<TargetPc> candidates = const [];
  String discoveryError = '';
  bool scanned = false, resolvingStart = false;
  bool get scanning => _scan != null;
  TargetPc? _remembered;
  Future<List<TargetPc>>? _scan;
  Future<void>? _boot, _refresh;
  bool _loaded = false;
  int _selectionEpoch = 0;
  bool get streaming =>
      phase == PhonePhase.active || phase == PhonePhase.connecting;
  StreamSubscription<dynamic>? _subscription;
  bool _disposed = false;
  int _stateEpoch = 0;
  Future<void> _save = Future.value();
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> initialize() => _boot ??= _initialize();

  Future<void> _initialize() async {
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
        if (_remembered == null) {
          if (prefs['port'] is int && validPort(prefs['port'])) {
            port = prefs['port'];
          }
          if (prefs['host'] is String && validHost(prefs['host'])) {
            address = (prefs['host'] as String).trim();
            _remembered = TargetPc(address, port);
          }
        }
        themeMode =
            ThemeMode.values
                .where((m) => m.name == prefs['theme'])
                .firstOrNull ??
            ThemeMode.system;
      }
    } catch (e) {
      preferencesError = '偏好读取失败：${_describe(e)}';
    }
    _loaded = true;
    await refresh();
  }

  Future<void> refresh() {
    if (!_loaded) return initialize();
    return _refresh ??= _refreshHost().whenComplete(() {
      _refresh = null;
    });
  }

  Future<void> _refreshHost() async {
    final selection = _selectionEpoch;
    await sync();
    if (!_disposed && selection == _selectionEpoch && !streaming && !pending) {
      await discover();
    }
  }

  static final _numeric = RegExp(r'^[0-9.]+$');
  static final _label = RegExp(
    r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$',
  );
  static bool validPort(int value) => isPlaybackPort(value);
  static bool validHost(String text) {
    final value = text.trim();
    if (value.isEmpty || value.length > 253) return false;
    final ip = InternetAddress.tryParse(value);
    if (ip != null) {
      return ip.type == InternetAddressType.IPv4 &&
          ip.address != '0.0.0.0' &&
          ip.address != '255.255.255.255';
    }
    if (_numeric.hasMatch(value)) return false;
    return value.split('.').every(_label.hasMatch);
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
        _level(level.clamp(0, 1).toDouble());
      }
      return;
    }
    if (data['event'] == 'state' && _state(data)) {
      _stateEpoch++;
      ready = true;
      _changed();
    }
  }

  void _level(double value) {
    final first = peak.value == null;
    peak.value = value;
    if (LevelMeter.decibels(value) > LevelMeter.floor) {
      _quiet?.cancel();
      _quiet = null;
      silent.value = false;
    } else if (first) {
      silent.value = true;
    } else if (!silent.value) {
      _quiet ??= Timer(quietAfter, () {
        _quiet = null;
        silent.value = true;
      });
    }
  }

  void _clearLevel() {
    _quiet?.cancel();
    _quiet = null;
    peak.value = null;
    silent.value = false;
  }

  bool _state(Map data) {
    final nextRoute = PhoneRoute.values
        .where((r) => r.wire == data['route'])
        .firstOrNull;
    final nextPhase = PhonePhase.values
        .where((p) => p.name == data['state'])
        .firstOrNull;
    if (nextRoute == null || nextPhase == null) return false;
    if (nextPhase == PhonePhase.connecting || nextPhase == PhonePhase.active) {
      _selectionEpoch++;
    }
    if (nextRoute != route || nextPhase != PhonePhase.active) _clearLevel();
    route = nextRoute;
    phase = nextPhase;
    peer = data['host'] is String ? data['host'] : '';
    peerPort = data['port'] is int
        ? data['port']
        : nextRoute == PhoneRoute.microphone
        ? 65529
        : port;
    message = data['message'] is String ? data['message'] : '';
    detail = data['detail'] is String ? data['detail'] : '';
    progress = data['progress'] is String ? data['progress'] : '';
    retryDelay = data['delay'] is int ? data['delay'] : 0;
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
    if (_disposed || streaming || pending) return;
    _selectionEpoch++;
    await _select(TargetPc(next.trim(), playPort));
  }

  Future<void> _select(TargetPc target) async {
    final changed =
        _remembered?.host != target.host || _remembered?.port != target.port;
    _remembered = target;
    address = target.host;
    port = target.port;
    _changed();
    if (changed) await _preferences({'host': address, 'port': port});
  }

  Future<void> setPort(int value) async {
    if (!validPort(value)) {
      throw const FormatException('请输入有效的播放端口。');
    }
    if (_disposed || streaming || pending) return;
    _selectionEpoch++;
    port = value;
    if (_remembered case final target?) {
      _remembered = TargetPc(target.host, value);
    }
    _changed();
    await _preferences({'port': value});
  }

  Future<void> theme(ThemeMode value) {
    themeMode = value;
    _changed();
    return _preferences({'theme': value.name});
  }

  Future<List<TargetPc>> discover() {
    if (_disposed || streaming || pending) return Future.value(candidates);
    if (_scan != null) return _scan!;
    final completion = Completer<List<TargetPc>>();
    _scan = completion.future;
    discoveryError = '';
    final selection = _selectionEpoch;
    _changed();
    unawaited(_scanDevices(completion, selection));
    return completion.future;
  }

  Future<void> _scanDevices(
    Completer<List<TargetPc>> completion,
    int selection,
  ) async {
    try {
      final found = await _discoverDevices();
      if (!_disposed) {
        candidates = found;
        if (_selectionEpoch == selection && !streaming && !pending) {
          final previous = _remembered;
          final sameHost = found.where((t) => t.host == previous?.host);
          final match =
              sameHost.where((t) => t.port == previous?.port).firstOrNull ??
              sameHost.singleOrNull ??
              found.singleOrNull;
          if (match != null) {
            await _select(match);
          } else if (found.length > 1) {
            address = '';
          } else if (previous != null) {
            address = previous.host;
            port = previous.port;
          }
        }
      }
    } catch (e) {
      if (!_disposed) {
        discoveryError = _describe(e);
        candidates = const [];
      }
    } finally {
      scanned = true;
      _scan = null;
      completion.complete(candidates);
      _changed();
    }
  }

  Future<List<TargetPc>> _discoverDevices() async {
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

  Future<bool> start(PhoneRoute next) async {
    if (!_loaded && !_disposed) await initialize();
    if (pending || resolvingStart || !ready || (streaming && route == next)) {
      return true;
    }
    resolvingStart = true;
    _changed();
    try {
      if (!streaming && (address.isEmpty || scanning)) await discover();
      if (_disposed || !ready || (streaming && route == next)) return true;
      if (!validHost(address)) return false;
      _selectionEpoch++;
      await _command('start', {
        'route': next.wire,
        'host': address,
        'port': next == PhoneRoute.microphone ? 65529 : port,
      });
      return true;
    } finally {
      resolvingStart = false;
      _changed();
    }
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
    _quiet?.cancel();
    peak.dispose();
    silent.dispose();
    super.dispose();
  }
}
