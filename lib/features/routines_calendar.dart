import 'dart:async';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart' show keepWords;
import '../workspace.dart';
import 'routines_book.dart';
import 'routines_detail.dart';
import 'routines_editor.dart';
import 'routines_rules.dart';
import 'routines_widgets.dart';

/// A week of routine runs: receipts for what ran and projections for what is
/// scheduled, one local day at a time.
class RoutineCalendarPage extends StatefulWidget {
  const RoutineCalendarPage({
    super.key,
    required this.book,
    required this.store,
    this.now,
  });
  final RoutineBook book;
  final Workspace store;
  final DateTime? now;

  @override
  State<RoutineCalendarPage> createState() => _RoutineCalendarPageState();
}

class _RoutineCalendarPageState extends State<RoutineCalendarPage> {
  late DateTime selected = _today;

  DateTime get _today {
    final now = widget.now ?? DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  void _shift(int days) => setState(
    () =>
        selected = DateTime(selected.year, selected.month, selected.day + days),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.book,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final book = widget.book;
      final zone = localTimeZone();
      final now = widget.now ?? DateTime.now();
      final week = weekOf(selected);
      final counts = [
        for (final day in week)
          calendarItems(
            book.routines,
            book.runs,
            day,
            now: now,
            localZone: zone,
          ).length,
      ];
      final items = calendarItems(
        book.routines,
        book.runs,
        selected,
        now: now,
        localZone: zone,
      );
      return Scaffold(
        appBar: AppBar(
          title: Text(monthYearText(selected)),
          actions: [
            TextButton(
              onPressed: selected == _today
                  ? null
                  : () => setState(() => selected = _today),
              child: Text(tr('오늘', 'Today')),
            ),
            IconButton(
              tooltip: tr('새 루틴', 'New routine'),
              onPressed: () => unawaited(showRoutineEditor(context, book)),
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        body: Column(
          children: [
            GestureDetector(
              onHorizontalDragEnd: (drag) {
                final speed = drag.primaryVelocity ?? 0;
                if (speed.abs() > 200) _shift(speed < 0 ? 7 : -7);
              },
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: tr('지난주', 'Last week'),
                      onPressed: () => _shift(-7),
                      icon: const Icon(Icons.chevron_left),
                    ),
                    for (final (index, day) in week.indexed)
                      Expanded(
                        child: _DayCell(
                          day: day,
                          count: counts[index],
                          selected: day == selected,
                          today: day == _today,
                          onTap: () => setState(() => selected = day),
                        ),
                      ),
                    IconButton(
                      tooltip: tr('다음 주', 'Next week'),
                      onPressed: () => _shift(7),
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
              child: Row(
                children: [
                  Text(
                    dayText(selected, now: now),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (isNearDay(selected, now: now))
                    Text(
                      '  ${monthDayText(selected)}',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                ],
              ),
            ),
            Expanded(
              child: book.loading && !book.loaded
                  ? const Center(child: CircularProgressIndicator())
                  : book.error != null && !book.loaded
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(book.error!, textAlign: TextAlign.center),
                      ),
                    )
                  : items.isEmpty
                  ? Center(
                      child: Text(
                        tr(
                          keepWords('이날 예정된 루틴이 없어요.'),
                          'No routines scheduled for this day.',
                        ),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: book.load,
                      child: ListView(
                        padding: const EdgeInsets.only(bottom: 24),
                        children: [
                          for (final item in items)
                            _ItemTile(
                              item: item,
                              book: book,
                              store: widget.store,
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      );
    },
  );
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.day,
    required this.count,
    required this.selected,
    required this.today,
    required this.onTap,
  });
  final DateTime day;
  final int count;
  final bool selected;
  final bool today;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = selected ? scheme.onPrimary : scheme.onSurface;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: selected ? scheme.primary : null,
            borderRadius: BorderRadius.circular(14),
            border: today && !selected
                ? Border.all(color: scheme.primary)
                : null,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                weekdayNames[day.weekday % 7],
                style: TextStyle(
                  fontSize: 12,
                  color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '${day.day}',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < count.clamp(0, 3); i++)
                    Container(
                      width: 5,
                      height: 5,
                      margin: const EdgeInsets.symmetric(horizontal: 1),
                      decoration: BoxDecoration(
                        color: selected ? scheme.onPrimary : scheme.primary,
                        shape: BoxShape.circle,
                      ),
                    ),
                  if (count == 0) const SizedBox(height: 5),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ItemTile extends StatelessWidget {
  const _ItemTile({
    required this.item,
    required this.book,
    required this.store,
  });
  final CalendarItem item;
  final RoutineBook book;
  final Workspace store;

  @override
  Widget build(BuildContext context) {
    final run = item.run;
    final routine = item.routine;
    final status = field(run, 'status');
    final name =
        field(routine, 'name') ??
        field(run, 'routineName') ??
        tr('삭제된 루틴', 'Deleted routine');
    final owner = routine != null
        ? ownerName(store, routine)
        : botName(store, field(run, 'botId'));
    return ListTile(
      leading: SizedBox(
        width: appLanguage == AppLanguage.en ? 68 : 48,
        child: Text(
          clockText(item.at),
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [owner, if (run != null) triggerLabel(run)].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: StatusBadge(status),
      onTap: () {
        if (run != null && runConversation(run) != null) {
          unawaited(openRun(context, store, run));
        } else if (field(routine, 'id') case final id?) {
          unawaited(
            Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) =>
                    RoutineDetailPage(book: book, store: store, routineId: id),
              ),
            ),
          );
        }
      },
    );
  }
}
