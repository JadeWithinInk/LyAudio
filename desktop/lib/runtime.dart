import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'lan_discovery.dart';

const usbipInstaller = 'USBip-0.9.8.1-x64.exe';
const usbipReleasePage =
    'https://github.com/vadimgrn/usbip-win2/releases/tag/v.0.9.8.1';

enum RouteKind { microphone, computer }

enum AecBackend { sonora, speex }

enum DenoiseStrength {
  standard('--ai-denoise'),
  strong('--strong-denoise');

  const DenoiseStrength(this.flag);
  final String flag;
}

class Adapter {
  const Adapter(this.address, this.name, {this.prefixLength});
  final int? prefixLength;
  final String address;
  final String name;

  bool get isLoopback => InternetAddress(address).isLoopback;
}

class Endpoint {
  const Endpoint(this.id, this.name, {this.system = false});
  final String id;
  final String name;
  final bool system;
}

class HostInfo {
  const HostInfo({
    required this.name,
    required this.adapters,
    required this.mic,
    required this.server,
    required this.usbClient,
    required this.driver,
    required this.otherMic,
    this.endpoints = const [],
    this.endpointError = '',
  });
  final String name;
  final List<Adapter> adapters;
  final List<Endpoint> endpoints;
  final bool mic, server, usbClient, driver, otherMic;
  final String endpointError;
}

abstract interface class AudioProcess {
  Stream<String> get output;
  Stream<String> get errors;
  Future<int> get exitCode;
  Future<void> stop();
}

abstract interface class DesktopRuntime {
  Future<HostInfo> inspect();
  Stream<void> get networkChanges;
  Future<void> advertise(Adapter? adapter, int port);
  void stopDiscovery();
  Future<bool> foreignMic();
  Future<void> openUrl(String url);
  Future<AudioProcess> start(
    RouteKind route,
    String address,
    int port,
    String endpoint, {
    String? echoReference,
    AecBackend aecBackend = AecBackend.sonora,
    DenoiseStrength? denoise,
  });
  Future<Map<String, dynamic>> load();
  Future<void> save(Map<String, dynamic> preferences);
}

class _Child implements AudioProcess {
  _Child(this.child);
  final Process child;
  @override
  Stream<String> get output => child.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());
  @override
  Stream<String> get errors => child.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());
  @override
  Future<int> get exitCode => child.exitCode;
  @override
  Future<void> stop() async {
    try {
      await child.stdin.close();
    } on IOException {
      // A child that has already exited also closes its pipe.
    }
    try {
      await child.exitCode.timeout(const Duration(seconds: 8));
    } on TimeoutException {
      // Killing an attached USB/IP client can leave Windows holding its port.
      throw StateError('引擎尚未退出，请稍后重试停止。');
    }
  }
}

class WindowsRuntime implements DesktopRuntime {
  static const engineNames = {
    RouteKind.microphone: 'LyAudioMic.exe',
    RouteKind.computer: 'LyAudioSender.exe',
  };
  WindowsRuntime({Directory? bin})
    : bin = bin ?? File(Platform.resolvedExecutable).parent;
  final Directory bin;
  String binFile(String name) => '${bin.path}${Platform.pathSeparator}$name';
  String? get winDir => Platform.environment['SystemRoot'];
  String systemExe(String name) =>
      winDir == null ? name : '$winDir\\System32\\$name';
  File get prefFile => File(
    '${Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path}\\LyAudio\\desktop-settings.json',
  );

  @override
  Future<Map<String, dynamic>> load() async {
    final file = prefFile;
    if (!await file.exists()) return {};
    final parsed = jsonDecode(await file.readAsString());
    if (parsed is! Map<String, dynamic>) {
      throw const FormatException('设置文件格式有误');
    }
    return parsed;
  }

  @override
  Future<void> save(Map<String, dynamic> preferences) async {
    final file = prefFile;
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.$pid.tmp');
    await tmp.writeAsString(jsonEncode(preferences), flush: true);
    await tmp.rename(file.path);
  }

  @override
  Future<void> openUrl(String url) async {
    final result = await Process.run(systemExe('rundll32.exe'), [
      'url.dll,FileProtocolHandler',
      url,
    ]);
    if (result.exitCode != 0) throw StateError('无法打开浏览器');
  }

