import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:webcrypto/webcrypto.dart' show OperationError;

import '../app_language.dart';
import 'link_path.dart';
import 'noise.dart';

const _initialWindow = 256 * 1024;
const _window = 2 * 1024 * 1024;
const _headerBytes = 12;
const _maxPayload = 65507;
const _data = 0, _update = 1, _ping = 2, _goAway = 3;
const _syn = 1, _ack = 2, _fin = 4, _rst = 8;
const _loopback = Duration(seconds: 2);

/// When more than this has moved either way since the last answered ping, a
/// ping or its answer may be waiting behind a file.
const _busyBytes = 64 * 1024;

class EncryptedSession {
  EncryptedSession._(
    this._socket,
    this._messages,
    this._send,
    this._receive,
    this.path,
    this._pingEvery,
    this._pongWithin,
  ) {
    _heard.start();
    _heartbeat = Timer.periodic(_pingEvery, (_) => _beat());
    unawaited(_read());
  }

  final WebSocket _socket;
  final StreamIterator<dynamic> _messages;
  final RecordCipher _send;
  final RecordCipher _receive;
  final LinkPath path;
  final _streams = <int, _Pipe>{};
  final Duration _pingEvery;
  final Duration _pongWithin;
  var _nextId = 1;
  var _pingId = 0;
  Timer? _heartbeat;
  Timer? _pongDeadline;

  /// The ping waiting for its answer, with [_moved] as it was before it.
  ({int id, int moved})? _awaited;
  int _moved = 0, _movedAnswered = 0;

  /// Time since anything last arrived.
  final _heard = Stopwatch();
  Future<void> _outbound = Future.value();
  bool closed = false;
  bool removed = false;

