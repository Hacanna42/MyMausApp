import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/chat/cards.dart' show openTranscriptThread;
import 'package:mymausbot/pair.dart';
import 'package:mymausbot/chat/widget_card.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/workspace.dart';

import 'cards_test.dart' show makeStore, pumpCard;

/// OpenMausBot's widget samples, normalized by the computer's own parser.
final Map<String, dynamic> samples = jsonDecode(
  File('test/fixtures/widget_samples.json').readAsStringSync(),
);

Json widgetMessage(String name, {Json? settled}) => {
  'id': 'w-$name',
  'role': 'bot',
  'kind': 'widget',
  'text': 'fallback',
  'widget': {...samples[name] as Json, 'settled': ?settled},
};

Json actionMessage(Json payload) => {
  'id': 'widget-actions',
  'kind': 'widget',
  'role': 'bot',
  'widget': {
    'root': {
      'type': 'Card',
      'children': [
        {
          'type': 'Button',
          'id': 'n1',
          'label': '대화 열기',
          'onClickAction': {'type': 'open_thread', 'payload': payload},
        },
      ],
      'confirm': {
        'label': '휴대폰 연결',
        'action': {'type': 'open_phone_pairing'},
      },
    },
    'settled': {'ref': 'n2', 'label': '답변 완료'},
  },
};

void main() {
  testWidgets('every OpenMausBot sample renders without layout errors', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    // WIDGET_DEBUG=<sample> lets Flutter print a layout error in full.
    final debug = Platform.environment['WIDGET_DEBUG'];
    for (final name in debug == null ? samples.keys : [debug]) {
      await pumpCard(tester, widgetMessage(name));
      await tester.pump();
      if (debug == null) {
        expect(tester.takeException(), isNull, reason: name);
      }
      expect(find.byType(WidgetCard), findsOneWidget, reason: name);
      expect(find.text('plain row'), findsNothing, reason: name);
    }
  });

  testWidgets('a table, a chart and a picked list row show', (tester) async {
    await pumpCard(tester, widgetMessage('spendTable'));
    expect(find.byType(Table), findsOneWidget);
    await pumpCard(tester, widgetMessage('tokenChart'));
    expect(find.byType(WidgetChart), findsOneWidget);
    await pumpCard(tester, widgetMessage('dinnerChoice'));
    expect(find.byIcon(Icons.radio_button_unchecked), findsWidgets);
    await tester.tap(find.text('Margherita pizza'));
    await tester.pump();
    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);
  });

  testWidgets('a settled widget shows its answer and no live buttons', (
    tester,
  ) async {
    await pumpCard(
      tester,
      widgetMessage(
        'routineForm',
        settled: {'ref': 'confirm', 'label': 'Save routine', 'tone': 'confirm'},
      ),
    );
    expect(find.text('Save routine'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
  });

  test('presses are numbered like the computer', () {
    final root = (samples['pullRequests'] as Json)['root'] as Json;
    final presses = widgetPresses(root);
    expect(presses, isNotEmpty);
    expect(
      presses.every((p) => RegExp(r'^(n\d+|confirm|cancel)$').hasMatch(p.ref)),
      isTrue,
    );
  });

  testWidgets('client actions resolve accessible bot and group threads', (
    tester,
  ) async {
    final store = makeStore(connected: false)
      ..bots = {
        'b2': {'id': 'b2', 'threadId': 't2', 'name': '다른 봇'},
      }
      ..rooms = {
        'g2': {
          'id': 'g2',
          'mainThreadId': 'gt2',
          'name': '그룹',
          'tasks': [
            {'threadId': 'gt3', 'title': '그룹의 다른 대화'},
          ],
        },
      };
    Conversation? opened;
    openTranscriptThread = (_, _, _, target) => opened = target;
    addTearDown(() => openTranscriptThread = null);

    await pumpCard(
      tester,
      actionMessage({'botId': 'b2', 'threadId': 't2'}),
      store: store,
    );
    await tester.tap(find.text('대화 열기'));
    expect(
      (opened?.id, opened?.thread, opened?.title, opened?.room),
      ('b2', 't2', '다른 봇', false),
    );

    await pumpCard(
      tester,
      actionMessage({'groupId': 'g2', 'threadId': 'gt3'}),
      store: store,
    );
    await tester.tap(find.text('대화 열기'));
    expect(
      (opened?.id, opened?.thread, opened?.title, opened?.room),
      ('g2', 'gt3', '그룹의 다른 대화', true),
    );
    await tester.tap(find.text('휴대폰 연결'));
    await tester.pumpAndSettle();
    expect(find.byType(PairPage), findsOneWidget);
  });

  testWidgets('client action rejects a mismatched thread owner', (
    tester,
  ) async {
    final store = makeStore()
      ..bots = {
        'b2': {'id': 'b2', 'threadId': 't2'},
      }
      ..rooms = {
        'g2': {'id': 'g2', 'threadId': 'gt2'},
      };
    Conversation? opened;
    openTranscriptThread = (_, _, _, target) => opened = target;
    addTearDown(() => openTranscriptThread = null);
    await pumpCard(
      tester,
      actionMessage({'botId': 'b2', 'threadId': 'gt2'}),
      store: store,
    );
    await tester.tap(find.text('대화 열기'));
    await tester.pump();
    expect(opened, isNull);
    expect(find.text('이 컴퓨터에서 해당 대화를 열 수 없어요.'), findsOneWidget);
  });
}
