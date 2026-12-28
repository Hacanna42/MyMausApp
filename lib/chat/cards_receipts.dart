import 'dart:async';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../chat.dart';
import '../home/roster.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'cards_kit.dart';
import 'media.dart';

/// Opens another conversation from a card (a routine's run thread). The
/// chat screen may replace it; by default a [ChatPage] is pushed and the
/// original conversation is opened again on return.
void Function(
  BuildContext context,
  Workspace store,
  Conversation from,
  Conversation to,
)?
openTranscriptThread;

Future<void> openCardThread(
  BuildContext context,
  Workspace store,
  Conversation from,
  Conversation to, {
  HomeFeed? homeFeed,
}) async {
  if (openTranscriptThread case final open?) {
    return open(context, store, from, to);
  }
  final api = store.api;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => ChatPage(store: store, chat: to, homeFeed: homeFeed),
    ),
  );
  if (context.mounted && identical(api, store.api)) {
    unawaited(store.open(from).catchError((Object _) {}));
  }
}

// ---------------------------------------------------------------- compaction

class CompactionCard extends StatefulWidget {
  const CompactionCard({super.key, required this.compaction});
  final Json compaction;

  @override
  State<CompactionCard> createState() => _CompactionCardState();
}

class _CompactionCardState extends State<CompactionCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final summary = words(widget.compaction, 'summary');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CardChip(
          icon: Icons.compress,
          label: tr('대화를 정리했어요', 'Summarized earlier messages'),
          onTap: summary == null ? null : () => setState(() => _open = !_open),
        ),
        if (_open && summary != null)
          CardFrame(
            icon: Icons.notes,
            label: tr('앞부분 요약', 'Summary so far'),
            children: [
              SelectableText(summary),
              CardNote(
                tr(
                  '이전 대화는 이 요약으로 이어져요.',
                  'The chat continues from this summary.',
                ),
              ),
            ],
          ),
      ],
    );
  }
}

// --------------------------------------------------------------- routine run

enum RunTone { error, attention, active, plain }

String routineState(Json run) {
  switch (field(run, 'goalStatus')) {
    case 'needs-input':
      return tr('입력이 필요해요', 'Needs your input');
    case 'blocked':
      return tr('막혀서 멈췄어요', 'Got stuck and stopped');
    case 'limit-reached':
      return tr('한도에 도달했어요', 'Reached its limit');
    case 'paused':
      return tr('일시정지됐어요', 'Paused');
    case 'stopped':
      return tr('중지됐어요', 'Stopped');
    case 'failed':
      return tr('실패했어요', 'Failed');
  }
  return switch (field(run, 'status')) {
    'waiting' => tr('확인이 필요해요', 'Needs your review'),
    'completed' => tr('완료했어요', 'Done'),
    'failed' => tr('실패했어요', 'Failed'),
    'cancelled' => tr('취소됐어요', 'Canceled'),
    'missed' => tr('예정된 시간에 실행하지 못했어요', "Didn't run at the scheduled time"),
    'running' => tr('실행 중이에요', 'Running'),
    'queued' when run['deferredAt'] != null => tr(
      '대상이 바빠서 미뤄졌어요',
      'Postponed because the target was busy',
    ),
    _ => tr('대기 중이에요', 'Waiting to start'),
  };
}

RunTone routineTone(Json run) {
  final goal = field(run, 'goalStatus');
  final status = field(run, 'status');
  if (goal == 'blocked' || goal == 'failed') return RunTone.error;
  if (goal == null && (status == 'failed' || status == 'missed')) {
    return RunTone.error;
  }
  if (const {'needs-input', 'limit-reached', 'paused'}.contains(goal) ||
      status == 'waiting' ||
      (status == 'queued' && run['deferredAt'] != null)) {
    return RunTone.attention;
  }
  if (status == 'running' && goal == null) return RunTone.active;
  return RunTone.plain;
}

/// The conversation holding [threadId], among bots' main and task threads,
/// then rooms.
Conversation? threadConversation(
  Workspace store,
  String threadId,
  String title,
) {
  for (final MapEntry(key: id, value: bot) in store.bots.entries) {
    final threads = [
      field(bot, 'threadId'),
      for (final task in objects(bot['tasks'])) field(task, 'threadId'),
    ];
    if (threads.contains(threadId)) {
      return Conversation(id, threadId, title, room: false);
    }
  }
  for (final MapEntry(key: id, value: room) in store.rooms.entries) {
    if (field(room, 'threadId') == threadId) {
      return Conversation(id, threadId, title, room: true);
    }
  }
  return null;
}

class RoutineRunCard extends StatefulWidget {
  const RoutineRunCard({
    super.key,
    required this.store,
    required this.chat,
    required this.run,
  });
  final Workspace store;
  final Conversation chat;
  final Json run;

  @override
  State<RoutineRunCard> createState() => _RoutineRunCardState();
}

