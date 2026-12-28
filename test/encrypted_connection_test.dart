import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/connection/encrypted_session.dart';
import 'package:mymausbot/connection/link_path.dart';
import 'package:mymausbot/connection/noise.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/workspace.dart';

// The public P-256 base point. This test only exercises descriptor parsing.
const _point =
    'BGsX0fLhLEJH-Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT-NC4v4af5uO5-tKfA-eFivOM1drMV7Oy7ZAaDe_UfU';
final _host = wireBase64(List.filled(16, 5));
final _pairingToken = 'omb_pair_${'a' * 43}';

String _descriptor(Json data) => wireBase64(utf8.encode(jsonEncode(data)));

PairInvite _invite(
  String descriptor, {
  String address = 'relay-only.invalid:443',
}) => PairInvite.read(
  Uri(
    scheme: 'openmausbot',
    host: 'pair',
    queryParameters: {
      'address': address,
      'token': _pairingToken,
      'name': 'Test Mac',
      'e2e': descriptor,
    },
  ).toString(),
);

void main() {
  test('relay-only QR persists its pinned identity and survives a rename', () {
    final invite = _invite(
      _descriptor({
        'v': 1,
        'k': _point,
        'h': _host,
        'r': ['relay1.openmausbot.com'],
      }),
    );
    final route = invite.encrypted!;
    expect(invite.label, 'Test Mac');
    expect(route.direct, isEmpty);
    expect(route.relays, ['relay1.openmausbot.com']);
    final restored = Connection.fromJson(
      Connection(
        invite.origin,
        invite.label,
        'test-token',
        encrypted: route,
      ).withName('Renamed').toJson(),
    )!;
    expect(restored.origin, invite.origin);
    expect(restored.name, 'Renamed');
    expect(restored.encrypted!.toJson(), route.toJson());
  });

  test('rejects untrusted relay nodes, future formats and pin rotation', () {
    Map<String, dynamic> data(Object version, String host) => {
      'v': version,
      'k': _point,
      'h': _host,
      'r': [host],
    };
    expect(
      () => _invite(_descriptor(data(2, 'relay1.openmausbot.com'))),
      throwsFormatException,
    );
    expect(
      () => _invite(_descriptor(data(1, 'relay1.example.com'))),
      throwsFormatException,
    );
    final route = _invite(
      _descriptor(data(1, 'relay1.openmausbot.com')),
    ).encrypted!;
    final altered = wireBytes(_point)..[5] ^= 1;
    expect(
      () => route.updated({'v': 1, 'k': wireBase64(altered)}, []),
      throwsFormatException,
    );
  });

  test(
    'uses QR fallback hosts and keeps a manually entered private address pinned',
    () {
      final qr = Uri(
        scheme: 'openmausbot',
        host: 'pair',
        queryParameters: {
          'address': 'relay-only.invalid:8810',
          'token': _pairingToken,
          'hosts': 'host.example.ts.net,100.75.10.5,untrusted.example',
          'e2e': _descriptor({'v': 1, 'k': _point}),
        },
      );
      final invite = PairInvite.read(qr.toString());
      expect(invite.encrypted!.direct.map((uri) => uri.toString()), [
        'http://host.example.ts.net:8810',
        'http://100.75.10.5:8810',
      ]);
      final preferred = invite.withDirectAddress('100.75.10.6').encrypted!;
      final persisted = Connection.fromJson(
        Connection(
          invite.origin,
          'Test',
          'token',
          encrypted: preferred,
        ).toJson(),
      )!;
      final refreshed = persisted.encrypted!.updated({'v': 1, 'k': _point}, []);
      expect(refreshed.direct.map((uri) => uri.toString()), [
        'http://100.75.10.6:8810',
      ]);
      expect(refreshed.identity, invite.origin);
      expect(
        () => invite.withDirectAddress('http://public.example:8810'),
        throwsFormatException,
      );
    },
  );

  test('a close before authentication does not confirm removal', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(
        request,
        protocolSelector: (_) => 'omb-e2e.v1',
      );
      socket.listen((_) => unawaited(socket.close(4001)));
    });
    final invite = _invite(
      _descriptor({'v': 1, 'k': _point}),
      address: '127.0.0.1:${server.port}',
    );
    final store = Workspace(cacheChats: false);
    addTearDown(store.dispose);
    final failure = Completer<PairingLinkFailure>();
    store.addListener(() {
      if (store.pairingLinkFailure case final value?
          when !failure.isCompleted) {
        failure.complete(value);
      }
    });
    await store.choose(
      Connection(
        invite.origin,
        'Test Mac',
        'omb_device_${'a' * 43}',
        encrypted: invite.encrypted,
      ),
    );
    expect(
      await failure.future.timeout(const Duration(seconds: 5)),
      PairingLinkFailure.unverified,
    );
    expect(store.nextRetryAt, isNull);
  });

  final fixture = Platform.environment['MYMAUS_E2E_FIXTURE'];
  group('public protocol fixture', skip: fixture == null, () {
    late Process server;
    late Json info;

    setUpAll(() async {
      server = await Process.start('node', [fixture!, '--exit-with-stdin']);
      server.stderr.drain<void>();
      info = object(
        jsonDecode(
          await server.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .first
              .timeout(const Duration(seconds: 10)),
        ),
      )!;
    });
    tearDownAll(() async {
      await server.stdin.close();
      await server.exitCode;
    });

    test(
      'encrypted HTTP requests share a session and receive the full response',
      () async {
        final unavailable = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final port = unavailable.port;
        await unavailable.close();
        final qr = _invite(
          _descriptor({'v': 1, 'k': info['k']}),
          address: '127.0.0.1:${info['port']}',
        ).withDirectAddress('127.0.0.1:$port');
        final api = MausApi.forConnection(
          Connection(
            qr.origin,
            'Test',
            info['deviceToken'],
            encrypted: qr.encrypted,
          ),
        );
        addTearDown(api.close);
        final other = api.fork();
        addTearDown(other.close);
        expect(api.activePath, isNull);
        final results = await Future.wait([
          api.call('GET', '/api/health'),
          other.call('GET', '/api/health'),
          api.checkEncryptedLink(),
        ]);
        expect(results, [
          {'ok': true},
          {'ok': true},
          LinkPath.direct,
        ]);
        expect(api.activePath, LinkPath.direct);
        expect(other.activePath, LinkPath.direct);
        expect(api.linkAttempts.map((attempt) => attempt.outcome), [
          LinkAttemptOutcome.connected,
          LinkAttemptOutcome.failed,
        ]);
        expect(other.linkAttempts, api.linkAttempts);
      },
    );

    test(
      'relayed records transfer a file across the initial flow control window',
      () async {
        final front = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => front.close(force: true));
        final admission = Completer<Json>();
        WebSocket? computer;
        WebSocket? simulatedRelay;
        StreamSubscription<dynamic>? fromComputer;
        StreamSubscription<dynamic>? fromPhone;
        addTearDown(() async {
          await simulatedRelay?.close();
          await computer?.close();
        });
        front.listen((request) async {
          final phone = simulatedRelay = await WebSocketTransformer.upgrade(
            request,
            protocolSelector: (_) => 'omb-relay.v1',
          );
          final upstream = computer = await WebSocket.connect(
            info['relayTransport'],
            protocols: ['omb-e2e.v1'],
          );
          fromComputer = upstream.listen((message) {
            if (phone.readyState == WebSocket.open) phone.add(message);
          });
          fromPhone = phone.listen((message) {
            if (!admission.isCompleted) {
              admission.complete(object(jsonDecode(message as String))!);
              phone.add('{"t":"ready"}');
            } else if (upstream.readyState == WebSocket.open) {
              upstream.add(message);
            }
          });
        });
        final session = await EncryptedSession.dial(
          Uri.parse('ws://127.0.0.1:${front.port}/v1/phone'),
          key: wireBytes(info['k']),
          credential: info['deviceToken'],
          hostId: wireBytes(_host),
        );
        addTearDown(session.close);
        expect(session.path, LinkPath.relay);
        final hello = await admission.future;
        expect(hello['t'], 'phone');
        expect(hello['hid'], _host);
        expect(
          hello['adm'],
          wireBase64(
            await relayAdmission(info['deviceToken'], wireBytes(_host)),
          ),
        );
        expect(jsonEncode(hello), isNot(contains(info['deviceToken'])));

        final socket = await session.connect();
        addTearDown(socket.destroy);
        final http = HttpClient()
          ..connectionFactory = (_, _, _) async =>
              ConnectionTask.fromSocket(Future.value(socket), socket.destroy);
        addTearDown(() => http.close(force: true));
        addTearDown(() async {
          await fromPhone?.cancel();
          await fromComputer?.cancel();
        });
        const count = 3 * 1024 * 1024;
        final request = await http.getUrl(
          Uri.parse('http://interop.invalid/bytes?n=$count'),
        );
        final response = await request.close();
        expect(response.statusCode, 200);
        final data = await response.fold(
          BytesBuilder(copy: false),
          (buffer, bytes) => buffer..add(bytes),
        );
        expect(data.length, count);
        expect(
          sha256.convert(data.takeBytes()).toString(),
          'a1feacf0d812ba4d0b0e463ed45bbd583cea1de55c54693116754b30b5794745',
        );
      },
    );

    group('keepalive', () {
      // The computer's records reach the phone at [rate] bytes a second, or
      // not at all once [mute] completes.
      Future<ServerSocket> link({required int rate, Future<void>? mute}) async {
        final front = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        var muted = false;
        unawaited(mute?.then((_) => muted = true));
        front.listen((phone) async {
          final computer = await Socket.connect(
            InternetAddress.loopbackIPv4,
            info['port'],
          );
          addTearDown(phone.destroy);
          addTearDown(computer.destroy);
          phone.listen(computer.add, onError: (Object _) {});
          late final StreamSubscription<List<int>> records;
          records = computer.listen((data) async {
            records.pause();
            for (var at = 0; at < data.length; at += 4096) {
              final end = (at + 4096).clamp(0, data.length);
              if (!muted) phone.add(data.sublist(at, end));
              await Future<void>.delayed(
                Duration(microseconds: (end - at) * 1000000 ~/ rate),
              );
            }
            records.resume();
          }, onError: (Object _) {});
        });
        return front;
      }

      Future<EncryptedSession> dial(ServerSocket front) =>
          EncryptedSession.dial(
            Uri.parse('ws://127.0.0.1:${front.port}/v1/e2e'),
            key: wireBytes(info['k']),
            credential: info['deviceToken'],
            pingEvery: const Duration(milliseconds: 400),
            pongWithin: const Duration(milliseconds: 200),
          );

      test('a file on a slow line outlasts the answer to a ping', () async {
        final front = await link(rate: 512 * 1024);
        addTearDown(front.close);
        final session = await dial(front);
        addTearDown(session.close);
        final socket = await session.connect();
        addTearDown(socket.destroy);
        const count = 1536 * 1024;
        socket.write(
          'GET /bytes?n=$count HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n',
        );
        var received = 0;
        await for (final chunk in socket) {
          received += chunk.length;
        }
        expect(received, greaterThan(count));
        expect(session.closed, isFalse);
      });

      test('a link gone quiet still closes', () async {
        final mute = Completer<void>();
        final front = await link(rate: 1 << 30, mute: mute.future);
        addTearDown(front.close);
        final session = await dial(front);
        addTearDown(session.close);
        // Answered pings keep an idle link open.
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        expect(session.closed, isFalse);
        mute.complete();
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        expect(session.closed, isTrue);
      });
    });

    test(
      'a structurally valid response from the wrong key fails closed',
      () async {
        await expectLater(
          EncryptedSession.dial(
            Uri.parse(info['wrongKey']),
            key: wireBytes(info['k']),
            credential: info['deviceToken'],
          ),
          throwsFormatException,
        );
      },
    );
  });
}
