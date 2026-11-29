import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/app_language.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/remote/browser_view.dart';
import 'package:mymausbot/remote/remote_controls.dart';
import 'package:mymausbot/ui_common.dart';

class _BrowserApi extends MausApi {
  _BrowserApi() : super(Uri.parse('https://qa.example'));
  final liveFrames = StreamController<EventFrame>.broadcast();
  final actions = <Json>[];
  bool denyTake = false;
  bool waitForTake = false;

  @override
  MausApi fork() => this;

  @override
  Stream<EventFrame> stream(String path, Map<String, String> query) {
    expectSync(path, '/api/bots/qa/browser/live');
    expectSync(query['threadId'], 'qa-thread');
    return liveFrames.stream;
  }

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    expectSync(method, 'POST');
    expectSync(path, '/api/bots/qa/browser/action');
    expectSync(body?['viewerId'], 'test-viewer');
    actions.add(body!);
    if (body['type'] == 'take') {
      if (denyTake) throw const ApiError(403);
      if (waitForTake) return {'ok': true, 'waited': true};
    }
    return {'ok': true};
  }
}

class _RefusingApi extends MausApi {
  _RefusingApi(this.refusals) : super(Uri.parse('https://qa.example'));
  int refusals;
  int opened = 0;
  final queries = <Map<String, String>>[];
  StreamController<EventFrame>? live;

  @override
  MausApi fork() => this;

  @override
  void close() {}

  @override
  Stream<EventFrame> stream(String path, Map<String, String> query) {
    opened++;
    queries.add(query);
    if (refusals > 0) {
      refusals--;
      // The computer refuses a third view of one browser.
      return Stream.error(const ApiError(429));
    }
    return (live = StreamController<EventFrame>()).stream;
  }

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async => {'ok': true};
}

