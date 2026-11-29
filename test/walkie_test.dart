import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/home/home_page.dart';
import 'package:mymausbot/voice/walkie.dart';
import 'package:mymausbot/voice/walkie_voice.dart';
import 'package:mymausbot/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _VoiceWorkspace extends Workspace {
  final sent = <({Conversation chat, String text, String id})>[];
  bool fail = false;
  String? queueId;

  @override
  Future<void> open(Conversation chat) async {
    active = chat;
    changed();
  }

  @override
  Future<({bool queued, String? queueId, bool steered})> send(
    Conversation chat,
    String text,
    String sendId, {
    String? replyToId,
  }) async {
    sent.add((chat: chat, text: text, id: sendId));
    if (fail) throw StateError('Connection lost');
    return (queued: queueId != null, queueId: queueId, steered: false);
  }
}

void main() {
  testWidgets('Walkie voice setting persists independently of chat', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const MaterialApp(home: WalkieVoicePage(api: null)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('휴대폰 목소리로 읽어요'), findsOneWidget);
    final switchTile = find.widgetWithText(SwitchListTile, '봇마다 다른 목소리');
    expect(tester.widget<SwitchListTile>(switchTile).value, isTrue);
    await tester.tap(switchTile);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(switchTile).value, isFalse);
    expect(await WalkieVoice.usesBotVoice(), isFalse);
    expect(find.text('샘플 들어 보기'), findsOneWidget);
  });

  group('walkie', () {
    const chat = Conversation('b', 't', 'Echo', room: false);

    test('new replies skip seen, user and non-text messages', () {
      final messages = [
        {'id': 'm1', 'role': 'bot', 'text': '예전 답'},
        {'id': 'm2', 'role': 'user', 'text': '안녕'},
        {'id': 'm3', 'role': 'bot', 'kind': 'tool', 'text': '도구'},
        {'id': 'm4', 'role': 'bot', 'text': '새 답'},
        {'id': 'm5', 'role': 'bot', 'text': '  '},
      ];
      expect(newReplies(messages, {'m1', 'm2'}), ['새 답']);
    });

    test('reads the answer once it arrives and the turn is over', () async {
      final store = Workspace()..active = chat;
      final spoken = <String>[];
      final walkie = Walkie(
        store,
        chat,
        speak: (text) async => spoken.add(text),
      );
      store.messages = [
        {'id': 'm1', 'role': 'bot', 'text': '예전 답'},
      ];
      expect(walkie.lastReply, '예전 답');
      walkie.waitingForTest({'m1'});
      store.messages = [
        ...store.messages,
        {'id': 'm2', 'role': 'user', 'text': '오늘 날씨'},
      ];
      walkie.check();
      expect(spoken, isEmpty);
      expect(walkie.phase, WalkiePhase.waiting);
      store.messages = [
        ...store.messages,
        {'id': 'm3', 'role': 'bot', 'text': '맑아요'},
      ];
      walkie.check();
      await pumpEventQueue();
      expect(spoken, ['맑아요']);
      expect(walkie.reply, '맑아요');
      expect(walkie.phase, WalkiePhase.idle);
      walkie.check();
      expect(spoken, hasLength(1));
      walkie.dispose();
    });

    test('nothing heard sends nothing', () {
      final walkie = Walkie(Workspace(), chat, speak: (_) async {});
      walkie.reviewTranscript('  ');
      expect(walkie.phase, WalkiePhase.idle);
      expect(walkie.note, WalkieCopy.nothingHeard);
      walkie.dispose();
    });

    test(
      'a failed send keeps the transcript and retries the same ID',
      () async {
        final store = _VoiceWorkspace()
          ..active = chat
          ..fail = true;
        final walkie = Walkie(store, chat, speak: (_) async {});
        addTearDown(walkie.dispose);
        walkie.reviewTranscript('  안녕하세요  ');
        expect(store.sent, isEmpty);
        await walkie.confirmDraft();
        expect(walkie.phase, WalkiePhase.draft);
        expect(walkie.heard, '안녕하세요');
        expect(walkie.note, WalkieCopy.sendFailed);

        store.fail = false;
        await walkie.confirmDraft();
        expect(store.sent, [store.sent.first, store.sent.first]);
        expect(walkie.phase, WalkiePhase.waiting);
      },
    );

    test(
      'an earlier answer does not count while a message is queued',
      () async {
        final store = _VoiceWorkspace()
          ..active = chat
          ..queueId = 'held';
        final spoken = <String>[];
        final walkie = Walkie(
          store,
          chat,
          speak: (text) async => spoken.add(text),
        );
        addTearDown(walkie.dispose);
        walkie.reviewTranscript('새 질문');
        await walkie.confirmDraft();

        store.messages = [
          {'id': 'old', 'role': 'bot', 'text': '이전 작업 답장'},
        ];
        walkie.check();
        expect(spoken, isEmpty);
        expect(walkie.phase, WalkiePhase.waiting);

        store.messages = [
          ...store.messages,
          {'id': 'sent', 'role': 'user', 'queueId': 'held', 'text': '새 질문'},
          {'id': 'answer', 'role': 'bot', 'text': '새 답장'},
        ];
        walkie.check();
        await pumpEventQueue();
        expect(spoken, ['새 답장']);
        expect(walkie.phase, WalkiePhase.idle);
      },
    );
  });

  testWidgets('home Walkie picks a bot and confirms or discards speech', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const speech = MethodChannel('plugin.csdcorp.com/speech_to_text');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(speech, (call) async {
      calls.add(call.method);
      return true;
    });

    final store = _VoiceWorkspace()
      ..connected = true
      ..bots = {
        'b': {'id': 'b', 'name': 'QA Echo', 'threadId': 'test-thread'},
        'private': {
          'id': 'private',
          'name': '숨긴 봇',
          'threadId': 'private',
          'hidden': true,
        },
      };
    addTearDown(store.dispose);
    await tester.pumpWidget(MaterialApp(home: HomePage(store: store)));
    await tester.tap(find.byTooltip(WalkieCopy.button));
    await tester.pumpAndSettle();
    expect(find.text('말할 봇 선택'), findsOneWidget);
    expect(find.text('숨긴 봇'), findsNothing);
    await tester.tap(find.widgetWithText(ListTile, 'QA Echo'));
    await tester.pumpAndSettle();
    expect(store.active?.thread, 'test-thread');

    Future<void> platformEvent(String method, Object arguments) async {
      final message = const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, arguments),
      );
      await messenger.handlePlatformMessage(speech.name, message, (_) {});
      await tester.pump();
    }

    Future<void> recognize(String words, {required bool isFinal}) =>
        platformEvent(
          'textRecognition',
          jsonEncode({
            'alternates': [
              {'recognizedWords': words, 'confidence': 1.0},
            ],
            'resultType': isFinal ? 2 : 0,
          }),
        );

    Future<TestGesture> holdToSpeak() async {
      final button = find.byIcon(Icons.mic_none);
      final hold = await tester.startGesture(tester.getCenter(button));
      await tester.pump();
      expect(calls.last, 'listen');
      await platformEvent('notifyStatus', 'listening');
      return hold;
    }

    final firstHold = await holdToSpeak();
    await recognize('버릴 말', isFinal: true);
    await firstHold.up();
    await tester.pump();
    expect(find.text(WalkieCopy.review), findsOneWidget);
    await tester.tap(find.text('버리기'));
    await tester.pumpAndSettle();
    expect(find.text('버릴 말'), findsNothing);
    expect(store.sent, isEmpty);

    final secondHold = await holdToSpeak();
    await recognize('보낼', isFinal: false);
    await secondHold.up();
    await tester.pump();
    await platformEvent('notifyStatus', 'notListening');
    expect(find.text(WalkieCopy.review), findsNothing);
    await recognize('보낼 말', isFinal: true);
    await tester.pumpAndSettle();
    expect(find.text('보낼 말'), findsOneWidget);
    expect(store.sent, isEmpty);
    await tester.tap(find.text('보내기'));
    await tester.pumpAndSettle();
    expect(store.sent.single.text, '보낼 말');
    expect(store.sent.single.chat.thread, 'test-thread');

    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(store.active, isNull);
  });

  testWidgets('a language the phone lacks is retried with any language', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const speech = MethodChannel('plugin.csdcorp.com/speech_to_text');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(speech, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(speech, null));

    final store = _VoiceWorkspace()
      ..connected = true
      ..bots = {
        'b': {'id': 'b', 'name': 'QA Echo', 'threadId': 'test-thread'},
      };
    addTearDown(store.dispose);
    await tester.pumpWidget(MaterialApp(home: HomePage(store: store)));
    await tester.tap(find.byTooltip(WalkieCopy.button));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'QA Echo'));
    await tester.pumpAndSettle();

    Future<void> platformEvent(String method, Object arguments) async {
      final message = const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, arguments),
      );
      await messenger.handlePlatformMessage(speech.name, message, (_) {});
      await tester.pump();
    }

    final hold = await tester.startGesture(
      tester.getCenter(find.byIcon(Icons.mic_none)),
    );
    await tester.pump();
    // Automatic leaves the language to the plugin, which names the phone's.
    final first = calls.lastWhere((call) => call.method == 'listen');
    expect((first.arguments as Map).containsKey('localeId'), isFalse);
    await platformEvent('notifyStatus', 'listening');

    // The phone reports the end of the session before the error itself.
    await platformEvent('notifyStatus', 'notListening');
    await platformEvent('notifyStatus', 'doneNoResult');
    await platformEvent(
      'notifyError',
      jsonEncode({
        'errorMsg': 'error_language_not_supported',
        'permanent': true,
      }),
    );
    expect(calls.last.method, 'cancel');
    await tester.pump(const Duration(milliseconds: 300));
    final retry = calls.last;
    expect(retry.method, 'listen');
    expect((retry.arguments as Map)['localeId'], '');
    await platformEvent('notifyStatus', 'listening');
    await platformEvent(
      'textRecognition',
      jsonEncode({
        'alternates': [
          {'recognizedWords': '안녕하세요', 'confidence': 1.0},
        ],
        'resultType': 2,
      }),
    );
    await hold.up();
    await tester.pump();
    expect(find.text(WalkieCopy.review), findsOneWidget);
    expect(find.text('안녕하세요'), findsOneWidget);
  });
}