  static Future<EncryptedSession> dial(
    Uri uri, {
    required Uint8List key,
    required String credential,
    Uint8List? hostId,
    Duration pingEvery = const Duration(seconds: 20),
    Duration pongWithin = const Duration(seconds: 10),
  }) async {
    final relayed = hostId != null;
    final subprotocol = relayed ? 'omb-relay.v1' : 'omb-e2e.v1';
    final NoiseInitiator noise;
    try {
      noise = await NoiseInitiator.start(key, credential, relayed: relayed);
    } on OperationError {
      throw EncryptedIdentityError(
        tr(
          '컴퓨터의 암호화 키를 확인할 수 없어요. 다시 페어링해 주세요.',
          "Can't verify your computer's encryption key. Pair again.",
        ),
      );
    }
    final http = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5)
      ..findProxy = (destination) {
        final expected = uri.replace(
          scheme: relayed && uri.scheme == 'wss' ? 'https' : 'http',
        );
        if (destination.origin != expected.origin ||
            destination.path != expected.path) {
          throw FormatException(
            tr(
              '암호화 연결이 다른 주소로 이동했어요.',
              'The encrypted connection moved to a different address.',
            ),
          );
        }
        return 'DIRECT';
      };
    WebSocket? socket;
    StreamIterator<dynamic>? messages;
    try {
      final connecting = WebSocket.connect(
        uri.toString(),
        protocols: [subprotocol],
        compression: CompressionOptions.compressionOff,
        customClient: http,
      );
      socket = await connecting.timeout(const Duration(seconds: 6));
      if (socket.protocol != subprotocol) {
        throw FormatException(
          tr(
            '컴퓨터의 암호화 연결 버전이 맞지 않아요.',
            "Your computer's encrypted connection version doesn't match.",
          ),
        );
      }
      final incoming = messages = StreamIterator<dynamic>(socket);
      Future<Object?> next(Duration deadline) async {
        if (await incoming.moveNext().timeout(deadline)) {
          return incoming.current;
        }
        throw EncryptedRouteError(socket?.closeCode);
      }

      if (relayed) {
        socket.add(
          jsonEncode({
            't': 'phone',
            'v': 1,
            'hid': wireBase64(hostId),
            'adm': wireBase64(await relayAdmission(credential, hostId)),
          }),
        );
        final ready = await next(const Duration(seconds: 10));
        if (ready is! String || ready.length > 512) {
          throw FormatException(
            tr(
              '중계 서버가 준비됐다는 응답을 읽지 못했어요.',
              "Couldn't read the relay's readiness response.",
            ),
          );
        }
        final value = jsonDecode(ready);
        if (value is! Map || value['t'] != 'ready') {
          throw FormatException(
            tr(
              '중계 서버의 준비 상태 응답이 올바르지 않아요.',
              "The relay returned an invalid readiness response.",
            ),
          );
        }
      }

      socket.add(noise.hello);
      final reply = await next(const Duration(seconds: 10));
      if (reply is! List<int>) {
        throw FormatException(
          tr('암호화 응답을 읽지 못했어요.', "Couldn't read the encrypted reply."),
        );
      }
      final ({RecordCipher send, RecordCipher receive}) ciphers;
      try {
        ciphers = await noise.finish(reply);
      } on OperationError {
        throw EncryptedIdentityError(
          tr(
            '컴퓨터의 암호화 키를 확인할 수 없어요. 다시 페어링해 주세요.',
            "Can't verify your computer's encryption key. Pair again.",
          ),
        );
      }
      return EncryptedSession._(
        socket,
        incoming,
        ciphers.send,
        ciphers.receive,
        relayed ? LinkPath.relay : LinkPath.forDirectAddress(uri),
        pingEvery,
        pongWithin,
      );
    } catch (_) {
      unawaited(messages?.cancel());
      unawaited(socket?.close(4000).then<void>((_) {}));
      http.close(force: true);
      rethrow;
    }
  }

  /// Dart's HTTP client still owns regular HTTP parsing, pooling and SSE.
  /// Pair two ephemeral loopback sockets and check the specific peer before
  /// forwarding bytes. The listener closes before the HTTP client sees it.
  Future<Socket> connect() async {
    if (closed || _streams.length >= 64 || _nextId > 0x7fffffff) {
      throw SocketException(
        tr(
          '암호화 연결로 새 요청을 보내지 못했어요.',
          "Couldn't start a new request over the encrypted connection.",
        ),
      );
    }
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = Completer<Socket>();
    final waiting = <Socket>[];
    Socket? client;
    Socket? bridge;
    final subscription = listener.listen(
      (socket) {
        final local = client;
        if (local == null) {
          if (waiting.length < 8) {
            waiting.add(socket);
          } else {
            socket.destroy();
          }
        } else if (socket.remotePort == local.port && !accepted.isCompleted) {
          accepted.complete(socket);
        } else {
          socket.destroy();
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!accepted.isCompleted) accepted.completeError(error, stack);
      },
    );
    try {
      client = await Socket.connect(
        listener.address,
        listener.port,
        timeout: _loopback,
      );
      for (final socket in waiting) {
        if (socket.remotePort == client.port && !accepted.isCompleted) {
          accepted.complete(socket);
        } else {
          socket.destroy();
        }
      }
      bridge = await accepted.future.timeout(_loopback);
      if (closed || _streams.length >= 64) {
        throw SocketException(
          tr(
            '암호화 연결로 새 요청을 보내지 못했어요.',
            "Couldn't start a new request over the encrypted connection.",
          ),
        );
      }
      final id = _nextId;
      _nextId += 2;
      final pipe = _Pipe(this, id, bridge);
      _streams[id] = pipe;
      await _write(_update, _syn, id, _window - _initialWindow);
      if (closed) {
        throw SocketException(
          tr('암호화 연결이 끊겼어요.', 'The encrypted connection dropped.'),
        );
      }
      pipe.start();
      return client;
    } catch (_) {
      bridge?.destroy();
      client?.destroy();
      rethrow;
    } finally {
      await subscription.cancel();
      await listener.close();
    }
  }

  Future<void> _write(
    int type,
    int flags,
    int id,
    int length, [
    List<int> data = const [],
  ]) {
    return _outbound = _outbound
        .then((_) async {
          if (closed) {
            throw SocketException(
              tr('암호화 연결이 끊겼어요.', 'The encrypted connection dropped.'),
            );
          }
          final head = ByteData(_headerBytes)
            ..setUint8(1, type)
            ..setUint16(2, flags)
            ..setUint32(4, id)
            ..setUint32(8, length);
          final bytes = Uint8List(_headerBytes + data.length)
            ..setRange(0, _headerBytes, head.buffer.asUint8List())
            ..setRange(_headerBytes, _headerBytes + data.length, data);
          final record = await _send.seal(bytes);
          if (closed) {
            throw SocketException(
              tr('암호화 연결이 끊겼어요.', 'The encrypted connection dropped.'),
            );
          }
          _moved += record.length;
          await _socket.addStream(Stream.value(record));
        })
        .onError((Object error, StackTrace stack) {
          close(4000);
          Error.throwWithStackTrace(error, stack);
        });
  }

  Future<void> _read() async {
    try {
      while (await _messages.moveNext()) {
        final message = _messages.current;
        if (message is! List<int> ||
            message.length < 28 ||
            message.length > 65535) {
          throw FormatException(
            tr('암호화 프레임이 올바르지 않아요.', "An encrypted frame isn't valid."),
          );
        }
        final clear = await _receive.open(message);
        if (closed) return;
        _moved += message.length;
        _heard.reset();
        final header = ByteData.sublistView(clear, 0, _headerBytes);
        final type = header.getUint8(1);
        final flags = header.getUint16(2);
        final id = header.getUint32(4);
        final size = header.getUint32(8);
        if (header.getUint8(0) != 0 ||
            type > _goAway ||
            clear.length != _headerBytes + (type == _data ? size : 0)) {
          throw FormatException(
            tr('암호화 프레임이 올바르지 않아요.', "An encrypted frame isn't valid."),
          );
        }
        if (type == _ping && id == 0) {
          if (flags == _syn) {
            await _write(_ping, _ack, 0, size);
          } else if (flags == _ack) {
            // An answer to a ping sent while an earlier one waited is fine.
            if (_awaited case final ping? when ping.id == size) {
              _movedAnswered = ping.moved;
              _awaited = null;
              _pongDeadline?.cancel();
            }
          } else {
            throw FormatException(
              tr('잘못된 연결 확인 응답이에요.', 'The connection check reply is invalid.'),
            );
          }
        } else if (type == _goAway && id == 0 && flags == 0 && size <= 3) {
          removed = size == 3;
          return;
        } else {
          if (id.isEven ||
              id >= _nextId ||
              type > _update ||
              (flags & ~14) != 0) {
            throw FormatException(
              tr('잘못된 암호화 스트림이에요.', 'The encrypted stream is invalid.'),
            );
          }
          _streams[id]?.receive(
            type,
            flags,
            size,
            Uint8List.sublistView(clear, _headerBytes),
          );
        }
      }
    } catch (_) {
      close(4000);
    } finally {
      close();
    }
  }

  void _beat() {
    if (closed) return;
    final moved = _moved;
    _pingId = (_pingId + 1) & 0xffffffff;
    unawaited(_write(_ping, _syn, 0, _pingId).catchError((Object _) {}));
    // While an earlier ping waits, this one only shows that the phone is here.
    if (_awaited != null) return;
    _awaited = (id: _pingId, moved: moved);
    _awaitPong(
      moved - _movedAnswered > _busyBytes
          ? _pingEvery + _pongWithin * 2
          : _pongWithin,
    );
  }

  /// Closes the session once a ping has gone unanswered and nothing at all has
  /// arrived for [silent]. A file on a slow line holds the answer back without
  /// the link being down. It looks twice, so an app that was asleep first
  /// reads what came in meanwhile.
  void _awaitPong(Duration silent) {
    final asked = Stopwatch()..start();
    final lastLook = _pongWithin ~/ 10;
    var looked = false;
    void look() {
      if (closed) return;
      final answer = _pongWithin - asked.elapsed;
      final quiet = silent - _heard.elapsed;
      final left = answer > quiet ? answer : quiet;
      if (left <= Duration.zero && looked) return close(1001);
      looked = left <= lastLook;
      _pongDeadline = Timer(looked ? lastLook : left - lastLook, look);
    }

    look();
  }

  void forget(int id) => _streams.remove(id)?.dispose();

  void close([int code = 1000]) {
    if (closed) return;
    closed = true;
    _heartbeat?.cancel();
    _pongDeadline?.cancel();
    for (final pipe in _streams.values) {
      pipe.dispose();
    }
    _streams.clear();
    unawaited(_messages.cancel());
    unawaited(_socket.close(code).then<void>((_) {}, onError: (Object _) {}));
  }
}

