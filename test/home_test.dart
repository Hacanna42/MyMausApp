import 'dart:async';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/app_language.dart';
import 'package:mymausbot/chat.dart';
import 'package:mymausbot/connection/link_path.dart';
import 'package:mymausbot/features/bot_appearance.dart';
import 'package:mymausbot/home/home_kit.dart';
import 'package:mymausbot/home/home_page.dart';
import 'package:mymausbot/home/roster.dart';
import 'package:mymausbot/home/sheets.dart';
import 'package:mymausbot/my_maus.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/settings/app_settings.dart';
import 'package:mymausbot/settings/app_skin.dart';
import 'package:mymausbot/settings/settings_page.dart';
import 'package:mymausbot/settings/skin_picker.dart';
import 'package:mymausbot/share/share_payload.dart';
import 'package:mymausbot/ui_common.dart';
import 'package:mymausbot/voice/dictation.dart';
import 'package:mymausbot/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SplitWorkspace extends Workspace {
  final opened = <String>[];

  @override
  Future<void> open(Conversation chat) async {
    active = chat;
    opened.add(chat.thread);
    changed();
  }
}

/// A workspace whose live stream the test writes.
class _FrameWorkspace extends Workspace {
  final sent = StreamController<Json>.broadcast();

  @override
  Stream<Json> get frames => sent.stream;
}

class _StatusWorkspace extends Workspace {
  DateTime? retryAt;
  var retries = 0;

  @override
  DateTime? get nextRetryAt => retryAt;

  @override
  void retryConnection() {
    retries++;
    retryAt = null;
    changed();
  }
}

class _SwitcherWorkspace extends Workspace {
  _SwitcherWorkspace(this.savedConnections);

  final List<Connection> savedConnections;

  @override
  List<Connection> get connections => savedConnections;

  @override
  Future<void> choose(Connection connection) async => current = connection;
}

class _SearchWorkspace extends Workspace {
  @override
  MausApi? api;
}

class _PreloadWorkspace extends _SearchWorkspace {
  final prepared = <String>[];

  @override
  Future<bool> preloadChat(Conversation chat) async {
    prepared.add(chat.thread);
    return true;
  }
}

class _EmptyRosterApi extends MausApi {
  _EmptyRosterApi() : super(Uri.parse('https://example.test'));

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async => const {};
}

class _SectionApi extends MausApi {
  _SectionApi() : super(Uri.parse('http://localhost:4001'));

  final names = <String>[];

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    expect(method, 'PATCH');
    expect(path, '/api/sidebar-sections');
    expect(query, {'section': '자료 조사'});
    names.add(body!['name'] as String);
    if (names.length == 1) throw const ApiError(403);
    return {
      'sections': [names.last],
    };
  }
}

class _OrderApi extends MausApi {
  _OrderApi() : super(Uri.parse('https://example.test'));

  final orders = <List<String>>[];

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (method != 'PUT' || path != '/api/bots/order') return const {};
    final ids = [...(body!['botIds'] as List).cast<String>()];
    orders.add(ids);
    return {'botIds': ids};
  }
}

class _SearchFeed extends HomeFeed {
  _SearchFeed(super.store);

  final requests = <(String, Completer<List<Json>>)>[];

  @override
  Future<void> refresh() async {}

  @override
  Future<List<Json>> search(String query) {
    final pending = Completer<List<Json>>();
    requests.add((query, pending));
    return pending.future;
  }
}

Json bot(
  String id, {
  bool pinned = false,
  String? section,
  bool unread = false,
  String? activity,
  bool busy = false,
  bool hidden = false,
  List<Json>? tasks,
}) => {
  'id': id,
  'name': id.toUpperCase(),
  'threadId': 't-$id',
  'pinned': pinned,
  'section': ?section,
  'unread': unread,
  'activity': ?activity,
  'busy': busy,
  'hidden': hidden,
  'tasks': ?tasks,
};

