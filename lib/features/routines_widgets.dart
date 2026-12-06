import 'dart:async';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../chat.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'routines_book.dart';
import 'routines_editor.dart';
import 'routines_rules.dart';

Color _statusColor(ColorScheme scheme, String? status) => switch (status) {
  'completed' => scheme.primary,
  'waiting' => scheme.tertiary,
  'running' => scheme.secondary,
  'failed' || 'missed' => scheme.error,
  _ => scheme.onSurfaceVariant,
};

IconData statusIcon(String? status) => switch (status) {
  'completed' => Icons.check_circle_outline,
  'waiting' => Icons.front_hand_outlined,
  'running' => Icons.play_circle_outline,
  'failed' => Icons.error_outline,
  'missed' => Icons.event_busy_outlined,
  'cancelled' => Icons.cancel_outlined,
  'queued' => Icons.hourglass_empty,
  _ => Icons.schedule,
};

class StatusBadge extends StatelessWidget {
  const StatusBadge(this.status, {super.key, this.label});
  final String? status;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final color = _statusColor(Theme.of(context).colorScheme, status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(statusIcon(status), size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            label ?? statusLabel(status),
            style: TextStyle(
              fontSize: 12,
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

String botName(Workspace store, String? id) =>
    field(store.bots[id], 'name') ?? tr('삭제된 봇', 'Removed bot');

/// Who a routine works for: its room for a team-goal routine, else its bot.
String ownerName(Workspace store, Json routine) {
  final group = field(routine, 'groupId');
  if (group != null) {
    return field(store.rooms[group], 'name') ?? tr('삭제된 대화방', 'Deleted room');
  }
  return botName(store, field(routine, 'botId'));
}

String placeLabel(String? runOn) => runOn == 'cloud'
    ? tr('클라우드 컴퓨터', 'Cloud computer')
    : tr('이 컴퓨터', 'This computer');

Future<void> openRun(BuildContext context, Workspace store, Json run) async {
  final chat = runConversation(run);
  if (chat == null) {
    notice(
      context,
      tr('이 실행의 대화를 찾을 수 없어요.', "Can't find the chat for this run."),
    );
    return;
  }
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => ChatPage(store: store, chat: chat),
    ),
  );
}

/// Runs [action], reporting failures in Korean; returns whether it worked.
Future<bool> attempt(
  BuildContext context,
  Future<void> Function() action, {
  String? done,
}) async {
  try {
    await action();
    if (done != null && context.mounted) notice(context, done);
    return true;
  } catch (failure) {
    if (context.mounted) notice(context, routineError(failure));
    return false;
  }
}

Future<void> runNow(BuildContext context, RoutineBook book, Json routine) =>
    attempt(
      context,
      () => book.runNow(field(routine, 'id')!),
      done: tr('지금 실행을 요청했어요.', 'Run requested.'),
    );

Future<void> toggle(BuildContext context, RoutineBook book, Json routine) {
  final enabled = routine['enabled'] == true;
  return attempt(
    context,
    () => book.setEnabled(field(routine, 'id')!, !enabled),
    done: enabled
        ? tr('루틴을 일시정지했어요.', 'Routine paused.')
        : tr('루틴을 다시 시작했어요.', 'Routine resumed.'),
  );
}

Future<bool> confirmDelete(
  BuildContext context,
  RoutineBook book,
  Json routine,
) async {
  final yes = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(
        tr(
          "'${field(routine, 'name') ?? '루틴'}' 루틴을 삭제할까요?",
          "Delete '${field(routine, 'name') ?? 'Routine'}'?",
        ),
      ),
      content: Text(
        tr(
          keepWords('앞으로 예약된 실행이 취소돼요. 지난 실행은 기록에서 볼 수 있어요.'),
          'Deleting this cancels future runs. Past runs stay in the history.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog, false),
          child: Text(tr('취소', 'Cancel')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(dialog).colorScheme.error,
          ),
          onPressed: () => Navigator.pop(dialog, true),
          child: Text(tr('삭제', 'Delete')),
        ),
      ],
    ),
  );
  if (yes != true || !context.mounted) return false;
  return attempt(context, () => book.delete(field(routine, 'id')!));
}

bool editable(Json routine) =>
    routine['target'] != 'room-goal' && field(routine, 'groupId') == null;

Future<void> edit(BuildContext context, RoutineBook book, Json routine) async {
  if (!editable(routine)) {
    notice(
      context,
      tr(
        '대화방 목표 루틴은 컴퓨터에서 편집해 주세요.',
        'Edit room goal routines on the computer.',
      ),
    );
    return;
  }
  await showRoutineEditor(context, book, routine: routine);
}

enum RoutineAction { run, toggle, edit, delete }

