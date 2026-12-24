import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyaudio/mobile/app.dart';
import 'package:lyaudio/mobile/controller.dart';

class TestMobileHost implements MobileHost {
  final emitter = StreamController<dynamic>.broadcast(sync: true);
  final calls = <String>[];
  final preferences = <String, dynamic>{};
  final discovery = <Map<String, dynamic>>[];
  bool denyMic = false;
  Map<String, dynamic> state = {
    'event': 'state',
    'route': 'microphone',
    'state': 'idle',
    'host': '',
    'port': 65529,
    'message': '',
  };
  Map<String, dynamic>? lastStart;
  Completer<dynamic>? delayed;
  Completer<dynamic>? delayedScan;
  @override
  Stream<dynamic> get events => emitter.stream;
  @override
  Future<dynamic> invoke(String method, [Map<String, dynamic>? values]) async {
    calls.add(method);
    switch (method) {
      case 'snapshot':
        return delayed?.future ?? state;
      case 'loadPreferences':
        return Map.of(preferences);
      case 'savePreferences':
        preferences.addAll(values!);
        return null;
      case 'discover':
        return delayedScan?.future ?? discovery;
      case 'start':
        if (denyMic && values!['route'] == 'microphone') {
          throw PlatformException(code: 'permission_denied');
        }
        lastStart = values;
        state = {...state, ...values!, 'state': 'connecting'};
        emitter.add(state);
        return null;
      case 'stop':
        state = {...state, 'state': 'idle'};
        emitter.add(state);
        return null;
      case 'openAppSettings':
        return null;
      default:
        throw UnsupportedError(method);
    }
  }

  void update(String phase) {
    state = {...state, 'state': phase};
    emitter.add(state);
  }
}

