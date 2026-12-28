import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/chat/transcript.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/workspace.dart';

const _emulatorHost = '10.0.2.2';
const _wait = Duration(seconds: 15);

// Keep the phone's non-loopback Host header, so no request accidentally gets
// the server owner's loopback privileges. Only the socket address is changed.
class _QaHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = (_) => 'DIRECT';
    client.connectionFactory = (uri, _, _) => Socket.startConnect(
      uri.host == _emulatorHost ? '127.0.0.1' : uri.host,
      uri.port,
    );
    return client;
  }
}

Matcher _status(int status) => throwsA(
  isA<ApiError>().having((failure) => failure.status, 'HTTP status', status),
);

Future<Json> _next(
  StreamIterator<EventFrame> events,
  bool Function(Json) match,
) async {
  while (await events.moveNext()) {
    final frame = events.current.data;
    if (match(frame)) return frame;
  }
  throw StateError(
    'OpenMausBot ended the event stream before the expected frame',
  );
}

Conversation _mainChat(Json bot) =>
    Conversation(bot['id'], bot['mainThreadId'], bot['name'], room: false);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final configuredOrigin = Platform.environment['MYMAUS_QA_ORIGIN'];
  group('isolated OpenMausBot server', skip: configuredOrigin == null, () {
    late MausApi owner;
    late MausApi phone;
    late Uri phoneOrigin;
    late Connection connection;
    late Conversation echo;
    late Conversation cards;
    late Conversation approvals;

    Future<Json> mint({required bool client}) => owner.call(
      'POST',
      '/api/auth/pairing',
      body: {
        'label': 'MyMaus contract QA',
        'ttlMs': 600000,
        if (client) 'scopes': ['client'],
      },
    );

    setUpAll(() async {
      final origin = Uri.parse(configuredOrigin!);
      if (origin.scheme != 'http' ||
          origin.host != '127.0.0.1' ||
          !origin.hasPort ||
          origin.port < 1024 ||
          {8799, 8800, 8810, 8811}.contains(origin.port) ||
          origin.toString() != origin.origin) {
        throw ArgumentError('Use the loopback origin from tools/qa-server.sh');
      }
      final original = HttpOverrides.current;
      HttpOverrides.global = _QaHttpOverrides();
      addTearDown(() => HttpOverrides.global = original);
      owner = MausApi(origin);
      addTearDown(owner.close);
      phoneOrigin = origin.replace(host: _emulatorHost);
      final health = await owner.call('GET', '/api/health');
      expect(health['app'], 'openmausbot');
      printOnFailure('OpenMausBot server ${health['version']}');
      final roster = objects(
        (await owner.call(
          'GET',
          '/api/bots',
          query: {'messages': '0'},
        ))['bots'],
      );
      echo = _mainChat(roster.singleWhere((bot) => bot['name'] == 'QA Echo'));
      cards = _mainChat(roster.singleWhere((bot) => bot['name'] == 'QA Cards'));
      approvals = _mainChat(
        roster.singleWhere(
          (bot) => bot['name'] == 'QA Approvals',
          orElse: () => throw StateError('Start the QA server with OMB_SRC'),
        ),
      );
      final invite = await mint(client: false);
      // The CLI fixture sets the companion name on the isolated service.
      expect(invite['serverName'], 'MyMaus QA');
      connection = await MausApi.pair(
        PairInvite.read(invite['code'], phoneOrigin.origin),
      );
      expect(connection.deviceId, isNotEmpty);
      phone = MausApi.forConnection(connection);
      addTearDown(phone.close);
      await expectLater(
        MausApi.pair(PairInvite.read(invite['code'], phoneOrigin.origin)),
        _status(401),
      );
    });

    test(
      'pairing replay is scoped to one request and client access remains read-limited',
      () async {
        final unauthenticated = MausApi(phoneOrigin);
        addTearDown(unauthenticated.close);
        await expectLater(
          unauthenticated.call('GET', '/api/bots'),
          _status(403),
        );
        final invite = await mint(client: true);
        final request = {
          'credential': invite['credential'],
          'deviceName': 'MyMaus QA client scope',
          'pairRequestId': requestId(),
        };
        final first = await unauthenticated.call(
          'POST',
          '/api/pair',
          body: request,
        );
        final retry = await unauthenticated.call(
          'POST',
          '/api/pair',
          body: request,
        );
        expect(retry['token'] == first['token'], isTrue);
        expect(retry['device']['id'], first['device']['id']);
        final client = MausApi(phoneOrigin, token: first['token']);
        addTearDown(client.close);
        expect(
          objects(
            (await client.call(
              'GET',
              '/api/bots',
              query: {'messages': '0'},
            ))['bots'],
          ).map((bot) => bot['id']),
          contains(echo.id),
        );
        for (final change in [
          {'chiefOfStaff': true},
          {'mainThreadChoice': echo.thread},
        ]) {
          await expectLater(
            client.call('PATCH', echo.path, body: change),
            _status(403),
          );
        }
        expect(
          await phone.call('GET', '/api/instances'),
          contains('instances'),
        );
      },
    );

    test(
      'an accepted send replays real SSE and retries do not create duplicates',
      () async {
        // A whole-roster listener keeps these frames in the server's replay
        // buffer. With zero listeners the server can require a fresh snapshot.
        final initial = StreamIterator(phone.events(null));
        addTearDown(initial.cancel);
        expect(await initial.moveNext().timeout(_wait), isTrue);
        final hello = initial.current;
        expect(hello.data['kind'], 'hello');
        expect(hello.data['resumed'], isFalse);
        final cursor = field(hello.data, 'cursor')!;
        final sendId = requestId();
        final request = {
          'threadId': echo.thread,
          'sendId': sendId,
          'text': 'qa-think $sendId',
        };
        final path = '${echo.path}/messages';
        final accepted = await phone.call('POST', path, body: request);
        final duplicate = await phone.call('POST', path, body: request);
        expect(accepted['threadId'], echo.thread);
        expect(duplicate['message']['id'], accepted['message']['id']);
        await expectLater(
          phone.call('POST', path, body: {...request, 'text': 'different'}),
          _status(409),
        );

        final events = StreamIterator(phone.events(cursor));
        addTearDown(events.cancel);
        final resumed = await _next(
          events,
          (frame) => frame['kind'] == 'hello',
        ).timeout(_wait);
        expect(resumed['resumed'], isTrue);
        expect(resumed['cursor'], isNot(cursor));
        await initial.cancel();
        final userFrame = await _next(
          events,
          (frame) =>
              frame['kind'] == 'message' &&
              object(frame['message'])?['sendId'] == sendId,
        ).timeout(_wait);
        expect(userFrame['threadId'], echo.thread);
        expect(userFrame['message']['id'], accepted['message']['id']);
        expect(events.current.id, matches(r'^.+:\d+$'));
        for (final streamKind in ['reasoning_text', 'assistant_text']) {
          final delta = await _next(events, (frame) {
            final event = object(frame['event']);
            return frame['kind'] == 'runtime' &&
                event?['type'] == 'content.delta' &&
                event?['threadId'] == echo.thread &&
                event?['streamKind'] == streamKind;
          }).timeout(_wait);
          expect(delta['event']['delta'], isNotEmpty);
        }
        await _next(events, (frame) {
          final event = object(frame['event']);
          return frame['kind'] == 'runtime' &&
              event?['threadId'] == echo.thread &&
              event?['type'] == 'turn.completed';
        }).timeout(_wait);

        final page = await phone.call(
          'GET',
          '${echo.threadPath}/messages',
          query: {'limit': '40'},
        );
        final rows = objects(page['messages']);
        expect(rows.where((row) => row['sendId'] == sendId), hasLength(1));
        expect(
          rows.any(
            (row) =>
                row['role'] == 'bot' &&
                '${row['text']}'.contains('Thinking finished.'),
          ),
          isTrue,
        );
        expect(page, contains('activeLeafId'));
        final newest = await phone.call(
          'GET',
          '${echo.threadPath}/messages',
          query: {'limit': '1'},
        );
        final latest = objects(newest['messages']).single;
        final older = await phone.call(
          'GET',
          '${echo.threadPath}/messages',
          query: {'limit': '1', 'before': latest['id']},
        );
        expect(older['messages'], hasLength(1));
        expect(objects(older['messages']).single['id'], isNot(latest['id']));
        final around = await phone.call(
          'GET',
          '${echo.threadPath}/messages',
          query: {'limit': '8', 'around': accepted['message']['id']},
        );
        expect(
          objects(around['messages']).map((row) => row['id']),
          contains(accepted['message']['id']),
        );
      },
    );

    late Workspace store;
    Future<void> open(Conversation chat) async {
      FlutterSecureStorage.setMockInitialValues({});
      store = Workspace(cacheChats: false);
      addTearDown(store.dispose);
      final connected = Completer<void>();
      store.addListener(() {
        if (store.connected && !connected.isCompleted) connected.complete();
      });
      await store.choose(connection);
      await connected.future.timeout(_wait);
      await store.open(chat);
    }

    test(
      'Workspace answers a live question and sees the persisted card patch',
      () async {
        await open(cards);
        final pending = store.frames.firstWhere(
          (frame) =>
              frame['kind'] == 'message' &&
              frame['threadId'] == cards.thread &&
              object(object(frame['message'])?['card'])?['requestType'] ==
                  'question',
        );
        await store.send(cards, 'qa-ask', requestId());
        final message = object((await pending.timeout(_wait))['message'])!;
        final finished = store.frames.firstWhere((frame) {
          final event = object(frame['event']);
          return frame['kind'] == 'runtime' &&
              event?['threadId'] == cards.thread &&
              event?['type'] == 'turn.completed';
        });
        final patched = store.frames.firstWhere(
          (frame) =>
              frame['kind'] == 'message.patch' &&
              frame['threadId'] == cards.thread &&
              object(frame['message'])?['id'] == message['id'] &&
              object(object(frame['message'])?['card'])?['answeredText'] ==
                  'Mint',
        );
        await store.respond(
          cards,
          message['card']['requestId'],
          'answer',
          answer: 'Mint',
        );
        final [patch, _] = await Future.wait([
          patched,
          finished,
        ]).timeout(_wait);
        expect(patch['message']['card']['answered'], 'answer');
        expect(patch['message']['card']['answeredText'], 'Mint');
        expect(
          store.messages.singleWhere(
            (row) => row['id'] == message['id'],
          )['card']['answeredText'],
          'Mint',
        );
      },
    );

    test(
      'Workspace denies an approval and receives the settled card',
      () async {
        await open(approvals);
        final pending = store.frames.firstWhere(
          (frame) =>
              frame['kind'] == 'message' &&
              frame['threadId'] == approvals.thread &&
              object(object(frame['message'])?['card'])?['requestType'] ==
                  'permission',
        );
        await store.send(approvals, 'please', requestId());
        final message = object((await pending.timeout(_wait))['message'])!;
        final patched = store.frames.firstWhere(
          (frame) =>
              frame['kind'] == 'message.patch' &&
              frame['threadId'] == approvals.thread &&
              object(frame['message'])?['id'] == message['id'] &&
              object(object(frame['message'])?['card'])?['answeredBy'] != null,
        );
        await store.respond(approvals, message['card']['requestId'], 'deny');
        final patch = await patched.timeout(_wait);
        expect(patch['message']['card']['answered'], 'deny');
        expect(patch['message']['card']['answeredBy'], isA<Json>());
      },
    );

    test(
      'Workspace upload retry preserves the path and download preserves UTF-8 bytes',
      () async {
        await open(echo);
        final bytes = Uint8List.fromList(utf8.encode('MyMaus QA 첨부\n'));
        final uploadId = requestId();
        const name = 'qa-notes.txt';
        Future<String> upload() => store.uploadAttachment(
          kind: 'file',
          name: name,
          mime: 'text/plain',
          bytes: bytes,
          uploadId: uploadId,
        );
        final path = await upload();
        expect(await upload(), path);
        final id = requestId();
        await store.send(
          echo,
          'QA attachment\n${attachmentTag('file', path, name)}',
          id,
        );
        final message = store.messages.singleWhere(
          (row) => row['sendId'] == id,
        );
        final downloaded = await store.download(echo, message['id'], path);
        expect(downloaded.bytes, bytes);
        expect(downloaded.name, name);
        expect(downloaded.mime, 'text/plain');
      },
    );
  });
}
