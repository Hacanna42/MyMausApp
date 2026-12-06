import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../app_language.dart';
import 'encrypted_session.dart';
import 'link_path.dart';
import 'noise.dart';

final _relayHost = RegExp(r'^relay[1-9][0-9]?\.openmausbot\.com$');

class EncryptedRoute {
  EncryptedRoute._(
    this.key,
    this.hostId,
    this.relays,
    this.direct,
    this.local, {
    this.preferred,
  });

  final Uint8List key;
  final Uint8List? hostId;
  final List<String> relays;
  final List<Uri> direct;
  final bool local;
  final Uri? preferred;

  EncryptedRoute prefer(Uri address) => EncryptedRoute._(
    key,
    hostId,
    relays,
    List.unmodifiable({address, ...direct}.take(8)),
    local,
    preferred: address,
  );

  // An HTTP authority used only in-process. It has no direct DNS route, and
  // each public key gets a distinct identity in saved connections.
  Uri get identity {
    final id = key
        .sublist(1, 17)
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return Uri.parse('http://h-$id.e2e.invalid');
  }

  factory EncryptedRoute.read(Object? value, Iterable<Uri> direct) {
    if (value is String) {
      if (value.length > 1024) throw _invalidDescriptor;
      value = jsonDecode(utf8.decode(wireBytes(value)));
    }
    if (value is! Map) throw _invalidDescriptor;
    if (value['v'] is int && (value['v'] as int) > 1) {
      throw FormatException(
        tr(
          '이 컴퓨터에 연결하려면 MyMausApp을 업데이트해 주세요.',
          'Update MyMausApp to connect to this computer.',
        ),
      );
    }
    final k = value['k'];
    final h = value['h'];
    final r = value['r'];
    final routes = value['routes'];
    if (value['v'] != 1 ||
        k is! String ||
        (routes != null && routes != 'any' && routes != 'local') ||
        value.containsKey('h') != value.containsKey('r')) {
      throw _invalidDescriptor;
    }
    final key = wireBytes(k);
    if (key.length != 65 || key.first != 4) throw _invalidDescriptor;
    if (value.containsKey('h')) {
      if (h is! String ||
          r is! List ||
          r.isEmpty ||
          r.length > 4 ||
          !r.every((item) => item is String && _relayHost.hasMatch(item))) {
        throw _invalidDescriptor;
      }
      final host = wireBytes(h);
      if (host.length != 16) throw _invalidDescriptor;
      return EncryptedRoute._(
        key,
        host,
        List.unmodifiable(r.cast<String>().toSet()),
        List.unmodifiable(direct.toSet().take(8)),
        routes == 'local',
      );
    }
    return EncryptedRoute._(
      key,
      null,
      const [],
      List.unmodifiable(direct.toSet().take(8)),
      routes == 'local',
    );
  }

  Map<String, Object> toJson() => {
    'v': 1,
    'k': wireBase64(key),
    if (hostId case final id?) 'h': wireBase64(id),
    if (hostId != null) 'r': relays,
    if (local) 'routes': 'local',
  };

  EncryptedRoute updated(Object? descriptor, Iterable<Uri> routes) {
    final next = EncryptedRoute.read(descriptor, routes);
    if (!sameBytes(key, next.key)) {
      throw EncryptedIdentityError(
        tr(
          '컴퓨터의 암호화 키가 달라졌어요. 다시 페어링해 주세요.',
          "Your computer's encryption key changed. Pair again.",
        ),
      );
    }
    return preferred == null ? next : next.prefer(preferred!);
  }
}

FormatException get _invalidDescriptor => FormatException(
  tr('잘못된 암호화 연결 정보예요.', 'The encrypted connection details are invalid.'),
);

class EncryptedTransport {
  EncryptedTransport(this.route, this.credential);

  EncryptedRoute route;
  final String credential;
  EncryptedSession? _session;
  Future<EncryptedSession>? _dialing;
  bool _closed = false;
  bool _removed = false;
  DateTime? _relayRetry;
  final _attempts = <LinkAttempt>[];

  List<LinkAttempt> get attempts => List.unmodifiable(_attempts.reversed);

  LinkPath? get activePath {
    final session = _session;
    return session == null || session.closed ? null : session.path;
  }

