import 'package:flutter/material.dart';

import '../app_language.dart';
import '../chat.dart';
import '../chat/transcript.dart'
    show namedTaskTitle, numberOf, taskArchived, taskTitle;
import '../connection/link_path.dart';
import '../features/bot_appearance.dart';
import '../pair.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'bot_avatar_image.dart';
import 'roster.dart';

/// The color of "your turn": an accent that asks, not the red of a failure.
Color waitingTone(ColorScheme scheme) => scheme.tertiary;

/// Connection state of the selected computer.
enum LinkState {
  none,
  connecting,
  connected,
  offline,
  revoked,
  unverified;

  bool get needsPairing => this == revoked || this == unverified;
}

final _revokedText = const ApiError(401).toString();

LinkState linkState(Workspace store, {DateTime? downSince, DateTime? now}) {
  if (store.current == null) return LinkState.none;
  if (store.connected) return LinkState.connected;
  if (store.pairingLinkFailure == PairingLinkFailure.unverified) {
    return LinkState.unverified;
  }
  if (store.pairingLinkFailure == PairingLinkFailure.revoked) {
    return LinkState.revoked;
  }
  if (store.error == _revokedText) return LinkState.revoked;
  if (downSince != null &&
      (now ?? DateTime.now()).difference(downSince) >=
          const Duration(seconds: 15)) {
    return LinkState.offline;
  }
  return LinkState.connecting;
}

String linkLabel(LinkState state) => switch (state) {
  LinkState.none => tr('연결 안 됨', 'Not connected'),
  LinkState.connecting => tr('연결 중', 'Connecting'),
  LinkState.connected => tr('연결됨', 'Connected'),
  LinkState.offline => tr('오프라인', 'Offline'),
  LinkState.revoked => tr('다시 페어링 필요', 'Re-pair'),
  LinkState.unverified => tr('컴퓨터 확인 실패', "Couldn't verify computer"),
};

Color linkColor(BuildContext context, LinkState state) {
  final scheme = Theme.of(context).colorScheme;
  return switch (state) {
    LinkState.connected => const Color(0xff2f9a5d),
    LinkState.connecting => const Color(0xffc9962a),
    LinkState.revoked || LinkState.unverified => scheme.error,
    _ => scheme.outline,
  };
}

/// The connection LED beside the selected computer.
class LinkIndicator extends StatelessWidget {
  const LinkIndicator({super.key, required this.state, required this.onTap});
  final LinkState state;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = linkColor(context, state);
    return Semantics(
      container: true,
      button: true,
      label: tr(
        '연결 상태: ${linkLabel(state)}',
        'Connection: ${linkLabel(state)}',
      ),
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: SizedBox.square(
          dimension: 48,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(
                  color: Color.alphaBlend(
                    color.withValues(alpha: .28),
                    Theme.of(context).scaffoldBackgroundColor,
                  ),
                  width: 2,
                ),
              ),
              child: const SizedBox.square(dimension: 12),
            ),
          ),
        ),
      ),
    );
  }
}

String? linkPathLabel(LinkPath? path) => switch (path) {
  LinkPath.direct => tr('직접 연결', 'Direct'),
  LinkPath.tailscale => 'Tailscale',
  LinkPath.relay => tr('암호화 중계', 'Encrypted relay'),
  null => null,
};

/// A bot's picture when it has one, otherwise its initial on its colour.
class BotAvatar extends StatelessWidget {
  const BotAvatar({
    super.key,
    required this.store,
    required this.item,
    this.room = false,
    this.size = 44,
    this.source,
  });
  final Workspace store;
  final Json item;
  final bool room;
  final double size;
  final ({Connection connection, MausApi api})? source;

  @override
  Widget build(BuildContext context) {
    final name = field(item, 'name') ?? '·';
    final color = room ? moss : botColor(field(item, 'color'));
    final fallback = !room && hasBotAppearance(item)
        ? BotMonogram(bot: item, size: size)
        : CircleAvatar(
            radius: size / 2,
            backgroundColor: color.withValues(alpha: 0.16),
            foregroundColor: color,
            child: room
                ? Icon(Icons.groups_outlined, size: size * 0.5)
                : Text(
                    name.characters.firstOrNull?.toUpperCase() ?? '·',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: size * 0.4,
                    ),
                  ),
          );
    final url = field(item, 'avatarUrl');
    if (room || url == null || url.isEmpty || item['avatarCrop'] == 'mascot') {
      return fallback;
    }
    return BotAvatarImage(
      store: store,
      path: url,
      size: size,
      borderRadius: BorderRadius.circular(size / 2),
      fallback: fallback,
      source: source,
    );
  }
}

bool _pairOpen = false;

