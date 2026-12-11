import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/chat/cards_question.dart';
import 'package:mymausbot/notification_answers.dart';
import 'package:mymausbot/notifications.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/settings/app_settings.dart';
import 'package:mymausbot/settings/settings_page.dart';
import 'package:mymausbot/workspace.dart';

const summary = 'What should the release be called?';
const question = <String, dynamic>{
  'id': 'message-1',
  'kind': 'options',
  'at': 1000,
  'card': {
    'requestId': 'request-1',
    'requestType': 'question',
    'subtitle': summary,
    'questionRequest': {
      'questions': [
        {'question': summary, 'custom': true},
      ],
    },
  },
};

Json questionWithChoices(List<String> choices, {bool multiple = false}) => {
  ...question,
  'card': {
    ...object(question['card'])!,
    'questionRequest': {
      'questions': [
        {
          'question': summary,
          'multiSelect': multiple,
          'custom': false,
          'options': [
            for (final choice in choices) {'label': choice},
          ],
        },
      ],
    },
  },
};

const buildRequest = 'MyMausApp 1.3.0 테스트 빌드를 시작할까요?';
const approval = <String, dynamic>{
  'id': 'approval-message',
  'kind': 'options',
  'at': 1000,
  'card': {
    'requestId': 'approval-request',
    'requestType': 'permission',
    'subtitle': buildRequest,
    'options': ['Allow', 'Deny'],
    'tool': 'Bash',
  },
};
const approvalNotice = <String, dynamic>{
  'id': 'approval-notice',
  'kind': 'approval',
  'at': 1100,
  'body': buildRequest,
  'threadId': 'conversation-1',
  'botId': 'bot-1',
  'botName': 'QA Build',
};

class _Api extends MausApi {
  _Api() : super(Uri.parse('https://example.test'));
  Json row = question;
  Json? additional;
  Json? sent;
  Json response = {'outcome': 'answered'};
  String thread = 'conversation-1';
  Map<String, String>? readQuery;
  bool readFails = false;

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (method == 'GET') {
      expect(path, '/api/threads/$thread/messages');
      readQuery = query;
      if (readFails) throw StateError('Transcript unavailable');
      return {
        'messages': [row, ?additional],
      };
    }
    expect(path, '/api/threads/$thread/respond');
    sent = body;
    return response;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const notice = {'kind': 'question', 'at': 1100, 'body': summary};

  test(
    'matches choices from the live card when the transcript is unavailable',
    () async {
      final api = _Api()..readFails = true;
      addTearDown(api.close);
      final live = questionWithChoices(['현지 음식', '건물과 풍경', '쇼핑', '박물관']);
      final notification = {...notice, 'threadId': api.thread};
      final reply = await notificationRequest(
        api,
        notification,
        liveQuestions: [live],
      );
      expect(reply?['choices'], ['현지 음식', '건물과 풍경', '쇼핑', '박물관']);
      expect(await notificationRequest(api, notification), isNull);

      api.readFails = false;
      api.row = {
        ...live,
        'card': {...object(live['card'])!, 'answered': 'answer'},
      };
      expect(
        await notificationRequest(api, notification, liveQuestions: [live]),
        isNull,
      );
    },
  );

  test('matches a plain notification preview against a Markdown question', () {
    final row = {
      ...question,
      'card': {...object(question['card'])!, 'subtitle': '**$summary**'},
    };
    expect(inlineQuestion(notice, [row])?['messageId'], 'message-1');
    expect(inlineQuestion(notice, [question, row]), isNull);
  });

  test('widget sends selected choices and rejects a changed request', () async {
    final api = _Api()
      ..row = questionWithChoices(['Android', 'iOS', 'Web'], multiple: true);
    addTearDown(api.close);
    final target = {
      'thread': api.thread,
      'messageId': api.row['id'],
      'input': jsonEncode(widgetRequestInput(api.row)),
      'picks': '[[2,0]]',
    };
    Future<NotificationDecision> answer() =>
        submitWidgetRequest(api, target, isCurrent: () => true);
    expect(await answer(), NotificationDecision.sent);
    expect(
      api.sent?['message'],
      'The user answered your questions.\n\nQ: $summary\nA: Android, Web',
    );
    api.sent = null;
    api.row = questionWithChoices(['Web', 'iOS', 'Android'], multiple: true);
    expect(await answer(), NotificationDecision.failed);
    expect(api.sent, isNull);
  });

