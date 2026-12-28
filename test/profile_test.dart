import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/chat/threads_sheet.dart';
import 'package:mymausbot/computer_abilities.dart';
import 'package:mymausbot/features/activity.dart';
import 'package:mymausbot/features/activity_rules.dart';
import 'package:mymausbot/features/apps.dart';
import 'package:mymausbot/features/apps_rules.dart';
import 'package:mymausbot/features/bot_profile.dart';
import 'package:mymausbot/features/memory.dart';
import 'package:mymausbot/features/memory_rules.dart';
import 'package:mymausbot/features/profile_instructions.dart';
import 'package:mymausbot/features/profile_rules.dart';
import 'package:mymausbot/features/profile_ui.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/workspace.dart';

typedef Sent = ({
  String method,
  String path,
  Json? body,
  Map<String, String>? query,
});

/// Answers calls from a table of "METHOD path" handlers and records them.
class FakeApi extends MausApi {
  FakeApi(this.routes) : super(Uri.parse('http://fake.local'));
  final Map<String, FutureOr<Object> Function(Sent)> routes;
  final sent = <Sent>[];

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final request = (method: method, path: path, body: body, query: query);
    sent.add(request);
    final handler = routes['$method $path'];
    if (handler == null) throw const ApiError(404);
    final answer = await handler(request);
    if (answer is ApiError) throw answer;
    return answer as Json;
  }
}

class _SwitchableWorkspace extends Workspace {
  _SwitchableWorkspace(this.selectedApi) : super(cacheChats: false);

  MausApi selectedApi;

  @override
  MausApi get api => selectedApi;
}

class _MainThreadWorkspace extends Workspace {
  _MainThreadWorkspace() : super(cacheChats: false);

  final chosen = <String>[];

  @override
  Future<void> setMainThread(Conversation chat, String thread) async =>
      chosen.add(thread);
}

Json engine(
  String id, {
  bool available = true,
  List<String> models = const ['m1', 'm2'],
  List<String> efforts = const ['low', 'high'],
}) => {
  'instanceId': id,
  'driverKind': 'codex',
  'displayName': id.toUpperCase(),
  'snapshot': {'state': available ? 'available' : 'unavailable'},
  'models': {
    'default': models.first,
    'options': [
      for (final model in models) {'id': model, 'label': 'Model $model'},
    ],
  },
  'capabilities': {'effortLevels': efforts},
};

Widget host(Widget page) => MaterialApp(home: page);