void main() {
  test('home default uses the latest personal conversation activity', () {
    final agent = {
      ...bot(
        'a',
        tasks: [
          {'threadId': 'main', 'createdAt': 1},
          {'threadId': 'direct', 'createdAt': 2, 'lastThreadOrderAt': 14},
          {
            'threadId': 'other',
            'createdAt': 3,
            'lastThreadOrderAt': 12,
            'updatedAt': 40,
            'pinned': true,
          },
          {'threadId': 'empty', 'createdAt': 45, 'lastThreadOrderAt': 45},
          {'threadId': 'renamed-empty', 'createdAt': 46, 'updatedAt': 48},
          {
            'threadId': 'archived',
            'createdAt': 4,
            'lastThreadOrderAt': 41,
            'archivedAt': 42,
          },
          {
            'threadId': 'auto',
            'createdAt': 5,
            'lastThreadOrderAt': 43,
            'routineRunId': 'routine',
          },
          {
            'threadId': 't-a',
            'createdAt': 6,
            'lastThreadOrderAt': 44,
            'openedBy': {'botId': 'peer'},
          },
        ],
      ),
      'mainThreadId': 'main',
    };
    expect(homeConversation(agent, room: false)?.thread, 'direct');
    expect(homeConversation(agent, room: false, thread: 't-a')?.thread, 't-a');
    expect(homeConversation(agent, room: true)?.thread, 't-a');
    expect(
      homeConversation({
        ...agent,
        'tasks': [
          {'threadId': 'main', 'createdAt': 1},
          {
            'threadId': 't-a',
            'createdAt': 2,
            'openedBy': {'botId': 'peer'},
          },
        ],
      }, room: false)?.thread,
      'main',
    );
  });

  testWidgets('section rename preserves input after permission is denied', (
    tester,
  ) async {
    final api = _SectionApi();
    final store = _SearchWorkspace()..api = api;
    addTearDown(api.close);
    addTearDown(store.dispose);
    String? name;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => name = await showRenameSection(
                context,
                store,
                '자료 조사',
                ['자료 조사', '작성'],
              ),
              child: const Text('섹션 열기'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('섹션 열기'));
    await tester.pumpAndSettle();
    final input = find.byType(TextField);
    expect(tester.widget<TextField>(input).controller?.text, '자료 조사');
    await tester.enterText(input, '작성');
    await tester.pump();
    await tester.tap(find.text('저장'));
    await tester.pumpAndSettle();
    expect(find.text('이미 사용 중인 섹션 이름이에요.'), findsOneWidget);
    expect(api.names, isEmpty);

    await tester.enterText(input, '자료 연구');
    await tester.pump();
    await tester.tap(find.text('저장'));
    await tester.pumpAndSettle();
    expect(find.text('이 연결로는 섹션 이름을 바꿀 수 없어요.'), findsOneWidget);
    expect(tester.widget<TextField>(input).controller?.text, '자료 연구');
    await tester.tap(find.text('저장'));
    await tester.pumpAndSettle();
    expect(api.names, ['자료 연구', '자료 연구']);
    expect(name, '자료 연구');
  });

  testWidgets(
    'home search keeps only results for the active input and computer',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final firstApi = MausApi(Uri.parse('http://localhost:4001'));
      final secondApi = MausApi(Uri.parse('http://localhost:4002'));
      final store = _SearchWorkspace()..api = firstApi;
      final feed = _SearchFeed(store);
      addTearDown(() {
        feed.dispose();
        store.dispose();
        firstApi.close();
        secondApi.close();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: HomePage(store: store, feed: feed),
        ),
      );
      final input = find.byType(TextField);
      Future<void> type(String value) async {
        await tester.enterText(input, value);
        await tester.pump(const Duration(milliseconds: 300));
      }

      await type('첫 검색');
      await type('새 검색');
      feed.requests[0].$2.complete([
        {'snippet': '늦은 이전 결과'},
      ]);
      await tester.pump();
      expect(find.text('늦은 이전 결과'), findsNothing);
      feed.requests[1].$2.complete([
        {'snippet': '이전 컴퓨터 결과'},
      ]);
      await tester.pump();
      expect(find.text('이전 컴퓨터 결과', findRichText: true), findsOneWidget);

      store.api = secondApi;
      store.changed();
      await tester.pump();
      expect(find.text('이전 컴퓨터 결과', findRichText: true), findsNothing);
      await tester.pump(const Duration(milliseconds: 300));
      expect(feed.requests.last.$1, '새 검색');
      feed.requests.last.$2.complete([
        {'snippet': '새 컴퓨터 결과'},
      ]);
      await tester.pump();
      expect(find.text('새 컴퓨터 결과', findRichText: true), findsOneWidget);
    },
  );

  testWidgets('appearance picks a named shape and validated color', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(480, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Json? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  saved = await pickBotAppearance(context, {'name': '별봇'}),
              child: const Text('외형 열기'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('외형 열기'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '별'));
    await tester.tap(find.widgetWithText(ChoiceChip, '보라'));
    await tester.pumpAndSettle();
    final scrollable = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.byType(TextField),
      180,
      scrollable: scrollable,
    );
    await tester.enterText(find.byType(TextField), '#xyz');
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('외형 적용'),
      180,
      scrollable: scrollable,
    );
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '외형 적용'))
          .onPressed,
      isNull,
    );
    await tester.enterText(find.byType(TextField), '#AABBCC');
    await tester.pumpAndSettle();
    await tester.tap(find.text('외형 적용'));
    await tester.pumpAndSettle();
    expect(saved, {
      'color': 'purple',
      'mascotBody': 'star',
      'mascotBodyColor': '#aabbcc',
    });
  });

  testWidgets('section bulk selection only includes visible bots', (
    tester,
  ) async {
    final store = Workspace()
      ..bots = {
        'a': {...bot('a', pinned: true), 'name': '고정 봇 A'},
        'b': bot('b', section: '기존 팀'),
        'c': bot('c', hidden: true),
      };
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NewSectionSheet(store: store, existing: const ['기존 팀']),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), '기존 팀');
    await tester.pump();
    await tester.tap(find.text('계속'));
    await tester.pump();
    expect(find.text('C'), findsNothing);
    await tester.tap(find.text('모든 봇 선택'));
    await tester.pump();
    expect(find.text('2개 봇 더하기'), findsOneWidget);
    await tester.tap(find.text('고정 봇 A'));
    await tester.pump();
    expect(find.text('1개 봇 더하기'), findsOneWidget);
    await tester.tap(find.text('모든 봇 선택'));
    await tester.pump();
    await tester.tap(find.text('모든 봇 선택'));
    await tester.pump();
    expect(find.text('봇을 골라 주세요'), findsOneWidget);
  });

  group('order', () {
    test('reorderStable moves only the listed bots within their slots', () {
      final bots = {
        for (final id in ['a', 'b', 'c', 'd', 'e']) id: bot(id),
      };
      expect(reorderStable(bots, ['d', 'b']).keys, ['a', 'd', 'c', 'b', 'e']);
      expect(reorderStable(bots, ['x', 'e', 'a']).keys, [
        'e',
        'b',
        'c',
        'd',
        'a',
      ]);
    });

    test('moved shifts one id and clamps at the ends', () {
      expect(moved(['a', 'b', 'c'], 'c', -1), ['a', 'c', 'b']);
      expect(moved(['a', 'b', 'c'], 'a', -1), ['a', 'b', 'c']);
      expect(moved(['a', 'b', 'c'], 'a', 1), ['b', 'a', 'c']);
      expect(moved(['a', 'b'], 'z', 1), ['a', 'b']);
    });
  });

  group('roster', () {
    final last = {
      't-a': {
        'id': 'm1',
        'role': 'assistant',
        'kind': 'options',
        'at': 2000,
        'card': {'title': '배포할까요?'},
      },
      't-b': {'id': 'm2', 'role': 'user', 'text': '**안녕**  하세요', 'at': 1000},
    };
    final bots = {
      'a': bot('a'),
      'b': bot('b', pinned: true),
      'c': bot('c', section: '디자인', busy: true),
      'd': bot('d', hidden: true),
      'e': bot('e', unread: true),
      'f': bot(
        'f',
        tasks: [
          {'threadId': 't-f', 'title': 'F'},
          {
            'threadId': 't-f2',
            'title': '보고서',
            'activity': 'waiting-on-you',
            'updatedAt': 5,
          },
        ],
      ),
    };
    final rooms = {
      'g': {'id': 'g', 'name': '출시', 'threadId': 't-g'},
      'h': {'id': 'h', 'name': '디자인 방', 'threadId': 't-h', 'section': '디자인'},
      'i': {'id': 'i', 'name': 'A ↔ B', 'threadId': 't-i', 'dm': true},
    };
    final roster = Roster(bots, rooms, last);

    test('builds sections in the home order and drops hidden bots', () {
      final sections = roster.sections(['디자인']);
      expect(sections.map((s) => s.key), [
        'needs',
        'pinned',
        'bots',
        'section:디자인',
        'groups',
        'between',
      ]);
      final byKey = {for (final s in sections) s.key: s};
      expect(byKey['pinned']!.rows.map((r) => r.id), ['b']);
      expect(byKey['bots']!.rows.map((r) => r.id), ['a', 'e', 'f']);
      expect(byKey['section:디자인']!.rows.map((r) => r.id), ['c', 'h']);
      expect(byKey['groups']!.rows.map((r) => r.id), ['g']);
      expect(byKey['between']!.rows.map((r) => r.id), ['i']);
      expect(sections.expand((s) => s.rows).any((r) => r.id == 'd'), isFalse);
    });

    test('needs-you rows name the waiting thread', () {
      final attention = roster.attention;
      expect(attention.map((r) => (r.id, r.thread)), [
        ('a', 't-a'),
        ('f', 't-f2'),
      ]);
      expect(attention.first.line, '질문에 답해 주세요 · 배포할까요?');
      expect(attention.last.detail, '보고서');
      expect(attention.last.line, '답을 기다리고 있어요');
    });

    test('updates list needs you, then working, then unread', () {
      expect(roster.updates.map((u) => (u.kind, u.row.id)), [
        (UpdateKind.needsYou, 'a'),
        (UpdateKind.needsYou, 'f'),
        (UpdateKind.working, 'c'),
        (UpdateKind.toReview, 'e'),
      ]);
    });

    test('a hidden wait stays hidden until that conversation moves on', () {
      final key = roster.attention.last.waitKey;
      final quiet = Roster(bots, rooms, last, quiet: {key});
      expect(quiet.attention.map((r) => r.id), ['a']);
      expect(
        quiet.updates.where((u) => u.kind == UpdateKind.needsYou).length,
        1,
      );
      final moved = {
        ...bots,
        'f': bot(
          'f',
          tasks: [
            {
              'threadId': 't-f2',
              'title': '보고서',
              'activity': 'waiting-on-you',
              'updatedAt': 9,
            },
          ],
        ),
      };
      expect(
        Roster(moved, rooms, last, quiet: {key}).attention.map((r) => r.id),
        ['a', 'f'],
      );
    });

    test('update summaries show the type and queue of each thread', () {
      final updates = Roster(
        {
          'a': bot(
            'a',
            tasks: [
              {'threadId': 't-a', 'busy': true},
              {'threadId': 't-other', 'busy': true},
              {'threadId': 't-private'},
              {'threadId': 't-plain'},
              {'threadId': 't-asks'},
            ],
          ),
        },
        {},
        {
          't-a': {
            'kind': 'options',
            'card': {'requestType': 'permission', 'title': '파일 변경'},
          },
          't-plain': {
            'kind': 'options',
            'card': {'requestType': 'permission', 'title': 'Approval needed'},
          },
          't-asks': {
            'kind': 'options',
            'card': {
              'requestType': 'question',
              'title': 'Your bot has a question',
              'subtitle': 'Which flight should I hold?',
            },
          },
          't-private': {
            'kind': 'secret',
            'text': 'value should stay private',
            'secret': {'target': 'qa-key'},
          },
        },
        queued: {
          't-a': [
            {'queueId': 'q1'},
          ],
          't-other': [
            {'queueId': 'q2'},
            {'queueId': 'q3'},
          ],
        },
      ).updates;
      expect(
        {for (final update in updates) update.row.thread: update.summary},
        {
          't-a': '승인이 필요해요 · 파일 변경 · 대기 메시지 1개',
          't-other': '작업 중… · 대기 메시지 2개',
          't-private': 'API 키가 필요해요',
          't-plain': '승인이 필요해요',
          't-asks': '질문에 답해 주세요 · Which flight should I hold?',
        },
      );
    });

    test('a request the bot wrote on after still says what it needs', () {
      final secret = {
        'id': 'key',
        'at': 1,
        'kind': 'secret',
        'text': 'value should stay private',
        'secret': {'target': 'customSecret', 'label': 'Stripe 키'},
      };
      final after = {'id': 'note', 'at': 2, 'role': 'bot', 'text': '키를 넣어 주세요'};
      Roster waiting(String activity) => Roster(
        {'l': bot('l', activity: activity)},
        {},
        {'t-l': after},
        requests: {'t-l': secret},
      );
      final row = waiting('waiting-on-you').attention.single;
      expect(row.request, PendingRequest.protectedInput);
      expect(row.line, 'API 키가 필요해요 · Stripe 키');
      expect(waiting('waiting-on-you').updates.single.summary, row.line);
      // Once the bot stops waiting, a remembered request is not a reason.
      expect(waiting('idle').attention, isEmpty);
      expect(
        Roster(
          {'s': bot('s', activity: 'waiting-on-you')},
          {},
          {'t-s': after},
          requests: {
            't-s': {
              'id': 'login',
              'kind': 'sign-in',
              'signIn': {'site': '시험 사이트'},
            },
          },
        ).attention.single.line,
        '로그인해 주세요 · 시험 사이트 로그인',
      );
    });

    test('updates use group thread state and skip archived threads', () {
      final group = Roster({}, {
        'g': {
          'id': 'g',
          'name': '출시',
          'threadId': 'main',
          'working': true,
          'unread': true,
          'tasks': [
            {'threadId': 'main', 'working': false, 'unread': false},
            {'threadId': 'working', 'working': true},
            {'threadId': 'review', 'unread': true},
            {'threadId': 'ask', 'activity': 'waiting-on-you'},
            {'threadId': 'archived', 'unread': true, 'archivedAt': 42},
          ],
        },
      }, {});

      expect(group.updates.map((update) => (update.kind, update.row.thread)), [
        (UpdateKind.needsYou, 'ask'),
        (UpdateKind.working, 'working'),
        (UpdateKind.toReview, 'review'),
      ]);
    });

    test('search filters rows by name, line and section', () {
      expect(
        roster.sections([], query: '안녕').expand((s) => s.rows).map((r) => r.id),
        ['b'],
      );
      expect(
        roster
            .sections([], query: '디자인')
            .expand((s) => s.rows)
            .map((r) => r.id),
        ['c', 'h'],
      );
    });

    test('preview lines strip markdown and label my messages', () {
      expect(previewLine(last['t-b']), '나: 안녕 하세요');
      expect(
        previewLine({
          'role': 'assistant',
          'attachments': [
            {'kind': 'image'},
          ],
        }),
        '사진',
      );
      expect(pendingRequest(last['t-a']), PendingRequest.question);
      expect(
        pendingRequest({
          'kind': 'options',
          'card': {'answered': 'yes'},
        }),
        isNull,
      );
      expect(displayable({'kind': 'activity'}), isFalse);
      expect(displayable({'kind': 'digest'}), isFalse);
    });
  });

  group('home feed', () {
    test('a patch to an earlier line keeps the newer reply in view', () async {
      final store = _FrameWorkspace();
      addTearDown(store.dispose);
      final feed = HomeFeed(store);
      addTearDown(feed.dispose);
      final mine = {
        'id': 'ask',
        'at': 10,
        'role': 'user',
        'kind': 'text',
        'text': 'CI 다시 봐 줘',
      };
      final reply = {
        'id': 'reply',
        'at': 11,
        'role': 'bot',
        'kind': 'text',
        'text': '고쳐서 올렸어요',
      };
      for (final frame in [
        {'kind': 'message', 'threadId': 't', 'message': mine},
        {'kind': 'message', 'threadId': 't', 'message': reply},
        {
          'kind': 'message',
          'threadId': 't',
          'message': {...reply, 'kind': 'digest', 'id': 'receipt', 'at': 12},
        },
        {
          'kind': 'message.patch',
          'threadId': 't',
          'message': {...mine, 'requestPending': false},
        },
      ]) {
        store.sent.add(frame);
      }
      await pumpEventQueue();
      expect(feed.last['t']?['id'], 'reply');
      expect(previewLine(feed.last['t']), '고쳐서 올렸어요');

      store.sent.add({
        'kind': 'message.patch',
        'threadId': 't',
        'message': {...reply, 'text': '고쳐서 올렸고 CI도 통과했어요'},
      });
      await pumpEventQueue();
      expect(previewLine(feed.last['t']), '고쳐서 올렸고 CI도 통과했어요');
    });

    test('remembers an open request until it is settled', () async {
      final store = _FrameWorkspace();
      addTearDown(store.dispose);
      final feed = HomeFeed(store);
      addTearDown(feed.dispose);
      final secret = {
        'id': 'key',
        'at': 1,
        'kind': 'secret',
        'secret': {'target': 'customSecret', 'label': 'Stripe 키'},
      };
      store.sent
        ..add({'kind': 'message', 'threadId': 't', 'message': secret})
        ..add({
          'kind': 'message',
          'threadId': 't',
          'message': {'id': 'note', 'at': 2, 'role': 'bot', 'text': '부탁해요'},
        });
      await pumpEventQueue();
      expect(feed.last['t']?['id'], 'note');
      expect(feed.openRequests['t']?['id'], 'key');

      store.sent.add({
        'kind': 'message.patch',
        'threadId': 't',
        'message': {
          ...secret,
          'secret': {...object(secret['secret'])!, 'provided': true},
        },
      });
      await pumpEventQueue();
      expect(feed.openRequests, isEmpty);
      expect(feed.last['t']?['id'], 'note');
    });
  });

  test('rows hidden in the updates sheet stay put as undo lines', () {
    RosterUpdate update(UpdateKind kind, String thread, {int at = 1}) =>
        RosterUpdate(
          kind,
          RosterRow(
            item: bot(thread),
            room: false,
            thread: thread,
            name: thread,
            at: at,
            needsYou: kind == UpdateKind.needsYou,
          ),
        );
    final opened = [
      update(UpdateKind.needsYou, 'a'),
      update(UpdateKind.needsYou, 'b'),
      update(UpdateKind.working, 'c'),
    ];
    final hiddenKey = opened[0].row.waitKey;
    // Hidden, "a" stops waiting and turns up as unread; a new reply lands
    // in "c".
    final now = [
      update(UpdateKind.needsYou, 'b'),
      update(UpdateKind.needsYou, 'd'),
      update(UpdateKind.toReview, 'a'),
      update(UpdateKind.toReview, 'c', at: 2),
    ];
    final shown = withHidden(opened, now, {hiddenKey});
    expect(shown.map((u) => (u.kind, u.row.thread)), [
      (UpdateKind.needsYou, 'a'),
      (UpdateKind.needsYou, 'b'),
      (UpdateKind.needsYou, 'd'),
      (UpdateKind.toReview, 'c'),
    ]);
    expect(withHidden(opened, now, {}), same(now));
  });

  group('helpers', () {
    test('direct paths identify Tailscale hosts without assuming Wi-Fi', () {
      LinkPath classify(String host) =>
          LinkPath.forDirectAddress(Uri.http(host));
      expect(classify('100.64.0.1'), LinkPath.tailscale);
      expect(classify('100.127.255.254'), LinkPath.tailscale);
      expect(classify('work.tailnet.ts.net'), LinkPath.tailscale);
      expect(classify('100.63.255.255'), LinkPath.direct);
      expect(classify('100.128.0.1'), LinkPath.direct);
      expect(classify('192.168.1.1'), LinkPath.direct);
    });

    test('stamp shows time, yesterday, date or year', () {
      final now = DateTime(2026, 11, 26, 15);
      int at(DateTime d) => d.millisecondsSinceEpoch;
      expect(stamp(at(DateTime(2026, 11, 26, 9, 5)), now: now), '09:05');
      expect(stamp(at(DateTime(2026, 11, 25, 23)), now: now), '어제');
      expect(stamp(at(DateTime(2026, 3, 4)), now: now), '3월 4일');
      expect(stamp(at(DateTime(2024, 3, 4)), now: now), '2024. 3. 4.');
      expect(stamp(null), '');
    });

    test('keepWords leaves the spaces as the only line breaks', () {
      expect(keepWords('봇에게 맡겨 보세요'), '봇⁠에⁠게 맡⁠겨 보⁠세⁠요');
      expect(keepWords('a 👍🏽b'), 'a 👍🏽⁠b');
    });

    test('link state reads connection, 401 and how long it is down', () {
      final store = Workspace(storage: const FlutterSecureStorage());
      expect(linkState(store), LinkState.none);
      store.current = Connection(Uri.parse('https://a.example'), 'A', 't');
      final now = DateTime(2026, 1, 1, 12);
      expect(linkState(store, downSince: now, now: now), LinkState.connecting);
      expect(
        linkState(
          store,
          downSince: now.subtract(const Duration(seconds: 20)),
          now: now,
        ),
        LinkState.offline,
      );
      store.error = const ApiError(401).toString();
      expect(linkState(store), LinkState.revoked);
      store.pairingLinkFailure = PairingLinkFailure.unverified;
      expect(linkState(store), LinkState.unverified);
      expect(linkLabel(linkState(store)), '컴퓨터 확인 실패');
      store.connected = true;
      expect(linkState(store), LinkState.connected);
    });
  });

  group('settings', () {
    test('persists and reloads device preferences', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettings();
      await settings.load();
      expect(settings.density, ListDensity.standard);
      expect(settings.skin, AppSkin.system);
      await settings.setSkin(AppSkin.midnight);
      await settings.setDensity(ListDensity.compact);
      await settings.setColorMyMessages(false);
      var changes = 0;
      settings.addListener(() => changes++);
      await settings.setNotify(routines: false);
      expect(changes, 1);
      final again = AppSettings();
      await again.load();
      expect(again.skin, AppSkin.midnight);
      expect(again.skin.themeMode, ThemeMode.dark);
      expect(again.density, ListDensity.compact);
      expect(again.colorMyMessages, isFalse);
      expect(again.notifyRoutines, isFalse);
      expect(again.notifyBlocking, isTrue);
    });

    test('reads an existing palette until a new skin is saved', () async {
      SharedPreferences.setMockInitialValues({
        'mymaus.settings.palette': 'forest',
      });
      final settings = AppSettings();
      await settings.load();
      expect(settings.skin, AppSkin.meadow);

      await settings.setSkin(AppSkin.system);
      final again = AppSettings();
      await again.load();
      expect(again.skin, AppSkin.system);
    });

    test('honours saved dark mode with a legacy light palette', () async {
      SharedPreferences.setMockInitialValues({
        'mymaus.settings.palette': 'clay',
        'mymaus.settings.theme': 'dark',
      });
      final settings = AppSettings();
      await settings.load();
      expect(settings.skin, AppSkin.foundry);
    });

    test('system switches palettes while a selected skin stays pinned', () {
      final light = mausTheme(Brightness.light);
      final dark = mausTheme(Brightness.dark);
      expect(light.extension<SkinColors>(), AppSkin.daylight.colors);
      expect(dark.extension<SkinColors>(), AppSkin.midnight.colors);
      final meadow = mausTheme(Brightness.dark, AppSkin.meadow);
      expect(meadow.brightness, Brightness.light);
      expect(meadow.extension<SkinColors>(), AppSkin.meadow.colors);
    });

    test('every skin has its own Korean name and keeps its English one', () {
      addTearDown(() => appLanguage = AppLanguage.ko);
      final korean = [for (final skin in AppSkin.values) skin.label];
      expect(korean.toSet(), hasLength(AppSkin.values.length));
      for (final name in korean) {
        expect(name, matches(RegExp(r'^[가-힣 ]+$')));
      }
      expect(AppSkin.midnight.label, '밤');
      appLanguage = AppLanguage.en;
      expect(
        [for (final skin in AppSkin.values) skin.label],
        [
          'Match system',
          'Daybreak',
          'Nightfall',
          'Studio',
          'Twilight',
          'Ember',
          'Charcoal',
          'Tide',
          'Cotton',
          'Grove',
        ],
      );
    });
  });

  group('screens', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      const channel = EventChannel('com.llfbandit.app_links/events');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            MethodChannel(channel.name),
            (_) async => null,
          );
    });

    testWidgets('compact home header keeps both link controls reachable', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(280, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final connection = Connection(
        Uri.parse('https://example.test'),
        '이름이 아주 긴 시험 컴퓨터',
        'test',
      );
      final store = Workspace()
        ..current = connection
        ..connected = true;
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: HomePage(store: store),
        ),
      );
      final header = find.byType(AppBar);
      final name = find.text(connection.name);
      final status = find.bySemanticsLabel('연결 상태: 연결됨');
      final computer = find.bySemanticsLabel(connection.name);
      final centerY = tester.getCenter(name).dy;
      for (final action in [
        name,
        status,
        find.byTooltip('루틴'),
        find.byTooltip('설정'),
      ]) {
        expect(
          tester.getRect(header).contains(tester.getCenter(action)),
          isTrue,
        );
        expect(tester.getCenter(action).dy, closeTo(centerY, 1));
      }
      expect(
        tester.getRect(computer).overlaps(tester.getRect(status)),
        isFalse,
      );
      expect(find.textContaining('MyMaus'), findsNothing);
      expect(find.text('연결됨'), findsNothing);

      await tester.tap(name);
      await tester.pumpAndSettle();
      expect(find.text('연결 상태'), findsOneWidget);
      expect(find.text('연결됨'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('컴퓨터 바꾸기'),
        150,
        scrollable: find.ancestor(
          of: find.text('연결 상태'),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.ensureVisible(find.text('컴퓨터 바꾸기'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('컴퓨터 바꾸기'));
      await tester.pumpAndSettle();
      expect(find.text('다른 컴퓨터 연결'), findsOneWidget);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      await tester.tap(status);
      await tester.pumpAndSettle();
      expect(find.text('연결 상태'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('welcome first, then the unpaired screen', (tester) async {
      await tester.pumpWidget(const MyMaus());
      await tester.pumpAndSettle();
      expect(find.text('MyMausApp에 오신 걸 환영해요'), findsOneWidget);
      expect(find.text('컴퓨터 연결'), findsOneWidget);
      await tester.ensureVisible(find.text('나중에 할게요'));
      await tester.tap(find.text('나중에 할게요'));
      await tester.pumpAndSettle();
      expect(find.text('컴퓨터에 연결해 주세요'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('mymaus.settings.welcomed'), isTrue);
    });

    testWidgets('a phone in English shows the app in English', (tester) async {
      tester.platformDispatcher.localesTestValue = const [Locale('en', 'US')];
      addTearDown(() => appLanguage = AppLanguage.ko);
      await tester.pumpWidget(const MyMaus());
      await tester.pumpAndSettle();
      expect(appLanguage, AppLanguage.en);
      expect(find.text('Welcome to MyMausApp'), findsOneWidget);
      expect(find.textContaining(RegExp('[가-힣]')), findsNothing);
    });

    testWidgets('a language picked in settings wins over the phone', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'mymaus.settings.language': 'en',
      });
      addTearDown(() => appLanguage = AppLanguage.ko);
      final told = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('mymaus/language'),
        (call) async {
          told.add(call.arguments);
          return true;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('mymaus/language'),
          null,
        ),
      );
      final settings = AppSettings();
      addTearDown(settings.dispose);
      await tester.runAsync(settings.load);
      await tester.pumpWidget(MyMaus(settings: settings));
      await tester.pumpAndSettle();
      expect(appLanguage, AppLanguage.en);
      expect(find.text('Welcome to MyMausApp'), findsOneWidget);

      // Back to the phone's Korean on the same screen, without starting over.
      await tester.runAsync(() => settings.setLanguage(LanguageChoice.phone));
      await tester.pumpAndSettle();
      expect(appLanguage, AppLanguage.ko);
      expect(find.text('MyMausApp에 오신 걸 환영해요'), findsOneWidget);
      expect(find.text('Welcome to MyMausApp'), findsNothing);
      expect(told, ['en', null]);
    });

    testWidgets(
      'home warms a bounded set of visible main threads in priority order',
      (tester) async {
        final api = _EmptyRosterApi();
        addTearDown(api.close);
        final store = _PreloadWorkspace()
          ..api = api
          ..connected = true
          ..bots = {
            for (var i = 0; i < 9; i++)
              'bot-$i': {
                'id': 'bot-$i',
                'name': '비서 $i',
                'threadId': 'recent-$i',
                'mainThreadId': 'main-$i',
                'updatedAt': i,
                if (i == 0) 'pinned': true,
                if (i == 1) 'unread': true,
                if (i == 8) 'hidden': true,
              },
          };
        addTearDown(store.dispose);
        await tester.pumpWidget(MaterialApp(home: HomePage(store: store)));
        expect(store.prepared, isEmpty);
        await tester.pump(const Duration(milliseconds: 251));
        expect(store.active, isNull);
        expect(store.prepared, [
          'main-0',
          'main-1',
          'main-7',
          'main-6',
          'main-5',
          'main-4',
        ]);
      },
    );

    testWidgets(
      'a failed initial connection offers retry from the empty home',
      (tester) async {
        final store = _StatusWorkspace()
          ..current = Connection(
            Uri.parse('https://example.test'),
            '컴퓨터',
            'test',
          )
          ..error = '컴퓨터에 다시 연결하는 중이에요.'
          ..retryAt = DateTime.now().add(const Duration(seconds: 4));
        addTearDown(store.dispose);
        await tester.pumpWidget(MaterialApp(home: HomePage(store: store)));
        store.changed();
        await tester.pump();

        // A drop that may still recover keeps the calm loading state.
        expect(find.text('컴퓨터에서 목록을 불러오고 있어요'), findsOneWidget);
        await tester.pump(Workspace.linkGrace);
        expect(find.text('컴퓨터에 연결할 수 없어요'), findsOneWidget);
        expect(find.text('컴퓨터에서 목록을 불러오고 있어요'), findsNothing);
        await tester.tap(find.text('다시 연결'));
        await tester.pump();
        expect(store.retries, 1);
        expect(find.text('다시 연결하는 중…'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('home lists sections and opens row actions', (tester) async {
      final store = Workspace(storage: const FlutterSecureStorage());
      store.bots = {'a': bot('a', pinned: true), 'b': bot('b'), 'c': bot('c')};
      store.rooms = {
        'g': {'id': 'g', 'name': '출시', 'threadId': 't-g'},
      };
      final settings = AppSettings()..homeView = HomeView.list;
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(home: HomePage(store: store)),
        ),
      );
      await tester.pump();
      expect(find.text('고정됨'), findsOneWidget);
      expect(find.text('봇'), findsOneWidget);
      expect(find.text('그룹'), findsOneWidget);
      expect(find.text('모두 조용해요'), findsOneWidget);
      await tester.longPress(find.text('B').last);
      await tester.pumpAndSettle();
      expect(find.text('고정'), findsOneWidget);
      expect(find.text('아래로 이동'), findsOneWidget);
      expect(find.text('위로 이동'), findsNothing);
      expect(find.text('순서 바꾸기'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '출');
      await tester.pump();
      expect(find.byType(RosterTile), findsOneWidget);
      expect(find.text('출시'), findsOneWidget);
      store.dispose();
    });

    testWidgets('every home layout opens the main thread until one is chosen', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = _SplitWorkspace()
        ..bots = {
          'a': {
            ...bot(
              'a',
              tasks: [
                {
                  'threadId': 'main',
                  'title': 'Main Thread',
                  'createdAt': 1,
                  'updatedAt': 2,
                },
                {
                  'threadId': 't-a',
                  'title': '직접 대화',
                  'createdAt': 3,
                  'updatedAt': 4,
                },
                {
                  'threadId': 'peer',
                  'title': '다른 봇의 요청',
                  'createdAt': 5,
                  'updatedAt': 6,
                  'openedBy': {'botId': 'b'},
                },
              ],
            ),
            'mainThreadId': 'main',
          },
        };
      addTearDown(store.dispose);
      final settings = AppSettings()..homeView = HomeView.cards;
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(home: HomePage(store: store)),
        ),
      );
      await tester.pumpAndSettle();
      final agent = find.text('A').last;
      await tester.tap(agent);
      await tester.pumpAndSettle();
      expect(store.active?.thread, 'main');
      expect(find.text('스레드'), findsNothing);

      await tester.tap(agent);
      await tester.pumpAndSettle();
      await tester.tap(find.text('직접 대화'));
      await tester.pumpAndSettle();
      expect(store.active?.thread, 't-a');

      // The thread chosen on purpose opens next time.
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(agent);
      await tester.pumpAndSettle();
      expect(store.active?.thread, 't-a');

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.longPress(agent);
      await tester.pumpAndSettle();
      expect(find.byTooltip('봇 메뉴'), findsOneWidget);
      await tester.tap(find.text('다른 봇의 요청'));
      await tester.pumpAndSettle();
      expect(store.active?.thread, 'peer');

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(agent);
      await tester.pumpAndSettle();
      expect(store.active?.thread, 'peer');

      for (final view in [HomeView.list, HomeView.smallCards]) {
        await tester.pageBack();
        await tester.pumpAndSettle();
        await settings.setHomeView(view);
        await tester.pumpAndSettle();
        await tester.tap(agent);
        await tester.pumpAndSettle();
        expect(store.active?.thread, 'peer', reason: view.name);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'home cards change columns and search still opens list results',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(375, 760));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final store = _SplitWorkspace()
          ..bots = {
            'a': {...bot('a'), 'name': '첫 번째 봇', 'title': '계획을 세워요'},
            'b': {...bot('b'), 'name': '두 번째 봇'},
            'c': {...bot('c'), 'name': '세 번째 봇'},
          };
        final settings = AppSettings();
        addTearDown(settings.dispose);
        addTearDown(store.dispose);
        await tester.pumpWidget(
          AppSettingsScope(
            settings: settings,
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(1.6)),
                child: child!,
              ),
              home: HomePage(store: store),
            ),
          ),
        );
        final first = find.text('첫 번째 봇');
        final second = find.text('두 번째 봇');
        final third = find.text('세 번째 봇');
        expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
        expect(
          tester.getTopLeft(third).dy,
          greaterThan(tester.getTopLeft(first).dy),
        );
        expect(find.text('계획을 세워요'), findsOneWidget);
        // Without a description the state sits right under the name.
        final state = find.text('준비됨');
        expect(
          tester.getTopLeft(state.at(1)).dy - tester.getBottomLeft(second).dy,
          lessThan(16),
        );
        await settings.setHomeView(HomeView.smallCards);
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(first).dy, tester.getTopLeft(third).dy);
        expect(
          tester.getTopLeft(third).dx,
          greaterThan(tester.getTopLeft(second).dx),
        );
        final left = await tester.startGesture(const Offset(108, 255));
        final right = await tester.startGesture(const Offset(267, 255));
        await left.moveBy(const Offset(-24, 0));
        await right.moveBy(const Offset(24, 0));
        await left.moveBy(const Offset(-30, 0));
        await right.moveBy(const Offset(30, 0));
        await left.up();
        await right.up();
        await tester.pumpAndSettle();
        expect(settings.homeView, HomeView.cards);
        expect(tester.takeException(), isNull);
        await tester.enterText(find.byType(TextField), '두 번째');
        await tester.pumpAndSettle();
        expect(find.byType(RosterTile), findsOneWidget);
        await tester.tap(second);
        await tester.pumpAndSettle();
        expect(store.opened, ['t-b']);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    Future<(_PreloadWorkspace, _OrderApi)> arrangeHome(
      WidgetTester tester, {
      bool connected = true,
    }) async {
      await tester.binding.setSurfaceSize(const Size(390, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final api = _OrderApi();
      addTearDown(api.close);
      final store = _PreloadWorkspace()
        ..api = api
        ..connected = connected
        ..bots = {
          for (final id in ['a', 'b', 'c', 'd']) id: bot(id),
        };
      addTearDown(store.dispose);
      final settings = AppSettings()..homeView = HomeView.cards;
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(home: HomePage(store: store)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      return (store, api);
    }

    testWidgets('a held card drags into a new order that is saved', (
      tester,
    ) async {
      final (store, api) = await arrangeHome(tester);
      final hold = await tester.startGesture(
        tester.getCenter(find.text('A').last),
      );
      await tester.pump(const Duration(milliseconds: 520));
      await hold.moveTo(tester.getCenter(find.text('B').last));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      // The other card makes room before the drop.
      expect(
        tester.getCenter(find.text('B').last).dx,
        lessThan(tester.getCenter(find.text('C').last).dx),
      );
      expect(find.text('완료'), findsOneWidget);
      await hold.up();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(api.orders, [
        ['b', 'a', 'c', 'd'],
      ]);
      expect(store.bots.keys, ['b', 'a', 'c', 'd']);
      // Arranging lasts until Done, and a tap on a card opens nothing.
      expect(find.text('완료'), findsOneWidget);
      await tester.tap(find.text('C').last);
      await tester.pump(const Duration(milliseconds: 300));
      expect(store.active, isNull);
      expect(find.byTooltip('봇 메뉴'), findsNothing);
      await tester.tap(find.text('완료'));
      await tester.pumpAndSettle();
      expect(find.text('완료'), findsNothing);
      expect(
        tester.getCenter(find.text('B').last).dx,
        lessThan(tester.getCenter(find.text('A').last).dx),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a card held while the link drops still lands on release', (
      tester,
    ) async {
      final (store, api) = await arrangeHome(tester);
      final hold = await tester.startGesture(
        tester.getCenter(find.text('A').last),
      );
      await tester.pump(const Duration(milliseconds: 520));
      await hold.moveTo(tester.getCenter(find.text('B').last));
      await tester.pump(const Duration(milliseconds: 50));
      store
        ..connected = false
        ..changed();
      await tester.pump(const Duration(milliseconds: 50));
      await hold.up();
      await tester.pump(const Duration(milliseconds: 400));
      Finder lifted() => find.byWidgetPredicate(
        (widget) => widget is AnimatedScale && widget.scale > 1,
      );
      expect(lifted(), findsNothing);
      expect(api.orders, [
        ['b', 'a', 'c', 'd'],
      ]);
      expect(find.text('완료'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('holding a card still starts arranging without the menu', (
      tester,
    ) async {
      final (store, api) = await arrangeHome(tester);
      final before = tester.getCenter(find.text('A').last);
      final hold = await tester.startGesture(
        tester.getCenter(find.text('C').last),
      );
      for (var i = 0; i < 24; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('완료'), findsOneWidget);
      // The search field stops taking taps; the cards only rock in place.
      expect(find.byType(TextField).hitTestable(), findsNothing);
      expect(
        (tester.getCenter(find.text('A').last) - before).distance,
        lessThan(4),
      );
      await hold.up();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byTooltip('봇 메뉴'), findsNothing);
      expect(api.orders, isEmpty);
      // A tap beside the cards ends it, like the home screen of an iPhone.
      await tester.tapAt(const Offset(195, 680));
      await tester.pumpAndSettle();
      expect(find.text('완료'), findsNothing);
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
      expect(store.active, isNull);
    });

    testWidgets('a short hold opens the threads with an order button', (
      tester,
    ) async {
      final (_, api) = await arrangeHome(tester);
      await tester.longPress(find.text('B').last);
      await tester.pumpAndSettle();
      expect(find.byTooltip('봇 메뉴'), findsOneWidget);
      await tester.tap(find.text('순서 편집'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byTooltip('봇 메뉴'), findsNothing);
      expect(find.text('완료'), findsOneWidget);
      // Already arranging, a card lifts at once and moves.
      final hold = await tester.startGesture(
        tester.getCenter(find.text('D').last),
      );
      await tester.pump(const Duration(milliseconds: 220));
      await hold.moveTo(tester.getCenter(find.text('C').last));
      await tester.pump(const Duration(milliseconds: 50));
      await hold.up();
      await tester.pump(const Duration(milliseconds: 300));
      expect(api.orders, [
        ['a', 'b', 'd', 'c'],
      ]);
      await tester.tap(find.text('완료'));
      await tester.pumpAndSettle();
    });

    testWidgets('without a connection a hold only opens the threads', (
      tester,
    ) async {
      final (_, api) = await arrangeHome(tester, connected: false);
      final hold = await tester.startGesture(
        tester.getCenter(find.text('A').last),
      );
      await tester.pump(const Duration(milliseconds: 1300));
      await hold.up();
      await tester.pumpAndSettle();
      expect(find.text('완료'), findsNothing);
      expect(find.byTooltip('봇 메뉴'), findsOneWidget);
      expect(find.text('순서 편집'), findsNothing);
      expect(api.orders, isEmpty);
    });

    testWidgets('updates open the exact unread conversation of a busy bot', (
      tester,
    ) async {
      // A phone: beside a chat the busy row would keep animating.
      await tester.binding.setSurfaceSize(const Size(390, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final semantics = tester.ensureSemantics();
      final store = Workspace(storage: const FlutterSecureStorage())
        ..bots = {
          'a': bot(
            'a',
            busy: true,
            unread: true,
            tasks: [
              {'threadId': 't-a', 'title': '현재 작업', 'busy': true},
              {'threadId': 'finished', 'title': '완료한 작업', 'unread': true},
            ],
          ),
        };
      await tester.pumpWidget(MaterialApp(home: HomePage(store: store)));

      await tester.tap(find.textContaining('작업 중 1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('확인할 내용'), findsOneWidget);
      expect(find.bySemanticsLabel('업데이트 창 닫기'), findsOneWidget);
      await tester.tap(find.byTooltip('닫기'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('업데이트'), findsNothing);
      expect(find.byType(ChatPage), findsNothing);

      await tester.tap(find.textContaining('작업 중 1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('A · 완료한 작업'));
      await tester.pumpAndSettle();

      expect(
        tester.widget<ChatPage>(find.byType(ChatPage)).chat.thread,
        'finished',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
      semantics.dispose();
    });

    testWidgets('a narrow pane drops the last counts instead of cutting one', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = Workspace(storage: const FlutterSecureStorage())
        ..bots = {
          'a': bot(
            'a',
            busy: true,
            unread: true,
            tasks: [
              {'threadId': 't-a', 'title': '현재 작업', 'busy': true},
              {'threadId': 'finished', 'title': '완료한 작업', 'unread': true},
            ],
          ),
        };
      await tester.pumpWidget(MaterialApp(home: HomePage(store: store)));

      expect(find.text('작업 중 1'), findsOneWidget);
      expect(find.textContaining('확인 1'), findsNothing);

      // The test font is wider than the real one, so the pane is wider too.
      await tester.binding.setSurfaceSize(const Size(500, 840));
      await tester.pump();
      expect(find.text('작업 중 1 · 확인 1'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
    });

    testWidgets('a long press hides a waiting update with an undo', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = Workspace(storage: const FlutterSecureStorage())
        ..bots = {
          'a': bot(
            'a',
            tasks: [
              {
                'threadId': 't-a',
                'title': '보고서',
                'activity': 'waiting-on-you',
                'updatedAt': 5,
              },
            ],
          ),
        };
      await tester.pumpWidget(MaterialApp(home: HomePage(store: store)));
      await tester.tap(find.text('내 차례 1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.longPress(find.widgetWithText(ListTile, 'A · 보고서'));
      await tester.pump();
      expect(find.text('A 알림을 숨겼어요'), findsOneWidget);
      expect(store.quietWaits, hasLength(1));
      await tester.tap(find.text('되돌리기'));
      await tester.pump();
      expect(find.widgetWithText(ListTile, 'A · 보고서'), findsOneWidget);
      expect(store.quietWaits, isEmpty);

      await tester.longPress(find.widgetWithText(ListTile, 'A · 보고서'));
      await tester.tap(find.byTooltip('닫기'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('내 차례 1'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
    });

    testWidgets('connection details update while the sheet stays open', (
      tester,
    ) async {
      final store = _StatusWorkspace()
        ..current = Connection(Uri.parse('https://example.test'), 'QA', 'test')
        ..retryAt = DateTime.now().add(const Duration(seconds: 8));
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showStatusSheet(context, store),
                child: const Text('상태 보기'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('상태 보기'));
      await tester.pumpAndSettle();
      expect(find.text('자동 재연결'), findsOneWidget);
      expect(find.textContaining('초 후 다시 연결해요'), findsOneWidget);
      expect(find.text('다시 연결'), findsOneWidget);
      store
        ..retryAt = null
        ..connected = true
        ..changed();
      await tester.pump();
      expect(find.text('자동 재연결'), findsNothing);
      expect(find.text('다시 연결'), findsNothing);
      expect(find.text('컴퓨터와 실시간으로 연결 중이에요.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('computer switcher shows ports for otherwise identical rows', (
      tester,
    ) async {
      final first = Connection(
        Uri.parse('http://localhost:8001'),
        'QA',
        'test',
      );
      final second = Connection(
        Uri.parse('http://localhost:8002'),
        'QA',
        'test',
      );
      final other = Connection(
        Uri.parse('http://other.test:8001'),
        '기타',
        'test',
      );
      final store = _SwitcherWorkspace([first, second, other])..current = first;
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showComputerSwitcher(context, store),
                child: const Text('컴퓨터 선택'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('컴퓨터 선택'));
      await tester.pumpAndSettle();
      expect(find.text('http://localhost:8001'), findsOneWidget);
      expect(find.text('other.test'), findsOneWidget);
      await tester.tap(find.text('http://localhost:8002'));
      await tester.pumpAndSettle();
      expect(store.current, same(second));
    });

    testWidgets('theme picker fits large text and saves the live selection', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = Workspace(storage: const FlutterSecureStorage());
      final settings = AppSettings();
      addTearDown(store.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: ListenableBuilder(
            listenable: settings,
            builder: (context, _) => MaterialApp(
              theme: mausTheme(Brightness.light, settings.skin),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: SettingsPage(store: store),
            ),
          ),
        ),
      );
      await tester.tap(find.text('색상 테마'));
      await tester.pumpAndSettle();
      expect(find.text('시스템 따라가기').hitTestable(), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('밤').hitTestable(),
        180,
        scrollable: find.byType(Scrollable).hitTestable(),
      );
      await tester.tap(find.text('밤').hitTestable());
      await tester.pumpAndSettle();
      final option = tester.element(find.text('밤').hitTestable());
      expect(Theme.of(option).brightness, Brightness.dark);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, '밤'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('mymaus.settings.skin'), 'midnight');
    });

    testWidgets('an unfolded foldable shows the list beside the chat', (
      tester,
    ) async {
      final store = _SplitWorkspace()..bots = {'a': bot('a'), 'b': bot('b')};
      addTearDown(store.dispose);
      // Folded: the cover screen shows one thing at a time.
      await tester.binding.setSurfaceSize(const Size(344, 882));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(home: HomePage(store: store)));
      await tester.pumpAndSettle();
      expect(find.text('대화를 선택해 주세요'), findsNothing);
      // Unfolded, the inner screen is wide enough for both.
      await tester.binding.setSurfaceSize(const Size(720, 860));
      await tester.pumpAndSettle();
      expect(find.text('대화를 선택해 주세요'), findsOneWidget);
      expect(find.byType(RosterTile), findsNWidgets(2));
    });

    testWidgets('a two-screen phone splits along its hinge', (tester) async {
      final store = _SplitWorkspace()..bots = {'a': bot('a'), 'b': bot('b')};
      addTearDown(store.dispose);
      await tester.binding.setSurfaceSize(const Size(1114, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Widget phone(List<DisplayFeature> features) => MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(displayFeatures: features),
            child: HomePage(store: store),
          ),
        ),
      );
      const hinge = DisplayFeature(
        bounds: Rect.fromLTWH(540, 0, 34, 720),
        type: DisplayFeatureType.hinge,
        state: DisplayFeatureState.unknown,
      );
      await tester.pumpWidget(phone(const [hinge]));
      await tester.pumpAndSettle();
      final list = find.byType(RosterTile).first;
      expect(tester.getTopLeft(list).dx, lessThan(540));
      expect(tester.getTopRight(list).dx, lessThanOrEqualTo(540));
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('chat-pane'))).dx,
        574,
      );
      // A flat fold is one screen, so the usual split applies.
      const flat = DisplayFeature(
        bounds: Rect.fromLTWH(557, 0, 0, 720),
        type: DisplayFeatureType.fold,
        state: DisplayFeatureState.postureFlat,
      );
      await tester.pumpWidget(phone(const [flat]));
      await tester.pumpAndSettle();
      expect(tester.getTopRight(list).dx, closeTo(1114 * .36, .01));
    });

    testWidgets('side by side, each pane keeps only its own edge inset', (
      tester,
    ) async {
      final store = _SplitWorkspace()..bots = {'a': bot('a'), 'b': bot('b')};
      addTearDown(store.dispose);
      await tester.binding.setSurfaceSize(const Size(1000, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Future<(double, double)> edges(EdgeInsets padding) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(padding: padding, viewPadding: padding),
                child: HomePage(store: store),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (find.byType(ChatPage).evaluate().isEmpty) {
          await tester.tap(find.byType(RosterTile).first);
          await tester.pumpAndSettle();
        }
        final tiles = find
            .byType(RosterTile)
            .evaluate()
            .map((e) => tester.getTopRight(find.byWidget(e.widget)).dx);
        return (
          tiles.reduce((a, b) => a > b ? a : b),
          tester.getTopLeft(find.byType(CloseButton)).dx,
        );
      }

      final plain = await edges(EdgeInsets.zero);
      // A landscape notch on either side stays out of the pane away from it.
      final notched = await edges(const EdgeInsets.only(left: 80, right: 100));
      expect(notched.$1, plain.$1);
      expect(notched.$2, plain.$2);
    });

    testWidgets('wide home keeps a chat open through resizing and shortcuts', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1150, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = _SplitWorkspace()..bots = {'a': bot('a'), 'b': bot('b')};
      addTearDown(store.dispose);
      await tester.pumpWidget(MaterialApp(home: HomePage(store: store)));
      await tester.pumpAndSettle();
      expect(find.text('대화를 선택해 주세요'), findsOneWidget);
      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is RosterTile && widget.row.id == 'a',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(RosterTile), findsNWidgets(2));
      expect(find.byType(ChatPage), findsOneWidget);
      expect(store.active?.thread, 't-a');

      Future<void> shortcut(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      await shortcut(LogicalKeyboardKey.pageDown);
      expect(store.active?.thread, 't-b');
      await shortcut(LogicalKeyboardKey.pageUp);
      expect(store.active?.thread, 't-a');
      await shortcut(LogicalKeyboardKey.keyK);
      final search = tester.widget<TextField>(
        find.widgetWithText(TextField, '봇, 그룹, 메시지 검색'),
      );
      expect(search.focusNode?.hasFocus, isTrue);

      final detail = tester.state(find.byType(ChatPage));
      await tester.binding.setSurfaceSize(const Size(430, 740));
      await tester.pumpAndSettle();
      expect(find.byType(RosterTile), findsNothing);
      expect(tester.state(find.byType(ChatPage)), same(detail));
      expect(store.opened, ['t-a', 't-b', 't-a']);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ChatPage), findsNothing);
      expect(find.byType(RosterTile), findsNWidgets(2));
      expect(store.active, isNull);

      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is RosterTile && widget.row.id == 'b',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(RosterTile), findsNothing);
      final phoneChat = tester.state(find.byType(ChatPage));
      await tester.binding.setSurfaceSize(const Size(1150, 740));
      await tester.pumpAndSettle();
      expect(find.byType(RosterTile), findsNWidgets(2));
      expect(tester.state(find.byType(ChatPage)), same(phoneChat));
      expect(store.active?.thread, 't-b');
    });

    testWidgets('other pending requests open their own conversation', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(430, 790));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = _SplitWorkspace()
        ..connected = true
        ..bots = {
          'a': {...bot('a'), 'name': '첫 대화'},
          'b': {...bot('b'), 'name': '로그인 요청 봇'},
        };
      addTearDown(store.dispose);
      final feed = HomeFeed(store);
      addTearDown(feed.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: HomePage(store: store, feed: feed),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is RosterTile && widget.row.id == 'a',
        ),
      );
      await tester.pumpAndSettle();
      expect(store.active?.thread, 't-a');
      final shortcut = find.text('다른 대화 1개가 답을 기다려요');
      expect(shortcut, findsNothing);

      feed.last = {
        't-b': {
          'id': 'signin',
          'kind': 'sign-in',
          'signIn': {'site': '시험 사이트'},
        },
      };
      store.changed();
      await tester.pumpAndSettle();
      expect(shortcut, findsOneWidget);
      await tester.tap(shortcut);
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('시험 사이트 로그인'));
      await tester.pumpAndSettle();
      expect(store.active?.thread, 't-b');
      expect(shortcut, findsNothing);
    });

    testWidgets('a wide empty chat pane lists what waits on the person', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1150, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = _SplitWorkspace()
        ..connected = true
        ..bots = {
          'a': {...bot('a', activity: 'waiting-on-you'), 'name': 'Ledger'},
          'b': bot('b', unread: true),
        };
      addTearDown(store.dispose);
      await tester.pumpWidget(MaterialApp(home: HomePage(store: store)));
      await tester.pumpAndSettle();
      final pane = find.byKey(const ValueKey('chat-pane'));
      expect(
        find.descendant(of: pane, matching: find.text('지금 나를 기다려요')),
        findsOneWidget,
      );
      // Unread chats are counted under the list, not mistaken for its rows.
      expect(
        find.descendant(of: pane, matching: find.text('그 밖에 확인할 내용 1')),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(of: pane, matching: find.text('Ledger')),
      );
      await tester.pumpAndSettle();
      expect(store.active?.thread, 't-a');
    });

    testWidgets('a wide screen reopens the chat that was open last', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await tester.binding.setSurfaceSize(const Size(1150, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final computer = Connection(Uri.parse('https://last.example'), 'A', 't');
      _SplitWorkspace launch() => _SplitWorkspace()
        ..current = computer
        ..connected = true
        ..bots = {'a': bot('a'), 'b': bot('b')};

      final first = launch();
      addTearDown(first.dispose);
      await tester.pumpWidget(MaterialApp(home: HomePage(store: first)));
      await tester.pumpAndSettle();
      expect(first.opened, isEmpty);
      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is RosterTile && widget.row.id == 'b',
        ),
      );
      await tester.pumpAndSettle();
      expect(first.opened, ['t-b']);

      final second = launch();
      addTearDown(second.dispose);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(MaterialApp(home: HomePage(store: second)));
      await tester.pumpAndSettle();
      expect(second.opened, ['t-b']);

      // Closing the chat forgets it.
      await tester.tap(find.byType(CloseButton).hitTestable().last);
      await tester.pumpAndSettle();
      final third = launch();
      addTearDown(third.dispose);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(MaterialApp(home: HomePage(store: third)));
      await tester.pumpAndSettle();
      expect(third.opened, isEmpty);
    });

    testWidgets('wide chat regains its workspace after using home Walkie', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1150, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = _SplitWorkspace()
        ..connected = true
        ..bots = {'a': bot('a'), 'b': bot('b')};
      addTearDown(store.dispose);
      final routes = RouteObserver<PageRoute<dynamic>>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routes],
          home: HomePage(store: store, routeObserver: routes),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is RosterTile && widget.row.id == 'a',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('눌러 말하기'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'B').last);
      await tester.pumpAndSettle();
      expect(store.active?.thread, 't-b');
      await tester.tap(find.byType(CloseButton).hitTestable().last);
      await tester.pumpAndSettle();
      expect(store.active?.thread, 't-a');
      expect(store.opened, ['t-a', 't-b', 't-a']);
    });

    testWidgets('settings show voice choices and save the dictation language', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(800, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = Workspace(storage: const FlutterSecureStorage());
      final settings = AppSettings();
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(home: SettingsPage(store: store)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('음성'), findsOneWidget);
      expect(find.text('컴퓨터 목소리로 읽기'), findsOneWidget);
      expect(find.text('받아쓰기 언어'), findsOneWidget);
      expect(find.text('자동 (기기 언어)'), findsOneWidget);
      // the chosen language sits at the right of the row, like 색상 테마
      final dictationRow = tester.widget<ListTile>(
        find.widgetWithText(ListTile, '받아쓰기 언어'),
      );
      expect(dictationRow.subtitle, isNull);
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, '받아쓰기 언어'),
          matching: find.byIcon(Icons.chevron_right),
        ),
        findsOneWidget,
      );
      expect(
        tester.getCenter(find.text('자동 (기기 언어)')).dy,
        moreOrLessEquals(tester.getCenter(find.text('받아쓰기 언어')).dy, epsilon: 2),
      );
      expect(
        tester.getTopLeft(find.text('자동 (기기 언어)')).dx,
        greaterThan(tester.getTopRight(find.text('받아쓰기 언어')).dx),
      );
      await tester.tap(find.text('받아쓰기 언어'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('한국어').last);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, '한국어'), findsWidgets);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('mymaus.dictation.locale'), 'ko-KR');
      await tester.tap(find.text('컴퓨터 목소리로 읽기'));
      await tester.pumpAndSettle();
      expect(prefs.getBool('mymaus.readAloud.computerVoice'), isFalse);
      store.dispose();
    });

    testWidgets('notification settings open with a short note on top', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = Workspace(storage: const FlutterSecureStorage());
      final settings = AppSettings();
      addTearDown(store.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(home: SettingsPage(store: store)),
        ),
      );
      await tester.tap(find.text('알림'));
      await tester.pumpAndSettle();
      final note = find.text(
        keepWords('컴퓨터와 실시간 연결이 유지되는 동안 기기 알림을 받아요.'),
      );
      expect(note, findsOneWidget);
      expect(find.byIcon(Icons.info_outline_rounded), findsOneWidget);
      // the note leads the tab instead of trailing the switches
      expect(
        tester.getBottomLeft(note).dy,
        lessThan(tester.getTopLeft(find.text('기기 알림')).dy),
      );
      expect(
        find.descendant(of: find.byType(SurfacePanel), matching: note),
        findsNothing,
      );
      final lines =
          tester.getSize(note).height /
          tester.widget<Text>(note).style!.fontSize!;
      expect(lines, lessThan(3.2));
    });

    testWidgets('settings let the app language be picked', (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = Workspace(storage: const FlutterSecureStorage());
      final settings = AppSettings();
      addTearDown(store.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(home: SettingsPage(store: store)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, '기기 언어'), findsOneWidget);
      await tester.tap(find.text('앱 언어'));
      await tester.pumpAndSettle();
      expect(find.text('한국어'), findsWidgets);
      await tester.tap(find.text('English').last);
      await tester.pumpAndSettle();
      expect(settings.language, LanguageChoice.en);
      expect(find.widgetWithText(ListTile, 'English'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('mymaus.settings.language'), 'en');
    });

    testWidgets('settings name who made the app', (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = Workspace(storage: const FlutterSecureStorage());
      final settings = AppSettings();
      addTearDown(store.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(home: SettingsPage(store: store)),
        ),
      );
      await tester.tap(find.text('연결·관리'));
      await tester.pumpAndSettle();
      final licenses = find.text('오픈소스 라이선스');
      expect(find.textContaining('hacanna42가 만들었어요'), findsOneWidget);
      // the app is called by its full name, MyMausApp
      expect(find.widgetWithText(ListTile, 'MyMausApp'), findsOneWidget);
      expect(find.text('MyMaus'), findsNothing);
      await tester.tap(licenses);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('© 2026 hacanna42'), findsOneWidget);
      expect(find.text('MyMausApp'), findsWidgets);
    });

    test('sharing and microphone help call the app MyMausApp', () {
      expect(DictationCopy.micDenied, contains('MyMausApp의 마이크'));
      expect(ShareCopy.title, 'MyMausApp으로 보내기');
      expect(ShareCopy.notPaired, startsWith('먼저 MyMausApp을'));
      appLanguage = AppLanguage.en;
      addTearDown(() => appLanguage = AppLanguage.ko);
      expect(ShareCopy.title, 'Send to MyMausApp');
      expect(DictationCopy.micDenied, contains('for MyMausApp'));
    });

    testWidgets(
      'appearance choices fit narrow screens with larger font sizes',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(280, 750);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = Workspace();
        final settings = AppSettings();
        addTearDown(store.dispose);
        addTearDown(settings.dispose);
        await tester.pumpWidget(
          AppSettingsScope(
            settings: settings,
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(2)),
                child: child!,
              ),
              home: SettingsPage(store: store),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final row = find.widgetWithText(ListTile, '목록·대화 간격');
        await tester.scrollUntilVisible(
          row,
          180,
          scrollable: find.byWidgetPredicate(
            (widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down,
          ),
        );
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pumpAndSettle();
        await tester.tap(find.text('넉넉하게'));
        await tester.pumpAndSettle();
        expect(settings.density, ListDensity.comfortable);
        expect(find.widgetWithText(ListTile, '넉넉하게'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('settings and theme lists run under the home indicator', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(466, 678);
      tester.view.padding = const FakeViewPadding(right: 90, bottom: 34);
      addTearDown(tester.view.reset);
      final store = Workspace();
      final settings = AppSettings();
      addTearDown(store.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        AppSettingsScope(
          settings: settings,
          child: MaterialApp(home: SettingsPage(store: store)),
        ),
      );
      await tester.pumpAndSettle();

      void expectToBottom() {
        final list = find.byType(ListView).first;
        expect(tester.getRect(list).bottom, 678);
        final padding = tester
            .widget<ListView>(list)
            .padding!
            .resolve(TextDirection.ltr);
        expect(padding.bottom, greaterThanOrEqualTo(34));
        // the status column on the right stays clear
        expect(tester.getRect(list).right, lessThanOrEqualTo(466 - 90));
      }

      expectToBottom();
      await tester.tap(find.text('색상 테마'));
      await tester.pumpAndSettle();
      expect(find.byType(SkinPickerPage), findsOneWidget);
      expectToBottom();
      expect(tester.takeException(), isNull);
    });
  });
}