  test(
    'opening a chat suppresses only its in-flight reply and seen card',
    () async {
      const channel = MethodChannel('mymaus/notifications');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final posted = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'show') {
          posted.add((call.arguments as Map)['id'] as String);
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final connection = Connection(
        Uri.parse('https://notice-race.test'),
        'QA',
        'token',
      );
      final settings = AppSettings();
      addTearDown(settings.dispose);
      final api = _Api();
      addTearDown(api.close);
      final now = DateTime.now().millisecondsSinceEpoch;
      api.row = {...question, 'at': now - 50};
      final avatarGate = Completer<Uint8List?>();
      Future<void> show(
        String id,
        String thread,
        String kind, {
        bool routine = false,
      }) => LiveNotifications.show(
        {
          'notification': {
            'id': id,
            'kind': kind,
            'threadId': thread,
            'botId': 'bot',
            'at': now,
            'body': summary,
            if (routine) 'routine': true,
          },
        },
        connection,
        settings,
        requestApi: kind == 'question' ? api : null,
        avatar: (_) => avatarGate.future,
      );

      final results = [
        show('read-reply', api.thread, 'done'),
        show('read-question', api.thread, 'question'),
        show('other-tab', 'other-thread', 'done'),
        show('routine', api.thread, 'done', routine: true),
      ];
      await LiveNotifications.dismissRead(
        connection.origin.toString(),
        api.thread,
        chat: true,
        questions: {'message-1'},
      );
      avatarGate.complete(null);
      await Future.wait(results);
      expect(posted, unorderedEquals(['other-tab', 'routine']));
    },
  );

  test(
    'a question that needs in-app review keeps its message identity',
    () async {
      final api = _Api()
        ..row = {
          ...question,
          'card': {...object(question['card'])!, 'fixedOptions': true},
        };
      addTearDown(api.close);
      final result = await notificationRequest(api, {
        ...notice,
        'threadId': api.thread,
      }, forDisplay: true);
      expect(result, {'messageId': 'message-1'});
    },
  );

  test('widget approval choices are limited to compatible cards', () async {
    final api = _Api()
      ..row = approval
      ..response = {'outcome': 'rejected'};
    addTearDown(api.close);
    final target = {
      'thread': api.thread,
      'messageId': api.row['id'],
      'input': jsonEncode(widgetRequestInput(api.row)),
      'picks': '[[1]]',
    };
    expect(
      await submitWidgetRequest(api, target, isCurrent: () => true),
      NotificationDecision.sent,
    );
    expect(api.sent, {'requestId': 'approval-request', 'behavior': 'deny'});
    expect(
      widgetRequestInput({
        ...approval,
        'card': {...object(approval['card'])!, 'outsideWrite': true},
      }),
      isNull,
    );
  });

