import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/home/roster.dart';
import 'package:mymausbot/notifications.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/workspace.dart';

void main() {
  testWidgets(
    'active notices follow the open connection and conversation state',
    (tester) async {
      const channel = MethodChannel('mymaus/notifications');
      final messenger = tester.binding.defaultBinaryMessenger;
      final published = <List<Object?>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expectSync(call.method, 'syncWork');
        published.add(call.arguments as List<Object?>);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final origin = Uri.parse('https://qa.example');
      final store = Workspace()
        ..starting = false
        ..connected = true
        ..current = Connection(origin, 'QA', 'test fixture');
      final feed = HomeFeed(store);
      final status = WorkStatusSync(store, feed)
        ..configure(enabled: true, waiting: true);
      addTearDown(store.dispose);
      addTearDown(feed.dispose);
      addTearDown(status.dispose);

      void setActivity(String activity) {
        store.bots = {
          'qa': {
            'id': 'qa',
            'name': '테스트 봇',
            'threadId': 'qa-thread',
            'tasks': [
              {'threadId': 'qa-thread', 'activity': activity},
            ],
          },
        };
        store.changed();
      }

      setActivity('working');
      await tester.pump(const Duration(milliseconds: 250));
      expect(published.last.single, {
        'thread': 'qa-thread',
        'origin': origin.toString(),
        'bot': 'qa',
        'title': '테스트 봇',
        'status': '작업 중이에요',
      });
      feed.last['qa-thread'] = {
        'kind': 'options',
        'card': {'requestType': 'question', 'title': 'private question text'},
      };
      setActivity('waiting-on-you');
      await tester.pump(const Duration(milliseconds: 250));
      final waiting = published.last.single as Map<Object?, Object?>;
      expect(waiting['status'], '질문에 답해 주세요');
      expect(waiting.values, isNot(contains('private question text')));

      status.configure(enabled: true, waiting: false);
      await tester.pump(const Duration(milliseconds: 250));
      expect(published.last, isEmpty);
      setActivity('working');
      await tester.pump(const Duration(milliseconds: 250));
      expect(published.last, isEmpty);
      feed.last.clear();
      store.changed();
      await tester.pump(const Duration(milliseconds: 250));
      expect(published.last, hasLength(1));

      setActivity('idle');
      await tester.pump(const Duration(milliseconds: 250));
      expect(published.last, isEmpty);
      expect(published, hasLength(5));
    },
  );

  test('another thread of the same bot at work leaves this one idle', () {
    const chat = Conversation('bot', 'thread', 'QA', room: false);
    final store = Workspace(cacheChats: false);
    addTearDown(store.dispose);
    Json bot({bool? thread, required bool sibling}) => {
      'id': 'bot',
      'threadId': 'thread',
      'busy': true,
      'tasks': [
        {'threadId': 'thread', 'busy': ?thread},
        {'threadId': 'other', 'busy': sibling},
      ],
    };
    store.bots = {'bot': bot(thread: true, sibling: true)};
    expect(store.busy(chat), isTrue);
    store.applyFrame({'kind': 'bot', 'bot': bot(thread: false, sibling: true)});
    expect(store.busy(chat), isFalse);
    expect(
      store.busy(const Conversation('bot', 'other', 'QA', room: false)),
      isTrue,
    );
    // An older computer only says it for the whole bot.
    store.bots = {'bot': bot(sibling: false)};
    expect(store.busy(chat), isTrue);
  });
}
