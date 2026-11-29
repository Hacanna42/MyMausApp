import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/remote/desktop_socket.dart';
import 'package:mymausbot/remote/local_vm_control.dart';
import 'package:mymausbot/remote/rfb.dart';
import 'package:mymausbot/remote/zrle.dart';

const _bot = 'qa';
const _thread = 'run-1';
const _lease = 'fixture-control-lease';
const _proxy = '/api/desktop-viewer/local/shared/websockify';
const _password = 'test-vnc';
const _relayId = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef';

String _socketPath(String lease) => Uri(
  path: _proxy,
  queryParameters: {
    'botId': _bot,
    'threadId': _thread,
    'controlLeaseId': lease,
  },
).toString();

LocalVmSocketTarget _target(Json response) => localVmSocketTarget(
  response,
  botId: _bot,
  threadId: _thread,
  lease: _lease,
);

void main() {
  test(
    'viewer targets stay on the authorized proxy and preserve lease scope',
    () {
      expect(
        _target({'socketPath': _socketPath(_lease)}).route.toString(),
        _socketPath(_lease),
      );
      const relayId = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef';
      final relay = _target({
        'joinUrl':
            '/vps-viewer/$relayId/vnc.html#password=test-vnc&path=ignored',
      });
      expect(relay.route.path, '/vps-viewer/$relayId/websockify');
      expect(relay.password, _password);
      expect(
        () => _target({'socketPath': _socketPath('another-lease')}),
        throwsFormatException,
      );
      expect(
        () => _target({
          'socketPath': 'https://example.test${_socketPath(_lease)}',
        }),
        throwsFormatException,
      );
      expect(
        () =>
            _target({'joinUrl': '//example.test/vps-viewer/$relayId/vnc.html'}),
        throwsFormatException,
      );
    },
  );

  test('VNC challenge uses bit-reversed password bytes and DES ECB', () {
    // Bit-reversed bytes of the DES key 133457799BBCDFF1.
    final password = String.fromCharCodes([
      0xc8,
      0x2c,
      0xea,
      0x9e,
      0xd9,
      0x3d,
      0xfb,
      0x8f,
    ]);
    const block = [0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef];
    const cipher = [0x85, 0xe8, 0x13, 0x54, 0x0f, 0x0a, 0xb4, 0x05];
    expect(
      vncChallengeResponse(password, Uint8List.fromList([...block, ...block])),
      [...cipher, ...cipher],
    );
  });

  test(
    'ZRLE writes edge tiles and reuses the zlib stream across rectangles',
    () {
      final encoder = RawZLibFilter.deflateFilter();
      Uint8List compress(List<int> tileData) {
        encoder.process(tileData, 0, tileData.length);
        final bytes = BytesBuilder();
        for (
          var chunk = encoder.processed();
          chunk != null;
          chunk = encoder.processed()
        ) {
          bytes.add(chunk);
        }
        return bytes.takeBytes();
      }

      final decoder = ZrleDecoder();
      final pixels = Uint8List(67 * 4 * 4);
      List<int> pixel(int x, int y) =>
          pixels.sublist((67 * y + x) * 4, (67 * y + x + 1) * 4);
      decoder.paint(
        compress([
          2,
          7,
          8,
          9,
          21,
          22,
          23,
          ...List<int>.filled(8, 0x80),
          ...List<int>.filled(8, 0x08),
          0,
          40,
          41,
          42,
          50,
          51,
          52,
        ]),
        pixels,
        67,
        x: 1,
        y: 1,
        width: 65,
        height: 2,
      );
      expect(pixel(1, 1), [21, 22, 23, 255]);
      expect(pixel(2, 1), [7, 8, 9, 255]);
      expect(pixel(1, 2), [7, 8, 9, 255]);
      expect(pixel(5, 2), [21, 22, 23, 255]);
      expect(pixel(65, 1), [40, 41, 42, 255]);
      expect(pixel(65, 2), [50, 51, 52, 255]);
      expect(pixel(66, 2), [0, 0, 0, 0]);

      decoder.paint(
        compress([130, 7, 8, 9, 21, 22, 23, 129, 3, 0, 1]),
        pixels,
        67,
        x: 1,
        y: 1,
        width: 3,
        height: 2,
      );
      expect(pixel(1, 2), [21, 22, 23, 255]);
      expect(pixel(2, 2), [7, 8, 9, 255]);
      expect(pixel(3, 2), [21, 22, 23, 255]);
      decoder.paint(
        compress([128, 7, 8, 9, 191, 1, 40, 41, 42]),
        pixels,
        67,
        x: 1,
        y: 0,
        width: 65,
        height: 3,
      );
      expect(pixel(64, 2), [7, 8, 9, 255]);
      expect(pixel(65, 2), [40, 41, 42, 255]);
    },
  );

  test(
    'ZRLE rejects overflowing runs, incomplete palettes and oversized decoded data',
    () {
      for (final tile in <List<int>>[
        [128, 1, 2, 3, 1],
        [2, 1, 2, 3, 4],
        [127],
        List<int>.filled(4096, 0),
      ]) {
        final zipped = Uint8List.fromList(zlib.encode(tile));
        expect(
          () => ZrleDecoder().paint(
            zipped,
            Uint8List(4),
            1,
            x: 0,
            y: 0,
            width: 1,
            height: 1,
          ),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'a viewer cannot send the paired credential through an HTTP redirect',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <String>[];
      server.listen((request) async {
        requests.add(request.uri.path);
        if (request.uri.path == _proxy) {
          request.response.statusCode = 302;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            '/redirected',
          );
        }
        await request.response.close();
      });
      final api = MausApi(
        Uri.parse('http://127.0.0.1:${server.port}'),
        token: 'qa-token',
      );
      addTearDown(api.close);
      final target = _target({'socketPath': _socketPath(_lease)});
      await expectLater(
        openLocalVmSocket(api, target),
        throwsA(isA<ApiError>()),
      );
      expect(requests, [_proxy]);
    },
  );

  for (final surface in DesktopSurface.values) {
    test(
      '${surface.name} control opens a scoped viewer, sends input and releases',
      () async {
        final remote = surface == DesktopSurface.remote;
        final socketPath = remote ? '/vps-viewer/$_relayId/websockify' : _proxy;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final requests = <String>[];
        final rfb = Completer<void>();
        String? activeLease;
        server.listen((request) async {
          try {
            expect(
              request.headers.value(HttpHeaders.authorizationHeader),
              'Bearer qa-token',
            );
            if (!remote || request.uri.path != socketPath) {
              expect(request.uri.queryParameters['threadId'], _thread);
            }
            switch (request.uri.path) {
              case '/api/bots/qa/computer/control':
                final body = object(
                  jsonDecode(await utf8.decoder.bind(request).join()),
                )!;
                final action = field(body, 'action');
                requests.add(action!);
                if (action == 'take') {
                  activeLease = field(body, 'controlLeaseId');
                  await _response(request, {'owned': true});
                } else if (remote && action == 'check') {
                  expect(body['controlLeaseId'], activeLease);
                  await _response(request, {'owned': true});
                } else {
                  expect(action, 'release');
                  expect(body['controlLeaseId'], activeLease);
                  await _response(request, {'released': true});
                }
              case final path when path == '/api/bots/qa/${surface.route}/join':
                requests.add('join');
                expect(
                  request.uri.queryParameters['controlLeaseId'],
                  activeLease,
                );
                await _response(
                  request,
                  remote
                      ? {
                          'joinUrl':
                              '/vps-viewer/$_relayId/vnc.html#password=$_password',
                        }
                      : {
                          'socketPath': _socketPath(activeLease!),
                          'password': _password,
                        },
                );
              case final path when path == socketPath:
                requests.add('upgrade');
                if (!remote) {
                  expect(
                    request.uri.queryParameters['controlLeaseId'],
                    activeLease,
                  );
                }
                final socket = await WebSocketTransformer.upgrade(
                  request,
                  protocolSelector: (values) =>
                      values.contains('binary') ? 'binary' : null,
                );
                addTearDown(socket.close);
                await _serveDesktop(socket);
                rfb.complete();
              default:
                fail('Unexpected path ${request.uri.path}');
            }
          } catch (error, stack) {
            if (!rfb.isCompleted) rfb.completeError(error, stack);
          }
        });
        final api = MausApi(
          Uri.parse('http://127.0.0.1:${server.port}'),
          token: 'qa-token',
        );
        addTearDown(api.close);
        final control = LocalVmControl(api, _bot, _thread, surface: surface);
        addTearDown(control.close);
        final session = await control.connect();
        final frames = StreamIterator(session.viewer.frames(session.password));
        addTearDown(frames.cancel);
        expect(await frames.moveNext(), true);
        expect(frames.current.width, 2);
        expect(frames.current.height, 1);
        expect(frames.current.pixels, [11, 22, 33, 255, 44, 55, 66, 255]);
        session.viewer.pointer(1, 0, 1);
        session.viewer.pressKey(0x61, modifiers: [0xffe3, 0xffe1]);
        session.viewer.pressKey(0x0100ac00);
        expect(await frames.moveNext(), true);
        expect(frames.current.pixels, [11, 22, 33, 255, 11, 22, 33, 255]);
        expect(await frames.moveNext(), true);
        expect(frames.current.pixels, [9, 151, 45, 255, 9, 151, 45, 255]);
        expect(await frames.moveNext(), true);
        expect(frames.current.pixels, [10, 12, 14, 255, 20, 22, 24, 255]);
        await rfb.future;
        await control.close();
        await control.close();
        expect(requests, [
          'take',
          if (remote) 'check',
          'join',
          'upgrade',
          'release',
        ]);
      },
    );
  }

  test(
    'closing during a pending take releases the grant without opening a viewer',
    () async {
      final api = _PendingTake();
      addTearDown(api.close);
      final control = LocalVmControl(api, _bot, _thread);
      final connection = expectLater(
        control.connect(),
        throwsA(isA<ApiError>()),
      );
      final closing = control.close();
      api.take.complete({'owned': true});
      await connection;
      await closing;
      expect(api.actions.map((body) => body['action']), ['take', 'release']);
      expect(
        api.actions.first['controlLeaseId'],
        api.actions.last['controlLeaseId'],
      );
    },
  );
}

Future<void> _response(HttpRequest request, Json body) async {
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(body));
  await request.response.close();
}

