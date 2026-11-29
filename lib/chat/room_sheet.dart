import 'package:flutter/material.dart';

import '../app_language.dart';
import '../home/home_kit.dart' show BotAvatar;
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'cards_kit.dart' show strings;

Future<bool?> showRoomInfo(
  BuildContext context,
  Workspace store,
  Conversation chat,
) => showModalBottomSheet<bool>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  backgroundColor: softSurface(context, strength: .042),
  builder: (sheet) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: .55,
    maxChildSize: .9,
    builder: (_, scroll) => _RoomInfo(store: store, chat: chat, scroll: scroll),
  ),
);

class _RoomInfo extends StatefulWidget {
  const _RoomInfo({
    required this.store,
    required this.chat,
    required this.scroll,
  });

  final Workspace store;
  final Conversation chat;
  final ScrollController scroll;

  @override
  State<_RoomInfo> createState() => _RoomInfoState();
}

class _RoomInfoState extends State<_RoomInfo> {
  bool _stopping = false;

  Future<void> _stop() async {
    setState(() => _stopping = true);
    try {
      await widget.store.stop(widget.chat);
    } catch (failure) {
      if (mounted) notice(context, readable(failure));
    } finally {
      if (mounted) setState(() => _stopping = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final chat = widget.chat;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final room = store.rooms[chat.id];
        final far = {
          for (final member in objects(room?['farMembers']))
            ?field(member, 'id'): member,
        };
        final ids = strings(room?['memberIds']).toSet();
        final speaker = store.roomSpeaker(chat);
        final busy = store.busy(chat);
        final description = field(room, 'description')?.trim();
        return ListView(
          controller: widget.scroll,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            SurfacePanel(
              child: ListTile(
                leading: BotAvatar(
                  store: store,
                  item: room ?? const {},
                  room: true,
                ),
                title: Text(
                  field(room, 'name') ?? chat.title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                subtitle: description == null || description.isEmpty
                    ? null
                    : Text(description),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 16, 10, 6),
              child: Semantics(
                header: true,
                child: Text(
                  tr(
                    '멤버 ${ids.length}명',
                    ids.length == 1 ? '1 member' : '${ids.length} members',
                  ),
                ),
              ),
            ),
            SurfacePanel(
              child: Column(
                children: [
                  if (ids.isEmpty)
                    ListTile(
                      title: Text(tr('표시할 멤버가 없어요.', 'No members to show.')),
                    ),
                  for (final (index, id) in ids.indexed) ...[
                    if (index > 0)
                      const Divider(height: 1, indent: 62, endIndent: 16),
                    _member(store.bots[id] ?? far[id], live: id == speaker),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 10),
            if (busy)
              OutlinedButton.icon(
                onPressed:
                    store.connected &&
                        identical(store.active, chat) &&
                        !_stopping
                    ? _stop
                    : null,
                icon: const Icon(Icons.stop_circle_outlined),
                label: Text(
                  _stopping
                      ? tr('응답을 멈추는 중…', 'Stopping the reply…')
                      : tr('현재 응답 중지', 'Stop current reply'),
                ),
              ),
            SurfacePanel(
              child: ListTile(
                leading: const Icon(Icons.forum_outlined),
                title: Text(tr('스레드 목록', 'Threads')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(context, true),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _member(Json? member, {required bool live}) {
    final title = field(member, 'title');
    final place = field(member, 'place');
    final state = field(member, 'state');
    final summary = [
      if (title != null && title.isNotEmpty) title,
      if (place != null && place.isNotEmpty) place,
      if (state == 'off' || state == 'missing')
        tr('연결할 수 없어요', "Can't connect"),
      if (live) tr('응답 중', 'Replying'),
    ];
    return ListTile(
      leading: BotAvatar(
        store: widget.store,
        item: member ?? const {},
        size: 34,
      ),
      title: Text(
        field(member, 'name') ?? tr('이름을 볼 수 없는 멤버', 'Unnamed member'),
      ),
      subtitle: summary.isEmpty ? null : Text(summary.join(' · ')),
    );
  }
}
