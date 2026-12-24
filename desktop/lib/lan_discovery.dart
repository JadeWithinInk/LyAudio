import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

bool isPlaybackPort(int port) =>
    port > 0 && port <= 65535 && port != 65527 && port != 65529;

class LanDiscoveryResponder {
  LanDiscoveryResponder({this.discoveryPort = 65527});

  final int discoveryPort;
  static const _query = 'LYFIND01';
  static const _releaseTimeout = Duration(seconds: 2);

  RawDatagramSocket? _listener;
  RawDatagramSocket? _replySocket;
  InternetAddress? _address;
  int _prefixLength = 0;
  List<int> _reply = const [];
  int _generation = 0;
  Future<void> _pending = Future<void>.value();
  Future<void> _released = Future<void>.value();

  int? get boundPort => _listener?.port;

  Future<void> configure({
    required String address,
    required int prefixLength,
    required int playbackPort,
  }) async {
    final selected = InternetAddress.tryParse(address);
    if (selected == null ||
        selected.type != InternetAddressType.IPv4 ||
        selected.rawAddress.first == 0 ||
        selected.rawAddress.first >= 224) {
      throw ArgumentError.value(
        address,
        'address',
        'Expected a local IPv4 address',
      );
    }
    RangeError.checkValueInInterval(prefixLength, 1, 32, 'prefixLength');
    if (!isPlaybackPort(playbackPort)) {
      throw ArgumentError.value(playbackPort, 'playbackPort');
    }

    final generation = ++_generation;
    _prefixLength = prefixLength;
    _reply = ascii.encode('LYHERE01:$playbackPort');
    if (_address == selected && _listener != null) return;
    _closeSockets();
    final next = _pending.then((_) async {
      // close() returns before the OS frees the discovery port; binding it earlier fails.
      await _released.timeout(_releaseTimeout, onTimeout: () {});
      if (generation != _generation) return;
      RawDatagramSocket? response;
      RawDatagramSocket? listener;
      try {
        // Bound first so the reply socket's ephemeral port cannot take the discovery port.
        listener = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          discoveryPort,
          reuseAddress: false,
        );
        if (generation != _generation) return;
        response = await RawDatagramSocket.bind(
          selected,
          0,
          reuseAddress: false,
        );
        if (generation != _generation) return;
        _address = selected;
        _listener = listener;
        _replySocket = response;
        final socket = listener;
        final released = Completer<void>();
        _released = released.future;
        socket.listen(
          (event) {
            if (event == RawSocketEvent.read && identical(socket, _listener)) {
              _readQueries(socket, selected, response!);
            }
          },
          onError: (Object error) {
            if (identical(socket, _listener)) _closeSockets();
          },
          onDone: () {
            released.complete();
            if (identical(socket, _listener)) _closeSockets();
          },
        );
      } finally {
        if (!identical(_replySocket, response)) response?.close();
        if (listener != null && !identical(_listener, listener)) {
          final discarded = Completer<void>();
          listener.listen(
            null,
            onError: (Object _) {},
            onDone: discarded.complete,
          );
          listener.close();
          await discarded.future.timeout(_releaseTimeout, onTimeout: () {});
        }
      }
    });
    _pending = next.catchError((Object _) {});
    await next;
  }

  void stop() {
    ++_generation;
    _closeSockets();
  }

  void _closeSockets() {
    final listener = _listener;
    _listener = null;
    _address = null;
    listener?.close();
    _replySocket?.close();
    _replySocket = null;
  }

  void _readQueries(
    RawDatagramSocket socket,
    InternetAddress selected,
    RawDatagramSocket response,
  ) {
    Datagram? request;
    while ((request = socket.receive()) != null) {
      final packet = request!;
      if (packet.data.length != _query.length ||
          String.fromCharCodes(packet.data) != _query ||
          !_sameSubnet(selected.rawAddress, packet.address.rawAddress)) {
        continue;
      }
      try {
        response.send(_reply, packet.address, packet.port);
      } on SocketException {
        // The interface or the requesting phone can disappear between receive and reply.
      }
    }
  }

  bool _sameSubnet(Uint8List selected, Uint8List source) {
    if (source.length != 4 || source.first == 0 || source.first >= 224) {
      return false;
    }
    final difference =
        ByteData.sublistView(selected).getUint32(0) ^
        ByteData.sublistView(source).getUint32(0);
    return difference >> (32 - _prefixLength) == 0;
  }
}