  @override
  Future<bool> foreignMic() async {
    final name = engineNames[RouteKind.microphone]!;
    final tasks = await Process.run(systemExe('tasklist.exe'), [
      '/FI',
      'IMAGENAME eq $name',
      '/FO',
      'CSV',
      '/NH',
    ]);
    if (tasks.exitCode != 0) throw StateError('无法检查正在运行的麦克风接收器。');
    if (!tasks.stdout.toString().toLowerCase().contains(
      '"${name.toLowerCase()}"',
    )) {
      return false;
    }
    final result = await Process.run(
      systemExe(r'WindowsPowerShell\v1.0\powershell.exe'),
      [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        "\$ErrorActionPreference = 'Stop'; "
            "@(Get-CimInstance Win32_Process -Filter \"Name='$name'\" | "
            r"""Where-Object { $_.CommandLine -notmatch '^\s*(?:"[^"]+"|\S+)\s+"?devices"?\s*$' }).Count""",
      ],
    );
    return result.exitCode != 0 || result.stdout.toString().trim() != '0';
  }

  Future<bool> _clientInstalled() async {
    final roots = [
      if (Platform.environment['USBIP_EXE'] case final String path) path,
      '${Platform.environment['ProgramFiles']}\\USBip\\usbip.exe',
      for (final dir
          in (Platform.environment['PATH'] ?? '')
              .split(';')
              .where((p) => p.isNotEmpty))
        '$dir\\usbip.exe',
    ];
    for (final path in roots) {
      if (await File(path).exists()) return true;
    }
    return false;
  }

  static final _virtualAdapter = RegExp(
    r'vEthernet|Hyper-V|VMware|VirtualBox|WSL|VPN|Tailscale|Radmin|WireGuard|ZeroTier|Loopback',
    caseSensitive: false,
  );

  static int _rank(Adapter nic, Set<String> gateways) {
    final a = InternetAddress(nic.address);
    if (a.isLoopback) return 20;
    final o = a.rawAddress;
    final virtual = _virtualAdapter.hasMatch(nic.name);
    final private =
        o[0] == 192 && o[1] == 168 ||
        o[0] == 10 ||
        o[0] == 172 && o[1] >= 16 && o[1] <= 31;
    return (virtual ? 8 : 0) +
        (gateways.contains(nic.address) ? 0 : 3) +
        (private
            ? 0
            : o[0] == 169 && o[1] == 254
            ? 2
            : 1);
  }

  static List<Adapter> rankAdapters(List<Adapter> list, Set<String> gateways) =>
      [...list]..sort((a, b) {
        final rank = _rank(a, gateways).compareTo(_rank(b, gateways));
        return rank != 0 ? rank : a.name.compareTo(b.name);
      });

  final _discovery = LanDiscoveryResponder();

  @override
  Future<void> advertise(Adapter? adapter, int port) async {
    if (adapter == null || adapter.isLoopback) {
      _discovery.stop();
      return;
    }
    final prefix = adapter.prefixLength;
    if (prefix == null || prefix == 0) {
      _discovery.stop();
      throw StateError('无法读取所选网卡的子网前缀');
    }
    await _discovery.configure(
      address: adapter.address,
      prefixLength: prefix,
      playbackPort: port,
    );
  }

  @override
  void stopDiscovery() => _discovery.stop();

  static Future<String?> _networkSignature() async {
    try {
      final nics = await NetworkInterface.list(type: InternetAddressType.IPv4);
      final addresses = [
        for (final nic in nics)
          for (final ip in nic.addresses) '${nic.index}/${ip.address}',
      ]..sort();
      return addresses.join(',');
    } on SocketException {
      return null;
    }
  }

  Stream<String?> _networkSnapshots() async* {
    yield await _networkSignature();
    yield* Stream<int>.periodic(
      const Duration(seconds: 5),
      (n) => n,
    ).asyncMap((_) => _networkSignature());
  }

  @override
  Stream<void> get networkChanges => _networkSnapshots()
      .where((s) => s != null)
      .distinct()
      .skip(1)
      .map((_) {});

