import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'transcript.dart';

/// The threads (tasks) of one bot or room: open, start, rename, pin, snooze,
/// archive and delete. [open] opens the chosen thread after the sheet closes.
/// From a home card, [onArrange] starts reordering the cards.
Future<void> showThreads(
  BuildContext context,
  Workspace store,
  Conversation chat,
  void Function(String thread) open, {
  bool fromHome = false,
  VoidCallback? onBotMenu,
  VoidCallback? onArrange,
}) async {
  final api = store.api;
  final choice = await showModalBottomSheet<_Choice>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheet) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: .7,
      maxChildSize: .95,
      builder: (sheet, scroll) => ListenableBuilder(
        listenable: store,
        builder: (sheet, _) => ThreadList(
          store: store,
          chat: chat,
          scroll: scroll,
          onOpen: (thread) =>
              Navigator.pop(sheet, (thread: thread, then: null)),
          onBotMenu: onBotMenu == null
              ? null
              : () => Navigator.pop(sheet, (thread: null, then: onBotMenu)),
          onArrange: onArrange == null
              ? null
              : () => Navigator.pop(sheet, (thread: null, then: onArrange)),
        ),
      ),
    ),
  );
  if (!context.mounted || !identical(api, store.api) || choice == null) return;
  if (choice.then case final then?) {
    then();
  } else if (choice.thread case final thread?
      when fromHome || thread != chat.thread) {
    open(thread);
  }
}

/// A thread to open, or what to do instead once the sheet is closed.
typedef _Choice = ({String? thread, VoidCallback? then});

class ThreadList extends StatefulWidget {
  const ThreadList({
    super.key,
    required this.store,
    required this.chat,
    required this.onOpen,
    this.scroll,
    this.onBotMenu,
    this.onArrange,
    this.showHeading = true,
  });
  final Workspace store;
  final Conversation chat;
  final ScrollController? scroll;
  final ValueChanged<String> onOpen;
  final VoidCallback? onBotMenu;
  final VoidCallback? onArrange;
  final bool showHeading;

  @override
  State<ThreadList> createState() => _ThreadsState();
}

class _ThreadsState extends State<ThreadList> {
  bool working = false;
  bool showArchived = false;

  Workspace get store => widget.store;
  Conversation get chat => widget.chat;

