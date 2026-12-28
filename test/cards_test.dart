import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/app_language.dart';
import 'package:mymausbot/chat/cards.dart';
import 'package:mymausbot/chat/cards_approval.dart';
import 'package:mymausbot/chat/cards_question.dart';
import 'package:mymausbot/chat/cards_receipts.dart';
import 'package:mymausbot/chat/cards_requests.dart';
import 'package:mymausbot/computer_abilities.dart';
import 'package:mymausbot/connection/noise.dart';
import 'package:mymausbot/home/roster.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/remote/browser_view.dart';
import 'package:mymausbot/remote/place_preview.dart';
import 'package:mymausbot/workspace.dart';
import 'package:webcrypto/webcrypto.dart';

const bot = Conversation('b1', 't1', 'Maus', room: false);
const room = Conversation('g1', 'gt1', 'Team', room: true);

Json options(Json card, {String id = 'm1'}) => {
  'id': id,
  'role': 'bot',
  'kind': 'options',
  'card': card,
};

Json permission({Json extra = const {}}) => {
  'title': 'Run a shell command',
  'subtitle': 'git status\ncwd: /repo',
  'options': ['Allow', 'Deny'],
  'requestType': 'permission',
  'tool': 'Bash',
  'requestId': 'r1',
  ...extra,
};

Workspace makeStore({bool connected = true}) {
  FlutterSecureStorage.setMockInitialValues({});
  return Workspace(storage: const FlutterSecureStorage())
    ..connected = connected;
}

/// A computer that answers a screen card's picture on its own route.
class _ScreenStore extends Workspace {
  _ScreenStore(this.answer) : super(storage: const FlutterSecureStorage());
  final Future<Uint8List> Function() answer;
  final asked = <String>[];

  @override
  Future<Uint8List> messageImage(
    Conversation chat,
    String messageId, {
    bool small = false,
  }) {
    asked.add(messageId);
    return answer();
  }
}

class _SignInApi extends MausApi {
  _SignInApi() : super(Uri.parse('http://127.0.0.1'));

  final requests = <({String method, String path, Json? body})>[];
  // Browser pictures the card or its full view asked for.
  final streams = <String>[];

  @override
  MausApi fork() => this;

  @override
  void close() {}

  @override
  Stream<EventFrame> stream(String path, Map<String, String> query) {
    streams.add(path);
    // Stays open without a picture, like a browser still starting.
    return StreamController<EventFrame>().stream;
  }

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    requests.add((method: method, path: path, body: body));
    final outcome = path.endsWith('/done') ? 'done' : 'cancelled';
    return {outcome: true, 'resumed': outcome == 'cancelled'};
  }
}

class _SignInWorkspace extends Workspace {
  @override
  final _SignInApi api = _SignInApi();

  @override
  Future<void> reload(Conversation chat) async => throw const ApiError(503);
}

class _SecretApi extends MausApi {
  _SecretApi(super.origin);

  final calls = <({String path, Json? body})>[];
  final firstSend = Completer<void>.sync();

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    calls.add((path: path, body: body));
    if (!firstSend.isCompleted) {
      firstSend.complete();
      throw const ApiError(503);
    }
    return {'provided': true, 'resumed': true};
  }
}

class _SecretWorkspace extends Workspace {
  _SecretWorkspace(String recipient) {
    current = Connection(
      api.origin,
      'QA',
      'test-only',
      secretKey: recipient,
      deviceId: 'device',
    );
    connected = true;
  }

  @override
  final _SecretApi api = _SecretApi(Uri.https('example.test'));

  @override
  Future<void> reload(Conversation chat) async => throw const ApiError(503);
}

class _UndoApi extends MausApi {
  _UndoApi(this.failure) : super(Uri.parse('http://127.0.0.1'));

  final ApiError? failure;
  final calls = <({String path, Json? body})>[];

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    calls.add((path: path, body: body));
    if (failure case final failure?) throw failure;
    return {'ok': true, 'undone': true};
  }
}

class _UndoWorkspace extends Workspace {
  _UndoWorkspace([ApiError? failure]) : api = _UndoApi(failure) {
    connected = true;
    abilities = ComputerAbilities.server;
  }

  @override
  final _UndoApi api;
  var reloads = 0;

  @override
  Future<void> reload(Conversation chat) async => reloads++;
}

/// Keeps the answers a card sent.
class _AnswerWorkspace extends Workspace {
  _AnswerWorkspace() : super(storage: const FlutterSecureStorage()) {
    connected = true;
  }

  final answers = <(String, Json?)>[];

  @override
  Future<void> respond(
    Conversation chat,
    String id,
    String behavior, {
    String? answer,
    Json? more,
  }) async => answers.add((behavior, more));
}

/// Counts the times a card stopped the running task.
class _StopWorkspace extends Workspace {
  _StopWorkspace() : super(storage: const FlutterSecureStorage()) {
    connected = true;
  }

  var stops = 0;

  @override
  Future<void> stop(Conversation chat) async => stops++;
}

/// A skill the automatic conversation review wrote and applied by itself.
Json appliedSkill(
  String name, {
  String action = 'update',
  Json extra = const {},
}) => {
  'title': 'Skill "$name" ${action == 'create' ? 'enabled' : 'updated'}',
  'subtitle': 'Rewrote a section.\n\nAdds one line to the prompt index.',
  'options': <String>[],
  'answered': 'allow',
  'autoApplied': true,
  'requestId': 'req-$name',
  'tool': 'stage_skill',
  'skillRequest': {
    'name': name,
    'action': action,
    'source': 'learn:automatic review of this conversation',
    'preview': '# $name',
    'sha256': 'a' * 64,
  },
  ...extra,
};

