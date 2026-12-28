import 'dart:async';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../chat/model_sheet.dart' show selectionLabel;
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'routines_book.dart';
import 'routines_rules.dart';
import 'routines_widgets.dart';

/// One routine: what it does, when it runs next, its actions and its runs.
class RoutineDetailPage extends StatelessWidget {
  const RoutineDetailPage({
    super.key,
    required this.book,
    required this.store,
    required this.routineId,
  });
  final RoutineBook book;
  final Workspace store;
  final String routineId;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: book,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final routine = book.routine(routineId);
      if (routine == null) {
        return Scaffold(
          appBar: AppBar(title: Text(tr('루틴', 'Routine'))),
          body: Center(
            child: Text(tr('이 루틴은 삭제됐어요.', 'This routine was deleted.')),
          ),
        );
      }
      final runs = book.runsOf(routineId);
      return Scaffold(
        appBar: AppBar(
          title: Text(field(routine, 'name') ?? tr('루틴', 'Routine')),
          actions: [RoutineMenu(book: book, routine: routine)],
        ),
        body: RefreshIndicator(
          onRefresh: book.load,
          child: ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              _Summary(store: store, book: book, routine: routine, runs: runs),
              SectionLabel(
                tr('실행 기록', 'Run history'),
                trailing: Text(
                  tr(
                    '${runs.length}회',
                    runs.length == 1 ? '1 run' : '${runs.length} runs',
                  ),
                ),
              ),
              if (runs.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                  child: Text(
                    tr(
                      keepWords(
                        '아직 실행 기록이 없어요. 루틴이 예약 시간에 시작되거나 ‘지금 실행’을 누르면 여기에 기록돼요.',
                      ),
                      "No runs yet. You'll see them here after a scheduled run or after tapping Run now.",
                    ),
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
              for (final run in runs) RunTile(store: store, run: run),
            ],
          ),
        ),
      );
    },
  );
}

class _Summary extends StatelessWidget {
  const _Summary({
    required this.store,
    required this.book,
    required this.routine,
    required this.runs,
  });
  final Workspace store;
  final RoutineBook book;
  final Json routine;
  final List<Json> runs;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = routine['enabled'] == true;
    final next = instant(routine['nextRunAt']);
    final timeout = millis(routine['timeoutMinutes']);
    final status = routineStatus(field(routine, 'id') ?? '', runs);
    final prompt = field(routine, 'prompt')?.trim() ?? '';
    final rows = <(IconData, String, String)>[
      (
        field(routine, 'groupId') == null
            ? Icons.smart_toy_outlined
            : Icons.groups_outlined,
        field(routine, 'groupId') == null
            ? tr('맡은 봇', 'Bot')
            : tr('대화방', 'Room'),
        ownerName(store, routine),
      ),
      (
        Icons.event_repeat,
        tr('일정', 'Schedule'),
        scheduleLabel(object(routine['schedule']), localZone: localTimeZone()),
      ),
      (
        Icons.schedule,
        tr('다음 실행', 'Next run'),
        !enabled
            ? tr('일시정지됨', 'Paused')
            : next == null
            ? tr('예정 없음', 'None scheduled')
            : stampText(next),
      ),
      (
        Icons.computer_outlined,
        tr('실행 위치', 'Runs on'),
        placeLabel(field(routine, 'runOn')),
      ),
      (
        Icons.timer_outlined,
        tr('멈추기', 'Time limit'),
        timeout == null
            ? noLimitText(book.runLimits, room: routine['groupId'] != null)
            : tr(
                '${durationText(Duration(minutes: timeout))} 뒤',
                durationText(Duration(minutes: timeout)),
              ),
      ),
    ];
    if (selectionLabel(store, object(routine['modelSelection']))
        case final model?) {
      rows.add((Icons.tune_outlined, tr('모델', 'Model'), model));
    }
    return Card(
      elevation: 0,
      color: raised(context),
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (!enabled) StatusBadge(null, label: tr('일시정지됨', 'Paused')),
                if (status != null) StatusBadge(status),
              ],
            ),
            for (final (icon, label, value) in rows)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(icon, size: 20, color: scheme.primary),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 72,
                      child: Text(
                        label,
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        value,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            if (prompt.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(
                tr('할 일', 'What to do'),
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 4),
              SelectableText(prompt, minLines: 1, maxLines: 8),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => unawaited(runNow(context, book, routine)),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(tr('지금 실행', 'Run now')),
                ),
                if (canToggle(routine))
                  OutlinedButton.icon(
                    onPressed: () => unawaited(toggle(context, book, routine)),
                    icon: Icon(
                      enabled ? Icons.pause : Icons.play_circle_outline,
                    ),
                    label: Text(
                      enabled ? tr('일시정지', 'Pause') : tr('다시 시작', 'Resume'),
                    ),
                  ),
                if (editable(routine))
                  OutlinedButton.icon(
                    onPressed: () => unawaited(edit(context, book, routine)),
                    icon: const Icon(Icons.edit_outlined),
                    label: Text(tr('편집', 'Edit')),
                  ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                  ),
                  onPressed: () async {
                    final navigator = Navigator.of(context);
                    if (await confirmDelete(context, book, routine)) {
                      navigator.maybePop();
                    }
                  },
                  icon: const Icon(Icons.delete_outline),
                  label: Text(tr('삭제', 'Delete')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
