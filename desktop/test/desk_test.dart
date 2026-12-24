import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyaudio/controller.dart';
import 'package:lyaudio/main.dart';
import 'package:lyaudio/runtime.dart';
import 'package:lyaudio/steel.dart';

class FakeChild implements AudioProcess {
  final stdout = StreamController<String>(),
      stderr = StreamController<String>();
  final exit = Completer<int>();
  int stops = 0;
  bool failStop = false;
  @override
  Stream<String> get output => stdout.stream;
  @override
  Stream<String> get errors => stderr.stream;
  @override
  Future<int> get exitCode => exit.future;
  void event(Map<String, dynamic> e) => stdout.add(jsonEncode(e));
  void finish([int code = 0]) {
    stdout.close();
    stderr.close();
    exit.complete(code);
  }

  @override
  Future<void> stop() async {
    stops++;
    if (failStop) throw TimeoutException('still attached');
    finish();
  }
}

class FakeRuntime implements DesktopRuntime {
  static const addr = '192.168.1.10';
  bool external = false, usbClient = true, driver = true;
  bool failOpen = false, failAdvertise = false;
  final opened = <String>[];
  List<Adapter> adapters = const [Adapter(addr, 'Ethernet')];
  final advertised = <(String?, int)>[];
  bool discoveryClosed = false;
  @override
  Stream<void> get networkChanges => const Stream.empty();
  @override
  Future<void> advertise(Adapter? adapter, int port) async {
    advertised.add((adapter?.address, port));
    if (failAdvertise) throw StateError('port in use');
  }

  @override
  void stopDiscovery() => discoveryClosed = true;
  final processes = <RouteKind, FakeChild>{};
  final launches = <(RouteKind, String, String?, DenoiseStrength?)>[];
  final backends = <AecBackend>[];
  Map<String, dynamic> saved = {};
  @override
  Future<bool> foreignMic() async => external;
  @override
  Future<HostInfo> inspect() async => HostInfo(
    name: 'studio',
    adapters: adapters,
    mic: true,
    server: true,
    usbClient: usbClient,
    driver: driver,
    otherMic: external,
    endpoints: const [Endpoint('device1', 'Local playback')],
  );
  @override
  Future<void> openUrl(String url) async {
    if (failOpen) throw StateError('no browser');
    opened.add(url);
  }

  @override
  Future<Map<String, dynamic>> load() async => saved;
  @override
  Future<void> save(Map<String, dynamic> prefs) async {
    saved = prefs;
  }

