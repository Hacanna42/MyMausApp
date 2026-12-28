import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/chat/transcript.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/workspace.dart';

const _chat = Conversation('bot', 'thread', 'QA', room: false);
const _timeout = Duration(seconds: 8);

class _LoopbackHttp extends HttpOverrides {}

Future<void> _until(Workspace store, bool Function() condition) async {
  if (condition()) return;
  final ready = Completer<void>();
  void check() {
    if (condition() && !ready.isCompleted) ready.complete();
  }

  store.addListener(check);
  try {
    await ready.future.timeout(_timeout);
  } finally {
    store.removeListener(check);
  }
}

class _ReplayServer {
  _ReplayServer(this.server) {
    server.listen(_handle);
  }

  final HttpServer server;
  final streams = StreamController<HttpRequest>();
  late final events = StreamIterator(streams.stream);
  var rosterReads = 0;
  var messageReads = 0;
  var readReceipts = 0;
  Future<void> Function(int)? beforeMessages;
  bool hasOlder = false;
  List<Json> history = [];
  final sent = <String>[];
  var sendFailures = 0;
  var fileBytes = 0;

  Connection get connection => Connection(
    Uri.parse('http://127.0.0.1:${server.port}'),
    'Replay fixture',
    'fixture-session',
  );

  Future<void> _handle(HttpRequest request) async {
    if (request.uri.path == '/api/events') {
      streams.add(request);
      return;
    }
    final body = await utf8.decodeStream(request);
    final response = request.response..headers.contentType = ContentType.json;
    switch (request.uri.path) {
      case '/api/bots/bot/messages' when request.method == 'POST':
        final sendId = (jsonDecode(body) as Map)['sendId'] as String;
        sent.add(sendId);
        if (sendFailures > 0) {
          sendFailures--;
          response.statusCode = 503;
        } else {
          response.write(
            jsonEncode({
              'ok': true,
              'threadId': 'thread',
              'message': {
                'id': 'sent-${sent.length}',
                'role': 'user',
                'kind': 'text',
                'text': 'hi',
                'sendId': sendId,
              },
            }),
          );
        }
      case '/api/threads/thread/messages/m1/file':
        response
          ..headers.contentType = ContentType.binary
          ..headers.set('content-disposition', 'attachment; filename="big.apk"')
          ..contentLength = fileBytes;
        const chunk = 1024 * 1024;
        for (var left = fileBytes; left > 0; left -= chunk) {
          response.add(Uint8List(left < chunk ? left : chunk));
        }
      case '/api/bots':
        rosterReads++;
        response.write('{"bots":[],"groups":[]}');
      case '/api/threads/thread/messages':
        messageReads++;
        final page = {
          'messages': history,
          'activeLeafId': null,
          'hasMore': hasOlder,
        };
        await beforeMessages?.call(messageReads);
        response.write(jsonEncode(page));
      case '/api/bots/bot/read':
        readReceipts++;
        response.write('{"ok":true}');
      default:
        response.statusCode = 404;
    }
    await response.close();
  }

  Future<HttpResponse> open(String? cursor) async {
    expect(await events.moveNext().timeout(_timeout), isTrue);
    final request = events.current;
    expect(request.headers.value('last-event-id'), cursor);
    expect(request.headers.value('authorization'), 'Bearer fixture-session');
    expect(request.headers.value('accept'), 'text/event-stream');
    expect(request.uri.queryParameters, {
      'screens': 'off',
      'frames': 'thread',
      'runs': 'active',
      'replay': 'merged',
    });
    return request.response
      ..bufferOutput = false
      ..headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
  }

  Future<void> close() async {
    await server.close(force: true);
    await events.cancel();
    await streams.close();
  }
}

void _frame(HttpResponse response, Json data, [String? id]) {
  if (id != null) response.write('id: $id\n');
  response.write('data: ${jsonEncode(data)}\n\n');
}

void _hello(HttpResponse response, String cursor, {required bool resumed}) =>
    _frame(response, {'kind': 'hello', 'cursor': cursor, 'resumed': resumed});