  Future<Map<String, ({int prefix, bool gateway})>> _networkProperties() async {
    final properties = <String, ({int prefix, bool gateway})>{};
    try {
      final result = await Process.run(
        systemExe(r'WindowsPowerShell\v1.0\powershell.exe'),
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r'''
[Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { $_.OperationalStatus -eq 'Up' } | ForEach-Object {
  $p = $_.GetIPProperties()
  $hasGateway = [int][bool]($p.GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.ToString() -ne '0.0.0.0' })
  $p.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' } | ForEach-Object {
    '{0}/{1}/{2}' -f $_.Address, $_.PrefixLength, $hasGateway
  }
}''',
        ],
      );
      for (final line in const LineSplitter().convert(
        result.stdout.toString(),
      )) {
        final parts = line.trim().split('/');
        if (parts.length != 3) continue;
        final prefix = int.tryParse(parts[1]);
        if (prefix != null && prefix > 0 && prefix <= 32) {
          properties[parts.first] = (prefix: prefix, gateway: parts[2] == '1');
        }
      }
    } on ProcessException {
      return properties;
    }
    return properties;
  }

  Future<({List<Endpoint> endpoints, String error})> _endpoints(
    Iterable<RouteKind> engines,
  ) async {
    var error = '';
    for (final route in engines) {
      try {
        final process = await Process.start(binFile(engineNames[route]!), [
          'devices',
        ]);
        final lines = process.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .join();
        final errors = process.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .join();
        final code = await process.exitCode.timeout(
          const Duration(seconds: 8),
          onTimeout: () {
            process.kill();
            throw TimeoutException('等待音频设备列表超时。');
          },
        );
        final stdout = await lines;
        final stderr = await errors;
        if (code != 0) {
          throw StateError(stderr.trim().isEmpty ? '无法枚举音频设备。' : stderr.trim());
        }
        final data = jsonDecode(stdout) as List;
        return (
          endpoints: [
            for (final e in data.whereType<Map>())
              if (e['id'] is String && e['name'] is String)
                Endpoint(e['id'], e['name'], system: e['isDefault'] == true),
          ],
          error: '',
        );
      } catch (e) {
        error = e.toString();
      }
    }
    return (endpoints: const <Endpoint>[], error: error);
  }

  @override
  Future<HostInfo> inspect() async {
    final nics = NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: true,
    );
    final properties = _networkProperties();
    final mic = File(binFile(engineNames[RouteKind.microphone]!)).exists();
    final server = File(binFile(engineNames[RouteKind.computer]!)).exists();
    final usb = _clientInstalled();
    final driver = Process.run(systemExe('reg.exe'), [
      'query',
      r'HKLM\SYSTEM\CurrentControlSet\Services\usbip2_ude',
    ]);
    final others = foreignMic();
    // Listing devices runs the microphone engine, so it waits for the foreign-receiver check.
    final devices = others.then(
      (_) async => _endpoints([
        if (await mic) RouteKind.microphone,
        if (await server) RouteKind.computer,
      ]),
    );
    // The probes are independent; waiting for all of them also keeps a late failure handled.
    await Future.wait<void>([
      nics,
      properties,
      mic,
      server,
      usb,
      driver,
      others,
      devices,
    ]);
    final network = await properties;
    final listed = await devices;
    return HostInfo(
      name: Platform.localHostname,
      adapters: rankAdapters(
        [
          for (final nic in await nics)
            for (final address in nic.addresses)
              if (network.isEmpty || network.containsKey(address.address))
                Adapter(
                  address.address,
                  nic.name,
                  prefixLength: network[address.address]?.prefix,
                ),
        ],
        {
          for (final e in network.entries)
            if (e.value.gateway) e.key,
        },
      ),
      mic: await mic,
      server: await server,
      usbClient: await usb,
      driver: (await driver).exitCode == 0,
      otherMic: await others,
      endpoints: listed.endpoints,
      endpointError: listed.error,
    );
  }

  static List<String> engineArguments(
    RouteKind route,
    String address,
    int port,
    String endpoint, {
    String? echoReference,
    AecBackend aecBackend = AecBackend.sonora,
    DenoiseStrength? denoise,
  }) => [
    'start',
    '--bind',
    '$address:${route == RouteKind.microphone ? 65529 : port}',
    '--events-json',
    '--stop-on-stdin-close',
    if (route == RouteKind.computer) ...['--endpoint', endpoint],
    if (route == RouteKind.microphone) ...[
      if (echoReference != null) ...[
        '--aec-backend',
        aecBackend.name,
        '--aec-device',
        echoReference,
      ],
      if (denoise != null) denoise.flag,
    ],
  ];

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
    if (InternetAddress.tryParse(address)?.type != InternetAddressType.IPv4) {
      throw const FormatException('请选择有效的 IPv4 地址。');
    }
    final mic = route == RouteKind.microphone;
    if (mic && await foreignMic()) throw StateError('另一个麦克风接收器正在运行。');
    final process = await Process.start(
      binFile(engineNames[route]!),
      engineArguments(
        route,
        address,
        port,
        endpoint,
        echoReference: echoReference,
        aecBackend: aecBackend,
        denoise: denoise,
      ),
      workingDirectory: bin.path,
    );
    return _Child(process);
  }
}