class _RoutineRunCardState extends State<RoutineRunCard> {
  bool _full = false;

  @override
  Widget build(BuildContext context) {
    final run = widget.run;
    final title = words(run, 'routineName') ?? tr('루틴', 'Routine');
    final tone = switch (routineTone(run)) {
      RunTone.error => cardRed,
      RunTone.attention => cardAmber,
      RunTone.active => moss,
      RunTone.plain => Theme.of(context).colorScheme.outline,
    };
    final summary = words(run, 'summary');
    final error = words(run, 'error');
    final threadId = words(run, 'executionThreadId');
    final target = threadId == null
        ? null
        : threadConversation(widget.store, threadId, title) ??
              // Finished runs are left out of the bot's thread list.
              (widget.chat.room
                  ? null
                  : Conversation(widget.chat.id, threadId, title, room: false));
    final scheduled = count(run, 'scheduledFor');
    return CardFrame(
      icon: Icons.event_repeat,
      label: tr('루틴 실행', 'Routine run'),
      tone: tone,
      children: [
        CardTitle(title),
        CardNote(
          [
            routineState(run),
            if (scheduled != null && scheduled > 0)
              tr('${stamp(scheduled)} 예정', 'Scheduled for ${stamp(scheduled)}'),
          ].join(' · '),
          color: tone,
          icon: routineTone(run) == RunTone.active
              ? Icons.play_circle_outline
              : null,
        ),
        if (summary != null) ...[
          const SizedBox(height: 6),
          Text(
            summary,
            maxLines: _full ? null : 6,
            overflow: _full ? null : TextOverflow.ellipsis,
          ),
          if (summary.split('\n').length > 6 || summary.length > 280)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => _full = !_full),
                child: Text(
                  _full
                      ? tr('접기', 'Show less')
                      : tr('보고서 전체 보기', 'Show full report'),
                ),
              ),
            ),
        ],
        if (error != null)
          CardNote(error, icon: Icons.error_outline, color: cardRed),
        if (target != null)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () =>
                  openCardThread(context, widget.store, widget.chat, target),
              icon: const Icon(Icons.forum_outlined),
              label: Text(
                field(run, 'goalStatus') == 'needs-input'
                    ? tr('검토하기', 'Review')
                    : tr('실행 기록 열기', 'Open run history'),
              ),
            ),
          ),
      ],
    );
  }
}

// ------------------------------------------------------------------ goal run

String goalState(String? status) => switch (status) {
  'working' => tr('진행 중이에요', 'In progress'),
  'completed' => tr('목표를 달성했어요', 'Goal reached'),
  'needs-input' => tr('입력이 필요해요', 'Needs your input'),
  'blocked' => tr('막혀서 멈췄어요', 'Got stuck and stopped'),
  'limit-reached' => tr('한도에 도달했어요', 'Reached its limit'),
  'paused' => tr('일시정지됐어요', 'Paused'),
  'stopped' => tr('중지됐어요', 'Stopped'),
  'failed' => tr('실패했어요', 'Failed'),
  _ => tr('상태를 알 수 없어요', 'Status unknown'),
};

class GoalRunCard extends StatelessWidget {
  const GoalRunCard({super.key, required this.run});
  final Json run;

  @override
  Widget build(BuildContext context) {
    final status = field(run, 'status');
    final tone = switch (status) {
      'failed' || 'blocked' => cardRed,
      'needs-input' || 'limit-reached' || 'paused' => cardAmber,
      'working' => moss,
      _ => Theme.of(context).colorScheme.outline,
    };
    final turns = count(run, 'turnCount');
    final max = count(run, 'maxTurns');
    return CardFrame(
      icon: Icons.flag_outlined,
      label: tr('팀 목표', 'Team goal'),
      tone: tone,
      children: [
        CardTitle(words(run, 'goal') ?? tr('목표', 'Goal')),
        CardNote(goalState(status), color: tone),
        CardNote(
          [
            if (words(run, 'coordinatorName') case final name?)
              tr('진행: $name', 'Led by $name'),
            if (turns != null)
              max == null
                  ? tr('$turns차례', turns == 1 ? '1 turn' : '$turns turns')
                  : tr('$turns/$max차례', '$turns/$max turns'),
          ].join(' · '),
        ),
        if (words(run, 'detail') case final detail?) CardNote(detail),
      ],
    );
  }
}

// ------------------------------------------------------------- claude update

final _safeInstance = RegExp(r'^[A-Za-z0-9_.-]+$');

/// The Claude instance a bot chat's turn ran on, or null when unknown/unsafe.
String? claudeInstance(Workspace store, Conversation chat) {
  if (chat.room) return null;
  final bot = store.bots[chat.id];
  final task = objects(
    bot?['tasks'],
  ).where((task) => field(task, 'threadId') == chat.thread).firstOrNull;
  final id =
      field(object(task?['modelSelection']), 'instanceId') ??
      field(object(bot?['modelSelection']), 'instanceId');
  if (id == null || id == '.' || id == '..' || !_safeInstance.hasMatch(id)) {
    return null;
  }
  return id;
}

