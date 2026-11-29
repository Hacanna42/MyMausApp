import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/home/home_widget.dart';
import 'package:mymausbot/home/roster.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/workspace.dart';

void main() {
  testWidgets('settings save or clear only the widget being configured', (
    tester,
  ) async {
    const channel = MethodChannel('mymaus/homeWidget');
    final messenger = tester.binding.defaultBinaryMessenger;
    final targets = <int, dynamic>{};
    messenger.setMockMethodCallHandler(channel, (call) async {
      final id = call.arguments['id'] as int;
      if (call.method == 'setTarget') targets[id] = call.arguments['target'];
      return targets[id];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final store = Workspace()
      ..current = Connection(Uri.parse('https://computer.test'), 'QA', 'test')
      ..bots = {
        'report': {
          'id': 'report',
          'name': '리포트 봇',
          'threadId': 'old',
          'mainThreadId': 'main',
          'tasks': [
            {'threadId': 'old', 'title': '보관 대화', 'archivedAt': 10},
          ],
        },
      }
      ..rooms = {
        'room': {'id': 'room', 'name': '팀 대화', 'threadId': 'room-main'},
      };
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                for (final id in [2, 3])
                  TextButton(
                    onPressed: () => configureHomeWidget(context, store, id),
                    child: Text('$id번 위젯'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('2번 위젯'));
    await tester.pumpAndSettle();
    expect(find.textContaining('보관 대화'), findsNothing);
    await tester.tap(find.text('리포트 봇'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('3번 위젯'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('팀 대화'));
    await tester.pumpAndSettle();
    expect(targets[2]['thread'], 'main');
    expect(targets[2]['bot'], 'report');
    expect(targets[3]['thread'], 'room-main');
    expect(targets[3]['group'], 'room');
    await tester.tap(find.text('2번 위젯'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('작업 현황'));
    await tester.pumpAndSettle();
    expect(targets[2], isNull);
    expect(targets[3]['group'], 'room');
  });

  testWidgets(
    'publishes private activity counts and clears them on disconnect',
    (tester) async {
      final sent = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel('mymaus/homeWidget');
      messenger.setMockMethodCallHandler(channel, (call) async {
        sent.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final store = Workspace();
      final feed = HomeFeed(store);
      final widget = HomeWidgetSync(store, feed);
      addTearDown(store.dispose);
      addTearDown(feed.dispose);
      addTearDown(widget.dispose);
      const delay = Duration(milliseconds: 250);
      await tester.pump(delay);
      expect(sent, isEmpty);

      store.starting = false;
      store.changed();
      await tester.pump(delay);
      expect(sent.last.arguments, {
        'state': 'unpaired',
        'working': 0,
        'waiting': 0,
      });

      store.current = Connection(
        Uri.parse('https://test.example'),
        'QA',
        'test',
      );
      store.connected = true;
      store.bots = {
        'report': {
          'id': 'report',
          'name': 'Private bot name',
          'threadId': 'main',
          'tasks': [
            {'threadId': 'main', 'activity': 'idle'},
            {'threadId': 'hold', 'activity': 'waiting-on-you', 'busy': true},
          ],
        },
        'work': {'id': 'work', 'threadId': 'active', 'busy': true},
        'hidden': {
          'id': 'hidden',
          'threadId': 'hidden',
          'busy': true,
          'hidden': true,
        },
      };
      store.changed();
      await tester.pump(delay);
      expect(sent.last.arguments, {
        'state': 'online',
        'working': 1,
        'waiting': 1,
      });

      store.changed();
      await tester.pump(delay);
      expect(sent, hasLength(2));

      store.rooms = {
        'room': {'id': 'room', 'threadId': 'room-main'},
      };
      feed.last = {
        'room-main': {
          'kind': 'options',
          'card': {'title': 'Private approval request'},
        },
      };
      store.changed();
      await tester.pump(delay);
      expect(sent.last.arguments, {
        'state': 'online',
        'working': 1,
        'waiting': 2,
      });

      store.connected = false;
      store.changed();
      await tester.pump(delay);
      expect(sent.last.arguments, {
        'state': 'offline',
        'working': 0,
        'waiting': 0,
      });
      expect(sent.map((call) => call.method).toSet(), {'publish'});
      // Let the dropped link's warning delay run out before teardown.
      await tester.pump(Workspace.linkGrace);
    },
  );
}
