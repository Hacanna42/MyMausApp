import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/voice/walkie_voice.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'profile_test.dart' show FakeApi;

void main() {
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

  testWidgets('without a computer voice there is nothing to pick', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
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
    expect(find.text('컴퓨터에 음성이 설정되면 고를 수 있어요.'), findsOneWidget);
    expect(api.sent.where((s) => s.path == '/api/tts/voices'), isEmpty);
  });
}