enum _Update { ask, updating, updated, manual, failed }

class ClaudeUpdateCard extends StatefulWidget {
  const ClaudeUpdateCard({
    super.key,
    required this.store,
    required this.chat,
    required this.message,
  });
  final Workspace store;
  final Conversation chat;
  final Json message;

  @override
  State<ClaudeUpdateCard> createState() => _ClaudeUpdateCardState();
}

class _ClaudeUpdateCardState extends State<ClaudeUpdateCard> {
  late final String? _instance = claudeInstance(widget.store, widget.chat);
  late _Update _phase = _instance == null ? _Update.manual : _Update.ask;
  String? _version;
  String? _error;

  Future<void> _update() async {
    final api = widget.store.api;
    if (api == null || _instance == null) {
      setState(() => _phase = _Update.manual);
      return;
    }
    setState(() {
      _phase = _Update.updating;
      _error = null;
    });
    try {
      final result = await api
          .call(
            'POST',
            '/api/instances/${routeId(_instance)}/claude-update',
            body: {},
          )
          .timeout(const Duration(minutes: 3));
      if (mounted) {
        setState(() {
          _version = words(result, 'version');
          _phase = _Update.updated;
        });
      }
    } catch (failure) {
      if (mounted) {
        setState(() {
          _error = readable(failure);
          _phase = _Update.failed;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tool = object(widget.message['tool']);
    final problem =
        words(tool, 'summary') ??
        words(widget.message, 'text') ??
        tr('Claude Code를 업데이트해야 해요.', 'Claude Code needs an update.');
    return CardFrame(
      icon: Icons.system_update_alt,
      label: tr('Claude Code 업데이트', 'Claude Code update'),
      tone: switch (_phase) {
        _Update.updated => moss,
        _Update.failed => cardRed,
        _ => cardAmber,
      },
      children: [
        Text(problem),
        ...switch (_phase) {
          _Update.ask => [
            CardNote(
              tr(
                '이 모델을 쓰려면 Claude Code를 업데이트하세요. 이 화면에서 업데이트할 수 있어요.',
                'Update Claude Code here to use this model.',
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: widget.store.connected ? _update : null,
                  child: Text(tr('대신 업데이트하기', 'Update for me')),
                ),
                TextButton(
                  onPressed: () => setState(() => _phase = _Update.manual),
                  child: Text(tr('직접 할게요', "I'll handle it")),
                ),
              ],
            ),
          ],
          _Update.updating => [
            const SizedBox(height: 8),
            const LinearProgressIndicator(),
            CardNote(
              tr(
                'Claude Code를 업데이트하고 있어요… 1분쯤 걸릴 수 있어요.',
                'Updating Claude Code. It takes about a minute.',
              ),
            ),
          ],
          _Update.updated => [
            CardNote(
              tr(
                'Claude를 업데이트했어요${_version == null ? '' : ' — $_version'}. 메시지를 다시 보내 주세요.',
                'Claude is updated${_version == null ? '' : ' — $_version'}. Send your message again.',
              ),
              icon: Icons.check_circle_outline,
              color: moss,
            ),
          ],
          _Update.manual || _Update.failed => [
            if (_error != null)
              CardNote(_error!, icon: Icons.error_outline, color: cardRed),
            CardNote(
              tr(
                '컴퓨터의 터미널에서 아래 명령을 실행한 뒤 메시지를 다시 보내 주세요.',
                "Run this command in your computer's Terminal, then send your message again.",
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                const Expanded(
                  child: SelectableText(
                    'claude update',
                    style: TextStyle(fontFamily: 'monospace'),
                  ),
                ),
                const CopyButton(text: 'claude update', icon: Icons.copy),
              ],
            ),
            if (_phase == _Update.failed && _instance != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: widget.store.connected ? _update : null,
                  icon: const Icon(Icons.refresh),
                  label: Text(tr('다시 업데이트하기', 'Try updating again')),
                ),
              ),
          ],
        },
      ],
    );
  }
}

// -------------------------------------------------------------------- screen

class ScreenCard extends StatelessWidget {
  const ScreenCard({
    super.key,
    required this.store,
    required this.chat,
    required this.message,
  });
  final Workspace store;
  final Conversation chat;
  final Json message;

  @override
  Widget build(BuildContext context) => CardFrame(
    icon: Icons.desktop_windows_outlined,
    label: tr('컴퓨터 화면', 'Computer screen'),
    children: [
      // A page of messages leaves the picture out; it is fetched on its own.
      ScreenShot(store: store, chat: chat, message: message),
      if (words(message, 'text') case final text?) CardNote(text),
    ],
  );
}
