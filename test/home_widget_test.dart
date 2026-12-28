import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/avatar_cache.dart';
import 'package:mymausbot/home/home_widget.dart';
import 'package:mymausbot/home/roster.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/workspace.dart';

class _WidgetWorkspace extends Workspace {
  final events = StreamController<Json>.broadcast(sync: true);
  @override
  Stream<Json> get frames => events.stream;

  @override
  void dispose() {
    unawaited(events.close());
    super.dispose();
  }
}

class _AvatarWorkspace extends _WidgetWorkspace {
  final avatarCache = _IntermittentAvatarCache();

  @override
  MausApi get api => _testApi;
  final _testApi = _AvatarApi();

  @override
  AvatarCache get avatars => avatarCache;
}

class _AvatarApi extends MausApi {
  _AvatarApi() : super(Uri.parse('https://test.example'));

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async => {};
}

class _IntermittentAvatarCache extends AvatarCache {
  var attempts = 0;
  final recovered = Completer<Uint8List?>();

  @override
  Future<Uint8List?> read(
    String key,
    Future<Uint8List> Function() fetch, {
    required bool persist,
  }) async => ++attempts == 1 ? null : recovered.future;
}

class _HomeWidgetsApi extends MausApi {
  _HomeWidgetsApi(this.item) : super(Uri.parse('https://qa.example'));
  final Json item;

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async => path == '/api/home-widgets'
      ? {
          'widgets': [item],
        }
      : throw const ApiError(404);
}

class _BotWidgetWorkspace extends Workspace {
  _BotWidgetWorkspace(this.api) : super(cacheChats: false);

  @override
  final MausApi api;
  final _pushed = StreamController<Json>.broadcast();

  @override
  Stream<Json> get frames => _pushed.stream;

  void push(Json frame) => _pushed.add(frame);
}

