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

/// The computer's daily brief with three routine rows, shaped like
/// brief-cards.js builds it and numbered like its parser.
Json briefMessage() {
  var id = 0;
  String next() => 'n${++id}';
  Json routine(String name, String note, String thread, {String? page}) => {
    'type': 'Row',
    'id': next(),
    'gap': 3,
    'align': 'center',
    'children': [
      {
        'type': 'Col',
        'id': next(),
        'flex': 1,
        'children': [
          {'type': 'Text', 'id': next(), 'value': name, 'weight': 'medium'},
          {'type': 'Caption', 'id': next(), 'value': note},
        ],
      },
      if (page != null)
        {
          'type': 'Button',
          'id': next(),
          'label': '페이지 열기',
          'style': 'secondary',
          'onClickAction': {
            'type': 'open_url',
            'payload': {'url': page},
          },
        },
      {
        'type': 'Button',
        'id': next(),
        'label': '열기',
        'style': 'secondary',
        'onClickAction': {
          'type': 'open_thread',
          'payload': {'botId': 'b2', 'threadId': thread},
        },
      },
    ],
  };
  final root = {
    'type': 'Card',
    'id': next(),
    'title': '내 브리핑',
    'caption': '11월 29일 일요일',
    'i18n': {
      'title': {'key': 'brief.card.title'},
    },
    'children': [
      {'type': 'Title', 'id': next(), 'value': '루틴', 'size': 'sm'},
      routine('아침 하루 요약', '좋은 아침이에요, 옌니님!', 'r1'),
      routine(
        '쿠팡·배민 할인 확인',
        '옌니님, 오늘 쿠팡에서 새로 생긴 할인 네 가지를 찾았어요!',
        'r2',
        page: 'https://example.com/deals',
      ),
      routine('저녁 마무리', '오늘도 수고 많았어요, 옌니님 🌙 아직 남은 일은 하나예요.', 'r3'),
    ],
  };
  return {
    'id': 'brief',
    'role': 'bot',
    'kind': 'widget',
    'widget': {'v': 1, 'root': root},
  };
}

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

  testWidgets('a brief row opens its chat from anywhere on the row', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final store = makeStore()
      ..bots = {
        'b2': {
          'id': 'b2',
          'threadId': 'main',
          'name': '총괄 비서',
          'tasks': [
            {'threadId': 'r1', 'title': '아침 하루 요약'},
            {'threadId': 'r2', 'title': '쿠팡·배민 할인 확인'},
            {'threadId': 'r3', 'title': '저녁 마무리'},
          ],
        },
      };
    Conversation? opened;
    openTranscriptThread = (_, _, _, target) => opened = target;
    addTearDown(() => openTranscriptThread = null);

    await pumpCard(tester, briefMessage(), store: store);
    expect(tester.takeException(), isNull);
    expect(find.text('브리핑'), findsOneWidget);
    expect(find.text('열기'), findsNothing);
    expect(find.byIcon(Icons.chevron_right), findsNWidgets(3));
    expect(find.widgetWithText(TextButton, '페이지 열기'), findsOneWidget);

    await tester.tap(find.text('좋은 아침이에요, 옌니님!'));
    expect(opened?.thread, 'r1');
    await tester.tap(find.byIcon(Icons.chevron_right).last);
    expect(opened?.thread, 'r3');

    final handle = tester.ensureSemantics();
    expect(find.bySemanticsLabel(RegExp(r'^쿠팡·배민 할인 확인, 옌니님')), findsOneWidget);
    handle.dispose();
  });

  testWidgets('buttons take the look the computer names', (tester) async {
    Json button(String id, String style) => {
      'type': 'Button',
      'id': id,
      'label': style,
      'style': style,
      'onClickAction': {'type': 'pick'},
    };
    await pumpCard(tester, {
      'id': 'looks',
      'role': 'bot',
      'kind': 'widget',
      'widget': {
        'root': {
          'type': 'Card',
          'children': [
            button('n1', 'primary'),
            button('n2', 'secondary'),
            button('n3', 'quiet'),
            button('n4', 'danger'),
          ],
        },
      },
    });
    expect(find.widgetWithText(TextButton, 'quiet'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'secondary'), findsNothing);
    final secondary = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'secondary'),
    );
    expect(secondary.style?.backgroundColor, isNotNull);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'primary'))
          .style,
      isNull,
    );
    expect(find.widgetWithText(FilledButton, 'danger'), findsOneWidget);
  });
}
