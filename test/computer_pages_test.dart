import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/computer_abilities.dart';
import 'package:mymausbot/features/computer_page.dart';
import 'package:mymausbot/features/notification_history.dart';
import 'package:mymausbot/features/pause_bots.dart';
import 'package:mymausbot/features/plan_usage.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/settings/app_settings.dart';
import 'package:mymausbot/settings/settings_page.dart';
import 'package:mymausbot/workspace.dart';

class _Api extends MausApi {
  _Api(this.answer) : super(Uri.parse('http://fake.local'));
  final Json Function(String method, String path, Json? body) answer;
  final sent = <(String, Json?)>[];

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (method != 'GET') sent.add((path, body));
    return answer(method, path, body);
  }
}

class _Store extends Workspace {
  _Store(this.api) : super(cacheChats: false) {
    bots = {
      'a': {'id': 'a', 'name': '비서'},
      'b': {'id': 'b', 'name': '개발'},
    };
  }

  @override
  _Api api;
}

Future<void> _show(WidgetTester tester, _Store store, Widget page) async {
  addTearDown(store.dispose);
  await tester.pumpWidget(MaterialApp(home: page));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the notification tab opens this computer’s history', (
    tester,
  ) async {
    final settings = AppSettings();
    final store = _Store(_Api((_, _, _) => {'notifications': <Json>[]}))
      ..abilities = ComputerAbilities.read({'notices': 1});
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
    await tester.tap(find.text('알림 기록'));
    await tester.pumpAndSettle();
    expect(find.text('아직 알림이 없어요.'), findsOneWidget);
  });

  testWidgets('a late refresh cannot undo a change on screen', (tester) async {
    final store = _Store(_Api((_, _, _) => {}));
    final slow = Completer<String>();
    var first = true;
    await _show(
      tester,
      store,
      ComputerPage<String>(
        store: store,
        title: 'QA',
        load: (_) async {
          if (!first) return slow.future;
          first = false;
          return 'old';
        },
        builder: (_, value, _) => [Text(value)],
      ),
    );
    final state = tester.state<ComputerPageState<String>>(
      find.byType(ComputerPage<String>),
    );
    final refresh = state.reload();
    await state.change((_) async => 'new');
    slow.complete('old');
    await refresh;
    await tester.pumpAndSettle();
    expect(find.text('new'), findsOneWidget);
  });

  testWidgets('usage shows what is left of each plan', (tester) async {
    final store = _Store(
      _Api(
        (_, _, _) => {
          'providers': [
            {
              'name': 'Claude',
              'plan': 'Max',
              'ok': true,
              'fiveHour': {'available': true, 'remainingPercent': 72},
              'weekly': {'available': true, 'usedPercent': 95},
              'extra': <Json>[],
              'models': [
                {
                  'name': 'Opus',
                  'windows': [
                    {'label': 'Weekly', 'remainingPercent': 40},
                  ],
                },
              ],
            },
            {'name': 'Codex', 'plan': null, 'ok': false},
          ],
        },
      ),
    );
    await _show(tester, store, PlanUsagePage(store: store));
    expect(find.text('Claude · Max'), findsOneWidget);
    expect(find.text('72% 남음'), findsOneWidget);
    expect(find.text('5% 남음'), findsOneWidget);
    expect(find.text('Opus · Weekly'), findsOneWidget);
    expect(find.textContaining('사용량을 읽지 못했어요'), findsOneWidget);
  });

  testWidgets('pausing every bot asks first, one bot does not', (tester) async {
    var held = <String>[];
    final store = _Store(
      _Api((method, _, body) {
        final all = body?['kind'] == 'all';
        if (method == 'POST') {
          held = body!['paused'] == true
              ? (all ? ['a', 'b'] : [body['id'] as String])
              : [];
        }
        return {
          'bots': all ? <String>[] : held,
          'departments': <String>[],
          if (all && held.isNotEmpty) 'all': true,
          'heldBots': held,
          'stopped': 1,
        };
      }),
    );
    await _show(tester, store, PauseBotsPage(store: store));
    await tester.tap(find.text('개발'));
    await tester.pumpAndSettle();
    expect(store.api.sent.last.$2, {'kind': 'bot', 'id': 'b', 'paused': true});
    expect(find.byType(SnackBar), findsNothing);
    await tester.tap(find.text('개발'));
    await tester.pumpAndSettle();
    expect(store.api.sent.last.$2, {'kind': 'bot', 'id': 'b', 'paused': false});

    await tester.tap(find.text('모든 봇 멈추기'));
    await tester.pumpAndSettle();
    expect(store.api.sent, hasLength(2));
    await tester.tap(find.text('취소'));
    await tester.pumpAndSettle();
    expect(store.api.sent, hasLength(2));
    await tester.tap(find.text('모든 봇 멈추기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('모두 멈추기'));
    await tester.pumpAndSettle();
    expect(store.api.sent.last.$2, {'kind': 'all', 'paused': true});
    // Each bot resumes together with the rest, not alone.
    final switches = tester.widgetList<SwitchListTile>(
      find.byType(SwitchListTile),
    );
    expect(switches.map((tile) => tile.value), [true, true, true]);
    expect(switches.skip(1).every((tile) => tile.onChanged == null), isTrue);
  });

  testWidgets('a department pause locks even bots paused individually', (
    tester,
  ) async {
    final store = _Store(
      _Api(
        (_, _, _) => {
          'bots': ['a'],
          'heldBots': ['a'],
          'departments': ['Sales'],
        },
      ),
    );
    store.bots['a']!['section'] = 'Sales';
    await _show(tester, store, PauseBotsPage(store: store));
    expect(find.text('부서 전체가 멈춰 있어요'), findsOneWidget);
    final tile = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, '비서'),
    );
    expect(tile.onChanged, isNull);
    expect(tile.value, isTrue);
  });

  testWidgets('history lists the newest alert first and marks them read', (
    tester,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final store = _Store(
      _Api(
        (method, _, _) => method == 'POST'
            ? {'ok': true}
            : {
                'notifications': [
                  for (final (id, at) in [('old', now - 60000), ('new', now)])
                    {
                      'id': id,
                      'kind': 'done',
                      'botId': 'a',
                      'botName': '비서',
                      'threadId': 't',
                      'title': '끝',
                      'body': 'body $id',
                      'at': at,
                      'read': false,
                    },
                ],
              },
      ),
    );
    await _show(tester, store, NotificationHistoryPage(store: store));
    expect(
      tester.getTopLeft(find.text('body new')).dy,
      lessThan(tester.getTopLeft(find.text('body old')).dy),
    );
    await tester.tap(find.text('모두 읽음'));
    await tester.pumpAndSettle();
    expect(store.api.sent.single.$1, '/api/notifications/read-all');
    expect(find.text('모두 읽음'), findsNothing);
  });
}
