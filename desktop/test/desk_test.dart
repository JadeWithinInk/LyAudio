import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyaudio/controller.dart';
import 'package:lyaudio/main.dart';
import 'package:lyaudio/runtime.dart';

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
  bool external = false;
  List<Adapter> adapters = const [Adapter(addr, 'Ethernet')];
  final advertised = <(String?, int)>[];
  bool discoveryClosed = false;
  @override
  Stream<void> get networkChanges => const Stream.empty();
  @override
  Future<void> advertise(Adapter? adapter, int port) async {
    advertised.add((adapter?.address, port));
  }

  @override
  void stopDiscovery() => discoveryClosed = true;
  final processes = <RouteKind, FakeChild>{};
  final launches = <(RouteKind, String, String?, bool)>[];
  Map<String, dynamic> saved = {};
  @override
  Future<bool> foreignMic() async => external;
  @override
  Future<HostInfo> inspect() async => HostInfo(
    name: 'studio',
    adapters: adapters,
    mic: true,
    server: true,
    usbClient: true,
    driver: true,
    otherMic: external,
    endpoints: const [Endpoint('device1', 'Local playback')],
  );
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
    bool aiDenoise = false,
  }) async {
    final child = FakeChild();
    launches.add((route, endpoint, echoReference, aiDenoise));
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
      expect(on, isNot(contains('computer-source')));
      final off = WindowsRuntime.engineArguments(
        RouteKind.microphone,
        FakeRuntime.addr,
        65530,
        'computer-source',
      );
      expect(off, isNot(contains('--aec-device')));
      final sender = WindowsRuntime.engineArguments(
        RouteKind.computer,
        FakeRuntime.addr,
        65530,
        'computer-source',
        echoReference: id,
      );
      for (final args in [on, sender]) {
        expect(args.first, 'start');
        expect(args, containsAllInOrder(['--bind', '--events-json', '--stop-on-stdin-close']));
      }
      expect(sender, containsAllInOrder(['--endpoint', 'computer-source']));
      expect(sender, isNot(contains('--aec-device')));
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
      await desk.start(RouteKind.microphone);
      expect(rt.launches.last, (
        RouteKind.microphone,
        'device1',
        'default',
        false,
      ));
      desk.configure(
        cancelEcho: false,
        referenceDevice: 'changed-while-running',
      );
      expect(desk.echoCancellation, isTrue);
      expect(desk.echoReference, 'default');
      await desk.stop(RouteKind.microphone);
      await settle();
      desk.configure(referenceDevice: 'unplugged-device', cancelEcho: false);
      await desk.start(RouteKind.microphone);
      expect(rt.launches.last, (RouteKind.microphone, 'device1', null, false));
      await desk.shutdown();
      final reopened = DeskController(rt);
      await reopened.initialize();
      expect(reopened.endpoint, 'device1');
      expect(reopened.echoCancellation, isFalse);
      expect(reopened.echoReference, 'unplugged-device');
      reopened.configure(cancelEcho: true);
      expect(reopened.unavailable(RouteKind.microphone), isNull);
      await reopened.start(RouteKind.microphone);
      expect(rt.launches.last, (
        RouteKind.microphone,
        'device1',
        'unplugged-device',
        false,
      ));
      await reopened.shutdown();
    },
  );

  test('AI noise suppression is independent of echo cancellation and only reaches the receiver', () {
    for (final reference in [null, 'default']) {
      for (final denoise in [false, true]) {
        for (final route in RouteKind.values) {
          final args = WindowsRuntime.engineArguments(
            route,
            FakeRuntime.addr,
            65530,
            'default',
            echoReference: reference,
            aiDenoise: denoise,
          );
          expect(
            args.contains('--ai-denoise'),
            route == RouteKind.microphone && denoise,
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
    rt.external = true;
    await desk.refresh();
    desk.configure(denoise: true);
    expect(desk.aiDenoise, isFalse);
    rt.external = false;
    await desk.refresh();
    desk.configure(denoise: true);
    await desk.start(RouteKind.microphone);
    expect(rt.launches.last, (RouteKind.microphone, 'default', null, true));
    desk.configure(denoise: false);
    expect(desk.aiDenoise, isTrue);
    await desk.start(RouteKind.computer);
    expect(rt.launches.last, (RouteKind.computer, 'default', null, false));
    await desk.shutdown();
    final reopened = DeskController(rt);
    await reopened.initialize();
    expect(reopened.aiDenoise, isTrue);
    expect(reopened.echoCancellation, isFalse);
    reopened.configure(denoise: false);
    await reopened.shutdown();
    expect(rt.saved['aiDenoise'], isFalse);
  });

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
    'the receiver page selects a reference device and shows a bypass event',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 960);
      addTearDown(tester.view.reset);
      final rt = FakeRuntime();
      final desk = DeskController(rt);
      await tester.pumpWidget(LyAudioApp(controller: desk));
      await tester.pumpAndSettle();
      Finder toggle(String label) => find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == label,
        ),
        matching: find.byType(Switch),
      );
      final echo = toggle('消除电脑音响回声'), denoise = toggle('AI 语音降噪');
      expect(tester.widget<Switch>(echo).value, isTrue);
      expect(tester.widget<Switch>(denoise).value, isFalse);
      await tester.ensureVisible(denoise);
      await tester.tap(denoise);
      await tester.pumpAndSettle();
      expect(desk.aiDenoise, isTrue);
      expect(desk.echoCancellation, isTrue);
      await tester.ensureVisible(find.text('跟随系统默认播放设备'));
      await tester.tap(find.text('跟随系统默认播放设备'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Local playback').last);
      await tester.pumpAndSettle();
      expect(desk.endpoint, 'default');
      expect(desk.echoReference, 'device1');
      await tester.ensureVisible(find.text('开始接收'));
      await tester.tap(find.text('开始接收'));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(echo).onChanged, isNull);
      expect(tester.widget<Switch>(denoise).onChanged, isNull);
      expect(find.text('正在消除回声'), findsNothing);
      final proc = rt.processes[RouteKind.microphone]!;
      proc.event({'event': 'ready'});
      proc.event({'event': 'aec', 'state': 'bypass', 'message': '未能打开参考设备'});
      await tester.pumpAndSettle();
      expect(find.text('回声消除已旁路'), findsOneWidget);
      expect(find.text('未能打开参考设备'), findsOneWidget);
      await tester.tap(find.text('停止接收'));
      await tester.pumpAndSettle();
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
    child.event({
      'event': 'ready',
      'address': '${FakeRuntime.addr}:65530',
    });
    for (final p in [3000, 3001]) {
      child.event({'event': 'connected', 'peer': '192.168.1.20:$p'});
    }
    child.event({
      'event': 'disconnected',
      'peer': '192.168.1.20:3001',
    });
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
  testWidgets(
    'desktop and compact layouts expose routes, selections and settings',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final model = DeskController(FakeRuntime());
      tester.view.physicalSize = const Size(1100, 720);
      await tester.pumpWidget(LyAudioApp(controller: model));
      await tester.pumpAndSettle();
      expect(find.text('开始接收'), findsOneWidget);
      expect(find.text('输入电平'), findsOneWidget);
      await tester.tap(find.text('电脑声音').first);
      await tester.pumpAndSettle();
      expect(find.text('开始发送'), findsOneWidget);
      await tester.tap(find.text('跟随系统默认设备'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Local playback').last);
      await tester.pumpAndSettle();
      expect(model.endpoint, 'device1');
      for (final width in [760.0, 480.0]) {
        tester.view.physicalSize = Size(width, 640);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.byType(NavigationDestination).at(2));
      await tester.pumpAndSettle();
      expect(find.text('网络与设备'), findsOneWidget);
      expect(find.text('深色'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