/// Opens the pairing screen once at a time (deep links may race a tap).
Future<void> pairComputer(
  BuildContext context,
  Workspace store, [
  String? link,
]) async {
  if (_pairOpen) return;
  _pairOpen = true;
  try {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PairPage(store: store, incoming: link),
      ),
    );
  } finally {
    _pairOpen = false;
  }
}

bool get pairingOpen => _pairOpen;

/// Opens a bot or room, respecting an exact thread from a notification or widget.
Future<void> openConversation(
  BuildContext context,
  Workspace store,
  Json item, {
  required bool room,
  String? thread,
  String? focusMessageId,
  HomeFeed? homeFeed,
}) async {
  final target = await pickConversation(
    context,
    item,
    room: room,
    thread: thread,
  );
  if (target == null || !context.mounted) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => ChatPage(
        store: store,
        chat: target,
        focusMessageId: focusMessageId,
        homeFeed: homeFeed,
      ),
    ),
  );
}

Future<Conversation?> pickConversation(
  BuildContext context,
  Json item, {
  required bool room,
  String? thread,
}) async {
  final target = homeConversation(item, room: room, thread: thread);
  if (target == null || !room || thread != null) return target;
  final main = target.thread;
  final label = target.title;
  final tasks = objects(item['tasks']);
  final other = tasks
      .where(
        (task) =>
            field(task, 'threadId') != null &&
            task['threadId'] != main &&
            task['archivedAt'] == null &&
            task['routineRunId'] == null,
      )
      .toList();
  if (other.isNotEmpty) {
    return showModalBottomSheet<Conversation>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheet).height * 0.7,
          ),
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: const Icon(Icons.chat_bubble_outline),
                title: Text(label),
                subtitle: Text(tr('현재 대화', 'Current chat')),
                onTap: () => Navigator.pop(sheet, target),
              ),
              for (final task in other)
                ListTile(
                  leading: Icon(
                    task['unread'] == true
                        ? Icons.mark_chat_unread_outlined
                        : Icons.chat_bubble_outline,
                  ),
                  title: Text(taskTitle(task)),
                  trailing: task['busy'] == true
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : null,
                  onTap: () => Navigator.pop(
                    sheet,
                    Conversation(
                      target.id,
                      field(task, 'threadId')!,
                      namedTaskTitle(task) ?? label,
                      room: room,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
  return target;
}

Conversation? homeConversation(
  Json item, {
  required bool room,
  String? thread,
}) {
  final id = field(item, 'id');
  final target =
      thread ??
      (room
          ? field(item, 'threadId') ?? field(item, 'mainThreadId')
          : _personalThread(item));
  if (id == null || id.isEmpty || target == null || target.isEmpty) return null;
  final task = thread == null
      ? null
      : objects(
          item['tasks'],
        ).where((task) => task['threadId'] == target).firstOrNull;
  return Conversation(
    id,
    target,
    namedTaskTitle(task) ?? field(item, 'name') ?? tr('대화', 'Chat'),
    room: room,
  );
}

String? _personalThread(Json item) {
  final main = field(item, 'mainThreadId');
  final active = field(item, 'threadId');
  final tasks = {
    for (final task in objects(item['tasks'])) ?field(task, 'threadId'): task,
  };
  final eligible = tasks.entries.where((entry) {
    final task = entry.value;
    return entry.key.isNotEmpty &&
        !taskArchived(task) &&
        task['openedBy'] == null &&
        task['routineRunId'] == null;
  }).toList();
  // The transcript-order stamp follows messages, unlike updatedAt on legacy hosts.
  // Its initial value may be the creation time even on a thread with only a greeting.
  final hasOrderStamps = tasks.values.any(
    (task) => task['lastThreadOrderAt'] is num,
  );
  num activity(Json task) =>
      numberOf(hasOrderStamps ? task['lastThreadOrderAt'] : task['updatedAt']);
  final chatted =
      eligible
          .where(
            (entry) =>
                activity(entry.value) > numberOf(entry.value['createdAt']),
          )
          .toList()
        ..sort((a, b) {
          final order = activity(b.value).compareTo(activity(a.value));
          return order != 0
              ? order
              : numberOf(
                  b.value['createdAt'],
                ).compareTo(numberOf(a.value['createdAt']));
        });
  if (chatted.isNotEmpty) return chatted.first.key;
  // Prefer the bot's main conversation before an empty thread opened recently.
  for (final id in [main, active].nonNulls) {
    if (id.isNotEmpty &&
        (!tasks.containsKey(id) || eligible.any((entry) => entry.key == id))) {
      return id;
    }
  }
  return eligible.firstOrNull?.key;
}

/// A heading over a section of a list.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 18, 12, 6),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              text,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}