void _delta(
  HttpResponse response,
  String text,
  String id, {
  String kind = 'assistant_text',
}) => _frame(response, {
  'kind': 'runtime',
  'event': {
    'type': 'content.delta',
    'threadId': _chat.thread,
    'streamKind': kind,
    'delta': text,
  },
}, id);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _ReplayServer fixture;
  late Workspace store;
  setUp(() async {
    final original = HttpOverrides.current;
    HttpOverrides.global = _LoopbackHttp();
    addTearDown(() => HttpOverrides.global = original);
    FlutterSecureStorage.setMockInitialValues({});
    fixture = _ReplayServer(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    addTearDown(fixture.close);
    store = Workspace(cacheChats: false);
    addTearDown(store.dispose);
    await store.choose(fixture.connection);
  });

  test(
    'home preloading and opening share a page and mark read only on open',
    () async {
      final initial = await fixture.open(null);
      _hello(initial, 'server:10', resumed: false);
      await initial.flush();
      await _until(store, () => store.connected);
      final requested = Completer<void>();
      final release = Completer<void>();
      fixture.history = [
        {'id': 'first', 'role': 'bot', 'text': 'Already loaded'},
      ];
      fixture.hasOlder = true;
      fixture.beforeMessages = (_) {
        requested.complete();
        return release.future;
      };

      final preloading = store.preloadChat(_chat);
      await requested.future.timeout(_timeout);
      expect(store.active, isNull);
      expect(store.messages, isEmpty);
      expect(fixture.readReceipts, 0);
      final opening = store.open(_chat);
      release.complete();
      expect(await preloading, isTrue);
      await opening.timeout(_timeout);

      expect(store.messages.single['id'], 'first');
      expect(store.hasOlder, isTrue);
      expect(fixture.messageReads, 1);
      expect(fixture.readReceipts, 1);
      store.leave(_chat);
      await store.open(_chat).timeout(_timeout);
      expect(fixture.messageReads, 1);
      expect(fixture.readReceipts, 2);
    },
  );

  test(
    'the thread last opened is remembered per bot after a restart',
    () async {
      final initial = await fixture.open(null);
      _hello(initial, 'server:10', resumed: false);
      await initial.flush();
      final bots = {
        'bot': {
          'id': 'bot',
          'mainThreadId': 'main',
          'tasks': [
            {'threadId': 'main'},
            {'threadId': 'picked'},
          ],
        },
      };
      final before = Workspace();
      await before.choose(fixture.connection);
      before.bots = bots;
      expect(before.openedThread(bots['bot']!), isNull);
      before.rememberThread(
        const Conversation('bot', 'picked', '', room: false),
      );
      expect(before.openedThread(bots['bot']!), 'picked');
      before.dispose();

      final after = Workspace();
      addTearDown(after.dispose);
      await after.choose(fixture.connection);
      after.bots = bots;
      expect(after.openedThread(bots['bot']!), 'picked');
      // An archived thread falls back to the bot's main one.
      final archived = {
        'id': 'bot',
        'tasks': [
          {'threadId': 'picked', 'archivedAt': 1},
        ],
      };
      expect(after.openedThread(archived), isNull);
    },
  );

  test(
    'a live message invalidates a preload while opening the thread',
    () async {
      final initial = await fixture.open(null);
      _hello(initial, 'server:10', resumed: false);
      await initial.flush();
      await _until(store, () => store.connected);
      final requested = Completer<void>();
      final release = Completer<void>();
      final first = {'id': 'first', 'role': 'bot', 'text': 'Old page'};
      final recent = {'id': 'recent', 'role': 'bot', 'text': 'New reply'};
      fixture.history = [first];
      fixture.beforeMessages = (request) async {
        if (request == 1) {
          requested.complete();
          await release.future;
        }
      };

      final preloading = store.preloadChat(_chat);
      await requested.future.timeout(_timeout);
      final opening = store.open(_chat);
      fixture.history = [first, recent];
      _frame(initial, {
        'kind': 'message',
        'threadId': _chat.thread,
        'message': recent,
      }, 'server:11');
      await initial.flush();
      await _until(store, () => store.messages.isNotEmpty);
      release.complete();
      await preloading;
      await opening.timeout(_timeout);

      expect(store.messages.map((row) => row['id']), ['first', 'recent']);
      expect(fixture.messageReads, 2);
      expect(fixture.readReceipts, 1);
    },
  );

  test('an interrupted replay resumes from the last applied frame', () async {
    final initial = await fixture.open(null);
    _hello(initial, 'server:10', resumed: false);
    _delta(initial, '안녕', 'server:11');
    await initial.flush();
    await _until(store, () => store.streaming[_chat.thread] == '안녕');
    await store.open(_chat);
    await initial.close();

    final interrupted = await fixture.open('server:11');
    _hello(interrupted, 'server:14', resumed: true);
    _frame(interrupted, {'kind': 'ping'});
    await interrupted.close();

    final resumed = await fixture.open('server:11');
    _hello(resumed, 'server:14', resumed: true);
    _delta(resumed, '하세요', 'server:12');
    await resumed.flush();
    await _until(store, () => store.streaming[_chat.thread] == '안녕하세요');
    await resumed.close();

    final tail = await fixture.open('server:12');
    _hello(tail, 'server:14', resumed: true);
    for (final kind in ['message', 'message.patch']) {
      _frame(tail, {
        'kind': kind,
        'threadId': _chat.thread,
        'message': {
          'id': 'reply',
          'kind': 'text',
          'role': 'bot',
          'text': '안녕하세요',
          'turnSucceeded': kind == 'message.patch',
        },
      }, kind == 'message' ? 'server:13' : 'server:14');
    }
    await tail.flush();
    await _until(
      store,
      () => store.messages.singleOrNull?['turnSucceeded'] == true,
    );
    expect(store.messages.single['text'], '안녕하세요');
    expect(store.streaming, isEmpty);
    expect(fixture.rosterReads, 1);
    expect(fixture.messageReads, 1);
  });

  test(
    'an expired cursor reloads the roster and active chat and drops stale deltas',
    () async {
      final initial = await fixture.open(null);
      _hello(initial, 'old:1', resumed: false);
      _delta(initial, 'partial reply', 'old:2');
      _delta(initial, 'partial thinking', 'old:3', kind: 'reasoning_text');
      await initial.flush();
      await _until(store, () => store.reasoning.containsKey(_chat.thread));
      await store.open(_chat);
      expect(store.streaming[_chat.thread], 'partial reply');
      await initial.close();

      fixture.history = [
        {
          'id': 'saved',
          'role': 'bot',
          'kind': 'text',
          'text': 'Complete reply',
        },
      ];
      final reset = await fixture.open('old:3');
      _hello(reset, 'new:7', resumed: false);
      await reset.flush();
      await _until(store, () => store.connected && store.messages.isNotEmpty);
      expect(store.messages.single['id'], 'saved');
      expect(store.streaming, isEmpty);
      expect(store.reasoning, isEmpty);
      expect(fixture.rosterReads, 2);
      expect(fixture.messageReads, 2);
      await reset.close();

      final revoked = await fixture.open('new:7');
      await (revoked..statusCode = 401).close();
      await _until(
        store,
        () =>
            store.pairingLinkFailure == PairingLinkFailure.revoked &&
            store.messages.isEmpty,
      );
      expect(store.connected, isFalse);
      expect(store.nextRetryAt, isNull);
    },
  );

  test('a send made while the link is down waits for it to return', () async {
    final initial = await fixture.open(null);
    await store.open(_chat).timeout(_timeout);
    expect(store.connected, isFalse);

    final sending = store.send(_chat, 'hi', 'send-0000000000000001');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(fixture.sent, isEmpty);

    _hello(initial, 'server:1', resumed: false);
    await initial.flush();
    final receipt = await sending.timeout(_timeout);
    expect(receipt.queued, isFalse);
    expect(fixture.sent, ['send-0000000000000001']);
    await initial.close();
  });

  test('a send retries a gateway failure with the same sendId', () async {
    final initial = await fixture.open(null);
    _hello(initial, 'server:1', resumed: false);
    await initial.flush();
    await _until(store, () => store.connected);
    await store.open(_chat).timeout(_timeout);

    fixture.sendFailures = 1;
    await store.send(_chat, 'hi', 'send-0000000000000002').timeout(_timeout);
    expect(fixture.sent, ['send-0000000000000002', 'send-0000000000000002']);
    await initial.close();
  });

  test('a frame of changed threads keeps the bot\'s other ones', () async {
    final initial = await fixture.open(null);
    _hello(initial, 'server:1', resumed: false);
    await initial.flush();
    await _until(store, () => store.connected);
    store.bots = {
      'bot': {
        'id': 'bot',
        'tasks': [
          {'threadId': 'a', 'busy': false},
          {'threadId': 'b', 'title': 'B'},
        ],
      },
    };
    List<Object?> threads() => [
      for (final task in objects(store.bots['bot']!['tasks'])) task['threadId'],
    ];
    store.applyFrame({
      'kind': 'bot',
      'tasksPartial': true,
      'bot': {
        'id': 'bot',
        'tasks': [
          {'threadId': 'new'},
          {'threadId': 'a', 'busy': true},
        ],
      },
    });
    expect(threads(), ['new', 'a', 'b']);
    expect(objects(store.bots['bot']!['tasks'])[1]['busy'], isTrue);
    store.applyFrame({
      'kind': 'thread.deleted',
      'botId': 'bot',
      'threadIds': ['a'],
    });
    expect(threads(), ['new', 'b']);
    // A whole frame says which threads there are.
    store.applyFrame({
      'kind': 'bot',
      'bot': {
        'id': 'bot',
        'tasks': [
          {'threadId': 'b'},
        ],
      },
    });
    expect(threads(), ['b']);
    await initial.close();
  });

  test('a file past the in-memory limit streams to disk', () async {
    final initial = await fixture.open(null);
    _hello(initial, 'server:1', resumed: false);
    await initial.flush();
    await _until(store, () => store.connected);
    await store.open(_chat).timeout(_timeout);

    fixture.fileBytes = maxFileBytes + 5 * 1024 * 1024;
    final folder = await Directory.systemTemp.createTemp('download-test');
    addTearDown(() => folder.delete(recursive: true));
    final shares = <double?>[];
    final file = await store
        .downloadFile(_chat, 'm1', '/tmp/big.apk', folder, progress: shares.add)
        .timeout(_timeout);
    expect(file.name, 'big.apk');
    expect(file.bytes, fixture.fileBytes);
    expect(await file.file.length(), fixture.fileBytes);
    expect(file.file.path, endsWith('/big.apk'));
    expect(shares.first, 0);
    expect(shares.last, 1);
    await initial.close();
  });
}
