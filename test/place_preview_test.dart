import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/remote/browser_view.dart';
import 'package:mymausbot/remote/place_preview.dart';
import 'package:mymausbot/ui_common.dart';

// A one-pixel PNG.
final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
  '/x8AAwMCAO+a16sAAAAASUVORK5CYII=',
);

class _Api extends MausApi {
  _Api() : super(Uri.parse('https://example.test'));

  final streams = <({String path, Map<String, String> query})>[];
  final actions = <Json>[];
  StreamController<EventFrame>? live;

  @override
  MausApi fork() => this;

  @override
  void close() {}

  @override
  Stream<EventFrame> stream(String path, Map<String, String> query) {
    streams.add((path: path, query: query));
    return (live = StreamController<EventFrame>()).stream;
  }

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    actions.add({'path': path, ...?body});
    return {'ok': true};
  }
}

void main() {
  testWidgets('the browser shows live in the card without resizing it', (
    tester,
  ) async {
    final api = _Api();
    var opened = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlacePreview(
            api: api,
            botId: 'bot-1',
            threadId: 'thread-1',
            place: PreviewPlace.browser,
            label: '봇의 브라우저 열기',
            onOpen: () => opened.future,
          ),
        ),
      ),
    );
    expect(find.bySemanticsLabel('봇의 브라우저 열기'), findsOneWidget);
    // Until the first picture, it says one is on its way.
    expect(find.text(keepWords('화면을 불러오는 중…')), findsOneWidget);
    expect(api.streams.single.path, '/api/bots/bot-1/browser/live');
    // Asking for no size leaves the bot's page as it is.
    expect(api.streams.single.query, {'threadId': 'thread-1'});
    api.live!
      ..add(const EventFrame({'viewerId': 'v1'}, null, 'ready'))
      ..add(
        EventFrame({'seq': 3, 'data': base64Encode(_pixel)}, null, 'frame'),
      );
    await tester.pump();
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    expect(find.text(keepWords('화면을 불러오는 중…')), findsNothing);
    expect(api.actions.single, {
      'path': '/api/bots/bot-1/browser/action',
      'viewerId': 'v1',
      'type': 'ack',
      'seq': 3,
    });

    // While the full view is open, the card stops watching, then resumes.
    await tester.tap(find.byType(PlacePreview));
    await tester.pump();
    expect(api.live!.hasListener, isFalse);
    opened.complete();
    await tester.pump();
    expect(api.streams, hasLength(2));
    expect(api.live!.hasListener, isTrue);
    opened = Completer<void>();
  });

  testWidgets('cards for one bot share a stream that rests for its full view', (
    tester,
  ) async {
    final api = _Api();
    takeClosedBrowserView('bot-1');
    addTearDown(() => openBrowserViews.value = const {});
    Widget card(String label) => Expanded(
      child: PlacePreview(
        api: api,
        botId: 'bot-1',
        threadId: 'thread-1',
        place: PreviewPlace.browser,
        label: label,
        onOpen: () async {},
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Row(children: [card('첫 카드'), card('둘째 카드')])),
      ),
    );
    // The computer lets two views watch one browser, so the cards take one.
    expect(api.streams, hasLength(1));
    api.live!
      ..add(const EventFrame({'viewerId': 'v1'}, null, 'ready'))
      ..add(
        EventFrame({'seq': 1, 'data': base64Encode(_pixel)}, null, 'frame'),
      );
    await tester.pump();
    await tester.pump();
    expect(find.byType(Image), findsNWidgets(2));
    expect(api.actions, hasLength(1));

    // A full view of the bot gets the place; the cards keep their picture.
    openBrowserViews.value = {'bot-1': 1};
    await tester.pump();
    expect(api.live!.hasListener, isFalse);
    expect(find.byType(Image), findsNWidgets(2));
    openBrowserViews.value = const {};
    await tester.pump();
    expect(api.streams, hasLength(2));
    expect(api.live!.hasListener, isTrue);
    // The cards come back in place of their own view.
    expect(api.streams.last.query, {'threadId': 'thread-1', 'resume': 'v1'});
  });

  testWidgets('a card shown again starts from the last picture', (
    tester,
  ) async {
    final api = _Api();
    Widget card() => MaterialApp(
      home: Scaffold(
        body: PlacePreview(
          api: api,
          botId: 'bot-2',
          threadId: 'thread-2',
          place: PreviewPlace.browser,
          label: '봇의 브라우저 열기',
          onOpen: () async {},
        ),
      ),
    );
    await tester.pumpWidget(card());
    expect(find.byType(Image), findsNothing);
    api.live!
      ..add(const EventFrame({'viewerId': 'v2'}, null, 'ready'))
      ..add(
        EventFrame({'seq': 1, 'data': base64Encode(_pixel)}, null, 'frame'),
      );
    await tester.pump();
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);

    // Leaving the chat drops the card; coming back shows the page at once.
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    await tester.pumpWidget(card());
    expect(api.streams, hasLength(2));
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('without a picture it says so calmly, in the skin colours', (
    tester,
  ) async {
    final api = _Api();
    var enabled = true;
    var paused = false;
    late StateSetter update;
    final theme = ThemeData(brightness: Brightness.dark);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return PlacePreview(
                api: api,
                botId: 'bot-3',
                threadId: 'thread-3',
                place: PreviewPlace.browser,
                label: '봇의 브라우저 열기',
                enabled: enabled,
                paused: paused,
                onOpen: () async {},
              );
            },
          ),
        ),
      ),
    );
    final loading = find.text(keepWords('화면을 불러오는 중…'));
    final empty = find.text(keepWords('아직 보여 줄 화면이 없어요'));
    expect(loading, findsOneWidget);
    final box = tester.widget<Material>(
      find.descendant(
        of: find.byType(PlacePreview),
        matching: find.byType(Material),
      ),
    );
    final scheme = theme.colorScheme;
    expect(
      box.color,
      Color.alphaBlend(
        scheme.onSurface.withValues(alpha: .065),
        scheme.surface,
      ),
    );
    final black = find.byWidgetPredicate(
      (widget) =>
          (widget is ColoredBox && widget.color.toARGB32() & 0xffffff == 0) ||
          (widget is DecoratedBox &&
              (widget.decoration as BoxDecoration).color?.toARGB32() ==
                  0xff000000),
    );
    expect(
      find.descendant(of: find.byType(PlacePreview), matching: black),
      findsNothing,
    );

    // A browser that cannot be shown leaves nothing to show yet.
    api.live!.add(const EventFrame({'retryable': false}, null, 'error'));
    await tester.pump();
    expect(empty, findsOneWidget);
    expect(loading, findsNothing);
    // A browser still starting brings its picture back on the way.
    api.live!.add(const EventFrame({'reason': 'starting'}, null, 'waiting'));
    await tester.pump();
    expect(loading, findsOneWidget);

    // Resting while the card's full view is open, it stops watching.
    update(() => paused = true);
    await tester.pump();
    expect(api.live!.hasListener, isFalse);
    update(() => paused = false);
    await tester.pump();
    expect(api.streams, hasLength(2));
    expect(api.live!.hasListener, isTrue);

    // Offline, there is nothing to show and no spinner.
    update(() => enabled = false);
    await tester.pump();
    expect(empty, findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
