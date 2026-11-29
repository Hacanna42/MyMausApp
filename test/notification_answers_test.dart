import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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

class _Api extends MausApi {
  _Api() : super(Uri.parse('https://example.test'));
  Json row = question;
  Json? additional;
  Json? sent;

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (method == 'GET') {
      expect(path, '/api/threads/conversation-1/messages');
      return {
        'messages': [row, ?additional],
      };
    }
    expect(path, '/api/threads/conversation-1/respond');
    sent = body;
    return {'outcome': 'answered'};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const notice = {'kind': 'question', 'at': 1100, 'body': summary};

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
      expect(messages.map((row) => row['channel']), [
        'request',
        'chat',
        'routine',
        'chat',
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
    },
  );

  test(
    'offers inline replies only on fresh matching questions with free text',
    () {
      expect(inlineQuestion(notice, question), {
        'request': 'request-1',
        'messageId': 'message-1',
        'preview': summary,
      });
      expect(
        inlineQuestion({...notice, 'body': 'Different question'}, question),
        isNull,
      );
      expect(inlineQuestion({...notice, 'at': 4100}, question), isNull);
      expect(
        inlineQuestion(notice, {
          ...question,
          'card': {...object(question['card'])!, 'fixedOptions': true},
        }),
        isNull,
      );
    },
  );

  test(
    'answers only the original pending request on the active connection',
    () async {
      final target = {
        ...inlineQuestion(notice, question)!,
        'thread': 'conversation-1',
        'answer': ' Release QA ',
      };
      final api = _Api();
      addTearDown(api.close);
      expect(
        await submitNotificationAnswer(api, target, isCurrent: () => false),
        false,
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
        false,
      );
      expect(api.sent, isNull);
      api.row = question;
      api.additional = {...question, 'id': 'message-2'};
      expect(
        await submitNotificationAnswer(api, target, isCurrent: () => true),
        false,
      );
      expect(api.sent, isNull);
      api.additional = null;
      expect(
        await submitNotificationAnswer(api, target, isCurrent: () => true),
        true,
      );
      expect(api.sent, {
        'requestId': 'request-1',
        'behavior': 'answer',
        'message':
            'The user answered your questions.\n\nQ: $summary\nA: Release QA',
      });
    },
  );
}
