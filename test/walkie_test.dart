import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/home/home_page.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/voice/walkie.dart';
import 'package:mymausbot/voice/walkie_turns.dart';
import 'package:mymausbot/voice/walkie_voice.dart';
import 'package:mymausbot/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _VoiceWorkspace extends Workspace {
  final sent = <({Conversation chat, String text, String id})>[];
  final responded = <({String id, String behavior, String? answer})>[];
  bool fail = false;
  bool working = false;
  String? queueId;

  @override
  bool busy(Conversation chat) => working;

  @override
  Future<void> respond(
    Conversation chat,
    String id,
    String behavior, {
    String? answer,
    Json? more,
  }) async {
    responded.add((id: id, behavior: behavior, answer: answer));
  }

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

    test('only a turn\'s answer is read, never what came between steps', () {
      final messages = [
        {'id': 'n1', 'role': 'bot', 'text': 'Tap "마이".', 'turnId': 't1'},
        {'id': 'n2', 'role': 'bot', 'text': 'Open settings.', 'turnId': 't1'},
        {
          'id': 'a1',
          'role': 'bot',
          'text': '바꿨어요.',
          'turnId': 't1',
          'turnTerminal': true,
        },
        // An older computer marks no answer: the turn's last text is it.
        {'id': 'o1', 'role': 'bot', 'text': '먼저 열게요.', 'turnId': 't2'},
        {'id': 'o2', 'role': 'bot', 'text': '다 했어요.', 'turnId': 't2'},
        {'id': 'plain', 'role': 'bot', 'text': '예전 답'},
      ];
      expect(newReplies(messages, {}), ['바꿨어요.', '다 했어요.', '예전 답']);
      expect(answersTurn(messages, {}), isTrue);
      expect(answersTurn(messages, {'a1'}), isFalse);
    });

    test('a spoken yes or no counts only when it is plainly one', () {
      for (final yes in ['네', '응 허용해 줘', '네네', '좋아요', 'Yes please', 'OK']) {
        expect(spokenDecision(yes), isTrue, reason: yes);
      }
      for (final no in ['아니요', '안 돼', '아니 하지 마', 'no', 'Nope.', '취소해 줘']) {
        expect(spokenDecision(no), isFalse, reason: no);
      }
      for (final unclear in [
        '',
        '네 근데 잠깐만',
        '글쎄요',
        '아니 괜찮아',
        'sure, but check first',
        '어',
      ]) {
        expect(spokenDecision(unclear), isNull, reason: unclear);
      }
    });

    test('a spoken choice names an option or its place', () {
      const options = ['민트', '하늘', '레몬'];
      expect(spokenOption('하늘색으로 해 줘', options), '하늘');
      expect(spokenOption('두 번째', options), '하늘');
      expect(spokenOption('3번이요', options), '레몬');
      expect(spokenOption('the first one', options), '민트');
      expect(spokenOption('다섯 번째', options), isNull);
      expect(spokenOption('잘 모르겠어', options), isNull);
    });

    testWidgets('an approval is read out and answered by voice', (
      tester,
    ) async {
      final store = _VoiceWorkspace()
        ..active = chat
        ..working = true;
      final spoken = <String>[];
      final walkie = Walkie(
        store,
        chat,
        speak: (text) async => spoken.add(text),
        options: const WalkieOptions(),
        testMic: true,
      );
      addTearDown(walkie.dispose);
      walkie.reviewTranscript('빌드 폴더 지워 줘');
      await walkie.confirmDraft();
      expect(walkie.phase, WalkiePhase.waiting);

      store.messages = [
        {'id': 'u', 'role': 'user', 'sendId': store.sent.single.id},
        {'id': 'n1', 'role': 'bot', 'text': 'Let me look.', 'turnId': 't1'},
        {
          'id': 'c1',
          'role': 'bot',
          'kind': 'options',
          'card': {
            'title': '빌드 폴더를 지워도 될까요',
            'requestId': 'r1',
            'requestType': 'permission',
            'tool': 'Bash',
            'options': ['Allow', 'Deny'],
          },
        },
      ];
      store.changed();
      await tester.pump();
      expect(spoken, ['빌드 폴더를 지워도 될까요. ${WalkieAsk.allow}']);
      expect(walkie.phase, WalkiePhase.listening);
      expect(walkie.handsFree, isTrue);

      // Not plainly yes or no: asked again, nothing decided.
      await walkie.heardForTest('글쎄요');
      await tester.pump();
      expect(spoken.last, WalkieAsk.yesOrNo);
      expect(store.responded, isEmpty);
      expect(walkie.phase, WalkiePhase.listening);

      await walkie.heardForTest('응 해 줘');
      await tester.pump();
      expect(store.responded.single, (
        id: 'r1',
        behavior: 'allow',
        answer: null,
      ));
      expect(walkie.phase, WalkiePhase.waiting);

      store
        ..working = false
        ..messages = [
          ...store.messages,
          {
            'id': 'a1',
            'role': 'bot',
            'text': '지웠어요.',
            'turnId': 't1',
            'turnTerminal': true,
          },
        ];
      store.changed();
      await tester.pump();
      expect(spoken.last, '지웠어요.');
      expect(spoken.where((line) => line.contains('Let me')), isEmpty);
      // The conversation goes on until it is quiet.
      expect(walkie.phase, WalkiePhase.listening);
      await tester.pump(Walkie.patience);
      expect(walkie.phase, WalkiePhase.idle);
      expect(walkie.note, WalkieCopy.quiet);
    });

    testWidgets('a choice is answered by its place in the list', (
      tester,
    ) async {
      final store = _VoiceWorkspace()..active = chat;
      final spoken = <String>[];
      final walkie = Walkie(
        store,
        chat,
        speak: (text) async => spoken.add(text),
        options: const WalkieOptions(),
        testMic: true,
      );
      addTearDown(walkie.dispose);
      walkie.reviewTranscript('색 골라 줘');
      await walkie.confirmDraft();
      store.messages = [
        {'id': 'u', 'role': 'user', 'sendId': store.sent.single.id},
        {
          'id': 'a',
          'role': 'bot',
          'text': '세 가지가 있어요.',
          'turnId': 't1',
          'turnTerminal': true,
        },
        {
          'id': 'c1',
          'role': 'bot',
          'kind': 'options',
          'card': {
            'title': '어떤 색으로 할까요?',
            'requestId': 'q1',
            'requestType': 'question',
            'options': ['민트', '하늘', '레몬'],
          },
        },
      ];
      store.changed();
      await tester.pump();
      expect(spoken.single, '세 가지가 있어요.\n\n어떤 색으로 할까요? 민트, 하늘, 레몬 중에 골라 주세요.');
      await walkie.heardForTest('두 번째로 할게');
      await tester.pump();
      expect(store.responded.single, (
        id: 'q1',
        behavior: 'answer',
        answer: '하늘',
      ));
      // Waits on the bot's next answer; stop before the test ends.
      walkie.cancel();
    });

    testWidgets('a working bot\'s progress is said every so often', (
      tester,
    ) async {
      final store = _VoiceWorkspace()
        ..active = chat
        ..working = true;
      final spoken = <String>[];
      final walkie = Walkie(
        store,
        chat,
        speak: (text) async => spoken.add(text),
        options: const WalkieOptions(keepsListening: false),
      );
      addTearDown(walkie.dispose);
      walkie.reviewTranscript('화면 확인해 줘');
      await walkie.confirmDraft();
      store.messages = [
        {'id': 'u', 'role': 'user', 'sendId': store.sent.single.id},
        {'id': 'n1', 'role': 'bot', 'text': 'Taking a look.', 'turnId': 't1'},
        {
          'id': 's1',
          'kind': 'activity',
          'tool': {
            'name': 'mcp__computer__screenshot',
            'spoken': 'looking at the screen',
          },
        },
      ];
      store.changed();
      await tester.pump();
      expect(walkie.progress, '아직 작업 중이에요. 지금은 화면을 보고 있어요.');
      expect(spoken, isEmpty);
      await tester.pump(Walkie.progressEvery);
      expect(spoken, ['아직 작업 중이에요. 지금은 화면을 보고 있어요.']);
      expect(walkie.phase, WalkiePhase.waiting);

      store
        ..working = false
        ..messages = [
          ...store.messages,
          {
            'id': 'a1',
            'role': 'bot',
            'text': '다 봤어요.',
            'turnId': 't1',
            'turnTerminal': true,
          },
        ];
      store.changed();
      await tester.pump();
      expect(spoken.last, '다 봤어요.');
      expect(walkie.phase, WalkiePhase.idle);
      await tester.pump(Walkie.progressEvery * 2);
      expect(spoken, hasLength(2));
    });

    test('reads the answer once it arrives and the turn is over', () async {
      final store = Workspace()..active = chat;
      final spoken = <String>[];
      final walkie = Walkie(
        store,
        chat,
        speak: (text) async => spoken.add(text),
        options: const WalkieOptions(keepsListening: false),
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
      final walkie = Walkie(
        Workspace(),
        chat,
        speak: (_) async {},
        options: const WalkieOptions(),
      );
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
        final walkie = Walkie(
          store,
          chat,
          speak: (_) async {},
          options: const WalkieOptions(),
        );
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
          options: const WalkieOptions(keepsListening: false),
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
    SharedPreferences.setMockInitialValues({WalkieOptions.reviewKey: true});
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
      // Held, not tapped.
      await tester.pump(const Duration(milliseconds: 500));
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
    await recognize('오늘', isFinal: false);
    await recognize('보낼', isFinal: false);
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
    SharedPreferences.setMockInitialValues({WalkieOptions.reviewKey: true});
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
    await tester.pump(const Duration(milliseconds: 500));
    await hold.up();
    await tester.pump();
    expect(find.text(WalkieCopy.review), findsOneWidget);
    expect(find.text('안녕하세요'), findsOneWidget);
  });

  testWidgets('a tap listens until the person stops, then sends', (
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
    addTearDown(() => messenger.setMockMethodCallHandler(speech, null));
    const chat = Conversation('b', 'test-thread', 'QA Echo', room: false);
    final store = _VoiceWorkspace()
      ..connected = true
      ..active = chat;
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: WalkiePage(store: store, chat: chat, name: 'QA Echo'),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> platformEvent(String method, Object arguments) async {
      final message = const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, arguments),
      );
      await messenger.handlePlatformMessage(speech.name, message, (_) {});
      await tester.pump();
    }

    // Nothing said after a tap: listening stops on its own.
    await tester.tap(find.byIcon(Icons.mic_none));
    await tester.pump();
    expect(find.text(WalkieCopy.tapToSend), findsOneWidget);
    await tester.pump(Walkie.patience);
    expect(find.text(WalkieCopy.idle), findsOneWidget);
    expect(find.text(WalkieCopy.nothingHeard), findsOneWidget);
    expect(store.sent, isEmpty);

    await tester.tap(find.byIcon(Icons.mic_none));
    await tester.pump();
    await platformEvent('notifyStatus', 'listening');
    await platformEvent(
      'textRecognition',
      jsonEncode({
        'alternates': [
          {'recognizedWords': '오늘 날씨', 'confidence': 1.0},
        ],
        'resultType': 0,
      }),
    );
    await tester.pump(Walkie.endOfTurn ~/ 2);
    await platformEvent(
      'textRecognition',
      jsonEncode({
        'alternates': [
          {'recognizedWords': '오늘 날씨 어때', 'confidence': 1.0},
        ],
        'resultType': 0,
      }),
    );
    await tester.pump(Walkie.endOfTurn ~/ 2);
    expect(store.sent, isEmpty);
    await tester.pump(Walkie.endOfTurn);
    expect(calls.last, 'stop');
    await platformEvent(
      'textRecognition',
      jsonEncode({
        'alternates': [
          {'recognizedWords': '오늘 날씨 어때', 'confidence': 1.0},
        ],
        'resultType': 2,
      }),
    );
    await tester.pump();
    expect(store.sent.single.text, '오늘 날씨 어때');
    expect(find.text(WalkieCopy.review), findsNothing);
    expect(find.text(WalkieCopy.waiting), findsOneWidget);
    await tester.tap(find.text(WalkieCopy.end));
    await tester.pump();
    expect(find.text(WalkieCopy.idle), findsOneWidget);
  });
}
