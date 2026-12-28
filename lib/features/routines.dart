import 'dart:async';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../section_tabs.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'routines_book.dart';
import 'routines_calendar.dart';
import 'routines_detail.dart';
import 'routines_editor.dart';
import 'routines_rules.dart';
import 'routines_widgets.dart';
import 'webhooks.dart';

/// Scheduled routines on the selected computer, grouped by the bot that runs
/// them, with webhook triggers and the latest runs underneath.
class RoutinesPage extends StatefulWidget {
  const RoutinesPage({
    super.key,
    required this.store,
    this.botId,
    this.book,
    this.api,
    this.embedded = false,
  });
  final Workspace store;
  final String? botId;
  final MausApi? api;
  final bool embedded;

  /// Shared book; the page makes (and disposes) its own when null.
  final RoutineBook? book;

  @override
  State<RoutinesPage> createState() => _RoutinesPageState();
}

class _RoutinesPageState extends State<RoutinesPage> {
  int _section = 0;
  RoutineBook? _own;
  RoutineBook get book =>
      widget.book ??
      (_own ??= RoutineBook(widget.store, call: widget.api?.call));

  @override
  void initState() {
    super.initState();
    if (!book.loaded) unawaited(book.load());
  }

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  void _open(String id) => unawaited(
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            RoutineDetailPage(book: book, store: widget.store, routineId: id),
      ),
    ),
  );

  void _create() =>
      unawaited(showRoutineEditor(context, book, botId: widget.botId));

  bool _belongsToBot(Json row) =>
      widget.botId == null ||
      (field(row, 'groupId') == null && field(row, 'botId') == widget.botId);

  /// Bot groups in the workspace's bot order; rooms and unknown bots after.
  List<(String, List<Json>)> _groups() {
    final groups = <String, List<Json>>{};
    for (final routine in soonestFirst(book.routines).where(_belongsToBot)) {
      final key = field(routine, 'groupId') != null
          ? 'room:${routine['groupId']}'
          : field(routine, 'botId') ?? '';
      (groups[key] ??= []).add(routine);
    }
    final order = [...widget.store.bots.keys];
    int rank(String key) {
      final index = order.indexOf(key);
      return index < 0
          ? order.length + (key.startsWith('room:') ? 0 : 1)
          : index;
    }

    final keys = groups.keys.toList()
      ..sort((a, b) => rank(a).compareTo(rank(b)));
    return [
      for (final key in keys)
        (ownerName(widget.store, groups[key]!.first), groups[key]!),
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: book,
    builder: (context, _) {
      final groups = _groups();
      final recent = newestFirst(
        book.runs,
      ).where(_belongsToBot).take(20).toList();
      final scoped = widget.botId != null;
      final name =
          field(widget.store.bots[widget.botId], 'name') ?? tr('봇', 'Bot');
      final refresh = IconButton(
        tooltip: tr('새로고침', 'Refresh'),
        onPressed: book.loading ? null : () => unawaited(book.load()),
        icon: const Icon(Icons.refresh),
      );
      final list = RefreshIndicator(
        onRefresh: book.load,
        child: ListView(
          primary: !widget.embedded,
          key: ValueKey(_section),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(bottom: widget.embedded ? 24 : 96),
          children: [
            if (book.loading && !book.loaded)
              const Padding(
                padding: EdgeInsets.all(48),
                child: Center(child: CircularProgressIndicator()),
              ),
            if (book.error case final error?)
              _Notice(
                icon: book.unavailable
                    ? Icons.update_outlined
                    : Icons.cloud_off_outlined,
                text: error,
                action: book.unavailable ? null : book.load,
              ),
            if (scoped || _section == 0) ...[
              if (book.loaded && groups.isEmpty)
                _Empty(
                  icon: Icons.event_repeat,
                  title: tr('아직 루틴이 없어요.', 'No routines yet.'),
                  body: tr(
                    keepWords('매일 아침 브리핑이나 매주 보고서처럼 반복되는 일을 봇에게 맡겨 보세요.'),
                    'Hand a bot the things you do again and again, like a morning briefing or a weekly report.',
                  ),
                  onCreate: _create,
                ),
              for (final (owner, routines) in groups) ...[
                SectionLabel(
                  scoped ? tr('일정', 'Schedules') : owner,
                  trailing: Text(
                    tr(
                      '${routines.length}개',
                      routines.length == 1
                          ? '1 routine'
                          : '${routines.length} routines',
                    ),
                  ),
                ),
                for (final routine in routines)
                  _RoutineCard(
                    book: book,
                    routine: routine,
                    onTap: () => _open(field(routine, 'id')!),
                  ),
              ],
            ],
            if (!scoped && _section == 2 && book.loaded)
              if (book.webhooksListed && book.webhooks.isEmpty)
                _Empty(
                  icon: Icons.webhook_outlined,
                  title: tr('아직 외부 연결이 없어요.', 'No webhooks yet.'),
                  body: tr(
                    keepWords(
                      canManageWebhooks(book)
                          ? '다른 서비스에서 연결 주소를 호출하면 봇이 작업을 시작해요.'
                          : '다른 서비스에서 연결 주소를 호출하면 봇이 작업을 시작해요. 연결 주소는 컴퓨터에서 만드세요.',
                    ),
                    canManageWebhooks(book)
                        ? 'The bot starts when another service calls the link.'
                        : 'The bot starts when another service calls the link. Set up the link on your computer.',
                  ),
                  createLabel: tr('새 외부 연결', 'New webhook'),
                  onCreate: canManageWebhooks(book)
                      ? () => unawaited(showWebhookEditor(context, book))
                      : null,
                )
              else
                ..._webhooks(context),
            if ((scoped || _section == 1) && recent.isNotEmpty) ...[
              if (scoped) SectionLabel(tr('최근 실행', 'Recent runs')),
              for (final run in recent)
                RunTile(store: widget.store, run: run, showName: true),
            ] else if (_section == 1 && book.loaded)
              _Empty(
                icon: Icons.history,
                title: tr('아직 실행 기록이 없어요.', 'No runs yet.'),
                body: tr(
                  keepWords('예약한 루틴이나 직접 실행한 루틴의 결과를 여기서 볼 수 있어요.'),
                  'See results from scheduled and manual runs here.',
                ),
              ),
          ],
        ),
      );
      if (widget.embedded) {
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  refresh,
                  // With none yet, the empty state below offers the one button.
                  if (!book.unavailable && groups.isNotEmpty)
                    FilledButton.tonalIcon(
                      onPressed: _create,
                      icon: const Icon(Icons.add),
                      label: Text(tr('새 루틴', 'New routine')),
                    ),
                ],
              ),
            ),
            Expanded(child: list),
          ],
        );
      }
      return Scaffold(
        appBar: AppBar(
          title: Text(
            scoped ? tr('$name 루틴', "$name's routines") : tr('루틴', 'Routines'),
          ),
          actions: [
            if (!scoped)
              IconButton(
                tooltip: tr('캘린더', 'Calendar'),
                onPressed: () => unawaited(
                  Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) =>
                          RoutineCalendarPage(book: book, store: widget.store),
                    ),
                  ),
                ),
                icon: const Icon(Icons.calendar_month_outlined),
              ),
            refresh,
          ],
        ),
        // With none yet, the empty state offers the one button instead.
        floatingActionButton:
            !scoped &&
                _section == 2 &&
                canManageWebhooks(book) &&
                book.webhooks.isNotEmpty
            ? FloatingActionButton.extended(
                onPressed: () => unawaited(showWebhookEditor(context, book)),
                icon: const Icon(Icons.add),
                label: Text(tr('새 외부 연결', 'New webhook')),
              )
            : book.unavailable || groups.isEmpty || (!scoped && _section != 0)
            ? null
            : FloatingActionButton.extended(
                onPressed: _create,
                icon: const Icon(Icons.add),
                label: Text(tr('새 루틴', 'New routine')),
              ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: scoped
                  ? list
                  : Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                          child: SectionTabs(
                            labels: [
                              tr('일정', 'Schedules'),
                              tr('실행 기록', 'Run history'),
                              tr('외부 연결', 'Webhooks'),
                            ],
                            selected: _section,
                            onSelected: (index) =>
                                setState(() => _section = index),
                          ),
                        ),
                        Expanded(child: list),
                      ],
                    ),
            ),
          ),
        ),
      );
    },
  );

  List<Widget> _webhooks(BuildContext context) {
    const note = '외부 연결은 컴퓨터에서만 관리할 수 있어요.';
    const noteEn = 'You can manage webhooks only on the computer.';
    final style = TextStyle(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    if (!book.webhooksListed) {
      return [
        SectionLabel(tr('외부 연결', 'Webhooks')),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
          child: Text(tr(keepWords(note), noteEn), style: style),
        ),
      ];
    }
    if (book.webhooks.isEmpty) return const [];
    return [
      SectionLabel(tr('외부 연결', 'Webhooks')),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
        child: Text(
          tr(
            keepWords(
              [
                '외부 서비스가 요청을 보내면 봇이 실행돼요.',
                if (!canManageWebhooks(book)) note,
              ].join(' '),
            ),
            [
              'A bot runs when an outside service sends a request.',
              if (!canManageWebhooks(book)) noteEn,
            ].join(' '),
          ),
          style: style,
        ),
      ),
      for (final hook in book.webhooks) _WebhookTile(book: book, hook: hook),
    ];
  }
}

