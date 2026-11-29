import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/protocol.dart';

void main() {
  test('reads manual codes, browser links, and direct Android QR links', () {
    final manual = PairInvite.read('7kq2-m9xd-h4tp', '192.168.10.5:8810');
    expect(manual.origin.toString(), 'http://192.168.10.5:8810');
    expect(manual.credential, '7KQ2M9XDH4TP');
    final web = PairInvite.read(
      'https://maus.example/pair#code=7KQ2-M9XD-H4TP',
    );
    expect(web.origin.toString(), 'https://maus.example');
    final qr = PairInvite.read(
      'openmausbot://pair?address=192.168.1.8&port=8810&code=123456&name=Test%20Mac',
    );
    expect(qr.origin.port, 8810);
    expect(qr.label, 'Test Mac');
    expect(qr.credential, '123456');
  });

  test('rejects relay downgrade, public HTTP and embedded credentials', () {
    expect(
      () => PairInvite.read(
        'openmausbot://pair?address=192.168.1.8:8810&code=123456&e2e=ignored',
      ),
      throwsFormatException,
    );
    expect(
      () => PairInvite.read('123456', 'http://example.com'),
      throwsFormatException,
    );
    expect(
      () => PairInvite.read('123456', 'https://owner@example.com'),
      throwsFormatException,
    );
  });

  test(
    'preserves SSE ids across chunk splits and ignores malformed data',
    () async {
      final encoded = utf8.encode(
        ': keepalive\r\nid: 33\r\ndata: {"kind":\r\ndata: "message"}\r\n\r\n'
        'id: 34\ndata: not-json\n\nid: 35\ndata: {"kind":"message.patch"}\n\n',
      );
      final events = await decodeEvents(
        Stream.fromIterable([
          encoded.sublist(0, 23),
          encoded.sublist(23, 68),
          encoded.sublist(68),
        ]),
      ).toList();
      expect(events.map((frame) => frame.id), ['33', '35']);
      expect(events.map((frame) => frame.data['kind']), [
        'message',
        'message.patch',
      ]);
    },
  );

  test('decodes named SSE and UTF-8 across individual byte chunks', () async {
    final bytes = utf8.encode(
      'event: patch\r\nid: stream:19\r\ndata: {"text":"한글 🌟"}\r\n\r\n'
      ': keepalive\r\ndata: {"kind":"ping"}\r\n\r\n'
      'id: stream:20\r\ndata: {"text":"unfinished"}',
    );
    final frames = await decodeEvents(
      Stream.fromIterable(bytes.map((byte) => [byte])),
    ).toList();
    expect(frames.map((frame) => frame.event), ['patch', null]);
    expect(frames.map((frame) => frame.id), ['stream:19', null]);
    expect(frames.first.data, {'text': '한글 🌟'});
    expect(frames.last.data, {'kind': 'ping'});
  });

  test('preserves HTTP error details and stops at redirects', () async {
    final source = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => source.close(force: true));
    addTearDown(() => target.close(force: true));
    var redirectedRequests = 0;
    target.listen((request) async {
      redirectedRequests++;
      await request.response.close();
    });
    source.listen((request) async {
      final response = request.response;
      if (request.uri.path == '/api/redirect') {
        response.statusCode = 302;
        response.headers.set(
          'location',
          'http://127.0.0.1:${target.port}/api/receiver',
        );
      } else {
        response.statusCode = 409;
        response.headers.contentType = ContentType.json;
        response.write(
          '{"error":{"message":"inactive call","code":-32001},"activeCall":false}',
        );
      }
      await response.close();
    });
    final api = MausApi(
      Uri.parse('http://127.0.0.1:${source.port}'),
      token: 'fixture-token',
    );
    addTearDown(api.close);
    await expectLater(
      api.call('GET', '/api/redirect'),
      throwsA(isA<ApiError>().having((error) => error.status, 'status', 302)),
    );
    expect(redirectedRequests, 0);
    await expectLater(
      api.call('POST', '/api/conflict'),
      throwsA(
        isA<ApiError>()
            .having((error) => error.status, 'status', 409)
            .having((error) => error.detail, 'detail', 'inactive call')
            .having((error) => error.code, 'code', -32001)
            .having((error) => error.body?['activeCall'], 'activeCall', false),
      ),
    );
  });

  test(
    'uses one-time pairing, scoped token, replay cursor, and raw upload',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <Json>[];
      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      server.listen((request) async {
        final path = request.uri.path;
        final bytes = await request.fold<List<int>>(
          [],
          (buffer, part) => buffer..addAll(part),
        );
        requests.add({
          'path': path,
          'auth': request.headers.value('authorization'),
          'cursor': request.headers.value('last-event-id'),
          'mime': request.headers.contentType?.mimeType,
          'body': bytes,
        });
        final response = request.response;
        response.headers.contentType = ContentType.json;
        if (path == '/api/pair') {
          response.write(
            jsonEncode({'token': 'test-token', 'serverName': 'Fixture'}),
          );
        } else if (path == '/api/events') {
          response.headers.set('content-type', 'text/event-stream');
          response.write(
            'data: {"kind":"hello","resumed":true,"cursor":"new:43"}\n\n'
            'id: new:44\ndata: {"kind":"message.patch","message":{"id":"m1","text":"hi"}}\n\n',
          );
        } else if (path == '/api/attachments') {
          response.statusCode = 201;
          response.write(jsonEncode({'path': '/fixture/attachment.png'}));
        } else if (path == '/api/attachments/attachment.png') {
          response.headers.contentType = ContentType('image', 'png');
          response.add([1, 2, 3]);
        } else {
          response.write('{}');
        }
        await response.close();
      });

      final paired = await MausApi.pair(
        PairInvite.read('123456', origin.toString()),
      );
      expect(paired.name, 'Fixture');
      final api = MausApi(paired.origin, token: paired.token);
      addTearDown(api.close);
      final frames = await api.events('old:42').toList();
      expect(frames.last.data['message']['text'], 'hi');
      await api.call(
        'POST',
        '/api/bots/bot/messages',
        body: {'text': 'hi', 'threadId': 'thread', 'sendId': requestId()},
      );
      await api.call(
        'POST',
        '/api/threads/thread/respond',
        body: {'requestId': 'pending', 'behavior': 'answer', 'message': 'yes'},
      );
      final uploaded = await api.uploadImage(
        'image/png',
        Uint8List.fromList([1, 2, 3]),
      );
      expect(await api.readImage(uploaded['path']), [1, 2, 3]);

      final pairBody = jsonDecode(utf8.decode(requests.first['body']));
      expect(pairBody['credential'], '123456');
      expect(pairBody['pairRequestId'], matches(r'^[a-f0-9-]{36}$'));
      expect(requests.first['auth'], isNull);
      expect(requests[1]['cursor'], 'old:42');
      expect(
        requests.skip(1).map((req) => req['auth']),
        everyElement('Bearer test-token'),
      );
      expect(requests[4]['mime'], 'image/png');
      expect(requests[4]['body'], [1, 2, 3]);
    },
  );
}