class EncryptedRouteError implements Exception {
  const EncryptedRouteError(this.code);
  final int? code;
}

class EncryptedIdentityError extends FormatException {
  const EncryptedIdentityError(super.message);
}

class EncryptedPairingRemoved extends EncryptedIdentityError {
  EncryptedPairingRemoved()
    : super(
        tr(
          '이 휴대폰의 연결이 해제됐어요. 다시 페어링해 주세요.',
          'This phone was disconnected from your computer. Pair again.',
        ),
      );
}

class _Pipe {
  _Pipe(this.session, this.id, this.socket);

  final EncryptedSession session;
  final int id;
  final Socket socket;
  StreamSubscription<Uint8List>? _subscription;
  int _sendWindow = _initialWindow, _receiveWindow = _window, _consumed = 0;
  bool _acknowledged = false, _sentFin = false, _receivedFin = false;
  Completer<void>? _credit;
  Future<void> _delivery = Future.value();
  bool _closed = false;

  void start() {
    unawaited(socket.done.then<void>((_) {}, onError: (Object _) => _reset()));
    final subscription = socket.listen(
      (bytes) {
        _subscription?.pause();
        unawaited(
          _sendBytes(bytes).then<void>((_) {
            if (!_closed) _subscription?.resume();
          }, onError: (Object _) => _reset()),
        );
      },
      onDone: () async {
        if (_closed) return;
        try {
          await session._write(_update, _fin, id, 0);
          _sentFin = true;
          if (_receivedFin) session.forget(id);
        } catch (_) {
          _reset();
        }
      },
      onError: (Object _) => _reset(),
    );
    _subscription = subscription;
  }

