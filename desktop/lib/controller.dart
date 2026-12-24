import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'lan_discovery.dart';
import 'runtime.dart';

enum Phase { idle, starting, listening, stopping }

enum EchoState { waiting, active, bypass }

class Session {
  Phase phase = Phase.idle;
  AudioProcess? process;
  Future<void>? launch;
  String error = '';
  final peers = <String>{};
  final peak = ValueNotifier<double?>(null);
  bool get busy => phase != Phase.idle;
}

class DeskController extends ChangeNotifier {
  DeskController(this.runtime);
  final DesktopRuntime runtime;
  final mic = Session();
  final computer = Session();
  HostInfo? host;
  String address = '', endpoint = 'default', notice = '';
  bool echoCancellation = true;
  AecBackend aecBackend = AecBackend.sonora;
  bool aiDenoise = false;
  DenoiseStrength denoiseStrength = DenoiseStrength.standard;
  String echoReference = 'default', echoMessage = '';
  EchoState? echoState;
  bool get canConfigureMicrophone => !mic.busy && !externalMic;
  String? preferredAddress;
  String discoveryError = '';
  StreamSubscription<void>? _networks;
  int _discoveryRevision = 0;
  int port = 65530;
  bool light = false, refreshing = false, externalMic = false, closing = false;
  Future<void> _write = Future.value();
  Session session(RouteKind route) =>
      route == RouteKind.microphone ? mic : computer;

  Future<void> initialize() async {
    try {
      final saved = await runtime.load();
      if (saved['preferredAddress'] is String) {
        preferredAddress = saved['preferredAddress'];
      }
      if (saved['endpoint'] is String) endpoint = saved['endpoint'];
      if (saved['echoCancellation'] is bool) {
        echoCancellation = saved['echoCancellation'];
      }
      if (saved['echoReference'] case final String id when id.isNotEmpty) {
        echoReference = id;
      }
      aecBackend =
          AecBackend.values
              .where((backend) => backend.name == saved['aecBackend'])
              .firstOrNull ??
          AecBackend.sonora;
      aiDenoise = saved['aiDenoise'] == true;
      denoiseStrength =
          DenoiseStrength.values
              .where((value) => value.name == saved['denoiseStrength'])
              .firstOrNull ??
          DenoiseStrength.standard;
      if (saved['port'] is int && validPort(saved['port'])) {
        port = saved['port'];
      }
      light = saved['light'] == true;
    } catch (e) {
      notice = '读取偏好设置失败：$e';
    }
    if (closing) return;
    _networks = runtime.networkChanges.listen((_) => unawaited(refresh()));
    await refresh();
  }

  Future<void> refresh() async {
    if (refreshing || closing) return;
    refreshing = true;
    notifyListeners();
    try {
      final current = await runtime.inspect();
      if (closing) return;
      host = current;
      externalMic = current.otherMic && !mic.busy;
      if (!mic.busy && !computer.busy) _selectAddress();
      await _advertise();
    } catch (e) {
      notice = '无法刷新设备：$e';
    } finally {
      refreshing = false;
      if (!closing) notifyListeners();
    }
  }

  void _selectAddress() {
    final adapters = host?.adapters ?? const <Adapter>[];
    address =
        adapters
            .where((a) => a.address == preferredAddress)
            .firstOrNull
            ?.address ??
        adapters.firstOrNull?.address ??
        '';
  }

  Future<void> _advertise() async {
    final rev = ++_discoveryRevision;
    var error = '';
    try {
      final adapter = host?.adapters
          .where((a) => a.address == address)
          .firstOrNull;
      await runtime.advertise(adapter, port);
    } catch (e) {
      error = '手机自动发现暂不可用：$e';
    }
    if (!closing && rev == _discoveryRevision && discoveryError != error) {
      discoveryError = error;
      notifyListeners();
    }
  }

  static bool validPort(int value) => isPlaybackPort(value);

  void configure({
    String? ip,
    String? device,
    bool? cancelEcho,
    AecBackend? backend,
    bool? denoise,
    DenoiseStrength? strength,
    String? referenceDevice,
    int? serverPort,
    bool? lightTheme,
  }) {
    final oldAddress = address, oldPort = port;
    if (ip != null &&
        !mic.busy &&
        !computer.busy &&
        (ip.isEmpty || host?.adapters.any((a) => a.address == ip) == true)) {
      preferredAddress = ip.isEmpty ? null : ip;
      _selectAddress();
    }
    if (device != null && !computer.busy) endpoint = device;
    if (canConfigureMicrophone) {
      if (cancelEcho != null) echoCancellation = cancelEcho;
      if (backend != null) aecBackend = backend;
      if (denoise != null) aiDenoise = denoise;
      if (strength != null) denoiseStrength = strength;
      if (referenceDevice != null && referenceDevice.isNotEmpty) {
        echoReference = referenceDevice;
      }
    }
    if (serverPort != null && validPort(serverPort) && !computer.busy) {
      port = serverPort;
    }
    if (lightTheme != null) light = lightTheme;
    if (oldAddress != address || oldPort != port) unawaited(_advertise());
    final prefs = {
      'preferredAddress': preferredAddress,
      'endpoint': endpoint,
      'echoCancellation': echoCancellation,
      'aecBackend': aecBackend.name,
      'aiDenoise': aiDenoise,
      'denoiseStrength': denoiseStrength.name,
      'echoReference': echoReference,
      'port': port,
      'light': light,
    };
    _write = _write.then((_) => runtime.save(prefs)).catchError((Object e) {
      notice = '保存偏好设置失败：$e';
      if (!closing) notifyListeners();
    });
    notifyListeners();
  }

