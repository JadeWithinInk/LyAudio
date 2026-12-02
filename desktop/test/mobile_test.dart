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
        return discovery;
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
      final restored = PhoneDesk(h);
      await restored.initialize();
      expect(restored.address, '192.168.1.9');
      expect(restored.port, 65100);
      expect(restored.light, isTrue);
      restored.dispose();
      await h.emitter.close();
    },
  );

  testWidgets('phone discovery, start and switch work on a compact screen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    final h = TestMobileHost()
      ..discovery.add({'host': '192.168.1.9', 'port': 64500});
    final d = PhoneDesk(h);
    await tester.pumpWidget(PhoneApp(desk: d));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始发送'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('搜索局域网'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('192.168.1.9'));
    await tester.pumpAndSettle();
    expect(h.lastStart!['port'], 65529);
    expect(find.text('连接中'), findsOneWidget);
    h.update('active');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(NavigationDestination).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('切换为收听电脑'));
    await tester.pumpAndSettle();
    expect(h.lastStart, {
      'route': 'computer',
      'host': '192.168.1.9',
      'port': 64500,
    });
    await tester.tap(find.byType(NavigationDestination).at(2));
    await tester.pumpAndSettle();
    expect(find.text('局域网连接'), findsOneWidget);
    expect(find.text('64500'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await h.emitter.close();
  });
}