void main() {
  testWidgets('retries a failed widget avatar without a new server event', (
    tester,
  ) async {
    const channel = MethodChannel('mymaus/homeWidget');
    const origin = 'https://test.example';
    const publishDelay = Duration(milliseconds: 250);
    final messenger = tester.binding.defaultBinaryMessenger;
    Json snapshot = {};
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'subscriptions') {
        return [
          {'kind': 'roster'},
          {'kind': 'messages', 'origin': origin, 'bot': 'agent'},
        ];
      }
      snapshot = jsonDecode(call.arguments['snapshot'] as String) as Json;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final store = _AvatarWorkspace()
      ..starting = false
      ..connected = true
      ..current = Connection(Uri.parse(origin), 'QA', 'test')
      ..bots = {
        'agent': {
          'id': 'agent',
          'name': 'Agent',
          'threadId': 'main',
          'avatarUrl': '/api/attachments/avatar.png',
        },
      };
    final feed = HomeFeed(store);
    final widget = HomeWidgetSync(store, feed);
    addTearDown(store.dispose);
    addTearDown(feed.dispose);
    addTearDown(widget.dispose);
    await tester.pump(publishDelay);
    expect(objects(snapshot['roster']).single['avatar'], isNull);
    expect(store.avatarCache.attempts, 1);

    await tester.pump(const Duration(seconds: 11));
    await tester.pump(publishDelay);
    expect(store.avatarCache.attempts, 2);

    await tester.runAsync(() async {
      store.avatarCache.recovered.complete(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGP4b8gARAwQCgAlSgTBaKNGsAAAAABJRU5ErkJggg==',
        ),
      );
      await tester.pump(publishDelay);
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump(publishDelay);
        if (objects(snapshot['roster']).single['avatar'] != null) break;
      }
    });
    final photo = objects(snapshot['roster']).single['avatar'];
    expect(photo, isNotNull);
    expect(snapshot['chats']['agent']['avatar'], photo);

    store.connected = false;
    store.changed();
    await tester.pump(publishDelay);
    expect(snapshot['state'], 'offline');
    store.connected = true;
    store.changed();
    await tester.pump(publishDelay);
    expect(objects(snapshot['roster']).single['avatar'], photo);
    expect(store.avatarCache.attempts, 2);
    await tester.pump(publishDelay);
  });

  testWidgets(
    'publishes app-ordered agents with statuses and clears on disconnect',
    (tester) async {
      const channel = MethodChannel('mymaus/homeWidget');
      final messenger = tester.binding.defaultBinaryMessenger;
      Json snapshot = {};
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'subscriptions') {
          return [
            {'kind': 'roster'},
          ];
        }
        snapshot = jsonDecode(call.arguments['snapshot'] as String) as Json;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final store = Workspace()
        ..current = Connection(Uri.parse('https://test.example'), 'QA', 'test')
        ..bots = {
          'report': {
            'id': 'report',
            'name': 'Report',
            'threadId': 'main',
            'section': 'Research',
            'unread': true,
          },
          'work': {
            'id': 'work',
            'name': 'Work',
            'threadId': 'active',
            'busy': true,
            'pinned': true,
          },
          'hidden': {
            'id': 'hidden',
            'threadId': 'hidden',
            'busy': true,
            'hidden': true,
          },
          'ask': {
            'id': 'ask',
            'name': 'Ask',
            'threadId': 'ask',
            'activity': 'waiting-on-you',
          },
          'ready': {'id': 'ready', 'name': 'Ready'},
        }
        ..rooms = {
          'room': {'id': 'room', 'threadId': 'room-main'},
        };
      final feed = HomeFeed(store);
      final widget = HomeWidgetSync(store, feed);
      addTearDown(store.dispose);
      addTearDown(feed.dispose);
      addTearDown(widget.dispose);
      const delay = Duration(milliseconds: 250);
      await tester.pump(delay);
      expect(snapshot, isEmpty);

      store.starting = false;
      store.connected = true;
      store.changed();
      await tester.pump(delay);
      await tester.pump(delay);
      final roster = objects(snapshot['roster']);
      expect(roster.map((row) => row['name']), [
        'Work',
        'Ask',
        'Ready',
        'Report',
      ]);
      expect(roster.map((row) => row['status']), [
        'working',
        'waiting',
        'ready',
        'unread',
      ]);
      expect(roster.first['target']['thread'], 'active');

      store.connected = false;
      store.changed();
      await tester.pump(delay);
      expect(snapshot, {'state': 'offline', 'language': 'ko'});
      await tester.pump(Workspace.linkGrace);
    },
  );

  testWidgets('a closed widget request advances to the next open card', (
    tester,
  ) async {
    const channel = MethodChannel('mymaus/homeWidget');
    const origin = 'https://test.example';
    const delay = Duration(milliseconds: 250);
    final messenger = tester.binding.defaultBinaryMessenger;
    Json snapshot = {};
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'subscriptions') {
        return [
          {'kind': 'request'},
          {'kind': 'roster'},
          {'kind': 'messages', 'origin': origin, 'bot': 'chosen'},
        ];
      }
      snapshot = jsonDecode(call.arguments['snapshot'] as String) as Json;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final store = _WidgetWorkspace()
      ..starting = false
      ..connected = true
      ..current = Connection(Uri.parse(origin), 'QA', 'test')
      ..bots = {
        'chosen': {
          'id': 'chosen',
          'name': 'Chosen agent',
          'threadId': 'test-thread',
          'activity': 'waiting-on-you',
          'tasks': [
            {'threadId': 'test-thread', 'updatedAt': 10, 'title': 'Test build'},
            {'threadId': 'old-thread', 'updatedAt': 5},
            {'threadId': 'archived', 'updatedAt': 50, 'archivedAt': 60},
          ],
        },
        'other': {
          'id': 'other',
          'name': 'Other agent',
          'threadId': 'other-thread',
        },
      };
    final feed = HomeFeed(store);
    final widget = HomeWidgetSync(store, feed);
    addTearDown(store.dispose);
    addTearDown(feed.dispose);
    addTearDown(widget.dispose);
    await tester.pump(delay);
    await tester.pump(delay);
    void frame(Json message, {String kind = 'message'}) => store.events.add({
      'kind': kind,
      'threadId': 'test-thread',
      'message': message,
    });
    Json card(String id, int at, {bool closed = false}) => {
      'id': id,
      'at': at,
      'kind': 'options',
      'card': {
        'title': 'Question',
        'questionRequest': {
          'questions': [
            {'question': 'Question about $id'},
          ],
        },
        if (closed) 'answered': 'answer',
      },
    };
    store.events.add({
      'kind': 'message',
      'threadId': 'old-thread',
      'message': {'id': 'old', 'role': 'bot', 'text': 'Old chat', 'at': 4},
    });
    frame({'id': 'user', 'role': 'user', 'text': 'Test the widget', 'at': 1});
    frame({'id': 'reply', 'role': 'bot', 'text': 'Widget reply', 'at': 2});
    frame(card('older', 2));
    frame(card('latest', 3));
    await tester.pump(delay);
    expect(snapshot['request']['target']['messageId'], 'latest');
    expect(snapshot['request']['text'], 'Question about latest');
    expect(snapshot['request']['name'], 'Chosen agent');
    final chat = snapshot['chats']['chosen'] as Json;
    expect(chat['target']['thread'], 'test-thread');
    expect(chat['title'], 'Test build');
    expect(chat['messages'], [
      {'text': 'Test the widget', 'mine': true},
      {'text': 'Widget reply', 'mine': false},
    ]);
    expect(snapshot['chats'].keys, ['chosen']);
    expect(snapshot['roster'][0]['target']['messageId'], 'latest');

    void changeActivity(String activity) {
      store.applyFrame({
        'kind': 'bot',
        'bot': {
          'id': 'chosen',
          'activity': 'waiting-on-you',
          'busy': true,
          'tasks': [
            {
              'threadId': 'test-thread',
              'updatedAt': 10,
              'title': 'Test build',
              'activity': 'waiting-on-you',
              'busy': true,
            },
            {'threadId': 'old-thread', 'updatedAt': 5, 'activity': activity},
            {'threadId': 'archived', 'updatedAt': 50, 'archivedAt': 60},
          ],
        },
      });
      store.changed();
    }

    changeActivity('working');
    await tester.pump(delay);
    expect(snapshot['roster'][0]['status'], 'working');
    expect(snapshot['roster'][0]['target']['thread'], 'old-thread');
    expect(snapshot['roster'][0]['target'], isNot(contains('messageId')));
    expect(snapshot['request']['target']['messageId'], 'latest');

    changeActivity('idle');
    await tester.pump(delay);
    expect(snapshot['roster'][0]['status'], 'waiting');
    expect(snapshot['roster'][0]['target']['messageId'], 'latest');

    frame(card('latest', 3, closed: true), kind: 'message.patch');
    await tester.pump(delay);
    expect(snapshot['request']['target']['messageId'], 'older');

    store.events.add({
      'kind': 'message',
      'threadId': 'old-thread',
      'message': {
        'id': 'new',
        'role': 'user',
        'text': 'New chat activity',
        'at': 15,
      },
    });
    await tester.pump(delay);
    expect(snapshot['chats']['chosen']['target']['thread'], 'old-thread');
    expect(snapshot['chats']['chosen']['messages'], [
      {'text': 'New chat activity', 'mine': true},
    ]);
    expect(snapshot['request']['target']['messageId'], 'older');

    store.connected = false;
    store.changed();
    await tester.pump(delay);
    expect(snapshot['state'], 'offline');
    expect(snapshot, isNot(contains('request')));
    expect(snapshot, isNot(contains('chats')));
    expect(snapshot, isNot(contains('roster')));
    await tester.pump(Workspace.linkGrace);
  });

  testWidgets('pins a selected agent and the chosen roster columns', (
    tester,
  ) async {
    const channel = MethodChannel('mymaus/homeWidget');
    final pins = <Json>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'installed') return [];
      expect(call.method, 'pin');
      pins.add(Map<String, dynamic>.from(call.arguments as Map));
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final store = Workspace()
      ..current = Connection(Uri.parse('https://test.example'), 'QA', 'test')
      ..bots = {
        'test': {'id': 'test', 'name': '테스트 비서', 'threadId': 'chat'},
      };
    addTearDown(store.dispose);
    await tester.pumpWidget(MaterialApp(home: HomeWidgetsPage(store: store)));

    final button = find.widgetWithText(FilledButton, '홈 화면에 추가');
    await tester.tap(find.text('내 비서'));
    await tester.pumpAndSettle();
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(430, 700));
    await tester.pumpAndSettle();
    expect(find.text('검토 비서'), findsOneWidget);
    expect(find.text('채용 비서'), findsNothing);
    await tester.binding.setSurfaceSize(const Size(530, 700));
    await tester.pumpAndSettle();
    expect(find.text('기록 비서'), findsOneWidget);
    expect(find.text('번역 비서'), findsNothing);
    await tester.tap(find.text('2 × 2'));
    await tester.pumpAndSettle();
    expect(find.text('일정 비서'), findsOneWidget);
    expect(find.text('콘텐츠 비서'), findsNothing);
    await tester.tap(find.text('3열'));
    await tester.pumpAndSettle();
    expect(find.text('응답 필요'), findsOneWidget);
    expect(find.text('번역 비서'), findsOneWidget);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();

    await tester.tap(find.text('최근 채팅'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('테스트 비서').last);
    await tester.pumpAndSettle();
    final sample = find.text('네, 모두 통과했어요.');
    final fontSlider = find.byType(Slider);
    expect(tester.widget<Slider>(fontSlider).value, 17);
    await tester.tap(find.text('2 × 2'));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(fontSlider).value, 14);
    tester.widget<Slider>(fontSlider).onChanged!(20);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(sample, 130);
    expect(tester.widget<Text>(sample).style?.fontSize, 20);
    final limitPicker = find.byType(DropdownButtonFormField<int>);
    await tester.ensureVisible(limitPicker);
    await tester.tap(limitPicker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('2개').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(pins, [
      {'kind': 'roster', 'columns': 3},
      {
        'kind': 'messages',
        'origin': 'https://test.example',
        'bot': 'test',
        'chatTextSize': 20,
        'chatMessageLimit': 2,
      },
    ]);
  });

  testWidgets('a bot widget is drawn for the launcher and follows the bot', (
    tester,
  ) async {
    const channel = MethodChannel('mymaus/homeWidget');
    final messenger = tester.binding.defaultBinaryMessenger;
    final faces = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'botWidget') faces.add(call.arguments as Map);
      if (call.method != 'subscriptions') return null;
      return [
        {
          'kind': 'bot',
          'id': 7,
          'origin': 'https://qa.example',
          'widget': 'hwAbcdef',
          'width': 320,
          'height': 160,
        },
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Json item(String text, int at) => {
      'id': 'hwAbcdef',
      'botId': 'agent',
      'threadId': 'main',
      'title': '오늘 일정',
      'size': 'medium',
      'updatedAt': at,
      'root': {
        'type': 'Card',
        'id': 'r',
        'title': '오늘 일정',
        'children': [
          {'type': 'Text', 'id': 't', 'value': text},
        ],
      },
    };
    final store = _BotWidgetWorkspace(_HomeWidgetsApi(item('회의 2개', 1)))
      ..starting = false
      ..connected = true
      ..current = Connection(Uri.parse('https://qa.example'), 'QA', 'test')
      ..bots = {
        'agent': {'id': 'agent', 'name': 'Agent', 'threadId': 'main'},
      };
    final feed = HomeFeed(store);
    final widget = HomeWidgetSync(store, feed)
      ..configureAppearance({'surface': 1}, 'ko', ThemeData());
    addTearDown(store.dispose);
    addTearDown(feed.dispose);
    addTearDown(widget.dispose);

    Future<void> until(int count) => tester.runAsync(() async {
      for (var i = 0; i < 100 && faces.length < count; i++) {
        await tester.pump(const Duration(milliseconds: 10));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await until(1);
    expect(faces.single['id'], 7);
    expect(faces.single['title'], '오늘 일정');
    expect(faces.single['target'], {
      'origin': 'https://qa.example',
      'bot': 'agent',
      'thread': 'main',
    });
    final first = faces.single['picture']! as Uint8List;
    await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(first);
      final image = (await codec.getNextFrame()).image;
      expect((image.width, image.height), (800, 400));
    });

    store.push({'kind': 'home-widget', 'widget': item('회의 없음', 2)});
    await until(2);
    expect(faces.last['picture'], isNot(first));

    store.push({'kind': 'home-widget.deleted', 'id': 'hwAbcdef'});
    await until(3);
    expect(faces.last, {'id': 7, 'picture': null});
    await tester.pump(const Duration(seconds: 1));
  });
}