  bool get needsUsbip {
    final info = host;
    return info != null &&
        !mic.busy &&
        !externalMic &&
        !(info.usbClient && info.driver);
  }

  Future<void> openDriverPage() async {
    try {
      await runtime.openUrl(usbipReleasePage);
    } catch (_) {
      notice = '无法打开浏览器，请手动访问 $usbipReleasePage';
      if (!closing) notifyListeners();
    }
  }

  String? unavailable(RouteKind route) {
    final info = host;
    if (info == null) return '正在检测本机环境';
    if (address.isEmpty) return '没有可用的 IPv4 地址';
    if (route == RouteKind.computer) {
      if (!info.server) return '缺少电脑声音发送引擎';
      if (endpoint != 'default' &&
          !info.endpoints.any((e) => e.id == endpoint)) {
        return '原音频设备不可用，请重新选择。';
      }
      return null;
    }
    if (externalMic) return '已有其他接收器正在运行';
    if (!info.mic) return '缺少手机麦克风接收引擎';
    if (!info.usbClient || !info.driver) return '缺少 USB/IP 客户端或虚拟总线驱动';
    return null;
  }

  Future<void> start(RouteKind route) async {
    final state = session(route);
    if (closing || state.busy || unavailable(route) != null) return;
    state.phase = Phase.starting;
    state.error = '';
    notifyListeners();
    final launch = _launch(route, state);
    state.launch = launch;
    await launch;
    state.launch = null;
  }

  Future<void> _launch(RouteKind route, Session state) async {
    try {
      final process = await runtime.start(
        route,
        address,
        port,
        endpoint,
        echoReference: route == RouteKind.microphone && echoCancellation
            ? echoReference
            : null,
        aecBackend: aecBackend,
        denoise: route == RouteKind.microphone && aiDenoise
            ? denoiseStrength
            : null,
      );
      state.process = process;
      unawaited(_watch(route, state, process));
    } catch (e) {
      state.phase = Phase.idle;
      state.error = '$e';
      if (!closing) notifyListeners();
    }
  }

  Future<void> _watch(
    RouteKind route,
    Session state,
    AudioProcess process,
  ) async {
    var diagnostic = '';
    var exit = -1;
    try {
      await Future.wait([
        process.output.forEach((line) {
          if (state.process != process || line.trim().isEmpty) return;
          try {
            final data = jsonDecode(line);
            if (data is Map<String, dynamic>) _event(route, state, data);
          } on FormatException {
            diagnostic = line;
          }
        }),
        process.errors.forEach((line) {
          if (line.trim().isNotEmpty) diagnostic = line;
        }),
        process.exitCode.then((code) {
          exit = code;
        }),
      ]);
    } catch (e) {
      diagnostic = '$e';
    }
    if (state.process != process) return;
    if (state.phase != Phase.stopping && state.error.isEmpty) {
      state.error = diagnostic.isNotEmpty ? diagnostic : '引擎已退出（$exit）。';
    }
    state.process = null;
    if (route == RouteKind.microphone) {
      echoState = null;
      echoMessage = '';
    }
    state.peers.clear();
    if (!closing) state.peak.value = null;
    state.phase = Phase.idle;
    if (!closing) {
      if (!mic.busy && !computer.busy) {
        _selectAddress();
        unawaited(_advertise());
      }
      notifyListeners();
    }
  }

  void _event(RouteKind route, Session state, Map<String, dynamic> data) {
    if (closing || state.phase == Phase.stopping) return;
    final micRoute = route == RouteKind.microphone;
    switch (data['event']) {
      case 'ready':
        state.phase = Phase.listening;
      case 'aec':
        if (!micRoute || !echoCancellation) return;
        final reported = EchoState.values
            .where((s) => s.name == data['state'])
            .firstOrNull;
        if (reported == null) return;
        echoState = reported;
        echoMessage = data['message'] is String ? data['message'] : '';
      case 'connected':
        final peer = data['peer'];
        if (peer is String && peer.isNotEmpty) state.peers.add(peer);
      case 'disconnected':
        final peer = data['peer'];
        state.peers.remove(peer);
        if (micRoute && state.peers.isEmpty) {
          state.peak.value = null;
          echoState = null;
          echoMessage = '';
        }
      case 'level':
        final peak = data['peak'];
        if (micRoute &&
            state.peers.isNotEmpty &&
            peak is num &&
            peak.isFinite) {
          state.peak.value = peak.clamp(0, 1).toDouble();
        }
        return;
      case 'error':
        if (data['message'] is String) state.error = data['message'];
      default:
        return;
    }
    notifyListeners();
  }

  Future<void> stop(RouteKind route) async {
    final state = session(route);
    if (!state.busy || state.phase == Phase.stopping) return;
    final beforeStop = state.phase;
    state.phase = Phase.stopping;
    if (!closing) notifyListeners();
    await state.launch;
    final process = state.process;
    if (process == null) return;
    try {
      await process.stop();
    } catch (e) {
      if (state.process != process) return;
      state.error = '$e';
      state.phase = beforeStop;
      if (!closing) notifyListeners();
    }
  }

  Future<void> shutdown() async {
    closing = true;
    runtime.stopDiscovery();
    await _networks?.cancel();
    await Future.wait([
      stop(RouteKind.microphone),
      stop(RouteKind.computer),
      _write,
    ]);
  }

  @override
  void dispose() {
    closing = true;
    runtime.stopDiscovery();
    unawaited(_networks?.cancel());
    mic.peak.dispose();
    computer.peak.dispose();
    super.dispose();
  }
}