void main() {
  test('accepted starts use the correct direction and port; actual events drive level and connection', () async {
    final h = TestMobileHost()
      ..preferences.addAll({'host': '192.168.1.10', 'port': 64444});
    final d = PhoneDesk(h);
    await d.initialize();
    await d.start(PhoneRoute.microphone);
    expect(h.lastStart, {
      'route': 'microphone',
      'host': '192.168.1.10',
      'port': 65529,
    });
    expect(d.phase, PhonePhase.connecting);
    expect(d.peak.value, isNull);
    h.update('active');
    h.emitter.add({'event': 'level', 'route': 'microphone', 'peak': 0.25});
    expect(d.peak.value, 0.25);
    await d.start(PhoneRoute.computer);
    expect(h.lastStart!['port'], 64444);
    expect(d.peak.value, isNull);
    h.update('active');
    h.emitter.add({'event': 'level', 'route': 'microphone', 'peak': 1});
    expect(d.peak.value, isNull);
    h.emitter.add({'event': 'level', 'route': 'computer', 'peak': 0.125});
    expect(d.peak.value, 0.125);
    await d.stop();
    expect(d.phase, PhonePhase.idle);
    expect(d.peak.value, isNull);
    d.dispose();
    await h.emitter.close();
  });

  test('new state events win over old foreground snapshots', () async {
    final h = TestMobileHost();
    final d = PhoneDesk(h);
    await d.initialize();
    final old = Map.of(h.state);
    h.delayed = Completer<dynamic>();
    final sync = d.sync();
    h.update('active');
    h.delayed!.complete(old);
    await sync;
    expect(d.phase, PhonePhase.active);
    expect(d.ready, isTrue);
    d.dispose();
    await h.emitter.close();
  });

  test(
    'permission recovery opens only on request and allows another start',
    () async {
      final h = TestMobileHost()..denyMic = true;
      final d = PhoneDesk(h);
      await d.initialize();
      await d.target('host.lan', 65530);
      await d.start(PhoneRoute.microphone);
      expect(d.permissionDenied, isTrue);
      expect(h.calls, isNot(contains('openAppSettings')));
      await d.openPermissions();
      expect(h.calls.last, 'openAppSettings');
      h.denyMic = false;
      await d.start(PhoneRoute.microphone);
      expect(d.permissionDenied, isFalse);
      expect(d.phase, PhonePhase.connecting);
      d.dispose();
      await h.emitter.close();
    },
  );

  test(
    'discovery de-duplicates valid addresses and preferences survive reload',
    () async {
      final h = TestMobileHost()
        ..discovery.addAll([
          {'host': '192.168.1.9', 'port': 65530},
          {'host': '192.168.1.9', 'port': 65530},
          {'host': '999.1.1.1', 'port': 65530},
          {'host': 'http://invalid/', 'port': 65530},
          {'host': '192.168.1.4', 'port': 65529},
        ]);
      final d = PhoneDesk(h);
      await d.initialize();
      final computers = await d.discover();
      expect(computers.length, 1);
      await d.target(computers.first.host, 65100);
      await d.theme(true);
      expect(PhoneDesk.validHost('foo_bar'), isFalse);
      expect(PhoneDesk.validHost('0.0.0.0'), isFalse);
      d.dispose();
      h.discovery.clear();
      final restored = PhoneDesk(h);
      await restored.initialize();
      expect(restored.address, '192.168.1.9');
      expect(restored.port, 65100);
      expect(restored.light, isTrue);
      restored.dispose();
      await h.emitter.close();
    },
  );

  testWidgets(
    'phone controls stay above navigation while starting, switching and stopping',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 800);
      addTearDown(tester.view.reset);
      final h = TestMobileHost()
        ..discovery.add({'host': '192.168.1.9', 'port': 64500});
      final d = PhoneDesk(h);
      await tester.pumpWidget(PhoneApp(desk: d));
      await tester.pumpAndSettle();

      Rect primaryAction(String label) {
        final action = find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate((widget) => widget is FilledButton),
        );
        expect(action, findsOneWidget);
        expect(
          find.ancestor(of: action, matching: find.byType(ListView)),
          findsNothing,
        );
        final bounds = tester.getRect(action);
        final navigation = tester.getRect(find.byType(NavigationBar));
        expect(bounds.height, greaterThanOrEqualTo(56));
        expect(bounds.width, greaterThanOrEqualTo(navigation.width - 40));
        expect(navigation.top - bounds.bottom, inInclusiveRange(0, 24));
        return bounds;
      }

      expect(find.text('192.168.1.9'), findsOneWidget);
      expect(find.text('输入电平'), findsNothing);
      expect(h.lastStart, isNull);
      final start = primaryAction('开始发送');
      await tester.tap(find.text('开始发送'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(h.lastStart!['port'], 65529);
      expect(find.text('连接中'), findsOneWidget);
      h.update('active');
      h.emitter.add({'event': 'level', 'route': 'microphone', 'peak': 0.25});
      await tester.pumpAndSettle();
      expect(primaryAction('停止发送'), start);
      expect(find.text('输入电平'), findsOneWidget);
      expect(find.text('-12.0 dBFS'), findsOneWidget);
      await tester.tap(find.byType(NavigationDestination).at(1));
      await tester.pumpAndSettle();
      expect(find.text('播放电平'), findsNothing);
      expect(primaryAction('切换为收听电脑'), start);
      await tester.tap(find.text('切换为收听电脑'));
      await tester.pumpAndSettle();
      expect(h.lastStart, {
        'route': 'computer',
        'host': '192.168.1.9',
        'port': 64500,
      });
      h.update('active');
      h.emitter.add({'event': 'level', 'route': 'computer', 'peak': 0.125});
      await tester.pumpAndSettle();
      expect(primaryAction('停止收听'), start);
      expect(find.text('播放电平'), findsOneWidget);
      expect(find.text('-18.1 dBFS'), findsOneWidget);
      await tester.tap(find.text('停止收听'));
      await tester.pumpAndSettle();
      expect(h.calls, contains('stop'));
      expect(primaryAction('开始收听'), start);
      expect(find.text('播放电平'), findsNothing);
      await tester.tap(find.byType(NavigationDestination).at(2));
      await tester.pumpAndSettle();
      expect(find.text('局域网连接'), findsOneWidget);
      expect(find.text('64500'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await h.emitter.close();
    },
  );

  test('multiple computers use the previous host and advertised port, other networks require a choice', () async {
    final h = TestMobileHost()
      ..preferences.addAll({'host': '192.168.0.10', 'port': 64001});
    h.discovery.addAll([
      {'host': '192.168.0.10', 'port': 64002},
      {'host': '192.168.0.20', 'port': 65530},
    ]);
    final d = PhoneDesk(h);
    await d.initialize();
    expect(d.address, '192.168.0.10');
    expect(d.port, 64002);
    h.discovery.first = {'host': '10.0.0.1', 'port': 65530};
    await d.refresh();
    expect(d.address, isEmpty);
    expect(d.candidates.length, 2);
    expect(await d.start(PhoneRoute.microphone), false);
    expect(h.lastStart, isNull);
    await d.target('192.168.0.20', 65530);
    await d.refresh();
    expect(d.address, '192.168.0.20');
    h.discovery.removeLast();
    await d.refresh();
    expect(d.address, '10.0.0.1');
    expect(h.preferences['host'], '10.0.0.1');
    expect(h.lastStart, isNull);
    d.dispose();
    await h.emitter.close();
  });

  test('start discovers a newly available PC and a late scan cannot overwrite a manual choice', () async {
    final h = TestMobileHost();
    final d = PhoneDesk(h);
    await d.initialize();
    final scanCount = h.calls.where((m) => m == 'discover').length;
    h.delayedScan = Completer<dynamic>();
    final a = d.discover();
    final b = d.discover();
    final r = d.refresh();
    await Future<void>.delayed(Duration.zero);
    expect(h.calls.where((m) => m == 'discover').length, scanCount + 1);
    await d.target('manual.local', 64444);
    h.delayedScan!.complete([
      {'host': '192.168.10.10', 'port': 65530},
    ]);
    await Future.wait([a, b, r]);
    expect(d.address, 'manual.local');
    expect(d.port, 64444);
    expect(h.lastStart, isNull);
    d.dispose();
    await h.emitter.close();

    final h2 = TestMobileHost();
    final d2 = PhoneDesk(h2);
    await d2.initialize();
    expect(await d2.start(PhoneRoute.microphone), false);
    expect(h2.lastStart, isNull);
    h2.discovery.add({'host': '192.168.10.10', 'port': 65530});
    expect(await d2.start(PhoneRoute.microphone), true);
    expect(h2.lastStart?['host'], '192.168.10.10');
    final before = h2.calls.where((m) => m == 'discover').length;
    await d2.refresh();
    expect(h2.calls.where((m) => m == 'discover').length, before);
    expect(PhoneDesk.validPort(65527), false);
    expect(PhoneDesk.validPort(65528), true);
    expect(PhoneDesk.validPort(65529), false);
    d2.dispose();
    await h2.emitter.close();
  });

  test('stale discovery cannot change a target after a native session becomes active', () async {
    final h = TestMobileHost()
      ..preferences.addAll({'host': '192.168.0.5', 'port': 65530});
    final d = PhoneDesk(h);
    await d.initialize();
    h.delayedScan = Completer<dynamic>();
    final scanning = d.discover();
    h.state['host'] = '192.168.0.5';
    h.update('active');
    h.delayedScan!.complete([
      {'host': '10.0.0.9', 'port': 64001},
    ]);
    await scanning;
    expect(d.address, '192.168.0.5');
    expect(d.phase, PhonePhase.active);
    d.dispose();
    await h.emitter.close();
  });

  testWidgets(
    'returning to the foreground discovers a changed IP without starting audio',
    (tester) async {
      final h = TestMobileHost()
        ..discovery.add({'host': '192.168.1.8', 'port': 65530});
      final d = PhoneDesk(h);
      await tester.pumpWidget(PhoneApp(desk: d));
      await tester.pumpAndSettle();
      expect(d.address, '192.168.1.8');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      h.discovery.first = {'host': '192.168.1.12', 'port': 64500};
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(d.address, '192.168.1.12');
      expect(d.port, 64500);
      expect(h.lastStart, isNull);
      await tester.pumpWidget(const SizedBox());
      await h.emitter.close();
    },
  );

  testWidgets(
    'picker starts with discovered PCs and only opens address input on request',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 800);
      addTearDown(tester.view.reset);
      final h = TestMobileHost()
        ..discovery.addAll([
          {'host': '192.168.0.4', 'port': 65530},
          {'host': '192.168.0.5', 'port': 64001},
        ]);
      final d = PhoneDesk(h);
      await tester.pumpWidget(PhoneApp(desk: d));
      await tester.pumpAndSettle();
      expect(d.address, isEmpty);
      expect(h.lastStart, isNull);
      await tester.tap(find.text('选择电脑'));
      await tester.pumpAndSettle();
      expect(find.byType(TextFormField), findsNothing);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('192.168.0.5'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('手动填写'));
      await tester.pumpAndSettle();
      expect(find.byType(TextFormField), findsNWidgets(2));
      await tester.enterText(find.byType(TextFormField).first, 'my-pc.local');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(d.address, 'my-pc.local');
      await tester.tap(find.text('my-pc.local'));
      await tester.pumpAndSettle();
      final discovered = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('192.168.0.5'),
      );
      await tester.tap(discovered);
      await tester.pumpAndSettle();
      expect(d.address, '192.168.0.5');
      expect(d.port, 64001);
      expect(h.lastStart, isNull);
      await tester.pumpWidget(const SizedBox());
      await h.emitter.close();
    },
  );

  testWidgets('failures show the explanation and keep raw errors in details', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    final h = TestMobileHost()
      ..preferences.addAll({'host': '192.168.1.9', 'port': 65530});
    final d = PhoneDesk(h);
    await tester.pumpWidget(PhoneApp(desk: d));
    await tester.pumpAndSettle();
    h.state = {
      ...h.state,
      'message': '电脑没有开启麦克风接收。',
      'detail': '连接电脑（192.168.1.9:65529）：ECONNREFUSED',
    };
    h.update('error');
    await tester.pumpAndSettle();
    expect(find.text('电脑没有开启麦克风接收。'), findsOneWidget);
    expect(find.text('确认电脑已开启麦克风接收。'), findsNothing);
    expect(find.textContaining('ECONNREFUSED'), findsNothing);
    await tester.tap(find.text('技术详情'));
    await tester.pumpAndSettle();
    expect(find.textContaining('ECONNREFUSED'), findsOneWidget);

    h.state = {...h.state, 'message': '手机音频输出初始化失败', 'detail': ''};
    h.update('error');
    await tester.pumpAndSettle();
    expect(find.text('技术详情'), findsNothing);
    expect(find.text('确认电脑已开启麦克风接收。'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await h.emitter.close();
  });

  testWidgets('the PC picker is its own button for screen readers', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    final h = TestMobileHost();
    final d = PhoneDesk(h);
    await tester.pumpWidget(PhoneApp(desk: d));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('选择电脑')),
      isSemantics(
        label: '选择电脑\n未连接',
        isButton: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    await d.target('192.168.1.9', 65530);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('192.168.1.9')),
      isSemantics(label: '电脑\n192.168.1.9\n未连接', isButton: true),
    );
    await d.start(PhoneRoute.microphone);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('192.168.1.9')),
      isSemantics(isEnabled: false, hasTapAction: false),
    );
    await d.stop();
    await tester.tap(find.byType(NavigationDestination).at(2));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('电脑地址')),
      isSemantics(
        label: '电脑地址\n192.168.1.9',
        isButton: true,
        hasTapAction: true,
      ),
    );
    await tester.pumpWidget(const SizedBox());
    await h.emitter.close();
    semantics.dispose();
  });
}