  HttpClient client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 35)
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = (uri, proxyHost, _) async {
      if (proxyHost != null || uri.origin != route.identity.origin) {
        throw FormatException(
          tr(
            '암호화 연결 요청 주소가 올바르지 않아요.',
            "The encrypted connection request address isn't valid.",
          ),
        );
      }
      Socket? socket;
      var cancelled = false;
      final connecting = _connect().then((value) {
        if (cancelled) {
          value.destroy();
          throw SocketException(
            tr(
              '암호화 연결 요청이 취소됐어요.',
              'The encrypted connection request was canceled.',
            ),
          );
        }
        socket = value;
        return value;
      });
      return ConnectionTask.fromSocket(connecting, () {
        cancelled = true;
        socket?.destroy();
      });
    };

  Future<Socket> _connect() async {
    if (_session?.removed == true) _removed = true;
    if (_removed) {
      throw EncryptedPairingRemoved();
    }
    if (_closed) {
      throw SocketException(
        tr('암호화 연결이 닫혔어요.', 'The encrypted connection is closed.'),
      );
    }
    final active = _session;
    if (active != null && !active.closed) return active.connect();
    final pending = _dialing ??= _dial();
    try {
      final session = _session = await pending;
      return session.connect();
    } finally {
      if (identical(_dialing, pending)) _dialing = null;
    }
  }

  Future<EncryptedSession> _dial() async {
    final target = route;
    for (final origin in target.direct) {
      try {
        return await _tryRoute(
          origin.replace(scheme: 'ws', path: '/v1/e2e'),
          target,
        );
      } on EncryptedRouteError catch (error) {
        if (error.code == 4001) {
          // A pre-handshake close cannot prove the paired computer revoked it.
          throw EncryptedIdentityError(
            credential.startsWith('omb_pair_')
                ? tr(
                    '이 QR 코드로는 연결할 수 없어요. 컴퓨터에서 새 QR 코드를 열어 주세요.',
                    "This QR code doesn't work. Open a new one on your computer.",
                  )
                : tr(
                    '컴퓨터에서 이 휴대폰의 연결을 확인할 수 없어요. 다시 페어링해 주세요.',
                    "Your computer can't verify this phone. Pair again.",
                  ),
          );
        }
      } on IOException {
        // Try the next private route or the relay.
      } on TimeoutException {
        // A saved LAN address can be unreachable on a different network.
      }
    }
    if (target.local) {
      throw FormatException(
        tr(
          '이 휴대폰은 같은 Wi-Fi나 테일스케일에서만 연결할 수 있어요.',
          'This phone can only connect on the same Wi-Fi or over Tailscale.',
        ),
      );
    }
    final retry = _relayRetry;
    if (retry != null && DateTime.now().isBefore(retry)) {
      throw FormatException(
        tr('잠시 뒤 중계 서버에 다시 연결해요.', 'Reconnecting to the relay in a moment.'),
      );
    }
    for (final node in target.relays) {
      try {
        return await _tryRoute(
          Uri.https(node, '/v1/phone').replace(scheme: 'wss'),
          target,
          viaRelay: true,
        );
      } on EncryptedRouteError catch (error) {
        if (error.code == 4429 || error.code == 4503) {
          _relayRetry = DateTime.now().add(const Duration(seconds: 30));
          throw FormatException(
            tr(
              '중계 서버가 바빠요. 잠시 뒤 앱이 다시 연결을 시도해요.',
              "The relay is busy. MyMausApp will retry in a moment.",
            ),
          );
        }
      } on IOException {
        // The next relay node may be available.
      } on TimeoutException {
        // The next relay node may be available.
      }
    }
    if (target.direct.isEmpty && target.relays.isEmpty) {
      throw FormatException(
        tr(
          'QR 코드에 연결 주소가 빠져 있어요. 컴퓨터 주소를 직접 입력하세요.',
          "The QR code has no connection address. Enter your computer's address.",
        ),
      );
    }
    if (target.relays.isEmpty &&
        target.direct.any(
          (address) => LinkPath.forDirectAddress(address) == LinkPath.tailscale,
        )) {
      throw FormatException(
        tr(
          '테일스케일로 컴퓨터에 연결할 수 없어요. 휴대폰에서 테일스케일 연결을 확인하거나 컴퓨터의 테일스케일 IP를 입력하세요.',
          "Can't reach your computer over Tailscale. Check Tailscale on your phone or enter your computer's Tailscale IP address.",
        ),
      );
    }
    throw FormatException(
      tr(
        '암호화 연결을 열지 못했어요. 컴퓨터에서 연결 방법을 확인해 주세요.',
        "Couldn't open the encrypted connection. Check the connection options on your computer.",
      ),
    );
  }

  Future<EncryptedSession> _tryRoute(
    Uri uri,
    EncryptedRoute target, {
    bool viaRelay = false,
  }) async {
    final time = Stopwatch()..start();
    final path = viaRelay ? LinkPath.relay : LinkPath.forDirectAddress(uri);
    var outcome = LinkAttemptOutcome.connected;
    try {
      final session = await EncryptedSession.dial(
        uri,
        key: target.key,
        credential: credential,
        hostId: viaRelay ? target.hostId : null,
      );
      if (_closed || !identical(route, target)) {
        session.close();
        throw SocketException(
          tr('암호화 연결 설정이 바뀌었어요.', 'The encrypted connection settings changed.'),
        );
      }
      return session;
    } catch (failure) {
      outcome = switch (failure) {
        TimeoutException() => LinkAttemptOutcome.timedOut,
        EncryptedIdentityError() ||
        EncryptedRouteError(code: 4001) => LinkAttemptOutcome.rejected,
        _ => LinkAttemptOutcome.failed,
      };
      rethrow;
    } finally {
      _attempts.add((path: path, outcome: outcome, elapsed: time.elapsed));
      if (_attempts.length > 12) _attempts.removeAt(0);
    }
  }

  void update(EncryptedRoute next) {
    if (route.local != next.local && next.local) _session?.close();
    route = next;
  }

  void close() {
    _closed = true;
    _session?.close();
  }
}
