import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/features/bot_data.dart';
import 'package:mymausbot/features/bot_profile.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/workspace.dart';

const _dataPath = '/api/bots/qa/data';

class _DataApi extends MausApi {
  _DataApi() : super(Uri.parse('https://qa.example'));
  final requests = <Json>[];
  Object? unavailable;

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (path == _dataPath) {
      if (unavailable case final error?) throw error;
      return {
        'tables': [
          {'name': '주문', 'rowCount': 27},
        ],
        'sheet': {
          'cards': [
            {
              'id': 'c_1',
              'kind': 'table',
              'title': '진행 결과',
              'status': 'running',
            },
            {
              'id': 'c_2',
              'kind': 'text',
              'title': '메모',
              'status': 'ready',
              'text': '예시 메모',
            },
          ],
        },
      };
    }
    if (path == '$_dataPath/page') {
      expect(method, 'POST');
      requests.add(body!);
      final offset = body['offset'] as int;
      final limit = body['limit'] as int;
      return {
        'columns': [
          {'name': '이름', 'type': 'VARCHAR'},
          {'name': '순서', 'type': 'BIGINT'},
        ],
        'rows': [
          for (var row = offset; row < offset + limit && row < 27; row++)
            ['주문, "${row + 1}"', '${row + 1}'],
        ],
        'rowCount': 27,
      };
    }
    return {};
  }
}

class _DataWorkspace extends Workspace {
  final dataFrames = StreamController<Json>.broadcast();

  @override
  Stream<Json> get frames => dataFrames.stream;

  @override
  void dispose() {
    unawaited(dataFrames.close());
    super.dispose();
  }
}

void main() {
  testWidgets('bot profile opens data, pages rows and copies the shown CSV', (
    tester,
  ) async {
    final store = _DataWorkspace()
      ..bots = {
        'qa': {'id': 'qa', 'name': 'QA Echo', 'threadId': 'thread'},
      };
    final api = _DataApi();
    addTearDown(store.dispose);
    addTearDown(api.close);
    String? clipboard;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = call.arguments['text'] as String?;
          }
          return null;
        });
    await tester.pumpWidget(
      MaterialApp(
        home: BotProfilePage(store: store, botId: 'qa', api: api),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('봇 데이터').hitTestable(),
      160,
      scrollable: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    );
    await tester.tap(find.text('봇 데이터'));
    await tester.pumpAndSettle();
    expect(find.text('계산 중'), findsOneWidget);
    await tester.tap(find.text('메모'));
    await tester.pumpAndSettle();
    expect(find.text('예시 메모', findRichText: true), findsOneWidget);

    await tester.tap(find.text('주문'));
    await tester.pumpAndSettle();
    expect(api.requests.single, {'table': '주문', 'limit': 25, 'offset': 0});
    expect(find.text('1–25 / 27'), findsOneWidget);
    await tester.tap(find.byTooltip('다음 페이지'));
    await tester.pumpAndSettle();
    expect(api.requests.last, {'table': '주문', 'limit': 25, 'offset': 25});
    expect(find.text('26–27 / 27'), findsOneWidget);
    await tester.tap(find.text('이 페이지 CSV 복사'));
    await tester.pumpAndSettle();
    expect(clipboard, '"이름","순서"\r\n"주문, ""26""","26"\r\n"주문, ""27""","27"');
  });

  testWidgets('shows data unavailable and reacts to this bot’s data updates', (
    tester,
  ) async {
    final store = _DataWorkspace();
    final api = _DataApi()
      ..unavailable = const ApiError(503, null, null, {
        'error': {'code': 'engine_unavailable'},
      });
    addTearDown(store.dispose);
    addTearDown(api.close);
    await tester.pumpWidget(
      MaterialApp(
        home: BotDataPage(store: store, botId: 'qa', api: api),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('이 컴퓨터에서 데이터 기능을 사용할 수 없어요.'), findsOneWidget);
    api.unavailable = null;
    await tester.tap(find.text('다시 시도'));
    await tester.pumpAndSettle();
    expect(find.text('계산 중'), findsOneWidget);

    store.dataFrames.add({
      'kind': 'data',
      'botId': 'qa',
      'sheet': {
        'cards': [
          {
            'id': 'c_1',
            'kind': 'table',
            'title': '진행 결과',
            'status': 'ready',
            'rowCount': 27,
          },
        ],
      },
    });
    await tester.pumpAndSettle();
    expect(find.text('계산 중'), findsNothing);
    await tester.tap(find.text('진행 결과'));
    await tester.pumpAndSettle();
    expect(api.requests.single, {'cardId': 'c_1', 'limit': 25, 'offset': 0});
  });
}
