import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/voice/dictation.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('a chosen language the phone lacks is retried with any', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await DictationLanguage.save('ko-KR');
    const speech = MethodChannel('plugin.csdcorp.com/speech_to_text');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(speech, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(speech, null));

    Future<void> platformEvent(String method, Object arguments) async {
      final message = const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, arguments),
      );
      await messenger.handlePlatformMessage(speech.name, message, (_) {});
      await tester.pump();
    }

    final controller = TextEditingController(text: '초안');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DictationButton(controller: controller)),
      ),
    );
    await tester.tap(find.byType(IconButton));
    await tester.pump();
    await tester.pump();
    final first = calls.lastWhere((call) => call.method == 'listen');
    expect((first.arguments as Map)['localeId'], 'ko-KR');
    await platformEvent('notifyStatus', 'listening');

    // The phone reports the end of the session before the error itself.
    await platformEvent('notifyStatus', 'notListening');
    await platformEvent('notifyStatus', 'doneNoResult');
    await platformEvent(
      'notifyError',
      jsonEncode({'errorMsg': 'error_language_unavailable', 'permanent': true}),
    );
    expect(calls.last.method, 'cancel');
    await tester.pump(DictationLanguage.retryAfter);
    final retry = calls.last;
    expect(retry.method, 'listen');
    expect((retry.arguments as Map)['localeId'], '');
    await platformEvent('notifyStatus', 'listening');
    expect(find.byIcon(Icons.mic), findsOneWidget);
    await platformEvent(
      'textRecognition',
      jsonEncode({
        'alternates': [
          {'recognizedWords': '말로 추가', 'confidence': 1.0},
        ],
        'resultType': 2,
      }),
    );
    expect(controller.text, '초안 말로 추가');
    expect(find.byIcon(Icons.mic_none_outlined), findsOneWidget);
    // The plugin's own pause and stop timers run out.
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 2));
  });
}
