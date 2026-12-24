import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lyaudio/mobile/app.dart';
import 'package:lyaudio/mobile/controller.dart';
import 'package:lyaudio/mobile/dock.dart';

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

Finder tabButton(String name) => find.descendant(
  of: find.byWidgetPredicate((w) => w is PhoneDock || w is NavigationRail),
  matching: find.byWidgetPredicate(
    (w) => w is IconButton && w.tooltip == name || w is Text && w.data == name,
  ),
);

Future<void> openTab(WidgetTester tester, String name) async {
  await tester.tap(tabButton(name));
  await tester.pumpAndSettle();
}

Future<(TestMobileHost, PhoneDesk)> pumpPhone(
  WidgetTester tester, {
  String? host,
  List<Map<String, dynamic>> discovery = const [],
  Size size = const Size(390, 800),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final h = TestMobileHost()..discovery.addAll(discovery);
  if (host != null) h.preferences.addAll({'host': host, 'port': 65530});
  final d = PhoneDesk(h);
  await tester.pumpWidget(PhoneApp(desk: d));
  await tester.pumpAndSettle();
  return (h, d);
}

Future<void> closePhone(WidgetTester tester, TestMobileHost h) async {
  await tester.pumpWidget(const SizedBox());
  await h.emitter.close();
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
      await d.theme(ThemeMode.light);
      expect(PhoneDesk.validHost('foo_bar'), isFalse);
      expect(PhoneDesk.validHost('0.0.0.0'), isFalse);
      d.dispose();
      h.discovery.clear();
      final restored = PhoneDesk(h);
      await restored.initialize();
      expect(restored.address, '192.168.1.9');
      expect(restored.port, 65100);
      expect(restored.themeMode, ThemeMode.light);
      restored.dispose();
      await h.emitter.close();
    },
  );

  testWidgets(
    'the dock keeps the main action in place while starting, switching and stopping',
    (tester) async {
      final (h, d) = await pumpPhone(
        tester,
        discovery: [
          {'host': '192.168.1.9', 'port': 64500},
        ],
      );

      Rect primaryAction(String label) {
        final action = find.ancestor(
          of: find.text(label),
          matching: find.byType(FilledButton),
        );
        expect(action, findsOneWidget);
        final dock = tester.getRect(
          find
              .descendant(
                of: find.byType(PhoneDock),
                matching: find.byType(Material),
              )
              .first,
        );
        final bounds = tester.getRect(action);
        expect(bounds.height, greaterThanOrEqualTo(48));
        expect(dock.contains(bounds.topLeft), isTrue);
        expect(800 - dock.bottom, inInclusiveRange(8, 24));
        return bounds;
      }

      expect(find.text('192.168.1.9'), findsOneWidget);
      expect(find.text('可以开始'), findsOneWidget);
      expect(find.text('输入电平'), findsNothing);
      final start = primaryAction('开始发送');
      await tester.tap(find.text('开始发送'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(h.lastStart!['port'], 65529);
      expect(find.text('正在连接'), findsOneWidget);
      h.update('active');
      h.emitter.add({'event': 'level', 'route': 'microphone', 'peak': 0.25});
      await tester.pumpAndSettle();
      expect(primaryAction('停止发送'), start);
      expect(find.text('正在发送'), findsOneWidget);
      expect(find.text('-12.0 dBFS'), findsOneWidget);
      await openTab(tester, '电脑声音');
      expect(find.text('播放电平'), findsNothing);
      expect(find.text('正在发送手机麦克风'), findsOneWidget);
      expect(primaryAction('切换收听'), start);
      await tester.tap(find.text('切换收听'));
      await tester.pumpAndSettle();
      expect(h.lastStart, {
        'route': 'computer',
        'host': '192.168.1.9',
        'port': 64500,
      });
      h.update('active');
      h.emitter.add({'event': 'level', 'route': 'computer', 'peak': 0.125});
      await tester.pumpAndSettle();
      expect(find.text('-18.1 dBFS'), findsOneWidget);
      await openTab(tester, '设置');
      expect(find.text('64500'), findsOneWidget);
      expect(primaryAction('停止收听'), start);
      await tester.tap(find.text('停止收听'));
      await tester.pumpAndSettle();
      expect(h.calls, contains('stop'));
      expect(find.byType(FilledButton), findsNothing);
      await openTab(tester, '电脑声音');
      expect(primaryAction('开始收听'), start);
      expect(find.text('播放电平'), findsNothing);
      expect(d.phase, PhonePhase.idle);
      expect(tester.takeException(), isNull);
      await closePhone(tester, h);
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
    final (h, _) = await pumpPhone(tester, host: '192.168.1.9');
    h.state = {
      ...h.state,
      'message': '电脑没有开启麦克风接收。请在电脑上点「开始接收」。',
      'detail': '连接电脑（192.168.1.9:65529）：ECONNREFUSED',
    };
    h.update('error');
    await tester.pumpAndSettle();
    expect(find.text('电脑没有开启麦克风接收'), findsOneWidget);
    expect(find.text('请在电脑上点「开始接收」'), findsOneWidget);
    expect(find.textContaining('ECONNREFUSED'), findsNothing);
    await tester.tap(find.text('技术详情'));
    await tester.pumpAndSettle();
    expect(find.textContaining('ECONNREFUSED'), findsOneWidget);

    h.state = {...h.state, 'message': '手机音频输出初始化失败', 'detail': ''};
    h.update('error');
    await tester.pumpAndSettle();
    expect(find.text('技术详情'), findsNothing);
    expect(find.text('确认电脑已开启麦克风接收'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closePhone(tester, h);
  });

  testWidgets('reconnecting shows the attempt, the reason and the wait', (
    tester,
  ) async {
    final (h, _) = await pumpPhone(tester, host: '192.168.1.9');
    h.state = {
      ...h.state,
      'message': '与电脑的连接已断开。请确认电脑上的 LyAudio 仍在运行。',
      'progress': '2/3',
      'delay': 2,
    };
    h.update('connecting');
    await tester.pumpAndSettle();
    expect(find.text('正在重连（2/3）'), findsOneWidget);
    expect(find.text('与电脑的连接已断开，2 秒后重试'), findsOneWidget);
    h.state = {...h.state, 'message': '', 'delay': 0};
    h.update('connecting');
    await tester.pumpAndSettle();
    expect(find.text('正在重连（2/3）'), findsOneWidget);
    expect(find.text('等待电脑响应'), findsOneWidget);
    await closePhone(tester, h);
  });

  testWidgets(
    'a silent computer is explained without reacting to short pauses',
    (tester) async {
      final (h, d) = await pumpPhone(tester, host: '192.168.1.9');
      await openTab(tester, '电脑声音');
      Future<void> level(double peak) async {
        h.emitter.add({'event': 'level', 'route': 'computer', 'peak': peak});
        await tester.pump(const Duration(milliseconds: 100));
      }

      h.state = {...h.state, 'route': 'computer'};
      h.update('active');
      await level(0);
      expect(find.text('电脑当前没有播放声音'), findsOneWidget);
      expect(find.text('静音'), findsOneWidget);
      await level(.5);
      expect(find.text('正在收听'), findsOneWidget);
      await level(0);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('正在收听'), findsOneWidget);
      await level(.5);
      await level(0);
      await tester.pump(const Duration(milliseconds: 1500));
      expect(find.text('正在收听'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('电脑当前没有播放声音'), findsOneWidget);
      h.update('idle');
      await tester.pumpAndSettle();
      expect(d.silent.value, isFalse);
      await closePhone(tester, h);
    },
  );

  testWidgets('refreshing reports what was found and offers manual entry', (
    tester,
  ) async {
    final (h, d) = await pumpPhone(tester);
    expect(find.byType(SnackBar), findsNothing);
    await tester.tap(find.byTooltip('重新搜索电脑'));
    await tester.pumpAndSettle();
    expect(find.text('没有找到电脑'), findsOneWidget);
    expect(
      tester.getRect(find.byType(SnackBar)).bottom,
      lessThanOrEqualTo(tester.getRect(find.byType(PhoneDock)).top),
    );
    await tester.tap(find.text('手动填写'));
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsNWidgets(2));
    await tester.tap(find.text('返回列表'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    h.discovery.add({'host': '192.168.1.9', 'port': 65530});
    await tester.tap(find.byTooltip('重新搜索电脑'));
    await tester.pumpAndSettle();
    expect(find.text('已找到 192.168.1.9'), findsOneWidget);
    expect(d.address, '192.168.1.9');
    await closePhone(tester, h);
  });

  testWidgets('settings edit the port and follow the system theme', (
    tester,
  ) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final (h, d) = await pumpPhone(tester, host: '192.168.1.9');
    Brightness brightness() =>
        Theme.of(tester.element(find.byType(PhoneDock))).brightness;
    expect(brightness(), Brightness.light);
    await openTab(tester, '设置');
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.dark);
    expect(h.preferences['theme'], 'dark');
    await tester.tap(find.text('电脑声音端口'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '65529');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '64000');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(d.port, 64000);
    expect(h.preferences, containsPair('port', 64000));
    expect(h.preferences, containsPair('host', '192.168.1.9'));
    await closePhone(tester, h);
  });

  for (final (size, scale) in [
    (const Size(320, 568), 1.0),
    (const Size(360, 640), 1.5),
    (const Size(320, 568), 2.0),
    (const Size(800, 360), 1.0),
  ]) {
    testWidgets(
      'every state fits ${size.width}x${size.height} at ${scale}x text',
      (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final (h, _) = await pumpPhone(tester, host: '192.168.1.9', size: size);
        h.state = {
          ...h.state,
          'route': 'computer',
          'message': '电脑没有开启声音发送。请在电脑端「电脑声音」中点「开始发送」。',
          'detail': 'ECONNREFUSED',
        };
        for (final phase in ['error', 'connecting', 'active']) {
          h.update(phase);
          for (final name in ['手机麦克风', '电脑声音', '设置']) {
            await openTab(tester, name);
            expect(tester.takeException(), isNull, reason: '$phase $name');
          }
        }
        await closePhone(tester, h);
      },
    );
  }

  testWidgets('screen readers get separate, named controls', (tester) async {
    final semantics = tester.ensureSemantics();
    final (h, d) = await pumpPhone(tester);
    expect(
      tester.getSemantics(find.text('选择电脑')),
      isSemantics(
        label: '选择电脑',
        isButton: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    expect(
      tester.getSemantics(find.text('还没有选择电脑')),
      isSemantics(label: '还没有选择电脑\n电脑和手机需要在同一局域网', isLiveRegion: true),
    );
    expect(find.bySemanticsLabel('从手机麦克风到电脑'), findsOneWidget);
    for (final (name, selected) in [('手机麦克风', true), ('设置', false)]) {
      expect(
        tester.getSemantics(tabButton(name)),
        isSemantics(
          tooltip: name,
          isButton: true,
          isSelected: selected,
          hasTapAction: true,
        ),
      );
    }
    await d.target('192.168.1.9', 65530);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('192.168.1.9')),
      isSemantics(label: '电脑\n192.168.1.9', isButton: true),
    );
    await d.start(PhoneRoute.microphone);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('192.168.1.9')),
      isSemantics(isEnabled: false, hasTapAction: false),
    );
    await d.stop();
    await openTab(tester, '设置');
    expect(
      tester.getSemantics(find.text('电脑声音端口')),
      isSemantics(label: '电脑声音端口\n65530', isButton: true, hasTapAction: true),
    );
    await closePhone(tester, h);
    semantics.dispose();
  });
}