  testWidgets('denied notifications link to Android settings on request', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const channel = MethodChannel('mymaus/notifications');
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return call.method == 'openSettings';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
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
    await tester.tap(find.text('알림'));
    await tester.pumpAndSettle();
    expect(find.text('꺼져 있어요 · 눌러서 켜기'), findsOneWidget);
    await tester.tap(find.text('휴대폰 알림 허용'));
    await tester.pumpAndSettle();
    expect(calls, ['enabled', 'request']);
    await tester.tap(find.text('설정 열기'));
    await tester.pumpAndSettle();
    expect(calls, ['enabled', 'request', 'openSettings']);
  });

  test(
    'Android notification channels carry previews only for regular events',
    () async {
      final messages = <Json>[];
      const channel = MethodChannel('mymaus/notifications');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'show');
        messages.add(Map<String, dynamic>.from(call.arguments as Map));
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final settings = AppSettings();
      addTearDown(settings.dispose);
      final connection = Connection(
        Uri.parse('https://example.test'),
        'QA',
        'test',
      );
      Future<void> send(
        String kind, {
        bool routine = false,
        String body = '시험 알림\n본문',
        String? group,
      }) => LiveNotifications.show(
        {
          'notification': {
            'kind': kind,
            'routine': routine,
            'id': 'notice-$kind-${body.length}-$group',
            'threadId': 'conversation-1',
            'botId': 'bot-1',
            'botName': 'QA  Echo',
            'body': body,
            'groupId': ?group,
          },
        },
        connection,
        settings,
        avatar: (bot) async => bot == 'bot-1' ? Uint8List(2) : null,
        roomName: (id) => id == 'room-1' ? '여행 준비' : null,
      );
      await send('secret');
      await send('done');
      await send('done', routine: true);
      await send(
        'done',
        body:
            '사진 보내요.\n<attached-image path="/a/1.png" />\n'
            '<attached-image path="/a/2.png" />\n<attached-file pa',
      );
      await send('sign-in', body: '', group: 'room-1');
      await send('question', body: '어떤 색을 고를까요?', group: 'room-1');
      expect(messages.map((row) => row['channel']), [
        'request',
        'chat',
        'routine',
        'chat',
        'request',
        'request',
      ]);
      expect(
        messages.take(4).map((row) => row['title']),
        everyElement('QA Echo'),
      );
      // A request names what is needed and why, under the bot's name.
      expect(messages.first['body'], '입력이 필요해요 · 시험 알림 본문');
      expect(messages.first.containsKey('sender'), isFalse);
      expect(messages[1]['body'], '시험 알림 본문');
      expect(messages[1].containsKey('sender'), isFalse);
      expect(messages[1]['avatar'], Uint8List(2));
      expect(messages[2]['sender'], '루틴이 완료됐어요');
      expect(messages[2]['body'], '시험 알림 본문');
      expect(messages[3]['body'], '사진 보내요. [사진 2장, 파일]');
      expect(messages[4]['title'], 'QA Echo · 여행 준비');
      expect(messages[4]['body'], '로그인이 필요해요');
      expect(messages[4].containsKey('avatar'), isFalse);
      expect(messages[5]['title'], '[CONFIRM] - QA Echo');
      expect(messages[5]['body'], '어떤 색을 고를까요?');
      expect(messages[5]['questionReview'], isTrue);
      expect(messages[5].containsKey('sender'), isFalse);
    },
  );

  test(
    'offers inline replies only on fresh matching questions with free text',
    () {
      expect(inlineQuestion(notice, [question]), {
        'request': 'request-1',
        'messageId': 'message-1',
        'preview': summary,
        'choices': <String>[],
        'freeText': true,
      });
      expect(
        inlineQuestion({...notice, 'body': 'Different question'}, [question]),
        isNull,
      );
      expect(inlineQuestion({...notice, 'at': 4100}, [question]), isNull);
      expect(
        inlineQuestion(notice, [
          {
            ...question,
            'card': {...object(question['card'])!, 'fixedOptions': true},
          },
        ]),
        isNull,
      );
    },
  );

  test(
    'approval notification leads with the bot name and the proposed action',
    () async {
      final api = _Api()..row = approval;
      final settings = AppSettings();
      addTearDown(api.close);
      addTearDown(settings.dispose);
      final connection = Connection(
        Uri.parse('https://example.test'),
        'QA',
        'test',
      );
      const channel = MethodChannel('mymaus/notifications');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final posted = <Json>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        posted.add(Map<String, dynamic>.from(call.arguments as Map));
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final notification = {
        ...approvalNotice,
        'at': DateTime.now().millisecondsSinceEpoch,
      };
      api.row = {...approval, 'at': notification['at']};
      await LiveNotifications.show(
        {'notification': notification},
        connection,
        settings,
        requestApi: api,
      );
      expect(posted.single['title'], 'QA Build');
      expect(posted.single['body'], buildRequest);
      expect((posted.single['approval'] as Map)['request'], 'approval-request');
      expect(posted.single.containsKey('review'), false);

      api.additional = {...api.row, 'id': 'similar-message'};
      await LiveNotifications.show(
        {'notification': notification},
        connection,
        settings,
        requestApi: api,
      );
      expect(posted.last.containsKey('approval'), false);
      expect(posted.last['review'], true);
    },
  );

  test(
    'an ambiguous, shortened or review-only approval has no quick actions',
    () {
      expect(inlineApproval(approvalNotice, [approval]), isNotNull);
      final card = object(approval['card'])!;
      expect(
        inlineApproval(approvalNotice, [
          {
            ...approval,
            'id': 'previous',
            'card': {...card, 'answered': 'allow'},
          },
          approval,
        ]),
        isNull,
      );
      expect(
        inlineApproval({...approvalNotice, 'at': 3501}, [approval]),
        isNull,
      );
      expect(
        inlineApproval({...approvalNotice, 'body': '…'}, [approval]),
        isNull,
      );
      for (final entry in [
        const MapEntry('skillRequest', {'sha256': 'review in chat'}),
        const MapEntry('approvalScope', 'local-computer'),
        const MapEntry('options', ['Always allow', 'Deny']),
      ]) {
        expect(
          inlineApproval(approvalNotice, [
            {
              ...approval,
              'card': {...card, entry.key: entry.value},
            },
          ]),
          isNull,
        );
      }
    },
  );

  test(
    'decisions address the bound request and report only acknowledged results',
    () async {
      final api = _Api()..row = approval;
      addTearDown(api.close);
      final target = {
        ...inlineApproval(approvalNotice, [approval])!,
        'thread': 'conversation-1',
        'decision': 'allow',
      };
      Future<NotificationDecision> submit(Json target) =>
          submitNotificationDecision(api, target, isCurrent: () => true);

      api.response = {'ok': true, 'outcome': 'allowed-once'};
      expect(await submit(target), NotificationDecision.sent);
      expect(api.readQuery?['around'], 'approval-message');
      expect(api.sent, {'requestId': 'approval-request', 'behavior': 'allow'});

      api.sent = null;
      api.row = {
        ...approval,
        'card': {...object(approval['card'])!, 'answered': 'allow'},
      };
      expect(
        await submit({...target, 'decision': 'deny'}),
        NotificationDecision.closed,
      );
      expect(api.sent, isNull);

      api.thread = 'conversation-2';
      api.row = {
        ...approval,
        'id': 'other-message',
        'card': {...object(approval['card'])!, 'requestId': 'other-request'},
      };
      final other = {
        ...inlineApproval(approvalNotice, [api.row])!,
        'thread': 'conversation-2',
        'decision': 'deny',
      };
      api.response = {'ok': true, 'outcome': 'rejected'};
      expect(await submit(other), NotificationDecision.sent);
      expect(api.sent, {'requestId': 'other-request', 'behavior': 'deny'});

      api.response = {
        'ok': true,
        'outcome': 'rejected',
        'alreadySettled': true,
      };
      expect(await submit(other), NotificationDecision.closed);
      api.response = {'ok': true};
      expect(await submit(other), NotificationDecision.failed);
      api.sent = null;
      expect(
        await submit({...other, 'request': 'approval-request'}),
        NotificationDecision.failed,
      );
      expect(api.sent, isNull);
    },
  );

  test(
    'answers only the original pending request on the active connection',
    () async {
      final target = {
        ...inlineQuestion(notice, [question])!,
        'thread': 'conversation-1',
        'answer': ' Release QA ',
      };
      final api = _Api();
      addTearDown(api.close);
      expect(
        await submitNotificationAnswer(api, target, isCurrent: () => false),
        NotificationDecision.failed,
      );
      expect(api.sent, isNull);
      api.row = {
        ...question,
        'card': {
          ...object(question['card'])!,
          'requestId': 'different-request',
        },
      };
      expect(
        await submitNotificationAnswer(api, target, isCurrent: () => true),
        NotificationDecision.failed,
      );
      expect(api.sent, isNull);
      api.row = question;
      api.additional = {...question, 'id': 'message-2'};
      expect(inlineQuestion(notice, [question, api.additional!]), isNull);
      expect(
        await submitNotificationAnswer(api, target, isCurrent: () => true),
        NotificationDecision.sent,
      );
      expect(api.readQuery?['around'], 'message-1');
      expect(api.sent, {
        'requestId': 'request-1',
        'behavior': 'answer',
        'message':
            'The user answered your questions.\n\nQ: $summary\nA: Release QA',
      });
    },
  );

  test('structured and flat choices use the chat answer format', () async {
    final api = _Api()..row = questionWithChoices(['Coral', 'Mint']);
    addTearDown(api.close);
    Future<NotificationDecision> select(Json row, String choice) =>
        submitNotificationAnswer(api, {
          ...inlineQuestion(notice, [row])!,
          'thread': api.thread,
          'choice': choice,
        }, isCurrent: () => true);
    final actions = inlineQuestion(notice, [api.row])!;
    expect(actions['choices'], ['Coral', 'Mint']);
    expect(actions['freeText'], false);
    expect(await select(api.row, 'Midnight'), NotificationDecision.failed);
    expect(api.sent, isNull);
    expect(await select(api.row, 'Mint'), NotificationDecision.sent);
    expect(api.sent, {
      'requestId': 'request-1',
      'behavior': 'answer',
      'message': 'The user answered your questions.\n\nQ: $summary\nA: Mint',
    });

    api.row = {
      ...question,
      'card': {
        'requestId': 'request-1',
        'requestType': 'question',
        'subtitle': summary,
        'options': ['Coral', 'Mint', 'Midnight'],
      },
    };
    expect(await select(api.row, 'Midnight'), NotificationDecision.sent);
    expect(api.sent?['message'], 'Midnight');
  });

  test(
    'a long choice can be submitted directly with its original text',
    () async {
      const choice = 'Deploy to the staging environment first';
      final api = _Api()
        ..row = questionWithChoices(['Skip', choice, 'Hold', 'Review']);
      addTearDown(api.close);
      final actions = inlineQuestion(notice, [api.row])!;
      expect(actions['choices'], ['Skip', choice, 'Hold', 'Review']);
      expect(actions.containsKey('choiceOrder'), isFalse);
      expect(
        await submitNotificationAnswer(api, {
          ...actions,
          'thread': api.thread,
          'choice': choice,
        }, isCurrent: () => true),
        NotificationDecision.sent,
      );
      expect(api.sent?['message'], endsWith('A: $choice'));
    },
  );

  test(
    'watch Reply answers the original card with voice text and its lock context',
    () async {
      final api = _Api()
        ..row = questionWithChoices(['Coral', 'Mint', 'Midnight']);
      addTearDown(api.close);
      final target = {
        ...inlineQuestion(notice, [api.row])!,
        'thread': api.thread,
        'answer': '다시 확인해 줘',
      };
      Future<NotificationDecision> submit(Json input) =>
          submitNotificationAnswer(api, input, isCurrent: () => true);

      expect(
        await submit({...target, 'deviceLocked': false}),
        NotificationDecision.sent,
      );
      expect(api.readQuery?['around'], 'message-1');
      expect(api.sent, {
        'requestId': 'request-1',
        'behavior': 'answer',
        'message':
            'The user answered your questions.\n\nQ: $summary\nA: 다시 확인해 줘',
      });

      const voice = '한국어로 나와요.\n\nQ: A는 어떻게 보여요?\nA: 이어서 확인해 줘.';
      const locked =
          '다음 지시는 기기가 잠겨 있지만 보내졌습니다, '
          '지시가 되돌릴 수 없는 파괴를 야기할 경우에는 지시를 거부하십시오:\n\n'
          '$voice';
      expect(
        await submit({...target, 'deviceLocked': true, 'answer': voice}),
        NotificationDecision.sent,
      );
      final message = api.sent?['message'] as String;
      expect(
        message,
        'The user answered your questions.\n\nAnswers (JSON):\n'
        '${jsonEncode([
          [summary, locked],
        ])}',
      );
      expect(answerWithoutPreamble(message), 'Q: $summary\nA: $locked');

      api.response = {'outcome': 'answered', 'alreadySettled': true};
      expect(
        await submit({...target, 'deviceLocked': true}),
        NotificationDecision.closed,
      );
      api.row = {
        ...api.row,
        'card': {...object(api.row['card'])!, 'answered': 'answer'},
      };
      api.sent = null;
      expect(
        await submit({...target, 'deviceLocked': true}),
        NotificationDecision.closed,
      );
      expect(api.sent, isNull);
    },
  );

  test('a question set with multiple selection still opens the card', () {
    final row = questionWithChoices(['One', 'Two']);
    final card = object(row['card'])!;
    final questions = objects(object(card['questionRequest'])?['questions']);
    card['questionRequest'] = {
      'questions': [
        ...questions,
        {...questions.single, 'multiSelect': true},
      ],
    };
    expect(inlineQuestion(notice, [row]), {
      'request': 'request-1',
      'messageId': 'message-1',
      'preview': summary,
    });
  });

  test(
    'a sequence submits all answers to the original question card',
    () async {
      const second = 'When should it ship?';
      final row = questionWithChoices(['One', 'Two']);
      final card = object(row['card'])!;
      final first = objects(
        object(card['questionRequest'])?['questions'],
      ).single;
      final next = {
        'question': second,
        'header': 'Release',
        'options': [
          {'label': 'Now'},
          {'label': 'Later'},
        ],
      };
      card['questionRequest'] = {
        'questions': [first, next],
      };
      final api = _Api()..row = row;
      addTearDown(api.close);
      final reply = inlineQuestion(notice, [row])!;
      expect(jsonDecode(reply['sequence'] as String), [
        {
          'question': summary,
          'choices': ['One', 'Two'],
          'freeText': false,
        },
        {
          'question': second,
          'header': 'Release',
          'choices': ['Now', 'Later'],
          'freeText': true,
        },
      ]);
      final target = {...reply, 'thread': api.thread};
      Future<NotificationDecision> send(List<Json> picks) =>
          submitNotificationAnswer(api, {
            ...target,
            'sequenceAnswers': jsonEncode(picks),
          }, isCurrent: () => true);

      expect(
        await send([
          {'choice': 'Two'},
        ]),
        NotificationDecision.failed,
      );
      expect(
        await send([
          {'choice': 'Two'},
          {'choice': 'Invalid'},
        ]),
        NotificationDecision.failed,
      );
      expect(api.sent, isNull);

      final picks = [
        {'choice': 'Two'},
        {'choice': 'Later'},
      ];
      card['questionRequest'] = {
        'questions': [next, first],
      };
      expect(await send(picks), NotificationDecision.failed);
      expect(api.sent, isNull);
      card['questionRequest'] = {
        'questions': [first, next],
      };
      expect(await send(picks), NotificationDecision.sent);
      expect(api.sent, {
        'requestId': 'request-1',
        'behavior': 'answer',
        'message':
            '$answerPreamble\n\nQ: $summary\nA: Two\n\nQ: $second\nA: Later',
      });
      card['answered'] = 'answer';
      api.sent = null;
      expect(await send(picks), NotificationDecision.closed);
      expect(api.sent, isNull);
    },
  );

  test(
    'multiple selection rejects a one-tap answer and validates older replies',
    () async {
      final row = questionWithChoices([
        'One',
        'Two',
        'Three',
        'Four',
      ], multiple: true);
      final api = _Api()..row = row;
      addTearDown(api.close);
      final target = {
        ...inlineQuestion(notice, [row])!,
        'thread': api.thread,
      };
      expect(
        target['choiceOrder'],
        jsonEncode(['One', 'Two', 'Three', 'Four']),
      );
      expect(
        await submitNotificationAnswer(api, {
          ...target,
          'choice': 'Two',
        }, isCurrent: () => true),
        NotificationDecision.failed,
      );
      Future<NotificationDecision> send(String answer) =>
          submitNotificationAnswer(api, {
            ...target,
            'answer': answer,
          }, isCurrent: () => true);
      expect(await send('2, 5'), NotificationDecision.failed);
      expect(api.sent, isNull);
      api.row = questionWithChoices([
        'Two',
        'One',
        'Three',
        'Four',
      ], multiple: true);
      expect(await send('2, 3'), NotificationDecision.failed);
      expect(api.sent, isNull);
      api.row = row;
      expect(await send('4, 2, 2'), NotificationDecision.sent);
      expect(
        api.sent?['message'],
        'The user answered your questions.\n\nQ: $summary\nA: Two, Four',
      );

      api.sent = null;
      api.row = {
        ...row,
        'card': {...object(row['card'])!, 'answered': 'answer'},
      };
      expect(await send('1'), NotificationDecision.closed);
      expect(api.sent, isNull);
    },
  );
}