Future<void> pumpCard(
  WidgetTester tester,
  Json message, {
  Workspace? store,
  Conversation chat = bot,
}) async {
  final workspace = store ?? makeStore();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: Builder(
            builder: (context) =>
                TranscriptCards(workspace, chat).build(message) ??
                const Text('plain row'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('approval rules', () {
    test('pending, refusal and behaviour follow the OpenMausBot card', () {
      expect(cardPending(permission()), isTrue);
      expect(cardPending(permission(extra: {'answered': 'allow'})), isFalse);
      expect(cardPending(permission(extra: {'expired': true})), isFalse);
      expect(isRefusal(' Skip '), isTrue);
      expect(behaviorFor(permission(), 'Allow'), 'allow');
      expect(behaviorFor(permission(), 'Deny'), 'deny');
      expect(behaviorFor({'options': <String>[]}, 'Tuesday'), 'answer');
    });

    test('presentation', () {
      expect(cardLayout(permission()), CardLayout.approval);
      expect(
        cardLayout({'tool': 'ask_bot', 'options': <String>[]}),
        CardLayout.approval,
      );
      expect(
        cardLayout({
          'tool': 'x',
          'options': ['Allow'],
        }),
        CardLayout.approval,
      );
      expect(cardLayout({'requestType': 'question'}), CardLayout.standard);
      expect(
        cardLayout({
          'outboundRequest': {'tool': 'outbound.send', 'app': 'Gmail'},
        }),
        CardLayout.outbound,
      );
    });

    test('outbound calls are parsed from the subtitle and collapsed', () {
      final card = {
        'outboundRequest': {'tool': 'outbound.send', 'app': 'Slack'},
        'subtitle':
            'Slack · Send message\n{"to":"a"}\n\nSlack · Send message\n{}\n\n'
            'Slack · React\n{}',
      };
      final calls = outboundCalls(card);
      expect(calls, hasLength(3));
      expect(outboundApp(calls), 'Slack');
      expect(cardHeadline(card), 'Slack(으)로 보낼까요?');
      expect(cardSummary(card), 'Send message ×2, React');
      expect(cardHasDetails(card), isTrue);
      final many = [
        for (final label in ['a', 'b', 'c', 'd']) (app: 'X', label: label),
        (app: 'Y', label: 'e'),
      ];
      expect(outboundApp(many), isNull);
      expect(collapseCalls(many, namingApps: true), 'X · a, X · b, X · c 외 2개');
    });

    test('summary is the first line, cut at 140 characters', () {
      expect(firstLine('\n  hello  \nworld'), 'hello');
      expect(firstLine('a' * 200).length, 140);
      expect(cardHasDetails(permission()), isTrue);
    });

    test('a settled card is titled by what happened', () {
      String title(Json card) => settledTitle(card, cardOutcome(card)!);
      expect(
        title(permission(extra: {'answered': 'allow'})),
        '허용했어요 · git status',
      );
      expect(
        title(permission(extra: {'answered': 'timeout'})),
        '시간이 지나 거절됐어요 · git status',
      );
      expect(
        title(permission(extra: {'expired': true})),
        '시간이 지나 닫혔어요 · git status',
      );
      expect(
        title({
          'title': 'Your bot has a question',
          'options': ['easyJet', 'TAP'],
          'requestType': 'question',
          'requestId': 'q',
          'answered': 'answer',
          'answeredText': 'easyJet',
        }),
        '답했어요 · easyJet',
      );
      expect(
        answerGist('Q: Which model?\nA: Opus\n\nQ: Day?\nA: Monday'),
        'Opus, Monday',
      );
    });

    test('outcomes', () {
      expect(cardOutcome(permission()), isNull);
      expect(
        cardOutcome(permission(extra: {'answered': 'allow'}))!.text,
        '허용했어요.',
      );
      expect(
        cardOutcome(permission(extra: {'answered': 'Deny'}))!.positive,
        isFalse,
      );
      expect(
        cardOutcome(permission(extra: {'answered': 'unavailable'}))!.text,
        '요청이 이미 끝나 실행을 건너뛰었어요.',
      );
      expect(
        cardOutcome(permission(extra: {'expired': true}))!.text,
        contains('요청이 만료돼'),
      );
      expect(
        cardOutcome(permission(extra: {'answered': 'timeout'}))!.positive,
        isFalse,
      );
      expect(
        cardOutcome({
          'answered': 'answer',
          'answeredText': '$answerPreamble\n\nQ: A?\nA: B',
        })!.text,
        'Q: A?\nA: B',
      );
      expect(
        cardOutcome({
          'teamMemoryRequest': {'section': 's', 'entryId': 'e', 'kind': 'k'},
          'options': ['Remember', 'Skip'],
          'answered': 'allow',
        })!.text,
        '팀 기억에 저장했어요.',
      );
      expect(
        cardOutcome({
          'title': 'Use Opus?',
          'options': ['Yes, switch', 'Skip'],
          'answered': 'allow',
        })!.text,
        'Yes, switch',
      );
    });

    test('always allow needs a key, a bot chat and an allow choice', () {
      final card = permission(extra: {'allowKey': 'Bash:git status'});
      expect(allowChoice(card), 'Allow');
      expect(offersAlwaysAllow(card, bot), isTrue);
      expect(offersAlwaysAllow(card, room), isFalse);
      expect(offersAlwaysAllow(permission(), bot), isFalse);
    });

    test('skill approvals need a reviewed hash', () {
      final good = {
        'skillRequest': {'preview': '# Skill', 'sha256': 'a' * 64},
      };
      expect(reviewedSha256(good), 'a' * 64);
      expect(
        reviewedSha256({
          'skillRequest': {'preview': '', 'sha256': 'a' * 64},
        }),
        isNull,
      );
      expect(
        reviewedSha256({
          'skillRequest': {'preview': 'x', 'sha256': 'zz'},
        }),
        isNull,
      );
    });

    test('changes that applied on their own read as one line', () {
      final created = appliedSkill('trip-notes', action: 'create');
      final updated = appliedSkill('chat-control', extra: {'held': null});
      expect(autoApplied(created), isTrue);
      expect(autoApplied({...created, 'held': 'Waiting'}), isFalse);
      expect(autoApplied({...created, 'autoApplied': null}), isFalse);
      expect(appliedLine(created), '새 스킬을 익혔어요 · trip-notes');
      expect(appliedLine(updated), '스킬을 발전시켰어요 · chat-control');
      expect(
        appliedLine({
          'title': 'Team memory',
          'subtitle': 'Office address — the new floor',
          'answered': 'allow',
          'autoApplied': true,
          'teamMemoryRequest': {'section': 'dev', 'revision': 2},
        }),
        '팀 기억에 저장했어요 · Office address',
      );
      expect(
        appliedSummary([
          created,
          updated,
          appliedSkill('a'),
          appliedSkill('b'),
        ]),
        '스킬 4개를 익히고 발전시켰어요 · trip-notes, chat-control 외 2개',
      );
      expect(
        appliedSummary([
          appliedSkill('a', action: 'create'),
          appliedSkill('b', action: 'create'),
        ]),
        '새 스킬 2개를 익혔어요 · a, b',
      );
      expect(
        skillSource({'source': 'learn:automatic review of this conversation'}),
        '대화를 마친 뒤 자동 검토',
      );
      expect(skillSource({'source': 'learn:conversation'}), '이 대화');
      expect(
        skillSource({'source': 'learn:save my trip steps'}),
        'save my trip steps',
      );
      // Nobody allowed it, so the card must not say "Allowed".
      expect(cardOutcome(created)!.text, '묻지 않고 바로 적용된 변경이에요.');
      expect(cardOutcome({...created, 'undone': true})!.text, '되돌렸어요.');
      expect(canUndoApplied(created), isTrue);
      expect(canUndoApplied(updated), isFalse);
      expect(
        canUndoApplied(
          appliedSkill(
            'x',
            extra: {
              'skillRequest': {
                'action': 'update',
                'previous': {'sha256': 'b'},
              },
            },
          ),
        ),
        isTrue,
      );
      expect(canUndoApplied({...created, 'undone': true}), isFalse);
    });
  });

  group('questions', () {
    final card = {
      'title': 'Questions',
      'subtitle': '',
      'options': <String>[],
      'requestType': 'question',
      'requestId': 'q1',
      'tool': 'AskUserQuestion',
      'questionRequest': {
        'version': 1,
        'origin': 'output',
        'questions': [
          {
            'question': 'Which model?',
            'header': 'Model',
            'options': [
              {'label': 'Opus', 'description': 'Most capable'},
              {'label': 'Sonnet'},
            ],
          },
          {
            'question': 'Which stores?',
            'header': 'Stores',
            'multiSelect': true,
            'options': [
              {'label': 'Instamart'},
              {'label': 'Blinkit'},
            ],
          },
        ],
      },
    };

    test('answer text matches the computer byte for byte', () {
      final questions = askQuestions(card);
      expect(
        formatQuestionAnswers(questions, [
          ['Opus'],
          ['Instamart', ' Blinkit '],
        ]),
        'The user answered your questions.\n\nQ: Which model?\nA: Opus\n\n'
        'Q: Which stores?\nA: Instamart, Blinkit',
      );
      expect(
        formatQuestionAnswers(questions, [
          ['Opus'],
        ]),
        'The user answered your questions.\n\nQ: Which model?\nA: Opus',
      );
      expect(formatQuestionAnswers(questions, []), '');
      expect(answerWithoutPreamble('plain'), 'plain');
    });

    testWidgets('tabs, auto-advance and submit gating', (tester) async {
      await pumpCard(tester, options(card));
      expect(find.text('Model'), findsOneWidget);
      expect(find.text('0/2개 답했어요'), findsOneWidget);
      expect(find.text('에이전트가 작성한 질문이에요'), findsOneWidget);
      FilledButton submit() =>
          tester.widget(find.widgetWithText(FilledButton, '모두 보내기'));
      expect(submit().onPressed, isNull);
      await tester.tap(find.text('Opus'));
      await tester.pump();
      // Picking a single answer moves to the next open question.
      expect(find.text('Which stores?'), findsOneWidget);
      expect(find.text('해당하는 것을 모두 골라 주세요'), findsOneWidget);
      await tester.tap(find.text('Blinkit'));
      await tester.tap(find.text('기타'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Zepto');
      await tester.pump();
      expect(find.text('2/2개 답했어요'), findsOneWidget);
      expect(submit().onPressed, isNotNull);
      // Without a live computer the answer fails and says so.
      await tester.tap(find.text('모두 보내기'));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);
      expect(submit().onPressed, isNotNull);
    });

    testWidgets('settled question shows what was sent', (tester) async {
      await pumpCard(
        tester,
        options({
          ...card,
          'answered': 'answer',
          'answeredText': '$answerPreamble\n\nQ: Which model?\nA: Opus',
        }),
      );
      // Folded to what was answered; the full reply opens on a tap.
      expect(find.text('답했어요 · Opus'), findsOneWidget);
      expect(find.text('Maus'), findsOneWidget);
      expect(find.text('Q: Which model?\nA: Opus'), findsNothing);
      expect(find.text('모두 보내기'), findsNothing);
      await tester.tap(find.text('답했어요 · Opus'));
      await tester.pumpAndSettle();
      expect(find.text('Q: Which model?\nA: Opus'), findsOneWidget);
    });
  });

  group('approval card', () {
    testWidgets('pending approval with details and always allow', (
      tester,
    ) async {
      await pumpCard(
        tester,
        options(permission(extra: {'allowKey': 'k', 'held': 'Guard asked'})),
      );
      expect(find.text('Maus · 승인이 필요해요'), findsOneWidget);
      expect(find.text('Run a shell command'), findsOneWidget);
      expect(find.text('git status'), findsOneWidget);
      expect(find.text('Guard asked'), findsOneWidget);
      expect(find.text('한 번 허용'), findsOneWidget);
      expect(find.text('거절'), findsOneWidget);
      expect(find.text('항상 허용'), findsOneWidget);
      expect(find.text('작업 취소'), findsOneWidget);
      await tester.tap(find.text('자세히 보기'));
      await tester.pump();
      expect(find.text('git status\ncwd: /repo'), findsOneWidget);
      expect(find.text('자세히 숨기기'), findsOneWidget);
    });

    testWidgets('a card offers every wider allow the computer would keep', (
      tester,
    ) async {
      final store = _AnswerWorkspace()
        ..abilities = ComputerAbilities.read({'botSettings': 1});
      addTearDown(store.dispose);
      final card = permission(
        extra: {
          'allowTurn': true,
          'allowSession': true,
          'commandAllowlist': {'command': 'git status', 'cwd': '/repo'},
        },
      );
      await pumpCard(tester, options(card), store: store);
      expect(find.text('한 번 허용'), findsOneWidget);
      for (final (label, sent) in [
        ('이번 작업 동안 허용', {'allowTurn': true}),
        ('이 세션 동안 허용', {'always': true}),
        ('이 명령 항상 허용', {'rememberCommand': true}),
      ]) {
        await tester.tap(find.text('다음부터 묻지 않기'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('git status'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        final (behavior, more) = store.answers.removeLast();
        expect(behavior, 'allow');
        expect(more, sent);
      }
    });

    test('a wider allow needs a card and a computer that take it', () {
      List<AllowScope> scopes(Json extra, {bool commands = true}) =>
          allowScopes(permission(extra: extra), bot, commands: commands);
      expect(scopes({}), isEmpty);
      expect(scopes({'allowSession': true}), [AllowScope.session]);
      const command = {
        'commandAllowlist': {'command': 'ls'},
      };
      expect(scopes(command), [AllowScope.command]);
      expect(scopes(command, commands: false), isEmpty);
      // A remembered tool already covers the session and the command.
      expect(scopes({...command, 'allowSession': true, 'allowKey': 'k'}), [
        AllowScope.always,
      ]);
      expect(scopes({'allowSession': true, 'answered': 'allow'}), isEmpty);
    });

    testWidgets('rooms never offer always allow', (tester) async {
      await pumpCard(
        tester,
        options(permission(extra: {'allowKey': 'k'})),
        chat: room,
      );
      expect(find.text('항상 허용'), findsNothing);
      expect(find.text('허용'), findsOneWidget);
    });

    testWidgets('offline cards cannot be answered', (tester) async {
      await pumpCard(
        tester,
        options(permission()),
        store: makeStore(connected: false),
      );
      expect(find.text('컴퓨터에 다시 연결하면 답할 수 있어요.'), findsOneWidget);
      final allow = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '허용'),
      );
      expect(allow.onPressed, isNull);
    });

    testWidgets('a failed answer shows a notice', (tester) async {
      await pumpCard(tester, options(permission()));
      await tester.tap(find.text('허용'));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);
    });

    testWidgets('held outbound send', (tester) async {
      await pumpCard(
        tester,
        options({
          'title': 'Send email',
          'subtitle': 'Gmail · Send email\n{"to":"a@b.c"}',
          'options': ['Allow', 'Deny'],
          'tool': 'outbound.send',
          'requestId': 'r2',
          'held': 'Sending is held for review',
          'outboundRequest': {'tool': 'outbound.send', 'app': 'Gmail'},
        }),
      );
      expect(find.text('Gmail(으)로 보낼까요?'), findsOneWidget);
      expect(find.text('Send email'), findsOneWidget);
      expect(find.text('Sending is held for review'), findsNothing);
    });

    testWidgets('settled approval shows its outcome', (tester) async {
      await pumpCard(
        tester,
        options(
          permission(
            extra: {
              'answered': 'deny',
              'answeredBy': {'kind': 'session', 'name': 'Ada'},
            },
          ),
        ),
      );
      // The outcome is the title, folded to one line under who answered.
      expect(find.text('거절했어요 · git status'), findsOneWidget);
      expect(find.text('Maus · Ada'), findsOneWidget);
      expect(find.text('승인 요청'), findsNothing);
      expect(find.text('Run a shell command'), findsNothing);
      expect(find.text('허용'), findsNothing);
      await tester.tap(find.text('거절했어요 · git status'));
      await tester.pumpAndSettle();
      expect(find.text('Run a shell command'), findsOneWidget);
    });

    testWidgets('deny is a quiet outline and cancelling the task asks first', (
      tester,
    ) async {
      final store = _StopWorkspace();
      await pumpCard(tester, options(permission()), store: store);
      expect(find.widgetWithText(OutlinedButton, '거절'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '허용'), findsOneWidget);
      expect(find.byIcon(Icons.stop_circle_outlined), findsNothing);

      await tester.tap(find.text('작업 취소'));
      await tester.pumpAndSettle();
      expect(find.text('작업을 취소할까요?'), findsOneWidget);
      await tester.tap(find.text('계속하기'));
      await tester.pumpAndSettle();
      expect(store.stops, 0);

      await tester.tap(find.text('작업 취소'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '작업 취소'));
      await tester.pumpAndSettle();
      expect(store.stops, 1);
    });

    testWidgets('an approval says why, in the words the bot gave its command', (
      tester,
    ) async {
      final store = makeStore()
        ..messages = [
          {
            'id': 'call',
            'kind': 'activity',
            'tool': {
              'name': 'approve',
              'input': jsonEncode({
                'tool_name': 'Bash',
                'input': {
                  'command': 'git push origin main',
                  'description': 'Push the CI fix to main',
                },
              }),
            },
          },
        ];
      await pumpCard(tester, {
        ...options(
          permission(
            extra: {
              'subtitle': 'git push origin main',
              'commandAllowlist': {'command': 'git push origin main'},
            },
          ),
        ),
        'parentId': 'call',
      }, store: store);
      expect(find.text('Push the CI fix to main'), findsOneWidget);
      expect(find.text('git push origin main'), findsOneWidget);
    });

    testWidgets('the helper hello never says it was closed', (tester) async {
      await pumpCard(tester, {
        ...options({
          'title': "Hey! I'm Maus. I'm new here.",
          'subtitle': "I'm here to be your Chief of Staff.",
          'options': ['What are my bots up to?'],
          'fixedOptions': true,
          'dismissed': true,
        }),
        'helperIntro': true,
      });
      expect(find.text("Hey! I'm Maus. I'm new here."), findsOneWidget);
      expect(find.text('Maus · 첫 인사'), findsOneWidget);
      expect(find.textContaining('닫은 요청'), findsNothing);
      expect(find.textContaining('닫혔'), findsNothing);
    });

    testWidgets('an unnamed hello takes the bot name, not the thread title', (
      tester,
    ) async {
      final store = makeStore()
        ..bots = {
          'b1': {'id': 'b1', 'name': 'MausBot'},
        };
      await pumpCard(
        tester,
        {
          ...options({
            'title': "Hey! I'm MausBot. I'm new here.",
            'options': ['What are my bots up to?'],
            'fixedOptions': true,
            'dismissed': true,
          }),
          'helperIntro': true,
        },
        store: store,
        chat: const Conversation('b1', 't1', 'Working on it', room: false),
      );
      expect(find.text('MausBot · 첫 인사'), findsOneWidget);
      expect(find.textContaining('Working on it'), findsNothing);
    });

    testWidgets('flat question takes a typed answer', (tester) async {
      await pumpCard(
        tester,
        options({
          'title': 'Which day?',
          'subtitle': 'Pick one',
          'options': ['Monday', 'Tuesday'],
          'requestType': 'question',
          'requestId': 'q2',
        }),
      );
      expect(find.text('Monday'), findsOneWidget);
      expect(find.text('직접 답하기'), findsOneWidget);
      expect(find.text('작업 취소'), findsNothing);
    });

    testWidgets('skill without a reviewable hash is deny-only', (tester) async {
      await pumpCard(
        tester,
        options({
          'title': 'Learn a skill',
          'subtitle': 'Adds deploy steps',
          'options': ['Approve', 'Skip'],
          'tool': 'skill_manage',
          'requestId': 'r3',
          'skillRequest': {'sha256': 'abc', 'source': 'chat'},
        }),
      );
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '승인'))
            .onPressed,
        isNull,
      );
      expect(find.text('요청 전체를 확인할 수 없어 거절만 할 수 있어요.'), findsOneWidget);
    });

    testWidgets('pending requests show their position', (tester) async {
      final store = makeStore();
      final first = options(permission(), id: 'm1');
      store.messages = [
        first,
        options(permission(extra: {'requestId': 'r9'}), id: 'm2'),
      ];
      await pumpCard(tester, first, store: store);
      expect(find.text('요청 1/2'), findsOneWidget);
    });
  });

  group('requests', () {
    Json connector(String status, {Json extra = const {}}) => {
      'id': 'c1',
      'kind': 'connector',
      'from': {'botId': 'b1', 'name': 'Maus'},
      'connector': {
        'slug': 'gmail',
        'label': 'Gmail',
        'description': 'Read and send mail',
        'status': status,
        'resumeKey': 'k',
        ...extra,
      },
    };

    testWidgets('connector states', (tester) async {
      await pumpCard(tester, connector('required'));
      expect(find.text('Gmail'), findsOneWidget);
      expect(find.text('연결하기'), findsOneWidget);
      await tester.tap(find.text('연결하기'));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);

      await pumpCard(tester, connector('authorizing'));
      expect(find.text('다시 열기'), findsOneWidget);
      await pumpCard(tester, connector('failed', extra: {'error': 'Denied'}));
      expect(find.text('다시 시도'), findsOneWidget);
      expect(find.text('Denied'), findsOneWidget);
      await pumpCard(tester, connector('connected', extra: {'resumed': true}));
      expect(find.text('Gmail에 연결했어요. 작업을 이어서 진행해요.'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
    });

    test('connector paused and dismissed wording', () {
      expect(
        connectorState({'label': 'Gmail', 'status': 'connected'}),
        contains('메시지를 보내'),
      );
      expect(
        connectorState({
          'label': 'Gmail',
          'status': 'required',
          'dismissed': true,
        }),
        contains('나중에'),
      );
    });

    testWidgets('secret cards never take or show the value', (tester) async {
      await pumpCard(tester, {
        'id': 's1',
        'kind': 'secret',
        'text': 'Complete this credential request securely on your computer.',
        'secret': {
          'target': 'OPENAI_API_KEY',
          'label': 'OpenAI API key',
          'description': 'Used for image generation',
          'placeholder': 'sk-...',
          'helpUrl': 'https://platform.openai.com/api-keys',
          'requestKey': 'rk',
        },
      });
      expect(find.text('OpenAI API key'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('컴퓨터에서 입력해 주세요'), findsOneWidget);
      expect(find.text('어디서 찾나요?'), findsOneWidget);
      expect(
        secretState({'provided': true, 'resumed': true}),
        '입력값을 안전하게 저장했어요. 작업을 이어서 진행해요.',
      );
      expect(secretState({'superseded': true}), '새 요청으로 바뀌었어요.');
    });

    testWidgets(
      'secure group input retries only its original encrypted envelope',
      (tester) async {
        final recipient = (await tester.runAsync(() async {
          final pair = await EcdhPrivateKey.generateKey(EllipticCurve.p256);
          return wireBase64(await pair.publicKey.exportRawKey());
        }))!;
        final store = _SecretWorkspace(recipient);
        addTearDown(store.dispose);
        const card = {
          'id': 'secret-card',
          'kind': 'secret',
          'from': {'botId': 'asking-bot'},
          'secret': {
            'label': 'QA credential',
            'target': 'custom',
            'requestKey': 'once',
          },
        };
        await pumpCard(tester, card, store: store, chat: room);
        final field = find.byType(TextField);
        final input = tester.widget<TextField>(field);
        expect(input.obscureText, isTrue);
        expect(input.autofillHints, isNull);
        expect(input.enableIMEPersonalizedLearning, isFalse);
        const value = 'qa-fixture-value';
        await tester.enterText(field, value);
        await tester.pump();
        expect(input.controller?.text, value);
        final submit = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, '안전하게 보내기'),
        );
        expect(submit.onPressed, isNotNull);
        await tester.runAsync(() async {
          submit.onPressed!();
          await store.api.firstSend.future.timeout(const Duration(seconds: 5));
        });
        await tester.pumpAndSettle();
        final first = store.api.calls.single;
        expect(
          first.path,
          '/api/bots/asking-bot/secret-cards/secret-card/provide',
        );
        expect(first.body?['threadId'], 'gt1');
        expect(first.body?['deviceId'], 'device');
        expect(first.body?['requestKey'], 'once');
        expect(first.body?['ciphertext'], isA<String>());
        expect(jsonEncode(first.body), isNot(contains(value)));
        expect(tester.widget<TextField>(field).controller?.text, isEmpty);
        await tester.tap(find.text('다시 보내기'));
        await tester.pumpAndSettle();
        expect(store.api.calls, hasLength(2));
        expect(store.api.calls.last.body, first.body);
        expect(find.text('입력값을 안전하게 저장했어요. 작업을 이어서 진행해요.'), findsOneWidget);
        expect(field, findsNothing);

        final next = {
          ...card,
          'secret': {...(card['secret']! as Json), 'requestKey': 'next'},
        };
        await pumpCard(tester, next, store: store, chat: room);
        await tester.enterText(field, 'unsent-fixture');
        store.current = Connection(
          store.api.origin,
          'QA',
          'test-only',
          secretKey: recipient,
          deviceId: 'other-device',
        );
        await pumpCard(tester, next, store: store, chat: room);
        expect(tester.widget<TextField>(field).controller?.text, isEmpty);
        expect(store.api.calls, hasLength(2));
      },
    );

    testWidgets('sign-in cards', (tester) async {
      await pumpCard(tester, {
        'id': 'si1',
        'kind': 'sign-in',
        'signIn': {'site': 'github.com'},
      });
      expect(find.text('github.com 로그인'), findsOneWidget);
      expect(find.text('로그인이 필요해요'), findsOneWidget);
      expect(find.textContaining('컴퓨터의 브라우저에서'), findsOneWidget);
      expect(signInState({'site': 'x', 'done': true}), 'x에 로그인했어요.');
      expect(signInState({'site': 'x', 'cancelled': true}), 'x 로그인을 취소했어요.');

      // Once answered, it folds to its outcome.
      await pumpCard(tester, {
        'id': 'si1',
        'kind': 'sign-in',
        'signIn': {'site': 'github.com', 'done': true},
      });
      expect(find.text('로그인이 필요해요'), findsNothing);
      expect(find.text('로그인했어요 · github.com'), findsOneWidget);
      expect(
        signInSettledTitle({
          'instruction': 'Solve the puzzle on the open page.',
          'need': 'captcha',
          'cancelled': true,
        }),
        '건너뛰었어요',
      );
      expect(
        signInSettledTitle({'site': 'x', 'expired': true}),
        '시간이 지나 닫혔어요 · x',
      );
    });

    test('sign-in hand-offs are named for what they ask', () {
      expect(signInHeader({'site': 'x'}), '로그인이 필요해요');
      const handoff = {'instruction': 'Sign in to GitHub on the open page.'};
      expect(signInHeader({...handoff, 'need': 'sign_in'}), '로그인이 필요해요');
      expect(
        signInHeader({...handoff, 'need': 'sign_in', 'done': true}),
        '로그인이 필요해요',
      );
      expect(signInHeader({...handoff, 'need': 'captcha'}), '직접 해 주실 일이 있어요');
      expect(signInHeader(handoff), '직접 해 주실 일이 있어요');
      expect(
        signInHeader({...handoff, 'need': 'payment', 'expired': true}),
        '직접 해 주실 일이 있어요',
      );
      appLanguage = AppLanguage.en;
      addTearDown(() => appLanguage = AppLanguage.ko);
      expect(signInHeader({'site': 'x'}), 'Sign-in needed');
      expect(
        signInHeader({...handoff, 'need': 'other'}),
        'Needs you to step in',
      );
    });

    testWidgets('handoff opens its VM and hides actions after expiry', (
      tester,
    ) async {
      const data = {'instruction': '화면의 확인 상자에 응답해 주세요.', 'place': 'vm'};
      const card = {'id': 'si1', 'kind': 'signin', 'signIn': data};
      await pumpCard(tester, card);
      expect(find.text(data['instruction']!), findsOneWidget);
      expect(find.text('직접 해 주실 일이 있어요'), findsOneWidget);
      expect(find.text('로컬 VM 열기'), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('로컬 VM 열기'),
          matching: find.byWidgetPredicate((widget) => widget is FilledButton),
        ),
        findsOneWidget,
      );
      expect(find.text('건너뛰기'), findsOneWidget);
      expect(previewLine(card), data['instruction']);
      final expired = {
        ...card,
        'signIn': {...data, 'expired': true},
      };
      await pumpCard(tester, expired);
      expect(find.text('직접 해 주실 일이 있어요'), findsNothing);
      expect(find.text('시간이 지나 닫혔어요'), findsOneWidget);
      await tester.tap(find.text('시간이 지나 닫혔어요'));
      await tester.pump();
      expect(find.text('응답 시간이 지나 요청이 닫혔어요.'), findsOneWidget);
      expect(find.text('로컬 VM 열기'), findsNothing);
      expect(find.text('완료'), findsNothing);
      expect(pendingRequest(expired), isNull);
    });

    testWidgets(
      'the browser leads until it is opened from the card, then Done',
      (tester) async {
        forgetOpenedSignInPlaces();
        addTearDown(forgetOpenedSignInPlaces);
        final store = _SignInWorkspace()..connected = true;
        addTearDown(store.dispose);
        const card = {
          'id': 'si-open',
          'kind': 'signin',
          'signIn': {'site': 'example.test', 'place': 'browser'},
        };
        Finder filled(String label) => find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate((widget) => widget is FilledButton),
        );
        Finder outlined(String label) => find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate(
            (widget) => widget is OutlinedButton,
          ),
        );
        await pumpCard(tester, card, store: store);
        expect(find.byType(PlacePreview), findsOneWidget);
        expect(filled('봇의 브라우저 열기'), findsOneWidget);
        expect(outlined('로그인 완료'), findsOneWidget);
        // The primary action sits last, after Done.
        expect(
          tester.getTopLeft(find.text('봇의 브라우저 열기')).dx,
          greaterThan(tester.getTopLeft(find.text('로그인 완료')).dx),
        );

        await tester.tap(find.text('봇의 브라우저 열기'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(BrowserViewPage), findsOneWidget);
        // The full view watches the browser on its own.
        expect(store.api.streams, hasLength(2));
        await tester.pageBack();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(BrowserViewPage), findsNothing);
        expect(filled('로그인 완료'), findsOneWidget);
        expect(outlined('봇의 브라우저 열기'), findsOneWidget);
        expect(
          store.api.requests.where((r) => r.path.contains('/sign-in-cards/')),
          isEmpty,
        );

        // The order holds for this request while the app runs.
        await tester.pumpWidget(const SizedBox());
        await pumpCard(tester, card, store: store);
        expect(filled('로그인 완료'), findsOneWidget);
        // Another request starts from the browser again.
        await pumpCard(tester, {...card, 'id': 'si-next'}, store: store);
        expect(filled('봇의 브라우저 열기'), findsOneWidget);
        expect(outlined('로그인 완료'), findsOneWidget);

        // Without a place to open, Done stays the main action.
        await pumpCard(tester, {
          'id': 'si-own',
          'kind': 'signin',
          'signIn': {'site': 'example.test'},
        }, store: store);
        expect(filled('로그인 완료'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('a sign-in is finished from inside the bot\'s browser', (
      tester,
    ) async {
      forgetOpenedSignInPlaces();
      addTearDown(forgetOpenedSignInPlaces);
      final store = _SignInWorkspace()..connected = true;
      addTearDown(store.dispose);
      const card = {
        'id': 'si-view',
        'kind': 'signin',
        'signIn': {'site': 'example.test', 'place': 'browser'},
      };
      Future<void> openView() async {
        await tester.tap(find.text('봇의 브라우저 열기'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(BrowserViewPage), findsOneWidget);
      }

      await pumpCard(tester, card, store: store);
      await openView();
      await tester.tap(find.text('로그인 다 했어요'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      // The same answer as the card's Done, then back to the chat.
      final done = store.api.requests.single;
      expect(
        (done.method, done.path),
        ('POST', '/api/bots/b1/sign-in-cards/si-view/done'),
      );
      expect(done.body, {'threadId': 't1'});
      expect(find.byType(BrowserViewPage), findsNothing);
      expect(find.text('로그인했어요 · example.test'), findsOneWidget);
      expect(find.text('봇의 브라우저 열기'), findsNothing);

      // A request already answered, though its card was drawn before, is not
      // offered again in the view.
      store
        ..active = bot
        ..messages = [
          {
            ...card,
            'id': 'si-late',
            'signIn': {
              'site': 'example.test',
              'place': 'browser',
              'done': true,
            },
          },
        ];
      await pumpCard(tester, {...card, 'id': 'si-late'}, store: store);
      await openView();
      expect(find.text('로그인 다 했어요'), findsNothing);
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      // Another step handed over is finished as just done.
      store.active = null;
      await pumpCard(tester, {
        'id': 'si-step',
        'kind': 'signin',
        'signIn': {
          'instruction': 'Solve the check on the open page.',
          'need': 'captcha',
          'place': 'browser',
        },
      }, store: store);
      await openView();
      expect(find.text('로그인 다 했어요'), findsNothing);
      expect(find.text('다 했어요'), findsOneWidget);
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('sign-in actions fit a folded cover screen', (tester) async {
      forgetOpenedSignInPlaces();
      addTearDown(forgetOpenedSignInPlaces);
      tester.view.physicalSize = const Size(260 * 3, 600 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final store = _SignInWorkspace()..connected = true;
      addTearDown(store.dispose);
      for (final place in ['browser', 'vm', 'cloud']) {
        await pumpCard(tester, {
          'id': 'si-$place',
          'kind': 'signin',
          'signIn': {
            'instruction': 'Sign in on the page that is open.',
            'need': 'sign_in',
            'place': place,
          },
        }, store: store);
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'room sign-in answers the requesting bot and preserves its receipt',
      (tester) async {
        final store = _SignInWorkspace()..connected = true;
        addTearDown(store.dispose);
        const card = {
          'id': 'si-room',
          'kind': 'signin',
          'from': {'botId': 'asking-bot', 'name': 'Agent'},
          'signIn': {'site': 'example.test', 'place': 'browser'},
        };
        await pumpCard(tester, card, store: store, chat: room);
        await tester.tap(find.text('로그인 완료'));
        await tester.pumpAndSettle();
        final done = store.api.requests.firstWhere(
          (request) => request.path.contains('/sign-in-cards/'),
        );
        expect(
          (done.method, done.path),
          ('POST', '/api/bots/asking-bot/sign-in-cards/si-room/done'),
        );
        expect(done.body, {'threadId': 'gt1'});
        expect(find.text('로그인했어요 · example.test'), findsOneWidget);
        expect(find.text('작업이 이어지기를 기다리고 있어요.'), findsOneWidget);
        expect(find.text('로그인 완료'), findsNothing);

        await pumpCard(
          tester,
          {...card, 'id': 'si-other'},
          store: store,
          chat: room,
        );
        await tester.tap(find.text('취소'));
        await tester.pumpAndSettle();
        final cancel = store.api.requests.last;
        expect(
          (cancel.method, cancel.path),
          ('POST', '/api/bots/asking-bot/sign-in-cards/si-other/cancel'),
        );
        expect(cancel.body, {'threadId': 'gt1'});
        expect(find.text('로그인을 취소했어요 · example.test'), findsOneWidget);
        expect(find.text('작업이 이어지기를 기다리고 있어요.'), findsNothing);
      },
    );
  });

  group('receipts', () {
    testWidgets('a requested compaction still opens its summary', (
      tester,
    ) async {
      await pumpCard(tester, {
        'id': 'k1',
        'kind': 'compaction',
        'compaction': {
          'summary': 'We fixed the build.',
          'firstKeptId': 'm9',
          'tokensBefore': 123456,
          'by': 'person',
        },
      });
      expect(find.text('대화를 정리했어요'), findsOneWidget);
      await tester.tap(find.byType(InkWell));
      await tester.pump();
      expect(find.text('We fixed the build.'), findsOneWidget);
    });

    testWidgets('routine run card opens its thread', (tester) async {
      final store = makeStore();
      store.bots = {
        'b1': {
          'id': 'b1',
          'threadId': 't1',
          // The list leaves finished runs out.
          'tasks': const [],
        },
      };
      Conversation? opened;
      openTranscriptThread = (_, _, _, to) => opened = to;
      addTearDown(() => openTranscriptThread = null);
      await pumpCard(tester, {
        'id': 'rr1',
        'kind': 'routine.run',
        'routineRun': {
          'runId': 'run1',
          'routineId': 'r1',
          'routineName': 'Morning brief',
          'status': 'completed',
          'goalStatus': 'needs-input',
          'executionThreadId': 'run-thread',
          'summary': 'Three things need you.',
        },
      }, store: store);
      expect(find.text('Morning brief'), findsOneWidget);
      expect(find.text('입력이 필요해요'), findsOneWidget);
      await tester.tap(find.text('검토하기'));
      expect(opened?.thread, 'run-thread');
      expect(opened?.id, 'b1');
    });

    test('routine wording and tone', () {
      expect(
        routineState({'status': 'queued', 'deferredAt': 1}),
        '대상이 바빠서 미뤄졌어요',
      );
      expect(
        routineTone({'status': 'queued', 'deferredAt': 1}),
        RunTone.attention,
      );
      expect(routineTone({'status': 'failed'}), RunTone.error);
      expect(routineTone({'status': 'running'}), RunTone.active);
      expect(routineState({'status': 'missed'}), contains('실행하지 못했어요'));
    });

    testWidgets('goal run card', (tester) async {
      await pumpCard(tester, {
        'id': 'g1',
        'kind': 'goal.run',
        'goalRun': {
          'runId': 'gr',
          'goal': 'Ship v2',
          'status': 'working',
          'coordinatorBotId': 'b1',
          'coordinatorName': 'Lead',
          'turnCount': 3,
          'maxTurns': 20,
          'startedAt': 1,
        },
      }, chat: room);
      expect(find.text('Ship v2'), findsOneWidget);
      expect(find.text('진행: Lead · 3/20차례'), findsOneWidget);
    });

    testWidgets('claude update card asks, then falls back to manual', (
      tester,
    ) async {
      final store = makeStore();
      store.bots = {
        'b1': {
          'threadId': 't1',
          'modelSelection': {'instanceId': 'claude-main', 'model': 'opus'},
        },
      };
      expect(claudeInstance(store, bot), 'claude-main');
      final message = {
        'id': 'a1',
        'kind': 'activity',
        'tool': {
          'name': 'error',
          'ok': false,
          'summary': 'Claude Code is too old for this model.',
          'claudeUpdate': true,
        },
      };
      await pumpCard(tester, message, store: store);
      expect(find.text('대신 업데이트하기'), findsOneWidget);
      await tester.tap(find.text('대신 업데이트하기'));
      await tester.pump();
      expect(find.text('claude update'), findsOneWidget);
      expect(find.text('대신 업데이트하기'), findsNothing);
    });

    test('unsafe Claude instances are refused', () {
      final store = makeStore();
      store.bots = {
        'b1': {
          'modelSelection': {'instanceId': '..'},
        },
      };
      expect(claudeInstance(store, bot), isNull);
      store.bots = {
        'b1': {
          'modelSelection': {'instanceId': 'bad/id'},
          'tasks': [
            {
              'threadId': 't1',
              'modelSelection': {'instanceId': 'task-one'},
            },
          ],
        },
      };
      expect(claudeInstance(store, bot), 'task-one');
      expect(claudeInstance(store, room), isNull);
    });

    testWidgets('a screen left out of the page is fetched on its own', (
      tester,
    ) async {
      // A page of messages carries no picture, as the computer sends it.
      final store = _ScreenStore(
        () async => base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
          '60e6kgAAAABJRU5ErkJggg==',
        ),
      );
      await pumpCard(tester, {'id': 'sc', 'kind': 'screen'}, store: store);
      await tester.pump();
      expect(store.asked, ['sc']);
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('a screen the computer no longer keeps says so', (
      tester,
    ) async {
      final store = _ScreenStore(() async => throw const ApiError(404));
      await pumpCard(tester, {'id': 'old', 'kind': 'screen'}, store: store);
      await tester.pump();
      expect(find.text('컴퓨터에 이전 화면이 남아 있지 않아요.'), findsOneWidget);
    });

    testWidgets('text and plain activity rows are left to the chat', (
      tester,
    ) async {
      await pumpCard(tester, {'id': 'x', 'kind': 'text', 'text': 'hi'});
      expect(find.text('plain row'), findsOneWidget);
      await pumpCard(tester, {
        'id': 'y',
        'kind': 'activity',
        'tool': {'name': 'shell', 'ok': true},
      });
      expect(find.text('plain row'), findsOneWidget);
    });
  });

  group('applied changes', () {
    testWidgets('fold to one line, open on tap and never say allowed', (
      tester,
    ) async {
      final store = _UndoWorkspace();
      addTearDown(store.dispose);
      await pumpCard(
        tester,
        options(appliedSkill('trip-notes', action: 'create')),
        store: store,
      );
      expect(find.text('새 스킬을 익혔어요 · trip-notes'), findsOneWidget);
      expect(find.text('Rewrote a section.', findRichText: true), findsNothing);
      expect(find.textContaining('허용했어요'), findsNothing);
      await tester.tap(find.text('새 스킬을 익혔어요 · trip-notes'));
      await tester.pumpAndSettle();
      expect(find.text('묻지 않고 바로 적용된 변경이에요.'), findsOneWidget);
      expect(find.text('스킬 내용 보기'), findsOneWidget);
      expect(find.text('바로 적용된 변경'), findsOneWidget);
      expect(find.text('출처: 대화를 마친 뒤 자동 검토'), findsOneWidget);
      expect(find.text('제안'), findsNothing);
      expect(find.textContaining('허용했어요'), findsNothing);
    });

    testWidgets('undo stays away where the phone gateway refuses it', (
      tester,
    ) async {
      final store = _UndoWorkspace()
        ..abilities = ComputerAbilities.read({'botSettings': 1});
      addTearDown(store.dispose);
      await pumpCard(
        tester,
        options(appliedSkill('trip-notes', action: 'create')),
        store: store,
      );
      expect(find.text('새 스킬을 익혔어요 · trip-notes'), findsOneWidget);
      expect(find.text('되돌리기'), findsNothing);
    });

    testWidgets('undo asks the computer and reloads the chat', (tester) async {
      final store = _UndoWorkspace();
      addTearDown(store.dispose);
      await pumpCard(
        tester,
        options(appliedSkill('trip-notes', action: 'create')),
        store: store,
      );
      await tester.tap(find.text('되돌리기'));
      await tester.pumpAndSettle();
      expect(store.api.calls.single.path, '/api/threads/t1/undo');
      expect(store.api.calls.single.body, {'requestId': 'req-trip-notes'});
      expect(store.reloads, 1);
    });

    testWidgets('undo explains a change that moved on since', (tester) async {
      final store = _UndoWorkspace(
        const ApiError(409, 'stale', null, {'code': 'changed-since'}),
      );
      addTearDown(store.dispose);
      await pumpCard(
        tester,
        options(appliedSkill('trip-notes', action: 'create')),
        store: store,
      );
      await tester.tap(find.text('되돌리기'));
      await tester.pumpAndSettle();
      expect(find.text('그 뒤로 바뀌어서 여기서는 되돌릴 수 없어요.'), findsOneWidget);
      expect(store.reloads, 0);
    });

    testWidgets('an undone change says so and offers no undo', (tester) async {
      await pumpCard(
        tester,
        options(
          appliedSkill('trip-notes', action: 'create', extra: {'undone': true}),
        ),
      );
      expect(find.text('새 스킬을 익혔어요 · trip-notes · 되돌림'), findsOneWidget);
      expect(find.text('되돌리기'), findsNothing);
    });
  });
}