void main() {
  testWidgets('a refused browser view is tried again before asking', (
    tester,
  ) async {
    final api = _RefusingApi(2);
    await tester.pumpWidget(
      MaterialApp(
        home: BrowserViewPage(api: api, botId: 'qa', threadId: 'qa-thread'),
      ),
    );
    await tester.pump();
    expect(openBrowserViews.value, {'qa': 1});
    await tester.pump();
    expect(api.opened, 1);
    expect(find.text('브라우저에 연결하고 있어요'), findsOneWidget);
    expect(find.text('다시 연결'), findsNothing);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(api.opened, 2);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(api.opened, 3);
    api.live!
      ..add(const EventFrame({'viewerId': 'test-viewer'}, null, 'ready'))
      ..add(
        const EventFrame(
          {
            'seq': 1,
            'metadata': {'deviceWidth': 400, 'deviceHeight': 300},
            'data':
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
                '/x8AAwMCAO+a16sAAAAASUVORK5CYII=',
          },
          null,
          'frame',
        ),
      );
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    expect(api.queries.last['resume'], isNull);

    // A dropped stream comes back in place of its own view.
    await api.live!.close();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(api.opened, 4);
    expect(api.queries.last['resume'], 'test-viewer');
    await tester.pumpWidget(const SizedBox());
    expect(openBrowserViews.value, isEmpty);
    // The next view of the bot replaces the one just closed.
    expect(takeClosedBrowserView('qa'), 'test-viewer');
  });

  testWidgets('a browser view that stays refused says why', (tester) async {
    final api = _RefusingApi(99);
    await tester.pumpWidget(
      MaterialApp(
        home: BrowserViewPage(api: api, botId: 'qa', threadId: 'qa-thread'),
      ),
    );
    await tester.pump();
    for (final wait in [500, 1000, 2000, 4000]) {
      await tester.pump();
      await tester.pump(Duration(milliseconds: wait));
    }
    await tester.pump();
    expect(api.opened, 5);
    expect(find.text(browserFailureText(const ApiError(429))), findsOneWidget);
    await tester.tap(find.text('다시 연결'));
    await tester.pump();
    expect(api.opened, 6);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'browser blocks replay after denied or delayed control and supports trackpad input',
    (tester) async {
      final api = _BrowserApi();
      addTearDown(api.close);
      addTearDown(api.liveFrames.close);
      await tester.pumpWidget(
        MaterialApp(
          home: BrowserViewPage(api: api, botId: 'qa', threadId: 'qa-thread'),
        ),
      );
      await tester.pump();
      api.liveFrames.add(
        const EventFrame({'viewerId': 'test-viewer'}, null, 'ready'),
      );
      api.liveFrames.add(
        const EventFrame(
          {
            'seq': 1,
            'metadata': {'deviceWidth': 400, 'deviceHeight': 300},
            'data':
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
                '/x8AAwMCAO+a16sAAAAASUVORK5CYII=',
          },
          null,
          'frame',
        ),
      );
      await tester.pumpAndSettle();

      api.denyTake = true;
      await tester.tapAt(const Offset(150, 220));
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      expect(api.actions.map((body) => body['type']), ['ack', 'take']);

      api.denyTake = false;
      api.waitForTake = true;
      await tester.tapAt(const Offset(150, 220));
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      expect(api.actions.map((body) => body['type']), ['ack', 'take', 'take']);

      api.liveFrames.add(
        const EventFrame(
          {'held': true, 'owned': true, 'controlling': true},
          null,
          'control',
        ),
      );
      await tester.pumpAndSettle();
      // Let the denied and delayed control notices clear from the toolbar.
      for (var notice = 0; notice < 2; notice++) {
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('트랙패드로 전환'));
      await tester.pumpAndSettle();
      expect(find.text(keepWords('내가 조작 중 · 트랙패드')), findsOneWidget);
      await tester.dragFrom(const Offset(150, 220), const Offset(60, 0));
      await tester.pumpAndSettle();
      final move = api.actions.singleWhere(
        (body) => body['eventType'] == 'mouseMoved',
      );
      expect(move['x'], greaterThan(200));
      await tester.tapAt(const Offset(120, 220));
      await tester.pumpAndSettle();
      final click = (api.actions.last['events'] as List).first as Map;
      expect(click['x'], greaterThan(200));
      expect(click['eventType'], 'mousePressed');
      await tester.tap(find.text('조작 끝내기'));
      await tester.pumpAndSettle();
      expect(api.actions.last['type'], 'release');
    },
  );

  testWidgets(
    'the keyboard keeps the page size, zooms to the tapped field and restores',
    (tester) async {
      final api = _BrowserApi();
      addTearDown(api.close);
      addTearDown(api.liveFrames.close);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpWidget(
        MaterialApp(
          home: BrowserViewPage(api: api, botId: 'qa', threadId: 'qa-thread'),
        ),
      );
      await tester.pump();
      api.liveFrames
        ..add(const EventFrame({'viewerId': 'test-viewer'}, null, 'ready'))
        ..add(
          const EventFrame(
            {'held': true, 'owned': true, 'controlling': true},
            null,
            'control',
          ),
        )
        ..add(
          const EventFrame(
            {
              'seq': 1,
              'metadata': {'deviceWidth': 1280, 'deviceHeight': 900},
              'data':
                  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
                  '/x8AAwMCAO+a16sAAAAASUVORK5CYII=',
            },
            null,
            'frame',
          ),
        );
      await tester.pumpAndSettle();
      expect(find.text('조작 끝내기'), findsOneWidget);

      await tester.tapAt(const Offset(400, 300));
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      final tap = (api.actions.last['events'] as List).first as Map;
      await tester.tap(find.byTooltip('키보드 열기'));
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();

      expect(api.actions.where((body) => body['type'] == 'resize'), isEmpty);
      expect(find.byTooltip('키보드 닫기'), findsOneWidget);
      expect(find.text('조작 끝내기'), findsNothing);
      expect(find.byTooltip('화면에 맞추기'), findsOneWidget);
      // The field tapped before typing is still under a tap on screen.
      final image = tester.getRect(find.byType(Image));
      final scale = image.width / 1280;
      final spot = Offset(
        image.left + (tap['x'] as num) * scale,
        image.top + (tap['y'] as num) * scale,
      );
      expect(spot.dy, inInclusiveRange(56, 600 - 300));

      await tester.tap(find.byTooltip('키보드 닫기'));
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.byTooltip('화면에 맞추기'), findsNothing);
      expect(find.text('조작 끝내기'), findsOneWidget);
      expect(api.actions.where((body) => body['type'] == 'resize'), isEmpty);
    },
  );

  testWidgets('the dock names its state and every tool, in both languages', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    addTearDown(() => appLanguage = AppLanguage.ko);
    final api = _BrowserApi();
    addTearDown(api.close);
    addTearDown(api.liveFrames.close);
    Future<void> show() async {
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: BrowserViewPage(api: api, botId: 'qa', threadId: 'qa-thread'),
        ),
      );
      await tester.pump();
      api.liveFrames
        ..add(const EventFrame({'viewerId': 'test-viewer'}, null, 'ready'))
        ..add(
          const EventFrame(
            {
              'seq': 1,
              'metadata': {'deviceWidth': 400, 'deviceHeight': 300},
              'data':
                  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
                  '/x8AAwMCAO+a16sAAAAASUVORK5CYII=',
            },
            null,
            'frame',
          ),
        );
      await tester.pumpAndSettle();
    }

    await show();
    // A filled dot in a pill, not a hollow circle.
    expect(find.byIcon(Icons.circle_outlined), findsNothing);
    final pill = tester.widget<StatusPill>(find.byType(StatusPill));
    expect(
      (pill.status, pill.active, pill.alert),
      ('브라우저 화면 보기', false, false),
    );
    expect(find.bySemanticsLabel('브라우저 화면 보기'), findsOneWidget);
    const korean = ['이전 페이지', '다음 페이지', '새로고침', '주소 열기', '키보드 열기', '트랙패드로 전환'];
    for (final label in korean) {
      // Long press shows it, and a screen reader reads it once.
      expect(find.byTooltip(label), findsOneWidget, reason: label);
      expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
      expect(
        tester.getSemantics(find.bySemanticsLabel(label)),
        isSemantics(label: label, isButton: true),
        reason: label,
      );
    }
    await tester.longPress(find.byTooltip('새로고침'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('새로고침'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 2));

    api.liveFrames.add(
      const EventFrame(
        {'held': true, 'owned': true, 'controlling': true},
        null,
        'control',
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<StatusPill>(find.byType(StatusPill)).active, isTrue);
    api.liveFrames.add(
      const EventFrame({'held': true, 'owned': false}, null, 'control'),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<StatusPill>(find.byType(StatusPill)).alert, isTrue);

    appLanguage = AppLanguage.en;
    await show();
    for (final label in const [
      'Back',
      'Forward',
      'Reload',
      'Go to address',
      'Show keyboard',
      'Switch to trackpad',
    ]) {
      expect(find.byTooltip(label), findsOneWidget, reason: label);
      expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
    }
    expect(find.bySemanticsLabel('Watching the browser'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    semantics.dispose();
  });

  testWidgets('a double tap zooms the page in and out, and taps still land', (
    tester,
  ) async {
    final api = _BrowserApi();
    addTearDown(api.close);
    addTearDown(api.liveFrames.close);
    await tester.pumpWidget(
      MaterialApp(
        home: BrowserViewPage(api: api, botId: 'qa', threadId: 'qa-thread'),
      ),
    );
    await tester.pump();
    api.liveFrames
      ..add(const EventFrame({'viewerId': 'test-viewer'}, null, 'ready'))
      ..add(
        const EventFrame(
          {'held': true, 'owned': true, 'controlling': true},
          null,
          'control',
        ),
      )
      ..add(
        const EventFrame(
          {
            'seq': 1,
            'metadata': {'deviceWidth': 1280, 'deviceHeight': 2400},
            'data':
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
                '/x8AAwMCAO+a16sAAAAASUVORK5CYII=',
          },
          null,
          'frame',
        ),
      );
    await tester.pumpAndSettle();
    // The desktop-wide page fits the width of the phone.
    final fitted = tester.getRect(find.byType(Image));
    final viewport = tester.getRect(find.byType(RemoteViewport));
    expect(fitted.width, closeTo(viewport.width - 24, 1));
    expect(find.byTooltip('화면에 맞추기'), findsNothing);
    final clicks = api.actions.where((body) => body['type'] == 'input_batch');

    const spot = Offset(300, 200);
    final under = (spot - fitted.topLeft) / (fitted.width / 1280);
    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(spot);
    await tester.pumpAndSettle();
    expect(find.byTooltip('화면에 맞추기'), findsOneWidget);
    // Zooming is not a click on the page.
    expect(clicks, isEmpty);
    final zoomed = tester.getRect(find.byType(Image));
    expect(zoomed.width, greaterThanOrEqualTo(fitted.width * 2 - 1));
    // The spot double-tapped stays under the finger.
    final scale = zoomed.width / 1280;
    final still = zoomed.topLeft + under * scale;
    expect(still.dx, closeTo(spot.dx, 1));
    expect(still.dy, closeTo(spot.dy, 1));

    // A single tap on the zoomed page clicks the page point under it.
    const target = Offset(500, 300);
    await tester.tapAt(target);
    await tester.pump(kDoubleTapTimeout);
    await tester.pumpAndSettle();
    final click = (clicks.single['events'] as List).first as Map;
    final expected = (target - zoomed.topLeft) / scale;
    expect(click['x'] as num, closeTo(expected.dx, 1));
    expect(click['y'] as num, closeTo(expected.dy, 1));

    // Another double tap fits the page again.
    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(spot);
    await tester.pumpAndSettle();
    expect(find.byTooltip('화면에 맞추기'), findsNothing);
    expect(tester.getRect(find.byType(Image)), fitted);
    expect(clicks, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a request opened here is finished from the view, which closes', (
    tester,
  ) async {
    final api = _BrowserApi();
    addTearDown(api.close);
    addTearDown(api.liveFrames.close);
    final pending = ValueNotifier(true);
    addTearDown(pending.dispose);
    var answers = 0;
    Object? failure;
    final finish = PlaceFinish(
      label: '로그인 다 했어요',
      pending: () => pending.value,
      changes: pending,
      done: () async {
        answers++;
        if (failure case final error?) throw error;
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => BrowserViewPage(
                  api: api,
                  botId: 'qa',
                  threadId: 'qa-thread',
                  finish: finish,
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    api.liveFrames
      ..add(const EventFrame({'viewerId': 'test-viewer'}, null, 'ready'))
      ..add(
        const EventFrame(
          {
            'seq': 1,
            'metadata': {'deviceWidth': 400, 'deviceHeight': 300},
            'data':
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
                '/x8AAwMCAO+a16sAAAAASUVORK5CYII=',
          },
          null,
          'frame',
        ),
      );
    await tester.pumpAndSettle();
    final done = find.text('로그인 다 했어요');
    expect(done, findsOneWidget);
    // Answered somewhere else meanwhile, it is no longer offered.
    pending.value = false;
    await tester.pump();
    expect(done, findsNothing);
    pending.value = true;
    await tester.pump();
    expect(done, findsOneWidget);

    // A failed answer keeps the view open to try again.
    failure = const ApiError(503);
    await tester.tap(done);
    await tester.pumpAndSettle();
    expect(answers, 1);
    expect(find.byType(BrowserViewPage), findsOneWidget);
    expect(
      tester
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: done,
              matching: find.byWidgetPredicate(
                (widget) => widget is FilledButton,
              ),
            ),
          )
          .enabled,
      isTrue,
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    failure = null;
    await tester.tap(done);
    await tester.pumpAndSettle();
    expect(answers, 2);
    expect(find.byType(BrowserViewPage), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('a view opened from elsewhere has nothing to finish', (
    tester,
  ) async {
    final api = _BrowserApi();
    addTearDown(api.close);
    addTearDown(api.liveFrames.close);
    await tester.pumpWidget(
      MaterialApp(
        home: BrowserViewPage(api: api, botId: 'qa', threadId: 'qa-thread'),
      ),
    );
    await tester.pump();
    expect(find.text('로그인 다 했어요'), findsNothing);
    expect(find.byIcon(Icons.check), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
