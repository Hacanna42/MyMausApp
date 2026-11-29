import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/voice/live_call.dart';
import 'package:mymausbot/voice/live_settings.dart';
import 'package:mymausbot/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'profile_test.dart' show FakeApi;

class _LiveSettingsWorkspace extends Workspace {
  _LiveSettingsWorkspace(this.api);

  @override
  final MausApi api;
}

void main() {
  testWidgets(
    'call settings save phone output and patch only the changed server field',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = <String, dynamic>{
        'configured': true,
        'voice': 'marin',
        'idleMinutes': 5,
        'readTypedReplies': true,
      };
      final api = FakeApi({
        'GET /api/config': (_) => {
          'live': {...settings},
        },
        'PATCH /api/live/settings': (request) {
          settings.addAll(request.body!);
          return {
            'live': {...settings},
          };
        },
      });
      final store = _LiveSettingsWorkspace(api);
      addTearDown(store.dispose);
      CallOutput? applied;
      await tester.pumpWidget(
        MaterialApp(
          home: LiveSettingsPage(
            store: store,
            onOutputChanged: (output) async {
              applied = output;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('스피커'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('수화기').last);
      await tester.pumpAndSettle();
      expect(await CallOutput.load(), CallOutput.earpiece);
      expect(applied, CallOutput.earpiece);
      expect(api.sent, hasLength(1));

      await tester.tap(find.text('입력한 메시지의 답도 읽기'));
      await tester.pumpAndSettle();
      expect(api.sent.last.body, {'readTypedReplies': false});
      expect(settings['voice'], 'marin');
      expect(find.text('5분'), findsOneWidget);
    },
  );

  group('live call', () {
    test('captions keep the bot words and the heard words apart', () {
      var view = (caption: '', heard: '');
      view = applyCaption(view, {
        'type': 'session.output_transcript.delta',
        'delta': '안녕하세요',
      });
      view = applyCaption(view, {
        'type': 'session.input_transcript.delta',
        'delta': '날씨',
      });
      expect(view.caption, '안녕하세요');
      expect(view.heard, '날씨');
      view = applyCaption(view, {
        'type': 'session.output_transcript.delta',
        'delta': '!',
      });
      expect(view.caption, '안녕하세요!');
      expect(view.heard, '');
      expect(applyCaption(view, {'type': 'other'}), view);
    });

    test('end reasons read as Korean notices', () {
      expect(endNotice('idle').text, CallCopy.endedIdle);
      expect(endNotice('hung-up'), (text: CallCopy.ended, dropped: false));
      expect(endNotice('connection-lost').dropped, isTrue);
      expect(endNotice('something-new').text, CallCopy.ended);
    });

    test('goes live once the server attaches and the channel opens, '
        'and ends on the live.call frame', () async {
      final store = Workspace();
      final call = LiveCall(store, botId: 'b', threadId: 't');
      call.startedForTest('c1');
      call.onFrame({
        'kind': 'live.call',
        'call': {
          'callId': 'other',
          'botId': 'b',
          'threadId': 't',
          'status': 'live',
        },
      });
      call.markChannelOpen();
      expect(call.phase, CallPhase.starting);
      call.onFrame({
        'kind': 'live.call',
        'call': {
          'callId': 'c1',
          'botId': 'b',
          'threadId': 't',
          'status': 'live',
        },
      });
      expect(call.phase, CallPhase.live);
      expect(call.liveSince, isNotNull);
      call.onFrame({
        'kind': 'live.call',
        'call': {
          'callId': 'c1',
          'botId': 'b',
          'threadId': 't',
          'status': 'ended',
          'endReason': 'idle',
        },
      });
      await pumpEventQueue();
      expect(call.phase, CallPhase.ended);
      expect(call.notice, CallCopy.endedIdle);
      call.dispose();
    });
  });
}