  @override
  Future<AudioProcess> start(
    RouteKind route,
    String address,
    int port,
    String endpoint, {
    String? echoReference,
    AecBackend aecBackend = AecBackend.sonora,
    DenoiseStrength? denoise,
  }) async {
    final child = FakeChild();
    launches.add((route, endpoint, echoReference, denoise));
    backends.add(aecBackend);
    processes[route] = child;
    return child;
  }
}

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'receiver arguments carry the independent AEC reference only when enabled',
    () {
      const id = '{render}.speaker with spaces';
      final on = WindowsRuntime.engineArguments(
        RouteKind.microphone,
        FakeRuntime.addr,
        65530,
        'computer-source',
        echoReference: id,
      );
      expect(on, containsAllInOrder(['--aec-device', id]));
      expect(on, containsAllInOrder(['--aec-backend', 'sonora']));
      final speex = WindowsRuntime.engineArguments(
        RouteKind.microphone,
        FakeRuntime.addr,
        65530,
        'computer-source',
        echoReference: id,
        aecBackend: AecBackend.speex,
      );
      expect(
        speex,
        containsAllInOrder(['--aec-backend', 'speex', '--aec-device', id]),
      );
      expect(on, isNot(contains('computer-source')));
      final off = WindowsRuntime.engineArguments(
        RouteKind.microphone,
        FakeRuntime.addr,
        65530,
        'computer-source',
      );
      expect(off, isNot(contains('--aec-device')));
      expect(off, isNot(contains('--aec-backend')));
      final sender = WindowsRuntime.engineArguments(
        RouteKind.computer,
        FakeRuntime.addr,
        65530,
        'computer-source',
        echoReference: id,
      );
      for (final args in [on, sender]) {
        expect(args.first, 'start');
        expect(
          args,
          containsAllInOrder([
            '--bind',
            '--events-json',
            '--stop-on-stdin-close',
          ]),
        );
      }
      expect(sender, containsAllInOrder(['--endpoint', 'computer-source']));
      expect(sender, isNot(contains('--aec-device')));
      expect(sender, isNot(contains('--aec-backend')));
    },
  );

  test(
    'AEC preferences migrate independently, lock on start, and survive restart',
    () async {
      final rt = FakeRuntime()..saved = {'endpoint': 'device1'};
      final desk = DeskController(rt);
      await desk.initialize();
      expect(desk.echoCancellation, isTrue);
      expect(desk.echoReference, 'default');
      expect(desk.aecBackend, AecBackend.sonora);
      await desk.start(RouteKind.microphone);
      expect(rt.launches.last, (
        RouteKind.microphone,
        'device1',
        'default',
        null,
      ));
      desk.configure(
        cancelEcho: false,
        referenceDevice: 'changed-while-running',
        backend: AecBackend.speex,
      );
      expect(desk.echoCancellation, isTrue);
      expect(desk.echoReference, 'default');
      expect(desk.aecBackend, AecBackend.sonora);
      await desk.stop(RouteKind.microphone);
      await settle();
      desk.configure(
        referenceDevice: 'unplugged-device',
        cancelEcho: false,
        backend: AecBackend.speex,
      );
      await desk.start(RouteKind.microphone);
      expect(rt.launches.last, (RouteKind.microphone, 'device1', null, null));
      await desk.shutdown();
      final reopened = DeskController(rt);
      await reopened.initialize();
      expect(reopened.endpoint, 'device1');
      expect(reopened.echoCancellation, isFalse);
      expect(reopened.echoReference, 'unplugged-device');
      expect(reopened.aecBackend, AecBackend.speex);
      reopened.configure(cancelEcho: true);
      expect(reopened.unavailable(RouteKind.microphone), isNull);
      await reopened.start(RouteKind.microphone);
      expect(rt.backends.last, AecBackend.speex);
      expect(rt.launches.last, (
        RouteKind.microphone,
        'device1',
        'unplugged-device',
        null,
      ));
      await reopened.shutdown();
    },
  );

  test('AI noise suppression is independent of echo cancellation and only reaches the receiver', () {
    for (final reference in [null, 'default']) {
      for (final denoise in [null, ...DenoiseStrength.values]) {
        for (final route in RouteKind.values) {
          final args = WindowsRuntime.engineArguments(
            route,
            FakeRuntime.addr,
            65530,
            'default',
            echoReference: reference,
            denoise: denoise,
          );
          expect(
            args.contains('--ai-denoise'),
            route == RouteKind.microphone &&
                denoise == DenoiseStrength.standard,
          );
          expect(
            args.contains('--strong-denoise'),
            route == RouteKind.microphone && denoise == DenoiseStrength.strong,
          );
          expect(
            args.contains('--aec-device'),
            route == RouteKind.microphone && reference != null,
          );
        }
      }
    }
  });

  test('denoise preference is opt-in, persistent, and locked while the microphone is occupied', () async {
    final rt = FakeRuntime()..saved = {'echoCancellation': false};
    final desk = DeskController(rt);
    await desk.initialize();
    expect(desk.aiDenoise, isFalse);
    expect(desk.denoiseStrength, DenoiseStrength.standard);
    rt.external = true;
    await desk.refresh();
    desk.configure(denoise: true, strength: DenoiseStrength.strong);
    expect(desk.aiDenoise, isFalse);
    expect(desk.denoiseStrength, DenoiseStrength.standard);
    rt.external = false;
    await desk.refresh();
    desk.configure(denoise: true, strength: DenoiseStrength.strong);
    await desk.start(RouteKind.microphone);
    expect(rt.launches.last, (
      RouteKind.microphone,
      'default',
      null,
      DenoiseStrength.strong,
    ));
    desk.configure(denoise: false, strength: DenoiseStrength.standard);
    expect(desk.aiDenoise, isTrue);
    expect(desk.denoiseStrength, DenoiseStrength.strong);
    await desk.start(RouteKind.computer);
    expect(rt.launches.last, (RouteKind.computer, 'default', null, null));
    await desk.shutdown();
    final reopened = DeskController(rt);
    await reopened.initialize();
    expect(reopened.aiDenoise, isTrue);
    expect(reopened.denoiseStrength, DenoiseStrength.strong);
    expect(reopened.echoCancellation, isFalse);
    reopened.configure(denoise: false);
    await reopened.shutdown();
    expect(rt.saved['aiDenoise'], isFalse);
    expect(rt.saved['denoiseStrength'], 'strong');
  });

  test(
    'existing enabled denoise settings launch with standard strength',
    () async {
      final rt = FakeRuntime()..saved = {'aiDenoise': true};
      final desk = DeskController(rt);
      await desk.initialize();
      await desk.start(RouteKind.microphone);
      expect(rt.launches.last.$4, DenoiseStrength.standard);
      await desk.shutdown();
    },
  );

  test('AEC status comes only from its receiver, bypass leaves audio streaming, exit clears status', () async {
    final rt = FakeRuntime();
    final desk = DeskController(rt);
    await desk.initialize();
    await desk.start(RouteKind.microphone);
    await desk.start(RouteKind.computer);
    final mic = rt.processes[RouteKind.microphone]!,
        pc = rt.processes[RouteKind.computer]!;
    pc.event({'event': 'aec', 'state': 'active'});
    mic.event({'event': 'ready'});
    await settle();
    expect(desk.echoState, isNull);
    mic.event({'event': 'aec', 'state': 'waiting', 'message': '等待音响播放'});
    await settle();
    expect(desk.echoState, EchoState.waiting);
    mic.event({'event': 'aec', 'state': 'active', 'message': ''});
    await settle();
    expect(desk.echoState, EchoState.active);
    mic.event({'event': 'aec', 'state': 'bypass', 'message': '设备已拔出'});
    await settle();
    expect(desk.echoState, EchoState.bypass);
    expect(desk.echoMessage, '设备已拔出');
    expect(desk.mic.phase, Phase.listening);
    expect(desk.mic.error, isEmpty);
    await desk.stop(RouteKind.microphone);
    await settle();
    expect(desk.echoState, isNull);
    expect(desk.echoMessage, isEmpty);
    await desk.shutdown();
  });

  testWidgets(
    'the receiver home exposes its connection, level and processing controls',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 960);
      addTearDown(tester.view.reset);
      final rt = FakeRuntime();
      final desk = DeskController(rt);
      String? copiedAddress;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedAddress = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      await tester.pumpWidget(LyAudioApp(controller: desk));
      await tester.pumpAndSettle();
      expect(find.text('${FakeRuntime.addr}:65529'), findsOneWidget);
      final phone = find.text('手机（未连接）');
      final microphone = find.text('LyAudio Microphone');
      expect(
        tester.getCenter(phone).dx,
        lessThan(tester.getCenter(microphone).dx),
      );
      await tester.tap(find.byTooltip('复制主机地址'));
      await tester.pumpAndSettle();
      expect(copiedAddress, FakeRuntime.addr);

      Finder toggle(String label) => find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == label,
        ),
        matching: find.byType(Switch),
      );
      final echo = toggle('消除电脑音响回声'), denoise = toggle('AI 语音降噪');
      expect(tester.widget<Switch>(echo).value, isTrue);
      expect(tester.widget<Switch>(denoise).value, isFalse);
      expect(find.text('降噪强度'), findsNothing);
      await tester.ensureVisible(denoise);
      await tester.tap(denoise);
      await tester.pumpAndSettle();
      expect(desk.aiDenoise, isTrue);
      expect(desk.echoCancellation, isTrue);
      await tester.ensureVisible(find.text('标准'));
      await tester.tap(find.text('标准'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<DenoiseStrength>, '强'),
      );
      await tester.pumpAndSettle();
      expect(desk.denoiseStrength, DenoiseStrength.strong);
      await tester.ensureVisible(find.text('跟随系统默认播放设备'));
      await tester.tap(find.text('跟随系统默认播放设备'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'Local playback'),
      );
      await tester.pumpAndSettle();
      expect(desk.endpoint, 'default');
      expect(desk.echoReference, 'device1');
      expect(find.text('回声消除算法'), findsNothing);
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sonora（双参考）'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<AecBackend>, 'Speex（单参考）'),
      );
      await tester.pumpAndSettle();
      expect(desk.aecBackend, AecBackend.speex);
      expect(find.text('停止接收后可更改。'), findsNothing);
      await tester.tap(find.text('手机麦克风'));
      await tester.pumpAndSettle();
      expect(find.text('停止接收后可更改。'), findsNothing);
      await tester.ensureVisible(find.text('开始接收'));
      await tester.tap(find.text('开始接收'));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(echo).onChanged, isNull);
      expect(tester.widget<Switch>(denoise).onChanged, isNull);
      expect(
        tester
            .widget<PopupMenuButton<DenoiseStrength>>(
              find.byType(PopupMenuButton<DenoiseStrength>),
            )
            .enabled,
        isFalse,
      );
      expect(rt.launches.last.$4, DenoiseStrength.strong);
      expect(
        tester
            .widget<PopupMenuButton<String>>(
              find.byType(PopupMenuButton<String>),
            )
            .enabled,
        isFalse,
      );
      expect(find.text('停止接收后可更改。'), findsOneWidget);
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<PopupMenuButton<AecBackend>>(
              find.byType(PopupMenuButton<AecBackend>),
            )
            .enabled,
        isFalse,
      );
      expect(find.text('停止接收后可更改。'), findsOneWidget);
      await tester.tap(find.text('手机麦克风'));
      await tester.pumpAndSettle();
      expect(rt.backends.last, AecBackend.speex);
      expect(find.text('正在消除回声'), findsNothing);
      final proc = rt.processes[RouteKind.microphone]!;
      proc.event({'event': 'ready'});
      await tester.pumpAndSettle();
      expect(find.text('等待连接'), findsOneWidget);
      proc.event({'event': 'connected', 'peer': '192.168.1.20:3881'});
      proc.event({'event': 'level', 'peak': 0.0630957344});
      proc.event({'event': 'aec', 'state': 'bypass', 'message': '未能打开参考设备'});
      await tester.pumpAndSettle();
      final level = find.text('-24.0 dBFS');
      expect(find.text('已连接'), findsOneWidget);
      expect(level, findsOneWidget);
      expect(find.text('手机 192.168.1.20'), findsOneWidget);
      expect(find.text('回声消除已旁路 · 未能打开参考设备'), findsOneWidget);

      tester.view.physicalSize = const Size(480, 640);
      await tester.pumpAndSettle();
      expect(find.text('${FakeRuntime.addr}:65529'), findsOneWidget);
      expect(level, findsOneWidget);
      expect(tester.takeException(), isNull);
      final stop = find.text('停止接收');
      await tester.ensureVisible(stop);
      await tester.tap(stop);
      await tester.pumpAndSettle();
      expect(find.text('开始接收'), findsOneWidget);
      expect(level, findsNothing);
    },
  );
  test(
    'automatic network follows the preferred LAN, manual selection persists',
    () async {
      const other = Adapter('192.168.2.10', 'Wi-Fi');
      final rt = FakeRuntime()..saved = {'address': '127.0.0.1'};
      final d = DeskController(rt);
      await d.initialize();
      expect(d.address, FakeRuntime.addr);
      expect(rt.advertised.last, (FakeRuntime.addr, 65530));
      rt.adapters = [other, ...rt.adapters];
      await d.refresh();
      expect(d.address, other.address);
      d.configure(ip: FakeRuntime.addr, serverPort: 65001);
      await d.refresh();
      expect(rt.advertised.last, (FakeRuntime.addr, 65001));
      await d.shutdown();
      expect(rt.discoveryClosed, isTrue);
      final reopened = DeskController(rt);
      await reopened.initialize();
      expect(reopened.address, FakeRuntime.addr);
      reopened.configure(ip: '');
      expect(reopened.address, other.address);
      await reopened.shutdown();
    },
  );
  test('physical LAN has priority with and without a gateway', () {
    const list = [
      Adapter('172.31.48.1', 'vEthernet (Default Switch)'),
      Adapter('198.51.100.26', 'Radmin VPN'),
      Adapter('127.0.0.1', 'Loopback'),
      Adapter(FakeRuntime.addr, '以太网 5'),
    ];
    expect(
      WindowsRuntime.rankAdapters(list, {
        '198.51.100.26',
        FakeRuntime.addr,
      }).first.address,
      FakeRuntime.addr,
    );
    expect(
      WindowsRuntime.rankAdapters(list, {}).first.address,
      FakeRuntime.addr,
    );
  });
  test('ready follows driver attach; levels follow a real peer; stopping only closes owned child', () async {
    final runtime = FakeRuntime();
    final model = DeskController(runtime);
    await model.initialize();
    await model.start(RouteKind.microphone);
    final child = runtime.processes[RouteKind.microphone]!;
    expect(model.mic.phase, Phase.starting);
    child.event({'event': 'ready', 'device': 'LyAudio Microphone', 'port': 3});
    child.event({'event': 'level', 'peak': 0.8});
    await settle();
    expect(model.mic.phase, Phase.listening);
    expect(model.mic.peak.value, isNull);
    child.event({'event': 'connected', 'peer': '192.168.1.20:3881'});
    child.event({'event': 'level', 'peak': 0.25});
    child.event({'event': 'aec', 'state': 'active', 'message': '正在消除回声'});
    await settle();
    expect(model.mic.peak.value, 0.25);
    expect(model.echoState, EchoState.active);
    child.event({'event': 'disconnected', 'peer': '192.168.1.20:3881'});
    await settle();
    expect(model.mic.peak.value, isNull);
    expect(model.mic.peers, isEmpty);
    expect(model.echoState, isNull);
    expect(model.echoMessage, isEmpty);
    expect(model.mic.phase, Phase.listening);
    child.failStop = true;
    await model.stop(RouteKind.microphone);
    expect(model.mic.phase, isNot(Phase.stopping));
    child.failStop = false;
    await model.stop(RouteKind.microphone);
    await settle();
    expect(child.stops, 2);
    expect(model.mic.phase, Phase.idle);
  });
  test(
    'external microphone is observed without opening or stopping it',
    () async {
      final rt = FakeRuntime()..external = true;
      final d = DeskController(rt);
      await d.initialize();
      expect(d.externalMic, isTrue);
      await d.start(RouteKind.microphone);
      await d.shutdown();
      expect(rt.processes, isEmpty);
    },
  );
  test('server peers distinguish client ports and unexpected exit keeps diagnostics', () async {
    final rt = FakeRuntime();
    final d = DeskController(rt);
    await d.initialize();
    await d.start(RouteKind.computer);
    final child = rt.processes[RouteKind.computer]!;
    child.event({'event': 'ready', 'address': '${FakeRuntime.addr}:65530'});
    for (final p in [3000, 3001]) {
      child.event({'event': 'connected', 'peer': '192.168.1.20:$p'});
    }
    child.event({'event': 'disconnected', 'peer': '192.168.1.20:3001'});
    await settle();
    expect(d.computer.phase, Phase.listening);
    expect(d.computer.peers, {'192.168.1.20:3000'});
    child.stderr.add('audio device unavailable');
    child.finish(1);
    await settle();
    expect(d.computer.phase, Phase.idle);
    expect(d.computer.peers, isEmpty);
    expect(d.computer.error, contains('audio device'));
  });
  test('selected endpoint, theme and listening port survive restart', () async {
    final rt = FakeRuntime();
    final a = DeskController(rt);
    await a.initialize();
    a.configure(device: 'device1', lightTheme: true, serverPort: 60000);
    await a.shutdown();
    final b = DeskController(rt);
    await b.initialize();
    expect(b.endpoint, 'device1');
    expect(b.light, isTrue);
    expect(b.port, 60000);
    b.configure(serverPort: 65529);
    expect(b.port, 60000);
    b.configure(serverPort: 65527);
    expect(b.port, 60000);
    b.configure(serverPort: 65528);
    expect(b.port, 65528);
  });
  testWidgets('missing driver shows setup steps until detection succeeds', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 720);
    addTearDown(tester.view.reset);
    final rt = FakeRuntime()..driver = false;
    final desk = DeskController(rt);
    await tester.pumpWidget(LyAudioApp(controller: desk));
    await tester.pumpAndSettle();
    expect(find.text('先安装虚拟麦克风驱动'), findsOneWidget);
    expect(find.text('开始接收'), findsNothing);
    expect(find.text('已就绪'), findsNWidgets(2));
    expect(find.text('未找到'), findsOneWidget);
    expect(find.textContaining(usbipInstaller), findsOneWidget);
    expect(find.text('「电脑声音」不需要这个驱动，现在就能使用。'), findsOneWidget);

    await tester.tap(find.text('打开下载页'));
    await tester.pumpAndSettle();
    expect(rt.opened, [usbipReleasePage]);
    rt.failOpen = true;
    await tester.tap(find.text('打开下载页'));
    await tester.pumpAndSettle();
    expect(find.textContaining(usbipReleasePage), findsOneWidget);

    tester.view.physicalSize = const Size(480, 640);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.text('重新检测'));
    await tester.tap(find.text('重新检测'));
    await tester.pumpAndSettle();
    expect(find.text('先安装虚拟麦克风驱动'), findsOneWidget);
    rt.driver = true;
    await tester.ensureVisible(find.text('重新检测'));
    await tester.tap(find.text('重新检测'));
    await tester.pumpAndSettle();
    expect(find.text('先安装虚拟麦克风驱动'), findsNothing);
    expect(find.text('开始接收'), findsOneWidget);
  });
  testWidgets('waiting sessions tell the user what to do on the phone', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 720);
    addTearDown(tester.view.reset);
    final rt = FakeRuntime();
    final desk = DeskController(rt);
    await tester.pumpWidget(LyAudioApp(controller: desk));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始接收'));
    await tester.pumpAndSettle();
    const micHint = '在手机上打开 LyAudio 的「手机麦克风」，选择「studio」，再点「开始发送」';
    expect(find.text(micHint), findsNothing);
    final mic = rt.processes[RouteKind.microphone]!;
    mic.event({'event': 'ready'});
    await tester.pumpAndSettle();
    expect(find.text(micHint), findsOneWidget);
    expect(find.text('手机找不到这台电脑？手动填写'), findsOneWidget);
    rt.failAdvertise = true;
    await desk.refresh();
    await tester.pumpAndSettle();
    expect(find.text(micHint), findsNothing);
    expect(find.textContaining('填写下方地址'), findsOneWidget);
    rt.failAdvertise = false;
    await desk.refresh();
    mic.event({'event': 'connected', 'peer': '192.168.1.20:3881'});
    await tester.pumpAndSettle();
    expect(find.text(micHint), findsNothing);
    expect(find.text('手机找不到这台电脑？手动填写'), findsNothing);

    await tester.tap(find.text('电脑声音').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始发送'));
    await tester.pumpAndSettle();
    rt.processes[RouteKind.computer]!.event({'event': 'ready'});
    await tester.pumpAndSettle();
    expect(
      find.text('在手机上打开 LyAudio 的「电脑声音」，选择「studio」，再点「开始收听」'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('navigation shows the state of every route from any page', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 720);
    addTearDown(tester.view.reset);
    final rt = FakeRuntime();
    final desk = DeskController(rt);
    await tester.pumpWidget(LyAudioApp(controller: desk));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    final pane = find.byType(NavigationPane);
    Finder dot(String status) =>
        find.descendant(of: pane, matching: find.byTooltip(status));
    expect(
      find.descendant(of: pane, matching: find.byType(StatusDot)),
      findsNothing,
    );
    await desk.start(RouteKind.microphone);
    await desk.start(RouteKind.computer);
    final mic = rt.processes[RouteKind.microphone]!,
        pc = rt.processes[RouteKind.computer]!;
    mic.event({'event': 'ready'});
    pc.event({'event': 'ready'});
    pc.event({'event': 'connected', 'peer': '192.168.1.20:3000'});
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(dot('等待连接')).dy,
      closeTo(tester.getCenter(find.text('手机麦克风')).dy, 0.1),
    );
    expect(
      tester.getCenter(dot('已连接')).dy,
      closeTo(tester.getCenter(find.text('电脑声音')).dy, 0.1),
    );
    pc.stderr.add('audio device unavailable');
    pc.finish(1);
    await tester.pumpAndSettle();
    expect(dot('出错'), findsOneWidget);

    for (final width in [760.0, 480.0]) {
      tester.view.physicalSize = Size(width, 640);
      await tester.pumpAndSettle();
      expect(find.byTooltip('手机麦克风 · 等待连接'), findsOneWidget);
      expect(find.byTooltip('电脑声音 · 出错'), findsOneWidget);
      expect(find.byTooltip('设置'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await desk.stop(RouteKind.microphone);
    rt.driver = false;
    await desk.refresh();
    await tester.pumpAndSettle();
    expect(find.byTooltip('手机麦克风 · 不可用'), findsOneWidget);
  });
  testWidgets(
    'LAN picker aligns to its field and distinguishes automatic and manual',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(480, 640);
      addTearDown(tester.view.reset);
      const ethernet = Adapter(FakeRuntime.addr, '以太网 3');
      const wifi = Adapter('192.168.2.10', 'Wi-Fi');
      const loopback = Adapter('127.0.0.1', 'Loopback Pseudo-Interface 1');
      final runtime = FakeRuntime()..adapters = [ethernet, wifi, loopback];
      final desk = DeskController(runtime);
      await tester.pumpWidget(LyAudioApp(controller: desk));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(NavigationDestination).at(2));
      await tester.pumpAndSettle();
      const autoValue = '自动 · 192.168.1.10';
      expect(
        tester.getCenter(find.text(autoValue)).dy,
        closeTo(tester.getCenter(find.text('局域网网卡')).dy, 0.1),
      );
      final field = find.widgetWithText(PopupMenuButton<String>, autoValue);
      final fieldRect = tester.getRect(field);
      await tester.tap(field);
      await tester.pumpAndSettle();
      final autoItem = find.widgetWithText(
        CheckedPopupMenuItem<String>,
        '自动选择网卡',
      );
      final autoRect = tester.getRect(autoItem);
      expect(autoRect.left, closeTo(fieldRect.left, 0.1));
      expect(autoRect.right, closeTo(fieldRect.right, 0.1));
      expect(autoRect.top, greaterThan(fieldRect.bottom));
      expect(
        tester.widget<CheckedPopupMenuItem<String>>(autoItem).checked,
        true,
      );
      expect(find.textContaining('127.0.0.1'), findsNothing);

      const wifiLabel = 'Wi-Fi · 192.168.2.10';
      final wifiItem = find.widgetWithText(
        CheckedPopupMenuItem<String>,
        wifiLabel,
      );
      await tester.tap(wifiItem);
      await tester.pumpAndSettle();
      expect(desk.preferredAddress, wifi.address);
      expect(desk.address, wifi.address);

      await tester.tap(find.text(wifiLabel));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckedPopupMenuItem<String>>(wifiItem).checked,
        true,
      );
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();

      runtime.adapters = [ethernet, loopback];
      await desk.refresh();
      await tester.pumpAndSettle();
      const fallbackValue = '备用 · 192.168.1.10';
      expect(find.text(fallbackValue), findsOneWidget);
      await tester.tap(find.text(fallbackValue));
      await tester.pumpAndSettle();
      await tester.tap(autoItem);
      await tester.pumpAndSettle();
      expect(desk.preferredAddress, isNull);
      expect(desk.address, ethernet.address);

      runtime.adapters = [loopback];
      await desk.refresh();
      await tester.pumpAndSettle();
      expect(find.text('暂无可用网卡'), findsOneWidget);
    },
  );
  testWidgets(
    'desktop and compact layouts expose routes, selections and settings',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final runtime = FakeRuntime();
      final model = DeskController(runtime);
      tester.view.physicalSize = const Size(1100, 720);
      await tester.pumpWidget(LyAudioApp(controller: model));
      await tester.pumpAndSettle();
      final refresh = find.byTooltip('刷新设备');
      expect(
        find.descendant(of: find.byType(NavigationPane), matching: refresh),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(find.byKey(const PageStorageKey('view-0'))).dy,
        16,
      );
      expect(find.text('开始接收'), findsOneWidget);
      expect(find.text('输入电平'), findsOneWidget);
      model.configure(serverPort: 65230);
      await tester.tap(find.text('电脑声音').first);
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byKey(const PageStorageKey('view-1'))).dy,
        16,
      );
      expect(find.text('开始发送'), findsOneWidget);
      expect(find.text('${FakeRuntime.addr}:65230'), findsOneWidget);
      expect(
        tester.getCenter(find.text('电脑播放设备')).dx,
        lessThan(tester.getCenter(find.text('手机（未连接）')).dx),
      );
      expect(find.text('输入电平'), findsNothing);
      await tester.tap(find.text('跟随系统默认设备'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'Local playback'),
      );
      await tester.pumpAndSettle();
      expect(model.endpoint, 'device1');
      await tester.tap(find.text('开始发送'));
      await tester.pumpAndSettle();
      final sender = runtime.processes[RouteKind.computer]!;
      sender.event({'event': 'ready'});
      await tester.pumpAndSettle();
      expect(find.text('等待连接'), findsOneWidget);
      sender.event({'event': 'connected', 'peer': '192.168.1.20:11000'});
      sender.event({'event': 'connected', 'peer': '192.168.1.20:11001'});
      sender.event({'event': 'connected', 'peer': '192.168.1.21:11000'});
      await tester.pumpAndSettle();
      expect(find.text('已连接'), findsOneWidget);
      expect(find.text('手机 192.168.1.20、192.168.1.21'), findsOneWidget);
      final picker = find.byType(PopupMenuButton<String>);
      expect(tester.widget<PopupMenuButton<String>>(picker).enabled, isFalse);
      for (final width in [760.0, 480.0]) {
        tester.view.physicalSize = Size(width, 640);
        await tester.pumpAndSettle();
        expect(refresh, findsOneWidget);
        final advertised = runtime.advertised.length;
        await tester.tap(refresh);
        await tester.pumpAndSettle();
        expect(runtime.advertised, hasLength(advertised + 1));
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text('停止发送'));
      await tester.pumpAndSettle();
      expect(find.text('已停止'), findsOneWidget);
      expect(tester.widget<PopupMenuButton<String>>(picker).enabled, isTrue);
      await tester.tap(find.byType(NavigationDestination).at(2));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byKey(const PageStorageKey('view-2'))).dy,
        12,
      );
      expect(find.text('网络'), findsOneWidget);
      expect(find.byType(PopupMenuButton<String>), findsOneWidget);
      expect(find.text('Local playback'), findsNothing);
      await tester.tap(find.text('电脑声音端口'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('深色'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