class _RoutineCard extends StatelessWidget {
  const _RoutineCard({
    required this.book,
    required this.routine,
    required this.onTap,
  });
  final RoutineBook book;
  final Json routine;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = routine['enabled'] == true;
    final next = instant(routine['nextRunAt']);
    final status = routineStatus(field(routine, 'id') ?? '', book.runs);
    final finished =
        field(object(routine['schedule']), 'type') == 'once' &&
        !canToggle(routine);
    final details = [
      scheduleLabel(object(routine['schedule']), localZone: localTimeZone()),
      if (routine['runOn'] == 'cloud') placeLabel('cloud'),
    ].join(' · ');
    return Card(
      elevation: 0,
      color: raised(context),
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      field(routine, 'name') ?? tr('루틴', 'Routine'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: enabled
                            ? scheme.onSurface
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      details,
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (finished)
                          StatusBadge(null, label: tr('끝남', 'Finished'))
                        else if (!enabled)
                          StatusBadge(null, label: tr('일시정지됨', 'Paused')),
                        if (status != null) StatusBadge(status),
                        if (enabled && next != null)
                          Text(
                            tr(
                              '다음 ${stampText(next)}',
                              'Next: ${stampText(next)}',
                            ),
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.primary,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              RoutineMenu(book: book, routine: routine),
            ],
          ),
        ),
      ),
    );
  }
}