void main() {
  testWidgets('chief role is shown and the phone explains where to change it', (
    tester,
  ) async {
    final api = FakeApi({
      'GET /api/bots/b1/skills': (_) => <String, Object?>{'skills': []},
      'GET /api/bots/b2/skills': (_) => <String, Object?>{'skills': []},
    });
    final store = _SwitchableWorkspace(api)
      ..bots = {
        'b1': {'id': 'b1', 'name': 'Scout', 'chiefOfStaff': true},
        'b2': {'id': 'b2', 'name': 'Helper'},
      };
    addTearDown(store.dispose);
    await tester.pumpWidget(host(BotProfilePage(store: store, botId: 'b1')));
    await tester.pumpAndSettle();
    expect(find.text('비서실장'), findsOneWidget);
    await tester.tap(find.text('비서실장'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    await tester.pumpWidget(host(BotProfilePage(store: store, botId: 'b2')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('비서실장으로 지정'));
    await tester.pumpAndSettle();
    expect(find.text('컴퓨터에서 바꿀 수 있어요'), findsOneWidget);
    expect(api.sent.where((s) => s.method == 'PATCH'), isEmpty);
  });

  group('settings the computer opened to phones', () {
    final open = ComputerAbilities.read({
      'botSettings': 1,
      'botDepth': 2,
      'botFields': ['chiefOfStaff', 'mainThreadChoice', 'approvalMode', 'cwd'],
    });

    testWidgets('role, approval, folder and skills save from here', (
      tester,
    ) async {
      var saved = <String, dynamic>{'id': 'b1', 'name': 'Scout', 'cwd': '/a'};
      final api = FakeApi({
        'GET /api/bots/b1/skills': (_) => <String, Object?>{
          'skills': [
            {'name': 'notes', 'enabled': true},
          ],
        },
        'PATCH /api/bots/b1/skills/notes': (sent) => <String, Object?>{
          'skill': {'name': 'notes', ...sent.body!},
        },
        'PATCH /api/bots/b1': (sent) => <String, Object?>{
          'bot': saved = {...saved, ...sent.body!},
        },
        'PATCH /api/bots/b1/tasks/t1': (_) => <String, Object?>{'bot': saved},
      });
      final store = _SwitchableWorkspace(api)
        ..abilities = open
        ..instances = [engine('codex')]
        ..bots = {'b1': saved};
      addTearDown(store.dispose);
      await tester.pumpWidget(
        host(BotProfilePage(store: store, botId: 'b1', threadId: 't1')),
      );
      await tester.pumpAndSettle();
      List<Json?> patches() => [
        for (final sent in api.sent)
          if (sent.method == 'PATCH') sent.body,
      ];
      Future<void> tap(Finder target) async {
        await tester.scrollUntilVisible(
          target,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tester.tap(find.text('비서실장으로 지정'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '지정'));
      await tester.pumpAndSettle();
      expect(patches().last, {'chiefOfStaff': true});
      expect(find.text('비서실장'), findsOneWidget);

      await tap(find.text('승인'));
      // Codex has no level of its own for edits, and Custom stays put.
      expect(find.text('편집 자동 허용'), findsNothing);
      expect(find.text('사용자 지정'), findsNothing);
      await tester.tap(find.text('전체 권한'));
      await tester.pumpAndSettle();
      expect(patches(), hasLength(1));
      await tester.tap(find.widgetWithText(FilledButton, '바꾸기'));
      await tester.pumpAndSettle();
      // A thread keeps the level it began with until it is told otherwise.
      expect(patches().skip(1), [
        {'approvalMode': 'full'},
        {'refreshPermissions': true},
      ]);
      expect(api.sent.last.path, '/api/bots/b1/tasks/t1');

      await tap(find.text('작업 폴더'));
      await tester.enterText(find.byType(TextField).last, '');
      await tester.tap(find.widgetWithText(FilledButton, '저장').last);
      await tester.pumpAndSettle();
      expect(patches().last, {'cwd': null});

      await tap(find.byType(Switch));
      expect(patches().last, {'enabled': false});
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    });

    testWidgets('a thread becomes the main one', (tester) async {
      final store = _MainThreadWorkspace()
        ..abilities = open
        ..bots = {
          'b1': {
            'id': 'b1',
            'mainThreadId': 'old',
            'tasks': [
              {'threadId': 'old', 'title': 'Old'},
              {'threadId': 'new', 'title': 'New'},
            ],
          },
        };
      addTearDown(store.dispose);
      await tester.pumpWidget(
        host(
          Scaffold(
            body: ThreadList(
              store: store,
              chat: const Conversation('b1', 'old', 'Scout', room: false),
              onOpen: (_) {},
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('스레드 메뉴').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('메인 스레드로 지정'));
      await tester.pumpAndSettle();
      expect(store.chosen, ['new']);
    });
  });

  testWidgets('main thread is marked and listed above pinned threads', (
    tester,
  ) async {
    final api = FakeApi({});
    final store = _SwitchableWorkspace(api)
      ..bots = {
        'b1': {
          'id': 'b1',
          'threadId': 'old',
          'mainThreadId': 'new',
          'tasks': [
            {'threadId': 'old', 'title': 'Old', 'pinned': true},
            {'threadId': 'new', 'title': 'New'},
          ],
        },
      };
    addTearDown(store.dispose);
    await tester.pumpWidget(
      host(
        Scaffold(
          body: ThreadList(
            store: store,
            chat: Conversation('b1', 'old', 'Scout', room: false),
            onOpen: (_) {},
          ),
        ),
      ),
    );
    Finder row(String title) =>
        find.ancestor(of: find.text(title), matching: find.byType(ListTile));
    expect(
      find.descendant(of: row('New'), matching: find.text('메인 스레드')),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(row('New')).dy,
      lessThan(tester.getTopLeft(row('Old')).dy),
    );

    // The computer refuses this change from a paired phone, so the menu
    // explains where to make it instead of sending it.
    await tester.tap(
      find.descendant(of: row('Old'), matching: find.byTooltip('스레드 메뉴')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('메인 스레드로 지정'));
    await tester.pumpAndSettle();
    expect(find.text('컴퓨터에서 바꿀 수 있어요'), findsOneWidget);
    expect(api.sent, isEmpty);
  });

  group('profile rules', () {
    test('names and labels are one line and bounded', () {
      expect(nameProblem('  '), isNotNull);
      expect(nameProblem('Researcher'), isNull);
      expect(nameProblem('a' * 101), isNotNull);
      expect(nameProblem('two\nlines'), isNotNull);
      expect(titleProblem(''), isNull);
      expect(titleProblem('b' * 201), isNotNull);
    });

    test('instructions are counted in UTF-8 bytes', () {
      expect(instructionBytes('abc'), 3);
      expect(instructionBytes('안녕'), 6);
    });

    test('avatar types and stored paths', () {
      expect(avatarMime('Photo.JPG'), 'image/jpeg');
      expect(avatarMime('image/webp'), 'image/webp');
      expect(avatarMime('scan.heic'), isNull);
      expect(
        avatarUrlFromPath('/Users/me/attachments/ab12-cd.png'),
        '/api/attachments/ab12-cd.png',
      );
      expect(avatarUrlFromPath('../../etc/passwd'), isNull);
      expect(avatarUrlFromPath('x/evil name.png'), isNull);
    });

    test('approval mode falls back to the legacy auto bit', () {
      expect(approvalModeOf({'approvalMode': 'full'}), 'full');
      expect(
        approvalModeOf({'approvalMode': 'later', 'autoApprove': true}),
        'auto',
      );
      expect(approvalModeOf({}), 'ask');
      expect(approvalLabel('edits'), '편집 자동 허용');
    });

    test('place and folder', () {
      expect(placeOf({}), 'auto');
      expect(placeLabel('cloud', backend: 'vps'), '내 서버');
      expect(placeLabel('cloud'), '클라우드 컴퓨터');
      expect(placeLabel('mars'), '기타');
      expect(folderOf({'cwd': '  '}), isNull);
      expect(folderOf({'cwd': '/work'}), '/work');
    });

    test('model choices, defaults and apply rule', () {
      final engines = parseEngines({
        'instances': [
          engine('a'),
          engine('b', available: false),
          {'nope': 1},
        ],
      });
      expect(engines.map((e) => e.id), ['a', 'b']);
      const saved = (instanceId: 'b', model: 'old', effort: 'high');
      expect(engineChoices(engines, saved).map((e) => e.id), ['b', 'a']);
      expect(modelChoices(engines.first, 'gone').map((m) => m.id), [
        'm1',
        'm2',
        'gone',
      ]);
      final picked = engineDefaults(engines.first, saved);
      expect(picked, (instanceId: 'a', model: 'm1', effort: null));
      expect(
        canApplyModel(
          loaded: true,
          busy: false,
          engine: engines.first,
          draft: picked,
          saved: saved,
        ),
        isTrue,
      );
      expect(
        canApplyModel(
          loaded: true,
          busy: true,
          engine: engines.first,
          draft: picked,
          saved: saved,
        ),
        isFalse,
      );
      expect(
        canApplyModel(
          loaded: true,
          busy: false,
          engine: engines.last,
          draft: saved,
          saved: (instanceId: 'b', model: 'old', effort: null),
        ),
        isFalse,
      );
      expect(selectionJson(picked), {'instanceId': 'a', 'model': 'm1'});
    });

    test('skills are read defensively', () {
      final result = {
        'skills': [
          'notes',
          {'name': 'pdf', 'description': 'Read PDFs', 'enabled': false},
          {'name': 'deck', 'origin': 'library'},
          {'description': 'no name'},
        ],
        'library': ['notes', 'sheets'],
      };
      final skills = parseSkills(result);
      expect(skills.map((s) => s.name), ['notes', 'pdf', 'deck']);
      expect(skills[1].enabled, isFalse);
      expect(skills[2].library, isTrue);
      final available = parseAvailableSkills(result, skills);
      expect(available.map((s) => s.name), ['sheets']);
      expect(available.single.enabled, isFalse);
      expect(parseSkills({'unexpected': true}), isEmpty);
    });
  });

  group('overview and activity rules', () {
    test('grants are read lossily', () {
      expect(readGrants(null), isNull);
      expect(readGrants([]), isEmpty);
      expect(
        readGrants([
          {'bad': 1},
        ]),
        isNull,
      );
      final grants = readGrants([
        {'slug': 'gmail', 'level': 'all'},
        {'slug': 'slack', 'level': 'future', 'toolCount': 3},
        'junk',
      ])!;
      expect(grants.map((g) => g.level), ['all', 'partial']);
      expect(grantSummary(grants.last), '도구 3개');
    });

    test('activity is newest first and grouped by day', () {
      final now = DateTime(2026, 11, 26, 15);
      final rows = parseActivity({
        'rows': [
          {
            'at': DateTime(2026, 11, 25, 23).toUtc().toIso8601String(),
            'tool': 'gmail_send',
            'label': '',
            'outcome': 'ran',
          },
          {
            'at': DateTime(2026, 11, 26, 9).toUtc().toIso8601String(),
            'tool': 'search',
            'label': 'Searched the web',
            'outcome': 'failed',
          },
          {'at': 'never', 'tool': 'x'},
        ],
      });
      expect(rows.map((r) => r.label), ['Searched the web', 'gmail_send']);
      expect(groupByDay(rows, now).map((g) => g.$1), ['오늘', '어제']);
      expect(dayHeading(DateTime(2026, 3, 1), now), '3월 1일');
      expect(dayHeading(DateTime(2025, 3, 1), now), '2025년 3월 1일');
      expect(outcomeLabel('waiting'), '응답 대기');
    });
  });

  group('team memory rules', () {
    test('entries parse, refuse unsafe ids and group by kind', () {
      final entries = parseMemory({
        'entries': [
          {'id': 'p1', 'kind': 'person', 'name': 'Mina', 'detail': 'PM'},
          {
            'id': 'd1',
            'kind': 'decision',
            'name': 'Ship Friday',
            'status': 'proposed',
            'source': {'botId': 'b1', 'botName': 'Scout'},
          },
          {'id': '../other', 'kind': 'term', 'name': 'Bad'},
          {
            'id': 't1',
            'kind': 'term',
            'name': 'OKR',
            'aliases': ['objectives'],
            'source': {'botName': 'you'},
          },
        ],
      });
      expect(entries.map((e) => e.id), ['p1', 'd1', 't1']);
      final (:pending, :groups) = groupMemory(entries);
      expect(pending.single.sourceLine, 'Scout 제안');
      expect(groups.map((g) => g.$1), ['person', 'term']);
      expect(groups.last.$2.single.sourceLine, '내가 추가함');
      expect(memoryIdSafe('a_b-1'), isTrue);
      expect(memoryIdSafe('a/b'), isFalse);
    });

    test('sections and validation', () {
      expect(
        memorySections([
          {'section': 'Sales'},
          {'section': ' '},
          {'section': 'Sales'},
          {},
        ]),
        ['', 'Sales'],
      );
      expect(memoryProblem(name: ' ', detail: ''), isNotNull);
      expect(memoryProblem(name: 'Mina', detail: ''), isNull);
    });
  });

  group('connected apps rules', () {
    test('an unreadable credential store keeps the last inventory', () {
      final first = acceptInventory(
        (statuses: null, unreadable: false),
        {
          'services': {
            'gmail': {
              'connected': true,
              'accounts': [
                {'id': 'ca_1', 'alias': ' ', 'status': 'ACTIVE'},
              ],
            },
          },
        },
      );
      expect(first.statuses!['gmail']!.connected, isTrue);
      expect(accountName(first.statuses!['gmail']!.accounts.single), '기본 계정');
      final second = acceptInventory(first, {
        'services': {},
        'credentialStore': 'unavailable',
      });
      expect(second.unreadable, isTrue);
      expect(second.statuses, same(first.statuses));
    });

    test('aliases, limits, filter and managed X', () {
      expect(additionalAccountAlias('  '), isNull);
      expect(additionalAccountAlias('w' * 80)!.length, 64);
      final five = [
        for (var i = 0; i < 5; i++) (id: '$i', alias: null, status: 'ACTIVE'),
      ];
      expect(canAddAnotherAccount(five), isFalse);
      expect(connectUnavailable('managed', 'twitter'), isTrue);
      expect(connectUnavailable('self-hosted', 'twitter'), isFalse);
      expect(connectorSlugSafe('../x'), isFalse);
      const cards = [
        (slug: 'gmail', label: 'Gmail', blurb: ''),
        (slug: 'slack', label: 'Slack', blurb: ''),
      ];
      expect(filterCards(cards, 'GMA').single.slug, 'gmail');
      expect(accountStatusLabel('EXPIRED'), '만료됨');
      expect(accountStatusLabel('NEEDS_REAUTH'), 'Needs Reauth');
    });

    test('per-bot access follows scopes, then tools, then the switch', () {
      expect(
        botAccess({
          'connectorScopes': {
            'apps': {'gmail': 'read', 'slack': 'write'},
          },
          'composio': true,
        }, 'gmail'),
        'read',
      );
      expect(
        botAccess({
          'connectorScopes': {'apps': <String, Object?>{}},
        }, 'slack'),
        'off',
      );
      expect(
        botAccess({
          'connectorTools': {'slack': {}},
        }, 'slack'),
        'on',
      );
      expect(
        botAccess({'connectorTools': <String, Object?>{}}, 'slack'),
        'off',
      );
      expect(botAccess({'composio': false}, 'slack'), 'off');
      expect(botAccess({}, 'slack'), 'on');
    });

    test('feature failures speak Korean', () {
      expect(featureFailure(const ApiError(403), forbidden: '권한 없음'), '권한 없음');
      expect(featureFailure(const ApiError(404)), contains('업데이트'));
    });
  });

  group('screens', () {
    testWidgets('a pending instruction save stays with its original computer', (
      tester,
    ) async {
      final pending = Completer<Json>();
      final first = FakeApi({
        'PATCH /api/bots/b1/profile': (_) => pending.future,
      });
      final next = FakeApi({});
      final store = _SwitchableWorkspace(first)
        ..bots = {
          'b1': {'id': 'b1', 'soul': '첫 컴퓨터 지시사항'},
        };
      addTearDown(store.dispose);
      await tester.pumpWidget(
        host(InstructionsPage(store: store, botId: 'b1')),
      );
      await tester.enterText(find.byType(TextField), '편집한 지시사항');
      await tester.pump();
      await tester.tap(find.text('저장'));
      await tester.pump();
      expect(first.sent.single.body, {'soul': '편집한 지시사항'});

      store.selectedApi = next;
      store.bots = {
        'b1': {'id': 'b1', 'soul': '다른 컴퓨터 지시사항'},
      };
      store.changed();
      pending.complete({
        'bot': {'id': 'b1', 'soul': '편집한 지시사항'},
      });
      await tester.pumpAndSettle();

      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('컴퓨터가 바뀌었어요.'), findsOneWidget);
      expect(store.bots['b1']?['soul'], '다른 컴퓨터 지시사항');
      expect(next.sent, isEmpty);
    });

    Workspace storeWith(Json bot) =>
        Workspace()..bots = {field(bot, 'id')!: bot};

    testWidgets('profile renames the bot and shows read-only policy', (
      tester,
    ) async {
      final store = storeWith({
        'id': 'b1',
        'name': 'Scout',
        'title': 'Research',
        'soul': 'Be brief.',
        'approvalMode': 'edits',
        'computer': 'browser',
        'modelSelection': {'instanceId': 'a', 'model': 'm1'},
      });
      final api = FakeApi({
        'GET /api/instances': (_) => {
          'instances': [engine('a')],
        },
        'GET /api/bots/b1/skills': (_) => {
          'skills': [
            {'name': 'pdf', 'origin': 'library'},
          ],
          'library': [
            {'name': 'available'},
          ],
        },
        'PATCH /api/bots/b1/profile': (sent) => {
          'bot': {'id': 'b1', ...?sent.body},
        },
      });
      tester.view.physicalSize = const Size(1080, 2600);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        host(BotProfilePage(store: store, botId: 'b1', api: api)),
      );
      await tester.pumpAndSettle();
      expect(find.text('이름과 라벨'), findsOneWidget);

      await tester.tap(find.text('이름과 라벨'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Scout'), 'Finder');
      await tester.pump();
      final save = find.widgetWithText(FilledButton, '저장').hitTestable();
      await tester.scrollUntilVisible(
        save,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      final patch = api.sent.lastWhere((s) => s.method == 'PATCH');
      expect(patch.body, {'name': 'Finder'});
      expect(field(store.bots['b1'], 'name'), 'Finder');
      expect(find.textContaining('바뀌었어요'), findsNothing);

      await tester.scrollUntilVisible(
        find.text('Be brief.'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Be brief.'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('라이브러리'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('편집 자동 허용'), findsOneWidget);
      expect(find.text('브라우저'), findsOneWidget);
      expect(find.textContaining('전용 작업 공간'), findsOneWidget);
      expect(find.text('pdf'), findsOneWidget);
      await tester.tap(find.text('스킬 라이브러리'));
      await tester.pumpAndSettle();
      expect(find.text('이 봇에 배정됨'), findsOneWidget);
      expect(find.text('사용 중'), findsOneWidget);
      expect(find.text('available'), findsOneWidget);
      expect(find.text('배정 안 됨'), findsOneWidget);
    });

    testWidgets('bot default model names the thread shown on the phone', (
      tester,
    ) async {
      const original = {'instanceId': 'a', 'model': 'm1'};
      const picked = {'instanceId': 'a', 'model': 'm2', 'effort': 'high'};
      const separate = {'instanceId': 'a', 'model': 'm3'};
      final bot = <String, dynamic>{
        'id': 'b1',
        'name': 'Scout',
        'threadId': 'desktop',
        'modelSelection': original,
        'tasks': [
          {'threadId': 'desktop', 'modelSelection': separate},
          {'threadId': 'phone', 'modelSelection': original},
        ],
      };
      final saved = {
        ...bot,
        'modelSelection': picked,
        'tasks': [
          {'threadId': 'desktop', 'modelSelection': separate},
          {'threadId': 'phone', 'modelSelection': picked},
        ],
      };
      final api = FakeApi({
        'GET /api/instances': (_) => {
          'instances': [
            engine('a', models: ['m1', 'm2', 'm3']),
          ],
        },
        'PATCH /api/bots/b1/model': (_) => const ApiError(409),
        'PATCH /api/bots/b1/tasks/phone': (_) => {'bot': saved},
      });
      addTearDown(api.close);
      final store = storeWith(bot);
      addTearDown(store.dispose);

      Widget profile() => host(
        BotProfilePage(
          store: store,
          botId: 'b1',
          threadId: 'phone',
          initialTab: BotProfileTab.model,
          api: api,
        ),
      );
      await tester.pumpWidget(profile());
      await tester.pumpAndSettle();

      final model = find.byKey(const ValueKey('model-a'));
      await tester.ensureVisible(model);
      await tester.tap(model);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Model m2').last);
      await tester.pumpAndSettle();
      final high = find.widgetWithText(ChoiceChip, '높음');
      await tester.ensureVisible(high);
      await tester.tap(high);
      await tester.pumpAndSettle();
      final apply = find.text('모델 적용');
      await tester.ensureVisible(apply);
      await tester.tap(apply);
      await tester.pumpAndSettle();

      final write = api.sent.singleWhere(
        (request) => request.method == 'PATCH',
      );
      expect(write.path, '/api/bots/b1/tasks/phone');
      expect(write.body, {
        'modelSelection': picked,
        'updateBotDefault': true,
        'requireAvailableModel': true,
      });
      expect(store.bots['b1']?['modelSelection'], picked);
      expect(
        objects(store.bots['b1']?['tasks']).first['modelSelection'],
        separate,
      );

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(profile());
      await tester.pumpAndSettle();
      await tester.ensureVisible(model);
      expect(
        find.descendant(of: model, matching: find.text('Model m2')),
        findsWidgets,
      );
      expect(tester.widget<ChoiceChip>(high).selected, isTrue);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '모델 적용'))
            .onPressed,
        isNull,
      );
    });

    testWidgets(
      'profile tabs show the active bot’s activity, routines and model',
      (tester) async {
        final store = storeWith({
          'id': 'b1',
          'name': 'Scout',
          'threadId': 't1',
          'modelSelection': {'instanceId': 'a', 'model': 'm1'},
          'tasks': [
            {'threadId': 't1', 'title': '오늘 대화'},
            {'threadId': 't2', 'title': '어제 대화'},
          ],
        });
        addTearDown(store.dispose);
        final api = FakeApi({
          'GET /api/instances': (_) => {
            'instances': [engine('a')],
          },
          'GET /api/bots/b1/skills': (_) => {'skills': <Json>[]},
          'GET /api/bots/b1/activity': (_) => {
            'rows': [
              {
                'at': DateTime.now().millisecondsSinceEpoch,
                'label': '자료 검토',
                'outcome': 'ran',
              },
            ],
          },
          'GET /api/routines': (_) => {
            'routines': [
              {'id': 'ours', 'name': '아침 보고', 'botId': 'b1'},
              {'id': 'theirs', 'name': '다른 봇의 루틴', 'botId': 'b2'},
            ],
          },
        });
        addTearDown(api.close);
        await tester.pumpWidget(
          host(
            BotProfilePage(
              store: store,
              botId: 'b1',
              threadId: 't1',
              initialTab: BotProfileTab.threads,
              api: api,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('오늘 대화'), findsOneWidget);
        expect(
          api.sent.where((request) => request.path == '/api/instances'),
          isEmpty,
        );
        expect(
          api.sent.where((request) => request.path.endsWith('/skills')),
          isEmpty,
        );
        await tester.tap(find.text('최근 일'));
        await tester.pumpAndSettle();
        expect(find.text('자료 검토'), findsOneWidget);
        await tester.tap(find.text('루틴'));
        await tester.pumpAndSettle();
        expect(find.text('아침 보고'), findsOneWidget);
        expect(find.text('다른 봇의 루틴'), findsNothing);
        await tester.tap(find.text('모델'));
        await tester.pumpAndSettle();
        expect(find.text('이 스레드'), findsOneWidget);
        expect(find.text('봇 기본 모델'), findsOneWidget);
        expect(
          api.sent.where((request) => request.path == '/api/instances'),
          hasLength(1),
        );
        expect(
          api.sent.where((request) => request.path.endsWith('/skills')),
          isEmpty,
        );
        await tester.tap(find.byTooltip('프로필 편집'));
        await tester.pumpAndSettle();
        expect(find.text('이름과 라벨'), findsOneWidget);
        expect(
          api.sent.where((request) => request.path.endsWith('/skills')),
          hasLength(1),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('profile says when the bot is gone', (tester) async {
      await tester.pumpWidget(
        host(
          BotProfilePage(
            store: Workspace(),
            botId: 'missing',
            api: FakeApi({}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('이 봇을 찾을 수 없어요'), findsOneWidget);
    });

    testWidgets('activity page shows overview and day groups', (tester) async {
      final store = storeWith({'id': 'b1', 'name': 'Scout'});
      final api = FakeApi({
        'GET /api/bots/b1/overview': (_) => {
          'who': {'name': 'Scout', 'title': 'Research'},
          'does': ['Morning digest at 8:00'],
          'grants': [],
          'recent': [],
        },
        'GET /api/bots/b1/activity': (_) => {
          'rows': [
            {
              'at': DateTime.now().toUtc().toIso8601String(),
              'tool': 'search',
              'label': 'Searched the web',
              'outcome': 'ran',
            },
          ],
        },
      });
      await tester.pumpWidget(
        host(ActivityPage(store: store, botId: 'b1', api: api)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Morning digest at 8:00'), findsOneWidget);
      expect(find.text('연결된 앱에서 허용된 도구가 없어요.'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Searched the web'), 300);
      expect(find.text('오늘'), findsOneWidget);
      expect(find.text('실행함'), findsOneWidget);
    });

    testWidgets('activity page words a forbidden overview', (tester) async {
      final api = FakeApi({
        'GET /api/bots/b1/overview': (_) => const ApiError(403),
        'GET /api/bots/b1/activity': (_) => {'rows': []},
      });
      await tester.pumpWidget(
        host(ActivityPage(store: Workspace(), botId: 'b1', api: api)),
      );
      await tester.pumpAndSettle();
      expect(find.text('이 연결에서는 봇 개요를 볼 수 없어요.'), findsOneWidget);
      expect(find.text('아직 기록된 활동이 없어요.'), findsOneWidget);
    });

    testWidgets('activity refuses delayed rows from a different computer', (
      tester,
    ) async {
      final old = Completer<Json>();
      final first = FakeApi({
        'GET /api/bots/b1/overview': (_) => {
          'who': {'name': 'Previous bot'},
        },
        'GET /api/bots/b1/activity': (_) => old.future,
      });
      final next = FakeApi({
        'GET /api/bots/b1/overview': (_) => const ApiError(403),
        'GET /api/bots/b1/activity': (_) => const ApiError(403),
      });
      final store = _SwitchableWorkspace(first);
      addTearDown(store.dispose);
      await tester.pumpWidget(host(ActivityPage(store: store, botId: 'b1')));
      store.selectedApi = next;
      store.changed();
      await tester.pumpAndSettle();
      old.complete({
        'rows': [
          {
            'at': DateTime.now().toUtc().toIso8601String(),
            'label': 'Previous activity',
            'tool': 'fake',
            'outcome': 'ran',
          },
        ],
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('Previous'), findsNothing);
      expect(find.text('이 연결에서는 봇 개요를 볼 수 없어요.'), findsOneWidget);
      expect(find.text('이 연결에서는 활동 기록을 볼 수 없어요.'), findsOneWidget);
    });

    testWidgets('team memory remembers a proposal and adds an entry', (
      tester,
    ) async {
      var entries = <Json>[
        {'id': 'p1', 'kind': 'person', 'name': 'Mina', 'detail': 'PM'},
        {
          'id': 'd1',
          'kind': 'decision',
          'name': 'Ship Friday',
          'status': 'proposed',
          'revision': 'decision-v1',
          'source': {'botId': 'b1', 'botName': 'Scout'},
        },
      ];
      final api = FakeApi({
        'GET /api/team-memory': (_) => {'entries': entries},
        'PATCH /api/team-memory/d1': (_) {
          entries = [
            entries.first,
            {...entries.last, 'status': 'accepted'},
          ];
          return {'entries': entries};
        },
        'POST /api/team-memory': (sent) {
          entries = [
            ...entries,
            {'id': 'n1', ...?sent.body},
          ];
          return {'entries': entries};
        },
      });
      await tester.pumpWidget(
        host(TeamMemoryPage(store: Workspace(), api: api)),
      );
      await tester.pumpAndSettle();
      expect(find.text('확인을 기다리는 제안'), findsOneWidget);
      expect(find.text('사람'), findsOneWidget);
      expect(api.sent.first.query, {'section': ''});

      await tester.tap(find.text('기억하기'));
      await tester.pumpAndSettle();
      expect(
        api.sent.singleWhere((request) => request.method == 'PATCH').body,
        {'accept': true, 'expectedRevision': 'decision-v1'},
      );
      expect(find.text('확인을 기다리는 제안'), findsNothing);
      expect(find.text('결정'), findsOneWidget);

      await tester.tap(find.text('추가'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, '용어'));
      await tester.enterText(find.widgetWithText(TextField, '이름'), 'OKR');
      await tester.enterText(find.widgetWithText(TextField, '설명'), 'Goals');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, '추가'));
      await tester.pumpAndSettle();
      expect(api.sent.singleWhere((request) => request.method == 'POST').body, {
        'kind': 'term',
        'name': 'OKR',
        'detail': 'Goals',
      });
      expect(find.text('OKR'), findsOneWidget);
    });

    testWidgets('team memory says when it is forbidden', (tester) async {
      final api = FakeApi({'GET /api/team-memory': (_) => const ApiError(403)});
      await tester.pumpWidget(
        host(TeamMemoryPage(store: Workspace(), api: api)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('팀 메모리를 볼 권한이 없어요'), findsOneWidget);
      expect(find.text('추가'), findsNothing);
    });

    testWidgets(
      'team memory discards a previous computer response after access is refused',
      (tester) async {
        final previous = Completer<Json>();
        final primary = FakeApi({
          'GET /api/team-memory': (_) => previous.future,
        });
        final restricted = FakeApi({
          'GET /api/team-memory': (_) => const ApiError(403),
        });
        final store = _SwitchableWorkspace(primary);
        addTearDown(store.dispose);
        await tester.pumpWidget(host(TeamMemoryPage(store: store)));
        expect(primary.sent, hasLength(1));
        store.selectedApi = restricted;
        store.changed();
        await tester.pumpAndSettle();
        previous.complete({
          'entries': [
            {
              'id': 'qa-private',
              'kind': 'term',
              'name': 'Previous computer entry',
            },
          ],
        });
        await tester.pumpAndSettle();
        expect(find.text('Previous computer entry'), findsNothing);
        expect(find.textContaining('팀 메모리를 볼 권한이 없어요'), findsOneWidget);
        expect(find.text('추가'), findsNothing);
      },
    );

    testWidgets(
      'team memory leaves the selected department list in place when another department edit returns',
      (tester) async {
        final edit = Completer<Json>();
        final api = FakeApi({
          'GET /api/team-memory': (request) => {
            'entries': request.query?['section'] == ''
                ? [
                    {
                      'id': 'general-proposal',
                      'name': 'General suggestion',
                      'status': 'proposed',
                      'revision': 'rev-1',
                    },
                  ]
                : [
                    {'id': 'department-entry', 'name': 'Department memory'},
                  ],
          },
          'PATCH /api/team-memory/general-proposal': (_) => edit.future,
        });
        final store = _SwitchableWorkspace(api)
          ..bots = {
            'b1': {'id': 'b1', 'section': 'QA 연구'},
          };
        addTearDown(store.dispose);
        await tester.pumpWidget(host(TeamMemoryPage(store: store)));
        await tester.pumpAndSettle();
        await tester.tap(find.text('기억하기'));
        await tester.pump();
        await tester.tap(find.text('QA 연구'));
        await tester.pumpAndSettle();
        edit.complete({
          'entries': [
            {'id': 'general-proposal', 'name': 'General suggestion'},
          ],
        });
        await tester.pumpAndSettle();
        expect(find.text('Department memory'), findsOneWidget);
        expect(find.text('General suggestion'), findsNothing);
        expect(
          api.sent.singleWhere((request) => request.method == 'PATCH').query,
          {'section': ''},
        );
      },
    );

    testWidgets('connected apps lists, searches and opens authorization', (
      tester,
    ) async {
      final store = storeWith({
        'id': 'b1',
        'name': 'Scout',
        'connectorScopes': {
          'apps': {'gmail': 'read'},
        },
      });
      final opened = <Uri>[];
      final api = FakeApi({
        'GET /api/connectors/catalog': (_) => {
          'configured': true,
          'mode': 'self-hosted',
          'cards': [
            {'slug': 'gmail', 'label': 'Gmail', 'blurb': 'Mail'},
            {'slug': 'slack', 'label': 'Slack', 'blurb': 'Chat'},
          ],
        },
        'GET /api/connectors/connected': (_) => {
          'configured': true,
          'services': {
            'gmail': {
              'connected': true,
              'accounts': [
                {'id': 'ca_1', 'status': 'ACTIVE'},
              ],
            },
          },
        },
        'POST /api/connectors/slack/authorize': (_) => {
          'url': 'https://auth.example/slack',
        },
      });
      await tester.pumpWidget(
        host(
          ConnectedAppsPage(
            store: store,
            api: api,
            openUrl: (url) async {
              opened.add(url);
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('기본 계정'), findsOneWidget);
      expect(find.text('Scout · 읽기 전용'), findsOneWidget);
      expect(find.text('다른 계정 연결'), findsOneWidget);

      await tester.tap(find.text('Slack 연결'));
      await tester.pumpAndSettle();
      expect(opened.single.toString(), 'https://auth.example/slack');
      expect(api.sent.last.body, isEmpty);

      await tester.enterText(find.byType(TextField), 'zzz');
      await tester.pump();
      expect(find.text('검색과 일치하는 앱이 없어요.'), findsOneWidget);
    });

    testWidgets('bot settings opens its access for connected apps', (
      tester,
    ) async {
      final store = storeWith({
        'id': 'b1',
        'name': 'Scout',
        'connectorScopes': {
          'apps': {'gmail': 'read', 'slack': 'write'},
        },
      });
      final api = FakeApi({
        'GET /api/connectors/catalog': (_) => {
          'configured': true,
          'mode': 'self-hosted',
          'cards': [
            {'slug': 'gmail', 'label': 'Gmail'},
            {'slug': 'slack', 'label': 'Slack'},
            {'slug': 'calendar', 'label': 'Calendar'},
            {'slug': 'drive', 'label': 'Drive'},
          ],
        },
        'GET /api/connectors/connected': (_) => {
          'services': {
            'gmail': {'connected': true},
            'slack': {'connected': true},
            'calendar': {
              'accounts': [
                {'id': 'active', 'status': 'ACTIVE'},
              ],
            },
            'drive': {'pending': true},
          },
        },
      });
      await tester.pumpWidget(
        host(BotProfilePage(store: store, botId: 'b1', api: api)),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('앱 접근 권한').hitTestable(),
        160,
        scrollable: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        ),
      );
      await tester.tap(find.text('앱 접근 권한'));
      await tester.pumpAndSettle();
      expect(find.text('봇의 앱 접근'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Gmail'), findsOneWidget);
      expect(find.text('읽기 전용'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Slack'), findsOneWidget);
      expect(find.text('켜짐'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Calendar'), findsOneWidget);
      expect(find.text('꺼짐'), findsOneWidget);
      expect(find.text('Drive'), findsNothing);
    });
  });
}
