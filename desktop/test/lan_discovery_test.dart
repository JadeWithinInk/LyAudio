import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lyaudio/lan_discovery.dart';

Future<Datagram?> query(
  int port, {
  String from = '127.0.0.1',
  String to = '127.0.0.1',
  String payload = 'LYFIND01',
  Duration timeout = const Duration(seconds: 2),
}) async {
  final socket = await RawDatagramSocket.bind(from, 0);
  try {
    final result = Completer<Datagram>();
    socket.listen((event) {
      if (event == RawSocketEvent.read && !result.isCompleted) {
        final packet = socket.receive();
        if (packet != null) result.complete(packet);
      }
    });
    socket.broadcastEnabled = true;
    socket.send(ascii.encode(payload), InternetAddress(to), port);
    return await result.future.timeout(timeout);
  } on TimeoutException {
    return null;
  } finally {
    socket.close();
  }
}

void main() {
  const silence = Duration(milliseconds: 200);
  test(
    'directed broadcast receives selected source and live playback port',
    () async {
      final responder = LanDiscoveryResponder(discoveryPort: 0);
      addTearDown(responder.stop);
      await responder.configure(
        address: '127.0.0.1',
        prefixLength: 8,
        playbackPort: 65530,
      );
      final port = responder.boundPort!;
      final initial = await query(port, to: '127.255.255.255');
      expect(initial, isNotNull);
      expect(initial!.address.address, '127.0.0.1');
      expect(initial.port, isNot(port));
      expect(ascii.decode(initial.data), 'LYHERE01:65530');

      await responder.configure(
        address: '127.0.0.1',
        prefixLength: 8,
        playbackPort: 65528,
      );
      expect(responder.boundPort, port);
      final changed = await query(port);
      expect(ascii.decode(changed!.data), 'LYHERE01:65528');
    },
  );

  test(
    'ignores unsupported packets and sources outside the selected prefix',
    () async {
      final responder = LanDiscoveryResponder(discoveryPort: 0);
      addTearDown(responder.stop);
      await responder.configure(
        address: '127.0.0.1',
        prefixLength: 32,
        playbackPort: 65530,
      );
      final port = responder.boundPort!;
      expect((await query(port))!.address.address, '127.0.0.1');
      expect(await query(port, payload: 'LYFIND00', timeout: silence), isNull);
      expect(await query(port, payload: 'LYFIND01x', timeout: silence), isNull);
      expect(await query(port, from: '127.0.0.2', timeout: silence), isNull);
    },
  );

  test('serializes address switches, cancels pending binds and releases the listener', () async {
    final reserve = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      0,
      reuseAddress: false,
    );
    final port = reserve.port;
    final reserveClosed = reserve.listen(null).asFuture<void>();
    final responder = LanDiscoveryResponder(discoveryPort: port);
    addTearDown(responder.stop);
    await expectLater(
      responder.configure(
        address: '127.0.0.1',
        prefixLength: 8,
        playbackPort: 5001,
      ),
      throwsA(isA<SocketException>()),
    );
    reserve.close();
    await reserveClosed;

    await Future.wait([
      responder.configure(
        address: '127.0.0.1',
        prefixLength: 8,
        playbackPort: 5001,
      ),
      responder.configure(
        address: '127.0.0.2',
        prefixLength: 8,
        playbackPort: 5002,
      ),
    ]);
    final selected = await query(port);
    expect(selected!.address.address, '127.0.0.2');
    expect(ascii.decode(selected.data), 'LYHERE01:5002');

    final pending = responder.configure(
      address: '127.0.0.1',
      prefixLength: 8,
      playbackPort: 5003,
    );
    responder.stop();
    await pending;
    expect(responder.boundPort, isNull);
    final released = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      port,
      reuseAddress: false,
    );
    released.close();
  });

  test('address switches wait for the previous listener to free the discovery port', () async {
    final probe = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      0,
      reuseAddress: false,
    );
    final port = probe.port;
    final probeClosed = probe.listen(null).asFuture<void>();
    probe.close();
    await probeClosed;
    final responder = LanDiscoveryResponder(discoveryPort: port);
    addTearDown(responder.stop);
    for (var i = 0; i < 3000; i++) {
      await responder.configure(
        address: i.isEven ? '127.0.0.1' : '127.0.0.2',
        prefixLength: 8,
        playbackPort: 5001,
      );
      expect(responder.boundPort, port);
    }
    responder.stop();
    await responder.configure(
      address: '127.0.0.1',
      prefixLength: 8,
      playbackPort: 5001,
    );
    expect((await query(port))!.address.address, '127.0.0.1');
  });
}