  Future<void> _run(Future<void> Function() action) async {
    if (working) return;
    setState(() => working = true);
    try {
      await action();
    } catch (failure) {
      if (mounted) notice(context, readable(failure));
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<String?> _ask(String title, String? initial, String action) => askText(
    context,
    title: title,
    initial: initial ?? '',
    hint: tr('스레드 제목', 'Thread title'),
    action: action,
    maxLength: null,
  );

  Future<void> _create() async {
    final title = await _ask(
      tr('새 스레드', 'New thread'),
      null,
      tr('만들기', 'Create'),
    );
    if (!mounted || title == null) return;
    await _run(() async {
      final thread = await store.createTask(chat, title: title);
      if (thread != null && mounted) widget.onOpen(thread);
    });
  }

  Future<void> _rename(Json task) async {
    final title = await _ask(
      tr('이름 바꾸기', 'Rename'),
      namedTaskTitle(task),
      tr('저장', 'Save'),
    );
    if (!mounted || title == null || title.isEmpty) return;
    await _run(
      () => store.updateTask(chat, field(task, 'threadId')!, {'title': title}),
    );
  }

  Future<void> _snooze(Json task) async {
    final preset = await showModalBottomSheet<SnoozePreset>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final preset in snoozePresets(
              DateTime.now(),
              snoozed: taskSnoozed(task),
            ))
              ListTile(
                leading: Icon(
                  preset.until == null
                      ? Icons.notifications_active_outlined
                      : Icons.snooze,
                ),
                title: Text(preset.label),
                onTap: () => Navigator.pop(sheet, preset),
              ),
          ],
        ),
      ),
    );
    if (preset == null) return;
    await _run(
      () => store.updateTask(chat, field(task, 'threadId')!, {
        'snoozedUntil': preset.until,
      }),
    );
  }

  Future<void> _archive(Json task, bool archive) async {
    final thread = field(task, 'threadId')!;
    final messenger = ScaffoldMessenger.of(context);
    await _run(() async {
      await store.updateTask(chat, thread, {
        'archivedAt': archive ? DateTime.now().millisecondsSinceEpoch : null,
      });
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            archive
                ? tr('스레드를 보관했어요.', 'Thread archived.')
                : tr('스레드를 보관함에서 꺼냈어요.', 'Thread moved out of the archive.'),
          ),
          action: SnackBarAction(
            label: tr('되돌리기', 'Undo'),
            onPressed: () => store
                .updateTask(chat, thread, {
                  'archivedAt': archive
                      ? null
                      : DateTime.now().millisecondsSinceEpoch,
                })
                .catchError((Object _) {}),
          ),
        ),
      );
    });
  }

  Future<void> _delete(Json task) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('스레드를 삭제할까요?', 'Delete this thread?')),
        content: Text(
          tr(
            '"${taskTitle(task)}"의 대화가 모두 지워지고 되돌릴 수 없어요.',
            'Everything in "${taskTitle(task)}" is deleted. You can\'t undo this.',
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
    if (sure != true) return;
    final thread = field(task, 'threadId')!;
    await _run(() async {
      await store.deleteTask(chat, thread);
      if (thread == chat.thread && mounted) {
        final next = field(store.entryFor(chat), 'threadId');
        if (next != null && next != thread) widget.onOpen(next);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final tasks = [
      for (final task in store.tasksFor(chat))
        if (field(task, 'threadId')?.isNotEmpty == true) task,
      if (store.entryFor(chat)?['tasks'] == null)
        {'threadId': chat.thread, 'title': chat.title},
    ];
    final mainThread = chat.room
        ? null
        : field(store.entryFor(chat), 'mainThreadId');
    final ordered = orderTasks(tasks, mainThread: mainThread);
    final open = ordered.where((t) => !taskArchived(t)).toList();
    final archived = ordered.where(taskArchived).toList();
    return Column(
      children: [
        if (widget.onBotMenu != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    chat.title,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
                if (widget.onArrange != null)
                  TextButton(
                    onPressed: widget.onArrange,
                    child: Text(tr('순서 편집', 'Edit order')),
                  ),
                IconButton(
                  tooltip: tr('봇 메뉴', 'Bot menu'),
                  onPressed: widget.onBotMenu,
                  icon: const Icon(Icons.more_horiz),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
          child: Row(
            children: [
              if (widget.showHeading)
                Expanded(
                  child: Text(
                    tr('스레드', 'Threads'),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                )
              else
                const Spacer(),
              if (working)
                const Padding(
                  padding: EdgeInsets.only(right: 10),
                  child: SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              FilledButton.tonalIcon(
                onPressed: working ? null : _create,
                icon: const Icon(Icons.add),
                label: Text(tr('새 스레드', 'New thread')),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            controller: widget.scroll,
            primary: false,
            children: [
              if (tasks.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    tr('이 대화에는 아직 스레드가 없어요.', 'This chat has no threads yet.'),
                  ),
                ),
              for (final task in open) _tile(task, tasks, mainThread),
              if (archived.isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.inventory_2_outlined),
                  title: Text(
                    tr(
                      '보관된 스레드 ${archived.length}개',
                      archived.length == 1
                          ? '1 archived thread'
                          : '${archived.length} archived threads',
                    ),
                  ),
                  trailing: Icon(
                    showArchived ? Icons.expand_less : Icons.expand_more,
                  ),
                  onTap: () => setState(() => showArchived = !showArchived),
                ),
              if (showArchived)
                for (final task in archived) _tile(task, tasks, mainThread),
            ],
          ),
        ),
      ],
    );
  }

  Widget _tile(Json task, List<Json> tasks, String? mainThread) {
    final thread = field(task, 'threadId')!;
    final current = thread == chat.thread;
    final isMain = thread == mainThread;
    final taskBusy = taskWorking(task);
    final scheme = Theme.of(context).colorScheme;
    final status = [
      if (isMain) tr('메인 스레드', 'Main thread'),
      if (taskBusy) tr('작업 중', 'Working'),
      if (task['unread'] == true) tr('읽지 않음', 'Unread'),
      if (taskSnoozed(task)) tr('다시 알림 대기', 'Snoozed'),
      if (task['closedBy'] != null) tr('완료됨', 'Done'),
      if (taskArchived(task)) tr('보관됨', 'Archived'),
    ].join(' · ');
    return ListTile(
      selected: current,
      leading: Icon(
        task['pinned'] == true
            ? Icons.push_pin
            : taskBusy
            ? Icons.autorenew
            : Icons.chat_bubble_outline,
        color: task['unread'] == true ? scheme.primary : null,
      ),
      title: Text(
        taskTitle(task),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: task['unread'] == true ? FontWeight.w800 : null,
        ),
      ),
      subtitle: status.isEmpty ? null : Text(status),
      onTap: () => widget.onOpen(thread),
      trailing: PopupMenuButton<String>(
        tooltip: tr('스레드 메뉴', 'Thread menu'),
        onSelected: (action) => switch (action) {
          'rename' => _rename(task),
          'pin' => _run(
            () => store.updateTask(chat, thread, {
              'pinned': task['pinned'] != true,
            }),
          ),
          'makeMain' =>
            store.abilities.botField('mainThreadChoice')
                ? _run(() => store.setMainThread(chat, thread))
                : showComputerOnly(context, tr('메인 스레드 지정', 'the main thread')),
          'snooze' => _snooze(task),
          'archive' => _archive(task, !taskArchived(task)),
          'delete' => _delete(task),
          _ => null,
        },
        itemBuilder: (_) => [
          PopupMenuItem(value: 'rename', child: Text(tr('이름 바꾸기', 'Rename'))),
          PopupMenuItem(
            value: 'pin',
            child: Text(
              task['pinned'] == true ? tr('고정 해제', 'Unpin') : tr('고정', 'Pin'),
            ),
          ),
          if (!chat.room) ...[
            if (!isMain)
              PopupMenuItem(
                value: 'makeMain',
                child: Text(tr('메인 스레드로 지정', 'Make main thread')),
              ),
            PopupMenuItem(
              value: 'snooze',
              enabled: !taskBusy,
              child: Text(tr('나중에 알림', 'Remind me later')),
            ),
            PopupMenuItem(
              value: 'archive',
              enabled: !taskBusy,
              child: Text(
                taskArchived(task)
                    ? tr('보관 해제', 'Unarchive')
                    : tr('보관', 'Archive'),
              ),
            ),
          ],
          PopupMenuItem(
            value: 'delete',
            enabled: canDeleteTask(tasks, task),
            child: Text(tr('삭제', 'Delete')),
          ),
        ],
      ),
    );
  }
}
