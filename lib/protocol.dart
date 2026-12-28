import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'app_language.dart';
import 'connection/encrypted_route.dart';
import 'connection/link_path.dart';
import 'connection/noise.dart';
import 'connection/phone_secret.dart';

typedef Json = Map<String, dynamic>;

Json? object(Object? value) => value is Json ? value : null;
List<Json> objects(Object? value) =>
    value is List ? value.whereType<Json>().toList() : [];
String? field(Json? object, String key) =>
    object?[key] is String ? object![key] as String : null;

final _random = Random.secure();
String requestId() {
  final bytes = List.generate(16, (_) => _random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

Uri? _origin(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  final url = Uri.tryParse(
    trimmed.contains('://') ? trimmed : 'http://$trimmed',
  );
  if (url == null ||
      !const ['https', 'http'].contains(url.scheme) ||
      !url.hasAuthority ||
      url.host.isEmpty ||
      url.userInfo.isNotEmpty ||
      url.hasQuery ||
      url.hasFragment ||
      (url.path.isNotEmpty && url.path != '/')) {
    return null;
  }
  if (url.scheme == 'http' && !_privateHost(url.host)) return null;
  return Uri.parse(url.origin);
}

bool _privateHost(String host) {
  final lower = host.toLowerCase();
  if (lower == 'localhost' || lower == '::1' || lower.endsWith('.local')) {
    return true;
  }
  if (lower.endsWith('.ts.net')) return true;
  final address = InternetAddress.tryParse(host);
  if (address == null || address.type != InternetAddressType.IPv4) return false;
  final bytes = address.rawAddress;
  return bytes[0] == 10 ||
      bytes[0] == 127 ||
      (bytes[0] == 192 && bytes[1] == 168) ||
      (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
      (bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127);
}

Iterable<Uri> _directRoutes(Object? value, [Uri? fallback]) sync* {
  if (value is String && value.length <= 4096) {
    try {
      value = jsonDecode(utf8.decode(wireBytes(value)));
    } on FormatException {
      value = null;
    }
  }
  if (value is List) {
    for (final item in value.take(8)) {
      final raw = item is String ? item : field(object(item), 'url');
      final origin = _origin(raw ?? '');
      if (origin?.scheme == 'http') yield origin!;
    }
  }
  if (fallback?.scheme == 'http') yield fallback!;
}

class PairInvite {
  const PairInvite._(
    this.origin,
    this.credential,
    this.label,
    this.encrypted, [
    this.secretKey,
  ]);
  final Uri origin;
  final String credential;
  final String label;
  final EncryptedRoute? encrypted;

  /// The computer's credential recipient key, only in a camera QR link.
  final String? secretKey;

  PairInvite withDirectAddress(String input) {
    final route = encrypted;
    if (route == null) return this;
    final address = _origin(input);
    if (address?.scheme != 'http') {
      throw FormatException(
        tr(
          '컴퓨터의 테일스케일 IP나 같은 Wi-Fi의 IP를 입력해 주세요.',
          "Enter your computer's Tailscale IP or its IP on the same Wi-Fi.",
        ),
      );
    }
    final destination = address!.hasPort
        ? address
        : address.replace(port: route.direct.firstOrNull?.port ?? 8810);
    return PairInvite._(
      origin,
      credential,
      label,
      route.prefer(destination),
      secretKey,
    );
  }

  factory PairInvite.read(String value, [String address = '']) {
    final input = value.trim();
    final link = Uri.tryParse(input);
    var credential = input;
    var host = address;
    String? label;
    String? descriptor;
    String? endpoints;
    String? secretKey;
    Iterable<String> hosts = const [];
    int? pairingPort;
    if (link != null && link.hasScheme) {
      if (link.scheme == 'openmausbot' && link.host == 'pair') {
        final query = link.queryParameters;
        descriptor = query['e2e'];
        secretKey = readSecretKey(query['secretKey']);
        endpoints = query['endpoints'];
        hosts = (query['hosts'] ?? '').split(',').take(8);
        credential = query['token'] ?? query['code'] ?? '';
        host = query['address'] ?? '';
        final port = int.tryParse(query['port'] ?? '');
        if (port != null && port > 0 && port <= 65535) pairingPort = port;
        if (port != null &&
            port > 0 &&
            port <= 65535 &&
            !host.contains('://') &&
            Uri.tryParse('http://$host')?.hasPort == false) {
          host = '$host:$port';
        }
        label = query['name'];
      } else if (const ['https', 'http'].contains(link.scheme) &&
          link.path == '/pair' &&
          link.userInfo.isEmpty) {
        final fragment = Uri.splitQueryString(link.fragment);
        credential = link.queryParameters['code'] ?? fragment['code'] ?? '';
        host = link.origin;
      } else {
        throw FormatException(
          tr(
            'OpenMausBot에서 만든 연결 링크를 입력하세요.',
            'Enter the connection link from OpenMausBot.',
          ),
        );
      }
    }
    final legacy = _origin(host);
    final addressPort = legacy?.hasPort == true
        ? legacy!.port
        : pairingPort ?? 8810;
    final alternates = _directRoutes(
      hosts
          .where((host) => host.trim().isNotEmpty)
          .map(
            (host) => Uri.tryParse('http://${host.trim()}')?.hasPort == true
                ? host.trim()
                : '${host.trim()}:$addressPort',
          )
          .toList(),
    );
    final encrypted = descriptor == null
        ? null
        : EncryptedRoute.read(descriptor, [
            ..._directRoutes(endpoints, legacy),
            ...alternates,
          ]);
    final origin = encrypted?.identity ?? legacy;
    if (origin == null) {
      throw FormatException(
        tr(
          'HTTPS 주소 또는 같은 네트워크의 컴퓨터 주소를 입력해 주세요.',
          "Enter an HTTPS address or your computer's address on the same network.",
        ),
      );
    }
    if (!RegExp(r'^omb_pair_[A-Za-z0-9_-]{43}$').hasMatch(credential)) {
      if (encrypted != null) {
        throw FormatException(
          tr(
            '컴퓨터에서 새 암호화 연결 QR을 열어 주세요.',
            'Open a new encrypted connection QR on your computer.',
          ),
        );
      }
      credential = credential.toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
      if (!RegExp(
        r'^(?:\d{6}|[23456789ABCDEFGHJKLMNPQRSTUVWXYZ]{12})$',
      ).hasMatch(credential)) {
        throw FormatException(
          tr(
            'QR 링크 또는 컴퓨터에서 표시한 페어링 코드를 확인해 주세요.',
            'Check the QR link or the pairing code shown on your computer.',
          ),
        );
      }
    }
    final invite = PairInvite._(
      origin,
      credential,
      label?.trim().isNotEmpty == true
          ? label!
          : legacy?.host ?? tr('내 컴퓨터', 'My computer'),
      encrypted,
      secretKey,
    );
    return encrypted != null && address.trim().isNotEmpty
        ? invite.withDirectAddress(address)
        : invite;
  }
}

class Connection {
  const Connection(
    this.origin,
    this.name,
    this.token, {
    this.encrypted,
    this.secretKey,
    this.deviceId,
  });
  final Uri origin;
  final String name;
  final String token;
  final EncryptedRoute? encrypted;

  /// Pinned at pairing; both are needed to enter a credential on the phone.
  final String? secretKey;
  final String? deviceId;

  Connection withName(String name) => Connection(
    origin,
    name,
    token,
    encrypted: encrypted,
    secretKey: secretKey,
    deviceId: deviceId,
  );

  /// The phone may send a credential only where the device token is not
  /// readable on the network: an encrypted route, HTTPS or Tailscale.
  bool get canEnterSecrets =>
      secretKey != null &&
      deviceId != null &&
      (encrypted != null ||
          origin.scheme == 'https' ||
          LinkPath.forDirectAddress(origin) == LinkPath.tailscale);

  String get addressLabel =>
      encrypted == null ? origin.host : tr('암호화 연결', 'Encrypted connection');

  Json toJson() => {
    'origin': origin.toString(),
    'name': name,
    'token': token,
    'secretKey': ?secretKey,
    'deviceId': ?deviceId,
    if (encrypted case final route?) ...{
      'e2e': route.toJson(),
      'direct': route.direct.map((origin) => origin.toString()).toList(),
      if (route.preferred case final address?)
        'preferredDirect': address.toString(),
    },
  };

  static Connection? fromJson(Object? input) {
    try {
      final data = object(input);
      final raw = field(data, 'origin') ?? '';
      final token = field(data, 'token');
      if (token == null || token.trim().isEmpty) return null;
      var encrypted = data?.containsKey('e2e') == true
          ? EncryptedRoute.read(data!['e2e'], _directRoutes(data['direct']))
          : null;
      final preferred = _origin(field(data, 'preferredDirect') ?? '');
      if (encrypted != null && preferred?.scheme == 'http') {
        encrypted = encrypted.prefer(preferred!);
      }
      final origin = encrypted?.identity ?? _origin(raw);
      if (origin == null || (encrypted != null && raw != origin.toString())) {
        return null;
      }
      return Connection(
        origin,
        field(data, 'name') ?? origin.host,
        token,
        encrypted: encrypted,
        secretKey: readSecretKey(field(data, 'secretKey')),
        deviceId: field(data, 'deviceId'),
      );
    } on FormatException {
      return null;
    }
  }
}

class ApiError implements Exception {
  const ApiError(this.status, [this.detail, this.code, this.body]);
  final int status;

  /// The server's own sentence and JSON-RPC code, when its body named them.
  final String? detail;
  final int? code;

  /// The whole JSON body, for routes that answer with more than `error`
  /// (a Live call's `needsKey` or `activeCall`).
  final Json? body;

  @override
  String toString() => switch (status) {
    401 => tr(
      '페어링 정보가 만료됐어요. 연결을 확인해 주세요.',
      'Your pairing has expired. Check the connection.',
    ),
    403 => tr(
      '이 휴대폰에 기능을 사용할 권한이 없어요.',
      "This phone doesn't have permission to use that feature.",
    ),
    404 => tr(
      '이 버전의 OpenMausBot은 해당 기능을 지원하지 않아요.',
      "This version of OpenMausBot doesn't support that feature.",
    ),
    409 => tr(
      '요청의 상태가 바뀌었어요. 대화를 새로고침해 주세요.',
      'This request has changed. Refresh the chat.',
    ),
    429 => tr(
      '시도가 너무 많아요. 잠시 뒤 다시 시도해 주세요.',
      'Too many tries. Try again in a moment.',
    ),
    _ => tr(
      '컴퓨터가 요청을 처리하지 못했어요. (HTTP $status)',
      "Your computer couldn't handle the request. (HTTP $status)",
    ),
  };
}

class EventFrame {
  const EventFrame(this.data, this.id, [this.event]);
  final Json data;
  final String? id;

  /// The SSE `event:` name, for streams that name their frames.
  final String? event;
}

Stream<EventFrame> decodeEvents(Stream<List<int>> source) async* {
  final data = <String>[];
  String? id;
  String? event;
  await for (final line
      in source.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.isEmpty) {
      if (data.isNotEmpty) {
        try {
          final payload = object(jsonDecode(data.join('\n')));
          if (payload != null) yield EventFrame(payload, id, event);
        } on FormatException {
          // Non-JSON event data does not advance the replay cursor.
        }
      }
      data.clear();
      id = null;
      event = null;
    } else if (line.startsWith('event:')) {
      event = line.substring(6).trim();
    } else if (line.startsWith('data:')) {
      final content = line.substring(5);
      data.add(content.startsWith(' ') ? content.substring(1) : content);
    } else if (line.startsWith('id:')) {
      id = line.substring(3).trim();
    }
  }
}

/// The bot and room list, without every finished routine run's thread: those
/// open from the routine's own history.
Map<String, String> rosterQuery(int messages) => {
  'messages': '$messages',
  'runs': 'active',
};

class MausApi {
  MausApi(
    this.origin, {
    this.token,
    EncryptedRoute? encrypted,
    String? credential,
  }) : _transport = encrypted == null
           ? null
           : EncryptedTransport(encrypted, credential ?? token!);

  MausApi._fork(this.origin, this.token, this._transport)
    : _ownsTransport = false;

  factory MausApi.forConnection(Connection connection) => MausApi(
    connection.origin,
    token: connection.token,
    encrypted: connection.encrypted,
  );

  final Uri origin;
  final String? token;
  final EncryptedTransport? _transport;
  bool _ownsTransport = true;
  late final HttpClient _http = createHttpClient();

  LinkPath? get activePath => _transport == null
      ? LinkPath.forDirectAddress(origin)
      : _transport.activePath;

  List<LinkAttempt> get linkAttempts => _transport?.attempts ?? const [];

  MausApi fork() => MausApi._fork(origin, token, _transport);

  Future<LinkPath> checkEncryptedLink() async {
    if (_transport == null) throw StateError('No encrypted transport');
    final probe = fork();
    try {
      final reply = await probe
          .call('GET', '/api/health')
          .timeout(const Duration(seconds: 20));
      final path = probe.activePath;
      if (path == null ||
          (reply['app'] != 'openmausbot' && reply['ok'] != true)) {
        throw const FormatException('Invalid connection health response');
      }
      return path;
    } finally {
      probe.close();
    }
  }

  HttpClient createHttpClient() =>
      _transport?.client() ??
      (HttpClient()..connectionTimeout = const Duration(seconds: 12));

  void close() {
    _http.close(force: true);
    if (_ownsTransport) _transport?.close();
  }

  Connection? updateEncryptedRoutes(Json event, Connection connection) {
    final transport = _transport;
    if (transport == null || !event.containsKey('e2e')) return null;
    final next = transport.route.updated(
      event['e2e'],
      _directRoutes(event['endpoints']),
    );
    transport.update(next);
    return Connection(
      origin,
      connection.name,
      connection.token,
      encrypted: next,
      secretKey: connection.secretKey,
      deviceId: connection.deviceId,
    );
  }

  Future<HttpClientRequest> _open(
    String method,
    String path, [
    Map<String, String>? query,
  ]) async {
    final url = Uri.parse(
      '${origin.origin}$path',
    ).replace(queryParameters: query);
    if (url.origin != origin.origin || !url.path.startsWith('/api/')) {
      throw FormatException(
        tr('잘못된 요청 주소예요.', 'The request address is invalid.'),
      );
    }
    final request = await _http.openUrl(method, url);
    request.followRedirects = false;
    if (token != null) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    return request;
  }

  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final request = await _open(method, path, query);
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (body != null) {
      final bytes = utf8.encode(jsonEncode(body));
      request.headers.contentType = ContentType.json;
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    return _json(await request.close().timeout(timeout));
  }

  Future<Json> _json(HttpClientResponse response) async {
    final content = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 30));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      Json? body;
      try {
        body = object(jsonDecode(content));
      } on FormatException {
        body = null;
      }
      final error = body?['error'];
      final detail = error is String ? error : field(object(error), 'message');
      final code = object(error)?['code'];
      throw ApiError(
        response.statusCode,
        detail,
        code is int ? code : null,
        body,
      );
    }
    return content.isEmpty ? {} : object(jsonDecode(content)) ?? {};
  }

  static Future<Connection> pair(PairInvite invite) async {
    final api = MausApi(
      invite.origin,
      encrypted: invite.encrypted,
      credential: invite.credential,
    );
    try {
      final result = await api.call(
        'POST',
        '/api/pair',
        body: {
          'credential': invite.credential,
          // Shown on the computer's device list and on answered cards.
          'deviceName': Platform.isIOS
              ? 'MyMausApp for iOS'
              : 'MyMausApp for Android',
          'pairRequestId': requestId(),
        },
      );
      final token = field(result, 'token');
      if (token == null || token.isEmpty) {
        throw FormatException(
          tr(
            '컴퓨터가 연결 정보를 보내지 않았어요.',
            "Your computer didn't send the connection details.",
          ),
        );
      }
      var encrypted = invite.encrypted;
      if (encrypted != null && result.containsKey('e2e')) {
        final endpoints = result.containsKey('endpoints')
            ? _directRoutes(result['endpoints'])
            : encrypted.direct;
        encrypted = encrypted.updated(result['e2e'], endpoints);
      }
      return Connection(
        invite.origin,
        field(result, 'serverName') ?? invite.label,
        token,
        encrypted: encrypted,
        secretKey: invite.secretKey,
        deviceId: field(object(result['device']), 'id'),
      );
    } finally {
      api.close();
    }
  }

  Future<Json> uploadImage(String mime, Uint8List bytes) async {
    if (bytes.length > 10 * 1024 * 1024) {
      throw FormatException(
        tr('사진은 10MB까지 첨부할 수 있어요.', 'Photos can be up to 10 MB.'),
      );
    }
    final request = await _open('POST', '/api/attachments', {
      'uploadId': requestId(),
    });
    request.headers.set(HttpHeaders.contentTypeHeader, mime);
    request.contentLength = bytes.length;
    request.add(bytes);
    return _json(await request.close().timeout(const Duration(seconds: 45)));
  }

  Stream<EventFrame> events(String? cursor) async* {
    // Older computers ignore what they don't know: `frames` sends only a bot's
    // changed threads, `runs` leaves finished routine runs out, `replay` lets
    // missed words of one reply arrive together.
    final request = await _open('GET', '/api/events', {
      'screens': 'off',
      'frames': 'thread',
      'runs': 'active',
      'replay': 'merged',
    });
    request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
    if (cursor != null) request.headers.set('Last-Event-ID', cursor);
    final response = await request.close().timeout(const Duration(seconds: 18));
    if (response.statusCode != 200) {
      await response.drain<void>();
      throw ApiError(response.statusCode);
    }
    if (response.headers.contentType?.mimeType != 'text/event-stream') {
      request.abort();
      throw FormatException(
        tr(
          '컴퓨터가 실시간 연결을 열지 못했어요.',
          "Your computer couldn't open the live connection.",
        ),
      );
    }
    yield* decodeEvents(response.timeout(const Duration(seconds: 75)));
  }

  /// A named-event stream such as the live browser view.
  Stream<EventFrame> stream(String path, Map<String, String> query) async* {
    final request = await _open('GET', path, query);
    request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
    final response = await request.close().timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      await response.drain<void>();
      throw ApiError(response.statusCode);
    }
    yield* decodeEvents(response.timeout(const Duration(seconds: 60)));
  }

  Future<Uint8List> readImage(String path) async {
    final name = path.replaceAll('\\', '/').split('/').last;
    if (!RegExp(
      r'^[A-Za-z0-9-]+\.(png|jpg|gif|webp)$',
      caseSensitive: false,
    ).hasMatch(name)) {
      throw FormatException(
        tr(
          '사진의 파일 형식을 확인할 수 없어요.',
          "Couldn't identify the photo's file format.",
        ),
      );
    }
    final request = await _open('GET', '/api/attachments/${routeId(name)}');
    final response = await request.close().timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      request.abort();
      throw ApiError(response.statusCode);
    }
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 25))) {
      if (buffer.length + chunk.length > 10 * 1024 * 1024) {
        throw FormatException(tr('사진이 너무 커요.', 'The photo is too large.'));
      }
      buffer.add(chunk);
    }
    return buffer.takeBytes();
  }
}

String routeId(String id) => Uri.encodeComponent(id);
