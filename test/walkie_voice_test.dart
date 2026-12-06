import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/voice/read_aloud.dart';
import 'package:mymausbot/voice/walkie_voice.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'profile_test.dart' show FakeApi;

const _tts = MethodChannel('flutter_tts');

/// Answers the phone's speech engine with [voices], recording each call.
List<MethodCall> _fakeEngine(List<Map<String, String>> voices) {
  final calls = <MethodCall>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_tts, (call) async {
        calls.add(call);
        return call.method == 'getVoices' ? voices : 1;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_tts, null),
  );
  return calls;
}

const _engineVoices = [
  {
    'name': 'ko-kr-x-net',
    'locale': 'ko-KR',
    'network_required': '1',
    'features': '',
  },
  {
    'name': 'ko-kr-x-local',
    'locale': 'ko-KR',
    'network_required': '0',
    'features': '',
  },
  {
    'name': 'ko-kr-x-missing',
    'locale': 'ko-KR',
    'network_required': '0',
    'features': 'notInstalled',
  },
  {
    'name': 'en-us-x-local',
    'locale': 'en-US',
    'network_required': '0',
    'features': '',
  },
];

void main() {
  test('a phone voice keeps its name and locale in its id', () {
    const voice = PhoneVoice('ko-kr-x-ism-local', 'ko-KR');
    expect(voice.id, 'phone:ko-KR:ko-kr-x-ism-local');
    final back = PhoneVoice.parse(voice.id)!;
    expect((back.name, back.locale), ('ko-kr-x-ism-local', 'ko-KR'));
    expect(PhoneVoice.parse('alloy'), isNull);
    expect(PhoneVoice.parse('phone:ko-KR:'), isNull);
    expect(PhoneVoice.parse(null), isNull);
  });

  test('the phone lists its installed voices in the app language', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _fakeEngine(_engineVoices);
    final voices = await ReadAloud.phoneVoices();
    expect(voices.map((voice) => voice.name), ['ko-kr-x-local', 'ko-kr-x-net']);
    expect(voices.last.network, isTrue);
  });

  test('a phone voice reads on the phone, not the computer', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final calls = _fakeEngine(_engineVoices);
    final api = FakeApi({});
    await ReadAloud.speak(
      '안녕하세요',
      api: api,
      voiceId: const PhoneVoice('ko-kr-x-local', 'ko-KR').id,
    );
    expect(api.sent, isEmpty);
    expect(calls.where((call) => call.method == 'setVoice').single.arguments, {
      'name': 'ko-kr-x-local',
      'locale': 'ko-KR',
    });
    expect(calls.last.method, 'speak');

    // The next reply without a pick goes back to the engine's own voice.
    calls.clear();
    await ReadAloud.speak('안녕하세요');
    expect(calls.map((call) => call.method), contains('clearVoice'));
    expect(calls.map((call) => call.method), isNot(contains('setVoice')));
  });

  test('a voice picked on the phone reads that bot\'s replies', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await WalkieVoice.voiceFor('b', 'alloy'), 'alloy');
    expect(await WalkieVoice.voiceFor('b', null), isNull);

    await WalkieVoice.choose('b', 'nova');
    expect(await WalkieVoice.chosenFor('b'), 'nova');
    expect(await WalkieVoice.voiceFor('b', 'alloy'), 'nova');
    expect(await WalkieVoice.voiceFor('other', 'alloy'), 'alloy');

    // One default voice for everyone.
    await WalkieVoice.setUsesBotVoice(false);
    expect(await WalkieVoice.voiceFor('b', 'alloy'), isNull);
    await WalkieVoice.setUsesBotVoice(true);

    await WalkieVoice.choose('b', null);
    expect(await WalkieVoice.chosenFor('b'), isNull);
    expect(await WalkieVoice.voiceFor('b', 'alloy'), 'alloy');
  });

  testWidgets('a bot\'s voice is picked from the computer\'s voices', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    _fakeEngine(const []);
    final api = FakeApi({
      'GET /api/config': (_) => {
        'tts': {'configured': true, 'voice': 'alloy'},
      },
      'GET /api/tts/voices': (_) => {
        'voices': [
          {'id': 'alloy', 'label': 'Alloy'},
          {'id': 'nova', 'label': 'Nova', 'description': '밝은 목소리'},
        ],
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: WalkieVoicePage(
          api: api,
          voiceId: 'alloy',
          botId: 'b',
          botName: 'QA Echo',
        ),
      ),
    );
    await tester.pumpAndSettle();
    final tile = find.byKey(const Key('walkie-bot-voice'));
    expect(
      find.descendant(of: tile, matching: find.text('QA Echo의 목소리')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: tile, matching: find.text('Alloy · 컴퓨터 설정')),
      findsOneWidget,
    );

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('컴퓨터에서 고른 Alloy'), findsOneWidget);
    expect(find.text('밝은 목소리'), findsOneWidget);
    expect(find.byKey(const Key('voice-sample-nova')), findsOneWidget);

    await tester.tap(find.byKey(const Key('voice-nova')));
    await tester.pumpAndSettle();
    expect(await WalkieVoice.chosenFor('b'), 'nova');

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: tile, matching: find.text('Nova · 이 휴대폰에서 골랐어요')),
      findsOneWidget,
    );

    await tester.tap(tile);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('voice-')));
    await tester.pumpAndSettle();
    expect(await WalkieVoice.chosenFor('b'), isNull);
  });

  testWidgets('without a computer voice the phone\'s voices are picked', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    _fakeEngine(_engineVoices);
    final api = FakeApi({
      'GET /api/config': (_) => {
        'tts': {'configured': false},
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: WalkieVoicePage(api: api, botId: 'b', botName: 'QA Echo'),
      ),
    );
    await tester.pumpAndSettle();
    final tile = find.byKey(const Key('walkie-bot-voice'));
    expect(tester.widget<ListTile>(tile).enabled, isTrue);
    expect(
      find.descendant(of: tile, matching: find.text('휴대폰의 기본 목소리')),
      findsOneWidget,
    );
    expect(api.sent.where((s) => s.path == '/api/tts/voices'), isEmpty);

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('기본 목소리'), findsOneWidget);
    expect(find.text('컴퓨터 목소리'), findsNothing);
    expect(find.text('휴대폰 목소리 1'), findsOneWidget);
    expect(find.text('휴대폰 목소리 2'), findsOneWidget);
    expect(find.text('휴대폰 목소리 3'), findsNothing);
    expect(find.text('인터넷이 연결돼 있어야 읽어요'), findsOneWidget);

    const local = PhoneVoice('ko-kr-x-local', 'ko-KR');
    await tester.tap(find.byKey(Key('voice-${local.id}')));
    await tester.pumpAndSettle();
    expect(await WalkieVoice.chosenFor('b'), local.id);
    expect(await WalkieVoice.voiceFor('b', null), local.id);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: tile,
        matching: find.text('휴대폰 목소리 1 · 이 휴대폰에서 골랐어요'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('with no voice anywhere there is nothing to pick', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    _fakeEngine(const []);
    final api = FakeApi({
      'GET /api/config': (_) => {
        'tts': {'configured': false},
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: WalkieVoicePage(api: api, botId: 'b', botName: 'QA Echo'),
      ),
    );
    await tester.pumpAndSettle();
    final tile = tester.widget<ListTile>(
      find.byKey(const Key('walkie-bot-voice')),
    );
    expect(tile.enabled, isFalse);
    expect(find.text('선택할 수 있는 목소리가 없어요.'), findsOneWidget);
  });
}