/// The overflow menu every routine row carries, in OpenMausBot's order.
class RoutineMenu extends StatelessWidget {
  const RoutineMenu({super.key, required this.book, required this.routine});
  final RoutineBook book;
  final Json routine;

  @override
  Widget build(BuildContext context) {
    final enabled = routine['enabled'] == true;
    final error = Theme.of(context).colorScheme.error;
    return PopupMenuButton<RoutineAction>(
      tooltip: tr('루틴 작업', 'Routine actions'),
      icon: const Icon(Icons.more_vert),
      onSelected: (action) => unawaited(switch (action) {
        RoutineAction.run => runNow(context, book, routine),
        RoutineAction.toggle => toggle(context, book, routine),
        RoutineAction.edit => edit(context, book, routine),
        RoutineAction.delete => confirmDelete(context, book, routine),
      }),
      itemBuilder: (_) => [
        PopupMenuItem(
          value: RoutineAction.run,
          child: ListTile(
            leading: const Icon(Icons.play_arrow_outlined),
            title: Text(tr('지금 실행', 'Run now')),
          ),
        ),
        if (canToggle(routine))
          PopupMenuItem(
            value: RoutineAction.toggle,
            child: ListTile(
              leading: Icon(
                enabled
                    ? Icons.pause_circle_outline
                    : Icons.play_circle_outline,
              ),
              title: Text(
                enabled ? tr('일시정지', 'Pause') : tr('다시 시작', 'Resume'),
              ),
            ),
          ),
        if (editable(routine))
          PopupMenuItem(
            value: RoutineAction.edit,
            child: ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(tr('편집', 'Edit')),
            ),
          ),
        PopupMenuItem(
          value: RoutineAction.delete,
          child: ListTile(
            leading: Icon(Icons.delete_outline, color: error),
            title: Text(tr('삭제', 'Delete'), style: TextStyle(color: error)),
          ),
        ),
      ],
    );
  }
}

/// One run receipt: status, when, how it started and how long it took;
/// expands to its report, error and the way into its thread.
class RunTile extends StatelessWidget {
  const RunTile({
    super.key,
    required this.store,
    required this.run,
    this.showName = false,
  });
  final Workspace store;
  final Json run;
  final bool showName;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = field(run, 'status');
    final at = instant(run['scheduledFor']) ?? instant(run['createdAt']);
    final duration = runDuration(run);
    final details = [
      if (showName) botName(store, field(run, 'botId')),
      if (!showName && at != null) stampText(at),
      triggerLabel(run),
      if (duration != null) durationText(duration),
      if (run['runOn'] == 'cloud') tr('클라우드', 'Cloud'),
    ].join(' · ');
    final output = field(run, 'output')?.trim() ?? '';
    final failure = field(run, 'error')?.trim() ?? '';
    final ask = field(run, 'attention')?.trim() ?? '';
    final chat = runConversation(run);
    return ExpansionTile(
      key: PageStorageKey('run-${run['id']}'),
      shape: const Border(),
      collapsedShape: const Border(),
      tilePadding: const EdgeInsets.symmetric(horizontal: 16),
      leading: Icon(statusIcon(status), color: _statusColor(scheme, status)),
      title: Text(
        showName
            ? '${field(run, 'routineName') ?? tr('루틴', 'Routine')}${at == null ? '' : ' · ${stampText(at)}'}'
            : at == null
            ? tr('실행', 'Run')
            : stampText(at),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(details),
      trailing: StatusBadge(status),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(56, 0, 16, 12),
      children: [
        // The tile keeps whether it is open under its key. The texts below
        // scroll, and a scroll view stores its offset under the nearest key,
        // so without one of their own they would read the tile's flag back
        // as an offset and fail to build.
        KeyedSubtree(
          key: PageStorageKey('run-${run['id']}-details'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (status == 'waiting')
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    ask.isEmpty
                        ? tr(
                            '이 실행이 내 응답을 기다리고 있어요.',
                            'This run is waiting for your reply.',
                          )
                        : ask,
                    style: TextStyle(color: scheme.tertiary),
                  ),
                ),
              if (output.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: SelectableText(output, minLines: 1, maxLines: 12),
                ),
              if (failure.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: SelectableText(
                    failure,
                    style: TextStyle(color: scheme.error),
                  ),
                ),
              if (output.isEmpty && failure.isEmpty && status != 'waiting')
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    tr('아직 결과가 없어요.', 'No results yet.'),
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
              if (chat != null)
                OutlinedButton.icon(
                  onPressed: () => openRun(context, store, run),
                  icon: const Icon(Icons.forum_outlined),
                  label: Text(tr('대화 열기', 'Open chat')),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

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
          child: Text(
            text,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}
