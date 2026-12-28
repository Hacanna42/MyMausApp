import 'dart:async';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../chat.dart' show ChatPage;
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'computer_page.dart';
import 'profile_ui.dart';

IconData _icon(String? kind) => switch (kind) {
  'approval' => Icons.verified_user_outlined,
  'question' => Icons.help_outline,
  'sign-in' || 'secret' => Icons.key_outlined,
  'routine-failed' || 'turn-failed' || 'incident' => Icons.error_outline,
  'routine-deferred' || 'wait' => Icons.schedule,
  'mention' => Icons.alternate_email,
  'spend' => Icons.payments_outlined,
  'done' || 'delegation-settled' => Icons.check_circle_outline,
  _ => Icons.notifications_none,
};

/// What the computer told the person about, newest first, so an alert that
/// was swiped away can still be found.
class NotificationHistoryPage extends StatelessWidget {
  const NotificationHistoryPage({super.key, required this.store});
  final Workspace store;

  static Future<List<Json>> _load(MausApi api) async {
    final rows = objects(
      (await api.call('GET', '/api/notifications'))['notifications'],
    );
    int at(Json row) => row['at'] is num ? (row['at'] as num).toInt() : 0;
    return rows..sort((a, b) => at(b).compareTo(at(a)));
  }

  Future<void> _open(
    BuildContext context,
    ComputerPageState<List<Json>> page,
    Json entry,
  ) async {
    final thread = field(entry, 'threadId');
    final group = field(entry, 'groupId');
    final owner = group ?? field(entry, 'botId');
    if (entry['read'] != true) {
      unawaited(
        page.change((api) async {
          await api.call(
            'POST',
            '/api/notifications/${routeId(field(entry, 'id')!)}/read',
          );
          return [
            for (final row in page.value ?? const <Json>[])
              row['id'] == entry['id'] ? {...row, 'read': true} : row,
          ];
        }),
      );
    }
    if (thread == null || owner == null) return;
    final item = (group == null ? store.bots : store.rooms)[owner];
    if (item == null) {
      notice(context, tr('이 대화를 찾을 수 없어요.', "Can't find this chat."));
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ChatPage(
          store: store,
          chat: Conversation(
            owner,
            thread,
            field(item, 'name') ?? tr('대화', 'Chat'),
            room: group != null,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ComputerPage<List<Json>>(
    store: store,
    title: tr('알림 기록', 'Notification history'),
    load: _load,
    actions: (rows, page) => [
      if (rows.any((row) => row['read'] != true))
        TextButton(
          onPressed: page.working
              ? null
              : () => page.change((api) async {
                  await api.call('POST', '/api/notifications/read-all');
                  return [
                    for (final row in page.value ?? const <Json>[])
                      {...row, 'read': true},
                  ];
                }),
          child: Text(tr('모두 읽음', 'Mark all read')),
        ),
    ],
    builder: (context, rows, page) {
      if (rows.isEmpty) {
        return [
          StateMessage(
            icon: Icons.notifications_none,
            text: tr('아직 알림이 없어요.', 'No notifications yet.'),
          ),
        ];
      }
      final now = DateTime.now();
      final days = <String, List<Json>>{};
      for (final row in rows) {
        final at = stampOf(row['at']);
        (days[at == null ? '' : dayHeading(at, now)] ??= []).add(row);
      }
      return [
        for (final MapEntry(key: day, value: entries) in days.entries)
          FormSection(
            title: day,
            children: [
              for (final entry in entries) _tile(context, page, entry),
            ],
          ),
      ];
    },
  );

  Widget _tile(
    BuildContext context,
    ComputerPageState<List<Json>> page,
    Json entry,
  ) {
    final unread = entry['read'] != true;
    final at = stampOf(entry['at']);
    final body = field(entry, 'body')?.trim() ?? '';
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      leading: Icon(
        _icon(field(entry, 'kind')),
        color: unread ? scheme.primary : scheme.onSurfaceVariant,
      ),
      title: Text(
        field(entry, 'botName') ?? field(entry, 'title') ?? tr('알림', 'Alert'),
        style: TextStyle(fontWeight: unread ? FontWeight.w800 : null),
      ),
      subtitle: Text(
        body.isEmpty ? field(entry, 'title') ?? '' : body,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: at == null ? null : Text(clock(at), style: quiet),
      onTap: () => _open(context, page, entry),
    );
  }
}
