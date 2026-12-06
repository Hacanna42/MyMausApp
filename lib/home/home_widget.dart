import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_language.dart';
import '../chat/transcript.dart' show namedTaskTitle;
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'roster.dart';

/// Publishes only aggregate activity to the Android launcher.
class HomeWidgetSync {
  HomeWidgetSync(this.store, this.feed) {
    store.addListener(_schedule);
    feed.addListener(_schedule);
    _schedule();
  }

  static const _channel = MethodChannel('mymaus/homeWidget');
  final Workspace store;
  final HomeFeed feed;
  Timer? _update;
  ({MausApi? api, String state, int working, int waiting})? _last;

  void _schedule() {
    _update ??= Timer(const Duration(milliseconds: 250), () {
      _update = null;
      if (!store.starting) unawaited(_publish());
    });
  }

  Future<void> _publish() async {
    final state = switch ((store.current, store.connected)) {
      (null, _) => 'unpaired',
      (_, false) => 'offline',
      (_, true) => 'online',
    };
    var working = 0;
    var waiting = 0;
    if (state == 'online') {
      for (final update in Roster(
        store.bots,
        store.rooms,
        feed.last,
        requests: feed.openRequests,
        quiet: store.quietWaits,
      ).updates) {
        switch (update.kind) {
          case UpdateKind.working:
            working++;
          case UpdateKind.needsYou:
            waiting++;
          case UpdateKind.toReview:
            break;
        }
      }
    }
    final snapshot = (
      api: store.api,
      state: state,
      working: working,
      waiting: waiting,
    );
    if (_last == snapshot) return;
    _last = snapshot;
    try {
      await _channel.invokeMethod<void>('publish', {
        'state': state,
        'working': working,
        'waiting': waiting,
      });
    } on MissingPluginException {
      // This widget is only available on Android.
    } on PlatformException {
      if (_last == snapshot) _last = null;
    }
  }

  void dispose() {
    store.removeListener(_schedule);
    feed.removeListener(_schedule);
    _update?.cancel();
  }
}

Iterable<String> homeWidgetThreads(Json item) {
  final tasks = objects(item['tasks']);
  final hidden = {
    for (final task in tasks)
      if (task['archivedAt'] != null || task['routineRunId'] != null)
        ?field(task, 'threadId'),
  };
  return {
    ?field(item, 'threadId'),
    ?field(item, 'mainThreadId'),
    for (final task in tasks) ?field(task, 'threadId'),
  }.where((id) => id.isNotEmpty && !hidden.contains(id));
}

Future<void> configureHomeWidget(
  BuildContext context,
  Workspace store,
  int id,
) async {
  final channel = HomeWidgetSync._channel;
  try {
    final current = await channel.invokeMapMethod<String, dynamic>('target', {
      'id': id,
    });
    if (!context.mounted) return;
    final result = await Navigator.of(context).push<Json>(
      MaterialPageRoute(builder: (_) => _WidgetTargetPage(store, current)),
    );
    if (!context.mounted || result == null) return;
    if (result.isNotEmpty &&
        result['origin'] != store.current?.origin.toString()) {
      notice(
        context,
        tr(
          '연결된 컴퓨터가 바뀌었어요. 홈 위젯 설정을 다시 열어 주세요.',
          'You switched computers. Open the home widget settings again.',
        ),
      );
      return;
    }
    await channel.invokeMethod<void>('setTarget', {
      'id': id,
      if (result.isNotEmpty) 'target': result,
    });
    if (context.mounted) {
      notice(context, tr('홈 위젯을 설정했어요.', 'Home widget set.'));
    }
  } on PlatformException {
    if (context.mounted) {
      notice(
        context,
        tr('홈 위젯 설정을 저장하지 못했어요.', "Couldn't save the home widget settings."),
      );
    }
  } on MissingPluginException {
    if (context.mounted) {
      notice(
        context,
        tr(
          'Android 홈 화면에서 위젯 설정을 열어 주세요.',
          'Open the widget settings from your Android home screen.',
        ),
      );
    }
  }
}

class _WidgetTargetPage extends StatelessWidget {
  const _WidgetTargetPage(this.store, this.current);

  final Workspace store;
  final Json? current;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('홈 위젯 설정', 'Home widget settings'))),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final origin = store.current?.origin.toString();
          final items = [
            for (final bot in store.bots.values)
              if (bot['hidden'] != true) (item: bot, room: false),
            for (final room in store.rooms.values)
              if (room['hidden'] != true) (item: room, room: true),
          ];
          return ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              ListTile(
                leading: const Icon(Icons.dashboard_outlined),
                title: Text(tr('작업 현황', 'Work overview')),
                subtitle: Text(
                  tr(
                    '위젯을 누르면 MyMausApp 홈을 열어요.',
                    'Tapping the widget opens MyMausApp home.',
                  ),
                ),
                selected: current == null,
                onTap: () => Navigator.pop(context, <String, dynamic>{}),
              ),
              const Divider(),
              if (origin == null || items.isEmpty)
                ListTile(
                  title: Text(
                    tr(
                      '컴퓨터에 연결하면 대화를 고를 수 있어요.',
                      'Connect to your computer to choose a chat.',
                    ),
                  ),
                ),
              if (origin != null)
                for (final (:item, :room) in items)
                  if (field(item, 'id') case final id?)
                    for (final thread in homeWidgetThreads(item))
                      _thread(context, origin, item, id, thread, room),
            ],
          );
        },
      ),
    ),
  );

  Widget _thread(
    BuildContext context,
    String origin,
    Json item,
    String id,
    String thread,
    bool room,
  ) {
    final name = field(item, 'name') ?? tr('대화', 'Chat');
    final task = objects(
      item['tasks'],
    ).where((task) => task['threadId'] == thread).firstOrNull;
    final title = namedTaskTitle(task);
    final label = title == null ? name : '$name · $title';
    final key = room ? 'group' : 'bot';
    return ListTile(
      leading: Icon(room ? Icons.groups_outlined : Icons.chat_bubble_outline),
      title: Text(label),
      selected:
          current?['origin'] == origin &&
          current?[key] == id &&
          current?['thread'] == thread,
      onTap: () => Navigator.pop(context, <String, dynamic>{
        'origin': origin,
        key: id,
        'thread': thread,
        'title': label,
      }),
    );
  }
}