Future<void> _serveDesktop(WebSocket socket) async {
  final stream = StreamIterator(socket);
  Future<List<int>> take() async {
    expect(await stream.moveNext(), true);
    return stream.current as List<int>;
  }

  try {
    socket.add(ascii.encode('RFB 003.'));
    socket.add(ascii.encode('008\n'));
    expect(ascii.decode(await take()), 'RFB 003.008\n');
    socket.add([1, 2]);
    expect(await take(), [2]);
    final challenge = Uint8List.fromList(List.filled(16, 0x5a));
    socket.add(challenge);
    expect(await take(), vncChallengeResponse(_password, challenge));
    socket.add([0, 0, 0, 0]);
    expect(await take(), [1]);
    socket.add(
      (ByteData(24)
            ..setUint16(0, 2)
            ..setUint16(2, 1))
          .buffer
          .asUint8List(),
    );
    expect(await take(), [
      0,
      0,
      0,
      0,
      32,
      24,
      0,
      1,
      0,
      255,
      0,
      255,
      0,
      255,
      0,
      8,
      16,
      0,
      0,
      0,
    ]);
    final encodings = ByteData.sublistView(Uint8List.fromList(await take()));
    expect(encodings.getUint16(2), 5);
    expect(encodings.getInt32(4), 1);
    expect(encodings.getInt32(8), 16);
    expect(await take(), [3, 0, 0, 0, 0, 0, 0, 2, 0, 1]);
    socket.add([
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      0,
      0,
      2,
      0,
      1,
      0,
      0,
      0,
      0,
      11,
      22,
      33,
      0,
      44,
      55,
      66,
      0,
    ]);
    expect(await take(), [5, 1, 0, 1, 0, 0]);
    expect(await take(), [4, 1, 0, 0, 0, 0, 0xff, 0xe3]);
    expect(await take(), [4, 1, 0, 0, 0, 0, 0xff, 0xe1]);
    expect(await take(), [4, 1, 0, 0, 0, 0, 0, 0x61]);
    expect(await take(), [4, 0, 0, 0, 0, 0, 0, 0x61]);
    expect(await take(), [4, 0, 0, 0, 0, 0, 0xff, 0xe1]);
    expect(await take(), [4, 0, 0, 0, 0, 0, 0xff, 0xe3]);
    expect(await take(), [4, 1, 0, 0, 1, 0, 0xac, 0]);
    expect(await take(), [4, 0, 0, 0, 1, 0, 0xac, 0]);
    expect(await take(), [3, 1, 0, 0, 0, 0, 0, 2, 0, 1]);
    socket.add([0, 0, 0, 1, 0, 1, 0, 0, 0, 1, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0]);
    // Two Z_SYNC_FLUSH fragments from one Python zlib stream.
    for (final compressed in const [
      [120, 156, 98, 228, 156, 174, 11, 0, 0, 0, 255, 255],
      [98, 224, 226, 225, 19, 17, 147, 0, 0, 0, 0, 255, 255],
    ]) {
      expect(await take(), [3, 1, 0, 0, 0, 0, 0, 2, 0, 1]);
      socket.add([
        0, 0, 0, 1, // FramebufferUpdate, one rectangle.
        0, 0, 0, 0, 0, 2, 0, 1, 0, 0, 0, 16, // Two pixels in ZRLE.
        0, 0, 0, compressed.length,
        ...compressed,
      ]);
    }
  } finally {
    await stream.cancel();
  }
}

class _PendingTake extends MausApi {
  _PendingTake() : super(Uri.parse('https://example.test'));
  final take = Completer<Json>();
  final actions = <Json>[];

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    expect(path, '/api/bots/qa/computer/control');
    actions.add(body!);
    return body['action'] == 'take' ? take.future : {'released': true};
  }
}