  Future<void> _sendBytes(Uint8List bytes) async {
    var offset = 0;
    while (!_closed && offset < bytes.length) {
      if (_sendWindow == 0) {
        await (_credit ??= Completer<void>()).future;
        continue;
      }
      final amount = [
        bytes.length - offset,
        _sendWindow,
        _maxPayload,
      ].reduce((a, b) => a < b ? a : b);
      _sendWindow -= amount;
      await session._write(
        _data,
        0,
        id,
        amount,
        Uint8List.sublistView(bytes, offset, offset + amount),
      );
      offset += amount;
    }
  }

  void receive(int type, int flags, int length, Uint8List data) {
    if (flags == _rst && length == 0) {
      session.forget(id);
      return;
    }
    if ((flags & _rst) != 0 ||
        ((flags & _ack) != 0 && (_acknowledged || type != _update))) {
      throw FormatException(
        tr('잘못된 암호화 스트림 응답이에요.', 'The encrypted stream reply is invalid.'),
      );
    }
    _acknowledged |= (flags & _ack) != 0;
    final terminal = (flags & _fin) != 0;
    if (type == _update) {
      if (_sendWindow + length > _window || (terminal && _receivedFin)) {
        throw FormatException(
          tr('암호화 스트림 한도를 초과했어요.', 'The encrypted stream went over its limit.'),
        );
      }
      _sendWindow += length;
      _credit?.complete();
      _credit = null;
    } else {
      if (length > _receiveWindow || _receivedFin) {
        throw FormatException(
          tr('암호화 데이터 한도를 초과했어요.', 'The encrypted data went over its limit.'),
        );
      }
      _receiveWindow -= length;
    }
    _receivedFin |= terminal;
    if (data.isEmpty && !terminal) return;
    _delivery = _delivery
        .then<void>((_) async {
          if (_closed) return;
          if (data.isNotEmpty) {
            socket.add(data);
            await socket.flush();
            if (_closed) return;
            _consumed += data.length;
            if (!_receivedFin && _consumed >= _window ~/ 2) {
              final increment = _consumed;
              _consumed = 0;
              _receiveWindow += increment;
              await session._write(_update, 0, id, increment);
            }
          }
          if (terminal && !_closed) {
            await socket.close();
            if (_sentFin) session.forget(id);
          }
        })
        .catchError((Object _) => _reset());
  }

  void _reset() {
    if (_closed) return;
    session.forget(id);
    if (!session.closed) {
      unawaited(session._write(_update, _rst, id, 0).catchError((Object _) {}));
    }
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    _credit?.complete();
    _credit = null;
    unawaited(_subscription?.cancel());
    socket.destroy();
  }
}
