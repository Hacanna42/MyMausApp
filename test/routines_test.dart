import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/app_language.dart';
import 'package:mymausbot/computer_abilities.dart';
import 'package:mymausbot/features/routines.dart';
import 'package:mymausbot/features/routines_book.dart';
import 'package:mymausbot/features/routines_editor.dart';
import 'package:mymausbot/features/routines_rules.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/settings/app_skin.dart';
import 'package:mymausbot/ui_common.dart';
import 'package:mymausbot/workspace.dart';

List<String> runs(String expression, String after, [int count = 3]) =>
    CronSchedule.parse(expression)
        .nextRuns(DateTime.parse(after), count)
        .map((at) => at.toIso8601String())
        .toList();

int ms(DateTime at) => at.millisecondsSinceEpoch;

class _RoutineWorkspace extends Workspace {
  @override
  MausApi? api;

  void switchApi(MausApi? next) {
    api = next;
    changed();
  }
}

void main() {
  group('cron date calculator (UTC)', () {
    test('normalizes five fields and keeps the chosen zone', () {
      expect(normalizeCron('  0  9\t1 * *  ', ' Asia/Kolkata '), {
        'type': 'cron',
        'expression': '0 9 1 * *',
        'timeZone': 'Asia/Kolkata',
      });
    });

    test(
      'hourly, daily, weekday and annual runs strictly after the cursor',
      () {
        expect(runs('0 * * * *', '2026-09-13T12:00:00Z', 2), [
          '2026-09-13T13:00:00.000Z',
          '2026-09-13T14:00:00.000Z',
        ]);
        expect(runs('15 9 * * *', '2026-09-13T09:14:59.999Z', 2), [
          '2026-09-13T09:15:00.000Z',
          '2026-09-14T09:15:00.000Z',
        ]);
        expect(runs('0 9 * * MON-FRI', '2026-09-11T09:00:00Z', 2), [
          '2026-09-14T09:00:00.000Z',
          '2026-09-15T09:00:00.000Z',
        ]);
        expect(runs('0 0 1 1 *', '2026-12-31T23:59:00Z', 2), [
          '2027-01-01T00:00:00.000Z',
          '2028-01-01T00:00:00.000Z',
        ]);
      },
    );

    test('skips missing month dates and finds leap days', () {
      expect(runs('0 9 31 * *', '2026-01-31T09:00:00Z'), [
        '2026-03-31T09:00:00.000Z',
        '2026-05-31T09:00:00.000Z',
        '2026-07-31T09:00:00.000Z',
      ]);
      expect(runs('0 9 29 2 *', '2025-01-01T00:00:00Z', 2), [
        '2028-02-29T09:00:00.000Z',
        '2032-02-29T09:00:00.000Z',
      ]);
    });

    test('last day, last weekday and nth weekday', () {
      expect(runs('0 9 L * *', '2026-02-01T00:00:00Z', 2), [
        '2026-02-28T09:00:00.000Z',
        '2026-03-31T09:00:00.000Z',
      ]);
      expect(runs('0 9 LW * *', '2026-05-01T00:00:00Z', 1), [
        '2026-05-29T09:00:00.000Z',
      ]);
      expect(runs('0 9 * * MON#2', '2026-09-01T00:00:00Z', 2), [
        '2026-09-14T09:00:00.000Z',
        '2026-10-12T09:00:00.000Z',
      ]);
      expect(runs('0 9 * * 5L', '2026-11-01T00:00:00Z', 1), [
        '2026-11-27T09:00:00.000Z',
      ]);
    });

    test('OR semantics when both day fields are restricted', () {
      expect(runs('0 9 1 * MON', '2026-09-30T23:59:00Z', 2), [
        '2026-10-01T09:00:00.000Z',
        '2026-10-05T09:00:00.000Z',
      ]);
    });

    for (final expression in [
      '@monthly',
      '0 0 9 1 * *',
      '0 0 9 1 * * 2027',
      '0 9 * *',
      '0 9 * * * @daily',
      '*' * 300,
    ]) {
      test('rejects non-five-field $expression', () {
        expect(
          () => normalizeCron(expression, 'UTC'),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('다섯 칸'),
            ),
          ),
        );
      });
    }

    for (final expression in [
      '60 9 * * *',
      '0 24 * * *',
      '0 9 32 * *',
      '0 9 * 13 *',
      '0 9 * * 8',
      '*/0 * * * *',
    ]) {
      test('rejects malformed $expression', () {
        expect(
          () => normalizeCron(expression, 'UTC'),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('칸을 확인해 주세요'),
            ),
          ),
        );
      });
    }

    test('rejects malformed zones', () {
      for (final zone in ['', '+05:30', 'Seoul']) {
        expect(
          () => normalizeCron('0 9 1 * *', zone),
          throwsA(isA<FormatException>()),
        );
      }
    });

    test('rejects impossible or exhausted schedules', () {
      for (final expression in ['0 9 31 2 *', '0 9 31 4 *']) {
        expect(
          () => normalizeCron(expression, 'UTC'),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('실행될 날짜가 없는'),
            ),
          ),
        );
      }
      expect(
        () => normalizeCron('0 0 1 1 *', 'UTC', now: DateTime.utc(3000, 1, 1)),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('labels', () {
    test('cron presets read as Korean words', () {
      expect(
        cronLabel('0 9 * * *', 'Asia/Seoul', localZone: 'Asia/Seoul'),
        '매일 09:00',
      );
      expect(cronLabel('30 8 * * 1-5', ''), '평일 08:30');
      expect(cronLabel('0 18 * * 5', ''), '매주 금요일 18:00');
      expect(cronLabel('0 9 L * *', ''), '매월 마지막 날 09:00');
      expect(cronLabel('0 9 15 * *', ''), '매월 15일 09:00');
      expect(cronLabel('0 9 25 12 *', ''), '매년 12월 25일 09:00');
      expect(cronLabel('0 10 * * 1#1', ''), '매월 첫째 주 월요일 10:00');
      expect(cronLabel('0 10 * * 5#L', ''), '매월 마지막 주 금요일 10:00');
      expect(cronLabel('*/5 * * * *', ''), '크론 */5 * * * *');
      expect(
        cronLabel('0 9 * * *', 'UTC', localZone: 'Asia/Seoul'),
        '매일 09:00 · UTC',
      );
    });

    test('schedule labels', () {
      final now = DateTime(2026, 11, 26, 12);
      expect(
        scheduleLabel({
          'type': 'daily',
          'time': '09:00',
          'weekdays': [0, 1, 2, 3, 4, 5, 6],
        }),
        '매일 09:00',
      );
      expect(
        scheduleLabel({
          'type': 'daily',
          'time': '07:30',
          'weekdays': [1, 2, 3, 4, 5],
        }),
        '평일 07:30',
      );
      expect(
        scheduleLabel({
          'type': 'daily',
          'time': '10:00',
          'weekdays': [3, 1],
        }),
        '매주 월·수 10:00',
      );
      expect(
        scheduleLabel({'type': 'interval', 'everyMinutes': 15, 'anchorAt': 0}),
        '15분마다',
      );
      expect(
        scheduleLabel({
          'type': 'interval',
          'everyMinutes': 90,
          'anchorAt': 0,
          'weekdays': [1, 2, 3, 4, 5],
          'window': {'start': '09:00', 'end': '18:00'},
        }),
        '1시간 30분마다 · 평일 · 09:00–18:00',
      );
      expect(
        scheduleLabel({
          'type': 'once',
          'at': ms(DateTime(2026, 11, 27, 9)),
        }, now: now),
        '한 번 · 내일 09:00',
      );
      expect(
        scheduleLabel({
          'type': 'once',
          'at': ms(DateTime(2026, 11, 28, 9)),
        }, now: now),
        '한 번 · 11월 28일 (토) 09:00',
      );
      expect(scheduleLabel({'type': 'solar'}), '새 버전의 일정');
      expect(daysLabel([0, 6]), '주말');
    });

    test('durations and statuses', () {
      expect(durationText(const Duration(seconds: 42)), '42초');
      expect(durationText(const Duration(minutes: 90)), '1시간 30분');
      expect(statusLabel('waiting'), '응답 필요');
      expect(statusLabel('missed'), '놓침');
      expect(triggerLabel({'triggerSource': 'webhook'}), '외부 연결로 실행');
    });
  });

  group('schedule draft', () {
    final now = DateTime(2026, 11, 26, 12);

    test('new routines start on weekdays at 09:00', () {
      final draft = ScheduleDraft.from(null, now: now, zone: 'Asia/Seoul');
      expect(draft.kind, ScheduleKind.weekdays);
      expect(draft.toJson(), {
        'type': 'daily',
        'time': '09:00',
        'weekdays': [1, 2, 3, 4, 5],
      });
    });

    test('daily schedules map to daily, weekdays or weekly', () {
      ScheduleKind kind(List<int> days) => ScheduleDraft.from({
        'type': 'daily',
        'time': '08:15',
        'weekdays': days,
      }, now: now).kind;
      expect(kind([0, 1, 2, 3, 4, 5, 6]), ScheduleKind.daily);
      expect(kind([1, 2, 3, 4, 5]), ScheduleKind.weekdays);
      expect(kind([2, 4]), ScheduleKind.weekly);
    });

    test('monthly cron round trips through the monthly editor', () {
      final draft = ScheduleDraft.from({
        'type': 'cron',
        'expression': '30 7 L * *',
        'timeZone': 'Asia/Seoul',
      }, now: now);
      expect(draft.kind, ScheduleKind.monthly);
      expect(draft.monthDay, 0);
      expect(draft.toJson(), {
        'type': 'cron',
        'expression': '30 7 L * *',
        'timeZone': 'Asia/Seoul',
      });
      final other = ScheduleDraft.from({
        'type': 'cron',
        'expression': '0 9 * * 1#1',
        'timeZone': 'UTC',
      }, now: now);
      expect(other.kind, ScheduleKind.cron);
    });

    test('problems are reported in Korean', () {
      final draft = ScheduleDraft.from(null, now: now, zone: 'UTC')
        ..kind = ScheduleKind.weekly
        ..days = {};
      expect(draft.problem(now: now), '요일을 하나 이상 골라 주세요.');
      draft
        ..kind = ScheduleKind.interval
        ..everyMinutes = 3;
      expect(draft.problem(now: now), contains('5분에서 1440분'));
      draft
        ..kind = ScheduleKind.once
        ..onceAt = now.subtract(const Duration(minutes: 1));
      expect(draft.problem(now: now), '지금 이후의 시간을 골라 주세요.');
      draft
        ..kind = ScheduleKind.cron
        ..cron = '0 9 31 2 *';
      expect(draft.problem(now: now), contains('실행될 날짜가 없는'));
      draft.cron = '0 9 * * 1-5';
      expect(draft.problem(now: now), isNull);
    });

    test('an unknown schedule is kept as is', () {
      final draft = ScheduleDraft.from({'type': 'solar', 'x': 1}, now: now);
      expect(draft.kind, ScheduleKind.unknown);
      expect(draft.toJson(), {'type': 'solar', 'x': 1});
      expect(draft.problem(now: now), isNotNull);
    });

    test('request body trims and clears the timeout only on update', () {
      Json body({required bool creating, int? timeout}) => routineBody(
        name: '  아침 브리핑 ',
        prompt: ' 정리해 줘 ',
        botId: 'b1',
        runOn: 'maus',
        schedule: const {'type': 'daily'},
        creating: creating,
        timeoutMinutes: timeout,
      );
      expect(body(creating: true), isNot(contains('timeoutMinutes')));
      expect(body(creating: true)['name'], '아침 브리핑');
      expect(body(creating: false), containsPair('timeoutMinutes', null));
      expect(body(creating: true, timeout: 45)['timeoutMinutes'], 45);
      expect(body(creating: true)['durationMinutes'], 30);
    });
  });

  group('routine state', () {
    final now = DateTime(2026, 11, 26, 12);

    test('pause and resume only where it means something', () {
      expect(
        canToggle({
          'schedule': {'type': 'daily'},
        }),
        isTrue,
      );
      expect(
        canToggle({
          'schedule': {'type': 'once', 'at': ms(now) - 1000},
        }, now: now),
        isFalse,
      );
      expect(
        canToggle({
          'schedule': {'type': 'interval', 'everyMinutes': 15, 'anchorAt': 1},
        }),
        isTrue,
      );
      expect(
        canToggle({
          'schedule': {'type': 'solar'},
        }),
        isFalse,
      );
    });

    test('an active run wins, waiting first', () {
      final rows = [
        {'routineId': 'r', 'status': 'completed', 'createdAt': 3},
        {'routineId': 'r', 'status': 'running', 'createdAt': 1},
        {'routineId': 'r', 'status': 'waiting', 'createdAt': 0},
        {'routineId': 'q', 'status': 'failed', 'createdAt': 9},
      ];
      expect(routineStatus('r', rows), 'waiting');
      expect(routineStatus('q', rows), 'failed');
      expect(routineStatus('none', rows), isNull);
    });

    test('a run opens its bot thread or room task', () {
      final bot = runConversation({
        'botId': 'b1',
        'threadId': 't1',
        'routineName': '브리핑',
      })!;
      expect(
        (bot.id, bot.thread, bot.title, bot.room),
        ('b1', 't1', '브리핑', false),
      );
      final room = runConversation({
        'botId': 'b1',
        'groupId': 'g1',
        'executionThreadId': 'x1',
      })!;
      expect((room.id, room.thread, room.room), ('g1', 'x1', true));
      expect(runConversation({'botId': 'b1'}), isNull);
    });

    test('cloud is offered only for a ready engine with computer tools', () {
      final config = {
        'box': {'configured': true},
      };
      final instances = {
        'instances': [
          {
            'instanceId': 'e1',
            'capabilities': {'computerMcp': true},
            'snapshot': {'state': 'available'},
          },
        ],
      };
      expect(cloudReady(config, instances, 'e1'), isTrue);
      expect(cloudReady(config, instances, 'e2'), isFalse);
      expect(cloudReady({}, instances, 'e1'), isFalse);
    });

    test('calendar shows receipts and replaces their projection', () {
      final day = DateTime(2026, 11, 27);
      final nine = ms(DateTime(2026, 11, 27, 9));
      final routines = [
        {
          'id': 'r1',
          'enabled': true,
          'createdAt': 0,
          'schedule': {
            'type': 'daily',
            'time': '09:00',
            'weekdays': [1, 2, 3, 4, 5],
          },
        },
        {
          'id': 'r2',
          'enabled': true,
          'nextRunAt': ms(DateTime(2026, 11, 27, 14)),
          'schedule': {'type': 'interval', 'everyMinutes': 60, 'anchorAt': 0},
        },
        {
          'id': 'r3',
          'enabled': false,
          'schedule': {
            'type': 'daily',
            'time': '10:00',
            'weekdays': [5],
          },
        },
      ];
      final projected = calendarItems(routines, [], day, now: now);
      expect(projected.map((item) => item.id), [
        'next-r1-$nine',
        'next-r2-${ms(DateTime(2026, 11, 27, 14))}',
      ]);
      final ran = calendarItems(
        routines,
        [
          {
            'id': 'u1',
            'routineId': 'r1',
            'status': 'running',
            'scheduledFor': nine,
          },
        ],
        day,
        now: now,
      );
      expect(ran.first.id, 'run-u1');
      expect(ran.length, 2);
      expect(weekOf(day).first, DateTime(2026, 11, 23));
      expect(
        calendarItems(routines, [], DateTime(2026, 11, 28), now: now),
        isEmpty,
      );
    });

    test('errors are Korean', () {
      expect(routineError(const ApiError(404)), contains('찾을 수 없어요'));
      expect(routineError(const FormatException('잘못됐어요')), '잘못됐어요');
    });
  });

  group('routine book', () {
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    test('loads, follows live frames and sends actions', () async {
      final frames = StreamController<Json>.broadcast();
      final calls = <String>[];
      Json? lastBody;
      final book = RoutineBook(
        Workspace(),
        frames: frames.stream,
        call: (method, path, {body}) async {
          calls.add('$method $path');
          lastBody = body;
          return switch ('$method $path') {
            'GET /api/routines' => {
              'routines': [
                {'id': 'r1', 'name': '브리핑', 'enabled': true},
              ],
              'runs': <Json>[],
            },
            'GET /api/webhooks' => throw const ApiError(403),
            'POST /api/routines/r1/run' => {
              'run': {'id': 'u1', 'routineId': 'r1', 'status': 'queued'},
            },
            'PATCH /api/routines/r1' => {
              'routine': {'id': 'r1', 'enabled': false},
            },
            _ => <String, dynamic>{},
          };
        },
      );
      await book.load();
      expect(book.loaded, isTrue);
      expect(book.routines.single['name'], '브리핑');
      await pumpEventQueue();
      expect(book.webhooksListed, isFalse);

      frames.add({
        'kind': 'routine',
        'routine': {'id': 'r2', 'name': '보고서'},
      });
      frames.add({
        'kind': 'routine.run',
        'run': {'id': 'u0', 'routineId': 'r2', 'status': 'running'},
      });
      await pumpEventQueue();
      expect(book.routines.map((r) => r['id']), ['r1', 'r2']);
      expect(routineStatus('r2', book.runs), 'running');
      frames.add({'kind': 'routine.deleted', 'routineId': 'r2'});
      await pumpEventQueue();
      expect(book.routine('r2'), isNull);

      await book.runNow('r1');
      expect(book.runsOf('r1').single['status'], 'queued');
      await book.setEnabled('r1', false);
      expect(lastBody, {'enabled': false});
      expect(book.routine('r1')!['enabled'], isFalse);
      expect(book.routine('r1')!['name'], '브리핑');
      await book.delete('r1');
      expect(book.routines, isEmpty);
      expect(calls, contains('DELETE /api/routines/r1'));

      book.dispose();
      await frames.close();
    });

    test('an older computer is unavailable, not an error to retry', () async {
      final book = RoutineBook(
        Workspace(),
        frames: const Stream.empty(),
        call: (method, path, {body}) async => throw const ApiError(404),
      );
      await book.load();
      expect(book.unavailable, isTrue);
      expect(book.error, contains('업데이트'));
      book.dispose();
    });

    test('ignores the old computer’s schedules and an in-flight run', () async {
      final first = MausApi(Uri.parse('http://localhost:4001'));
      final second = MausApi(Uri.parse('http://localhost:4002'));
      final store = _RoutineWorkspace()..api = first;
      final oldList = Completer<Json>();
      final oldRun = Completer<Json>();
      final book = RoutineBook(
        store,
        frames: const Stream.empty(),
        call: (method, path, {body}) {
          if (method == 'POST') return oldRun.future;
          if (store.api == first) return oldList.future;
          if (path == '/api/webhooks') {
            return Future.error(const ApiError(403));
          }
          return Future.value({
            'routines': [
              {'id': 'r1', 'name': '새 컴퓨터'},
            ],
          });
        },
      );
      addTearDown(() {
        book.dispose();
        store.dispose();
        first.close();
        second.close();
      });

      final loading = book.load();
      final running = expectLater(
        book.runNow('r1'),
        throwsA(isA<ApiError>().having((e) => e.status, 'status', 409)),
      );
      store.switchApi(second);
      await pumpEventQueue();
      oldList.complete({
        'routines': [
          {'id': 'r1', 'name': '이전 컴퓨터'},
        ],
        'webhooks': [
          {'id': 'old'},
        ],
      });
      oldRun.complete({
        'run': {'id': 'u1', 'routineId': 'r1', 'status': 'queued'},
      });
      await loading;
      await running;
      expect(book.routine('r1')?['name'], '새 컴퓨터');
      expect(book.runs, isEmpty);
      expect(book.webhooks, isEmpty);
      expect(book.webhooksListed, isFalse);
    });

    test('an older run receipt preserves newer live progress', () async {
      final store = Workspace();
      final frames = StreamController<Json>.broadcast();
      final receipt = Completer<Json>();
      final book = RoutineBook(
        store,
        frames: frames.stream,
        call: (method, path, {body}) => receipt.future,
      );
      addTearDown(() async {
        book.dispose();
        store.dispose();
        await frames.close();
      });

      final running = book.runNow('r1');
      frames.add({
        'kind': 'routine.run',
        'run': {'id': 'u1', 'status': 'running'},
      });
      await pumpEventQueue();
      receipt.complete({
        'run': {'id': 'u1', 'routineId': 'r1', 'status': 'queued'},
      });
      await running;
      expect(book.runsOf('r1').single['status'], 'running');
    });
  });

  testWidgets('routines page groups routines by bot', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = Workspace();
    store.bots['b1'] = {'id': 'b1', 'name': '비서'};
    final book = RoutineBook(
      store,
      frames: const Stream.empty(),
      call: (method, path, {body}) async => path == '/api/routines'
          ? {
              'routines': [
                {
                  'id': 'r1',
                  'name': '아침 브리핑',
                  'botId': 'b1',
                  'enabled': true,
                  'schedule': {
                    'type': 'daily',
                    'time': '09:00',
                    'weekdays': [1, 2, 3, 4, 5],
                  },
                },
              ],
              'runs': [
                {
                  'id': 'u1',
                  'routineId': 'r1',
                  'routineName': '아침 브리핑',
                  'botId': 'b1',
                  'status': 'failed',
                  'createdAt': 1,
                },
              ],
              'webhooks': <Json>[],
            }
          : <String, dynamic>{},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RoutinesPage(store: store, book: book),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('비서'), findsWidgets);
    expect(find.text('아침 브리핑'), findsOneWidget);
    expect(find.text('평일 09:00'), findsOneWidget);
    expect(find.text('실패'), findsWidgets);
    expect(find.text('새 루틴'), findsOneWidget);
    book.dispose();
  });

  testWidgets('a run opens to its result', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = Workspace();
    store.bots['b1'] = {'id': 'b1', 'name': '비서'};
    final book = RoutineBook(
      store,
      frames: const Stream.empty(),
      call: (method, path, {body}) async => path == '/api/routines'
          ? {
              'routines': [
                {'id': 'r1', 'name': '출시 알림', 'botId': 'b1'},
              ],
              'runs': [
                {
                  'id': 'u1',
                  'routineId': 'r1',
                  'routineName': '출시 알림',
                  'botId': 'b1',
                  'status': 'completed',
                  'createdAt': 1,
                  'output': 'NOTHING NEW',
                },
                {
                  'id': 'u2',
                  'routineId': 'r1',
                  'routineName': '출시 알림',
                  'botId': 'b1',
                  'status': 'failed',
                  'createdAt': 2,
                  'error': '시간이 초과됐어요.',
                },
              ],
              'webhooks': <Json>[],
            }
          : <String, dynamic>{},
    );
    addTearDown(store.dispose);
    addTearDown(book.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: RoutinesPage(store: store, book: book),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('실행 기록'));
    await tester.pumpAndSettle();
    // The tile's open flag and the result's scroll offset are stored apart,
    // so the result builds instead of failing.
    for (final (run, text) in [('u1', 'NOTHING NEW'), ('u2', '시간이 초과됐어요.')]) {
      await tester.tap(
        find.descendant(
          of: find.byKey(PageStorageKey('run-$run')),
          matching: find.byType(ListTile),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(text), findsOneWidget);
    }

    // Closed and opened again, it reads its flag back the same way.
    await tester.tap(
      find.descendant(
        of: find.byKey(const PageStorageKey('run-u1')),
        matching: find.byType(ListTile),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byKey(const PageStorageKey('run-u1')),
        matching: find.byType(ListTile),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('NOTHING NEW'), findsOneWidget);
  });

  testWidgets('one bot has its own routines and is preselected for a new one', (
    tester,
  ) async {
    final store = Workspace()
      ..bots = {
        'a': {'id': 'a', 'name': '먼저 있는 봇'},
        'b': {'id': 'b', 'name': '선택한 봇'},
      };
    final book = RoutineBook(
      store,
      frames: const Stream.empty(),
      call: (_, path, {body}) async => path == '/api/routines'
          ? {
              'routines': [
                {'id': 'r1', 'name': '다른 봇 일정', 'botId': 'a'},
                {'id': 'r2', 'name': '이 봇 일정', 'botId': 'b'},
                {'id': 'r3', 'name': '그룹 일정', 'botId': 'b', 'groupId': 'group'},
              ],
              'runs': <Json>[],
              'webhooks': <Json>[],
            }
          : <String, Object?>{},
    );
    addTearDown(store.dispose);
    addTearDown(book.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: RoutinesPage(store: store, botId: 'b', book: book),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('선택한 봇 루틴'), findsOneWidget);
    expect(find.text('다른 봇 일정'), findsNothing);
    expect(find.text('그룹 일정'), findsNothing);
    expect(find.text('이 봇 일정'), findsOneWidget);
    await tester.tap(find.text('새 루틴'));
    await tester.pumpAndSettle();
    final picker = tester.widget<DropdownButtonFormField<String>>(
      find.byType(DropdownButtonFormField<String>).first,
    );
    expect(picker.initialValue, 'b');
  });

  testWidgets('list, editor, detail and calendar honor the dark skin', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final store = Workspace();
    store.bots['b1'] = {'id': 'b1', 'name': '비서'};
    Json? saved;
    final book = RoutineBook(
      store,
      frames: const Stream.empty(),
      call: (method, path, {body}) async {
        if (method == 'POST' && path == '/api/routines') {
          saved = body;
          return {
            'routine': {...?body, 'id': 'r9', 'enabled': true},
          };
        }
        if (path == '/api/routines') {
          return {'routines': <Json>[], 'runs': <Json>[], 'webhooks': <Json>[]};
        }
        throw const ApiError(403);
      },
    );
    final theme = mausTheme(Brightness.dark, AppSkin.midnight);
    void expectScaffoldColor() {
      final scaffold = find.byType(Scaffold).last;
      final surface = find.descendant(
        of: scaffold,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Material &&
              widget.type == MaterialType.canvas &&
              widget.color == theme.scaffoldBackgroundColor,
        ),
      );
      expect(surface, findsWidgets);
    }

    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: RoutinesPage(store: store, book: book),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('아직 루틴이 없어요.'), findsOneWidget);
    expectScaffoldColor();
    await tester.tap(find.text('새 루틴 만들기'));
    await tester.pumpAndSettle();
    expect(find.text('루틴 편집'), findsNothing);
    expectScaffoldColor();
    for (final kind in ['매주', '매월', '반복 간격', '크론 직접 입력', '한 번']) {
      await tester.tap(find.widgetWithText(ChoiceChip, kind));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.widgetWithText(ChoiceChip, '평일'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '루틴 이름'), '아침 브리핑');
    await tester.enterText(find.widgetWithText(TextField, '봇이 할 일'), '정리해 줘');
    await tester.tap(find.text('저장'));
    await tester.pumpAndSettle();
    expect(saved?['botId'], 'b1');
    expect(saved?['schedule'], {
      'type': 'daily',
      'time': '09:00',
      'weekdays': [1, 2, 3, 4, 5],
    });
    expect(find.text('아침 브리핑'), findsOneWidget);
    // with a routine saved, new ones come from the floating button
    expect(find.widgetWithText(FloatingActionButton, '새 루틴'), findsOneWidget);
    expect(find.text('새 루틴 만들기'), findsNothing);
    expect(
      tester.widget<Card>(find.byType(Card)).color,
      AppSkin.midnight.colors!.raised,
    );

    await tester.tap(find.text('아침 브리핑'));
    await tester.pumpAndSettle();
    expectScaffoldColor();
    expect(find.text('실행 기록'), findsOneWidget);
    expect(tester.getSize(find.byType(SelectableText)).height, lessThan(40));
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('캘린더'));
    await tester.pumpAndSettle();
    expectScaffoldColor();
    expect(find.text('오늘'), findsWidgets);
    await tester.tap(find.byTooltip('다음 주'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    book.dispose();
  });

  testWidgets('an empty routine list offers one button to make the first', (
    tester,
  ) async {
    final store = Workspace();
    store.bots['b1'] = {'id': 'b1', 'name': '비서'};
    final book = RoutineBook(
      store,
      frames: const Stream.empty(),
      call: (method, path, {body}) async => {
        'routines': <Json>[],
        'runs': <Json>[],
        'webhooks': <Json>[],
      },
    );
    addTearDown(store.dispose);
    addTearDown(book.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: RoutinesPage(store: store, book: book),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('새 루틴 만들기'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(
      find.text(keepWords('매일 아침 브리핑이나 매주 보고서처럼 반복되는 일을 봇에게 맡겨 보세요.')),
      findsOneWidget,
    );
    await tester.tap(find.text('외부 연결'));
    await tester.pumpAndSettle();
    expect(find.text('아직 외부 연결이 없어요.'), findsOneWidget);
    expect(find.textContaining('웹훅'), findsNothing);
    // an empty tab says what will show up there, with no create button
    expect(find.text('새 루틴 만들기'), findsNothing);
    await tester.tap(find.text('실행 기록'));
    await tester.pumpAndSettle();
    expect(find.text('아직 실행 기록이 없어요.'), findsOneWidget);
    expect(
      find.text(keepWords('예약한 루틴이나 직접 실행한 루틴의 결과를 여기서 볼 수 있어요.')),
      findsOneWidget,
    );

    // a bot's own routines tab has no button of its own above the empty state
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RoutinesPage(
            store: store,
            botId: 'b1',
            book: book,
            embedded: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('새 루틴 만들기'), findsOneWidget);
    expect(find.text('새 루틴'), findsNothing);

    appLanguage = AppLanguage.en;
    addTearDown(() => appLanguage = AppLanguage.ko);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: RoutinesPage(store: store, book: book),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Webhooks'), findsOneWidget);
    expect(find.text('Create a routine'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  group('what a newer computer takes from a phone', () {
    late Workspace store;
    late RoutineBook book;
    late List<(String, String, Json?)> sent;

    Future<void> open(
      WidgetTester tester, {
      Json? abilities = const {'automations': 4},
      List<Json> webhooks = const [],
    }) async {
      sent = [];
      store = Workspace()
        ..abilities = ComputerAbilities.read(abilities)
        ..bots = {
          'a': {'id': 'a', 'name': '비서'},
        };
      book = RoutineBook(
        store,
        frames: const Stream.empty(),
        call: (method, path, {body}) async {
          sent.add((method, path, body));
          return switch ((method, path)) {
            ('GET', '/api/routines') => {
              'routines': [
                {
                  'id': 'r1',
                  'name': '아침 브리핑',
                  'prompt': '정리해 줘',
                  'botId': 'a',
                  'runOn': 'maus',
                  'enabled': true,
                  'sameConversation': true,
                  'pushLine': '브리핑 도착',
                  'modelSelection': {'instanceId': 'codex', 'model': 'm1'},
                  'schedule': {
                    'type': 'daily',
                    'time': '09:00',
                    'weekdays': [0, 1, 2, 3, 4, 5, 6],
                  },
                },
              ],
              'runs': <Json>[],
              'runLimits': {'runMinutes': 180, 'goalMinutes': 720},
            },
            ('GET', '/api/webhooks') => {'webhooks': webhooks},
            ('POST', '/api/webhooks') => {
              'webhook': {'id': 'w1', 'enabled': true, ...?body},
              'credential': {'url': 'https://hooks.example/hooks/e/pw'},
            },
            _ => {
              'routine': {'id': 'r1', ...?body},
            },
          };
        },
      );
      addTearDown(store.dispose);
      addTearDown(book.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: RoutinesPage(store: store, book: book),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> edit(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: RoutineEditor(book: book, routine: book.routines.single),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<Json> save(WidgetTester tester) async {
      await tester.tap(find.text('저장'));
      await tester.pumpAndSettle();
      return sent.lastWhere((call) => call.$1 == 'PATCH').$3!;
    }

    testWidgets('a routine keeps its chat, model and alert when edited', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 4000);
      addTearDown(tester.view.reset);
      await open(tester);
      await edit(tester);
      expect(find.text('기본 (3시간)'), findsOneWidget);
      final body = await save(tester);
      expect(body['sameConversation'], isTrue);
      expect(body['pushLine'], '브리핑 도착');
      expect(body['modelSelection'], {'instanceId': 'codex', 'model': 'm1'});
    });

    testWidgets('a routine can start over and drop its alert', (tester) async {
      tester.view.physicalSize = const Size(1200, 4000);
      addTearDown(tester.view.reset);
      await open(tester);
      await edit(tester);
      await tester.tap(find.byType(Switch));
      await tester.enterText(find.byType(TextField).last, ' ');
      final body = await save(tester);
      expect(body['sameConversation'], isFalse);
      expect(body, containsPair('pushLine', null));
    });

    testWidgets('an older computer is not sent what it does not know', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 4000);
      addTearDown(tester.view.reset);
      await open(tester, abilities: null);
      await edit(tester);
      expect(find.byType(Switch), findsNothing);
      final body = await save(tester);
      expect(
        body.keys,
        isNot(anyOf(contains('sameConversation'), contains('pushLine'))),
      );
    });

    testWidgets('webhook editor handles an empty roster without sending', (
      tester,
    ) async {
      await open(tester);
      store.bots = {};
      await tester.tap(find.text('외부 연결'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('새 외부 연결'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('봇을 골라 주세요'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '주문');
      await tester.enterText(find.byType(TextField).last, '확인해 줘');
      await tester.tap(find.text('저장'));
      await tester.pumpAndSettle();
      expect(find.text('외부 연결을 맡을 봇을 골라 주세요.'), findsOneWidget);
      expect(sent.where((call) => call.$1 == 'POST'), isEmpty);
      await tester.tap(find.byTooltip('취소'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    });

    testWidgets('a webhook is made here and shows its address once', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.text('외부 연결'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('새 외부 연결'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '주문');
      await tester.enterText(find.byType(TextField).last, '정리해 줘');
      await tester.tap(find.text('저장'));
      await tester.pumpAndSettle();
      expect(sent.last.$2, '/api/webhooks');
      expect(sent.last.$3, {'name': '주문', 'prompt': '정리해 줘', 'botId': 'a'});
      expect(find.text('https://hooks.example/hooks/e/pw'), findsOneWidget);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.text('https://hooks.example/hooks/e/pw'), findsOneWidget);
      await tester.tap(find.text('닫기'));
      await tester.pumpAndSettle();
      expect(find.text('https://hooks.example/hooks/e/pw'), findsNothing);
      expect(find.text('주문'), findsOneWidget);
      expect(find.byTooltip('외부 연결 메뉴'), findsOneWidget);
    });

    testWidgets('webhooks of an older computer stay read-only', (tester) async {
      await open(
        tester,
        abilities: null,
        webhooks: [
          {'id': 'w1', 'name': '주문', 'botId': 'a', 'enabled': true},
        ],
      );
      await tester.tap(find.text('외부 연결'));
      await tester.pumpAndSettle();
      expect(find.text('주문'), findsOneWidget);
      expect(find.byTooltip('외부 연결 메뉴'), findsNothing);
      expect(find.text('새 외부 연결'), findsNothing);
    });
  });
}