class _WebhookTile extends StatelessWidget {
  const _WebhookTile({required this.book, required this.hook});
  final RoutineBook book;
  final Json hook;

  Workspace get store => book.store;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final last = instant(hook['lastReceivedAt']);
    final count = millis(hook['deliveryCount']) ?? 0;
    final bot = field(hook, 'botId');
    final thread = field(hook, 'resultsThreadId');
    final enabled = hook['enabled'] == true;
    return Card(
      elevation: 0,
      color: raised(context),
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
        title: Text(
          field(hook, 'name') ?? tr('외부 연결', 'Webhook'),
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: enabled ? scheme.onSurface : scheme.onSurfaceVariant,
          ),
        ),
        subtitle: Text(
          [
            botName(store, bot),
            if (!enabled) tr('꺼짐', 'Off'),
            if (hook['verificationPending'] == true)
              tr('확인 대기 중', 'Waiting for verification'),
            last == null
                ? tr('받은 요청 없음', 'No requests yet')
                : tr(
                    '마지막 요청 ${stampText(last)}',
                    'Last request ${stampText(last)}',
                  ),
            if (count > 0)
              tr('$count회', count == 1 ? '1 request' : '$count requests'),
          ].join(' · '),
        ),
        trailing: canManageWebhooks(book)
            ? WebhookMenu(book: book, hook: hook)
            : bot != null && thread != null
            ? const Icon(Icons.chevron_right)
            : null,
        onTap: bot != null && thread != null
            ? () => unawaited(
                openRun(context, store, {
                  'botId': bot,
                  'threadId': thread,
                  'routineName': field(hook, 'name') ?? tr('외부 연결', 'Webhook'),
                }),
              )
            : null,
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final Future<void> Function()? action;

  @override
  Widget build(BuildContext context) => Card(
    elevation: 0,
    margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    color: raised(context),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Icon(icon, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(child: Text(text)),
          if (action case final retry?)
            TextButton(
              onPressed: () => unawaited(retry()),
              child: Text(tr('다시 시도', 'Retry')),
            ),
        ],
      ),
    ),
  );
}

/// An empty tab: what it holds and, for schedules, how to start one.
class _Empty extends StatelessWidget {
  const _Empty({
    required this.icon,
    required this.title,
    required this.body,
    this.onCreate,
    this.createLabel,
  });
  final IconData icon;
  final String title;
  final String body;
  final VoidCallback? onCreate;
  final String? createLabel;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 48, 32, 24),
    child: Column(
      children: [
        Icon(icon, size: 48, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: 12),
        Text(
          title,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Text(
          body,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        if (onCreate case final create?) ...[
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: create,
            icon: const Icon(Icons.add),
            label: Text(createLabel ?? tr('새 루틴 만들기', 'Create a routine')),
          ),
        ],
      ],
    ),
  );
}
