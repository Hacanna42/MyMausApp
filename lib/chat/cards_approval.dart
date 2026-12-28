import 'dart:convert';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'cards_kit.dart';
import 'cards_question.dart';
import 'message_row.dart' show senderName;

/// How an option card reads, mirroring OpenMausBot's `CardPresentation`.
enum CardLayout { outbound, approval, standard }

typedef OutboundCall = ({String? app, String label});
typedef CardOutcome = ({String text, bool? positive});

const _peerTools = {'ask_bot', 'delegate_bot', 'post_to_room'};
const _refusals = {'deny', 'cancel', 'dismiss', 'skip'};
const _summaryLimit = 140;

bool cardPending(Json card) =>
    words(card, 'requestId') != null &&
    field(card, 'answered') == null &&
    !flag(card, 'dismissed') &&
    !flag(card, 'expired');

bool isRefusal(String choice) =>
    _refusals.contains(choice.trim().toLowerCase());

List<String> cardOptions(Json card) => strings(card['options']);

/// The respond behaviour for [choice]: a question's choice is its answer.
String behaviorFor(Json card, String choice) {
  if (field(card, 'tool') == null) return 'answer';
  return isRefusal(choice) ? 'deny' : 'allow';
}

CardLayout cardLayout(Json card) {
  final tool = field(card, 'tool');
  if (object(card['outboundRequest']) != null) return CardLayout.outbound;
  if (object(card['teamMemoryRequest']) != null ||
      object(card['skillRequest']) != null ||
      card['requestType'] == 'question') {
    return CardLayout.standard;
  }
  if (card['requestType'] == 'permission' || _peerTools.contains(tool)) {
    return CardLayout.approval;
  }
  if (tool != null &&
      cardOptions(card).any((option) => option.toLowerCase() == 'allow')) {
    return CardLayout.approval;
  }
  return CardLayout.standard;
}

/// The calls an outbound card covers: the computer's list, else the subtitle.
List<OutboundCall> outboundCalls(Json card) {
  final request = object(card['outboundRequest']);
  if (request == null) return const [];
  final listed = objects(request['calls']);
  if (listed.isNotEmpty) {
    return [
      for (final call in listed)
        (app: words(call, 'app'), label: field(call, 'label') ?? ''),
    ];
  }
  final calls = <OutboundCall>[];
  for (final block in (field(card, 'subtitle') ?? '').split('\n\n')) {
    final heading = block.split('\n').first.trim();
    if (heading.isEmpty) return const [];
    final at = heading.indexOf(' · ');
    if (at < 0) {
      calls.add((app: null, label: heading));
      continue;
    }
    final app = heading.substring(0, at).trim();
    final label = heading.substring(at + 3).trim();
    if (app.isEmpty || label.isEmpty) return const [];
    calls.add((app: app, label: label));
  }
  return calls;
}

/// The one app an outbound card sends to, or null when several or unknown.
String? outboundApp(List<OutboundCall> calls) {
  if (calls.isEmpty || calls.any((call) => call.app == null)) return null;
  final apps = calls.map((call) => call.app).toSet();
  return apps.length == 1 ? apps.first : null;
}

/// Each distinct call once, "×N" when repeated, at most three named.
String collapseCalls(List<OutboundCall> calls, {required bool namingApps}) {
  final counts = <OutboundCall, int>{};
  for (final call in calls) {
    counts[call] = (counts[call] ?? 0) + 1;
  }
  final parts = counts.entries.take(3).map((entry) {
    final call = entry.key;
    final name = namingApps ? [?call.app, call.label].join(' · ') : call.label;
    return entry.value > 1 ? '$name ×${entry.value}' : name;
  }).toList();
  final hidden = counts.length - parts.length;
  final line = parts.join(', ');
  return hidden > 0 ? tr('$line 외 $hidden개', '$line and $hidden more') : line;
}

/// The first non-empty line, cut at 140 characters.
String firstLine(String text) {
  final line = text
      .split('\n')
      .map((line) => line.trim())
      .firstWhere((line) => line.isNotEmpty, orElse: () => '');
  if (line.length <= _summaryLimit) return line;
  return '${line.substring(0, _summaryLimit - 1).trim()}…';
}

String cardHeadline(Json card) {
  if (cardLayout(card) != CardLayout.outbound) {
    return words(card, 'title') ?? tr('확인이 필요해요', 'Needs your review');
  }
  final app = outboundApp(outboundCalls(card));
  final tool = field(object(card['outboundRequest']), 'tool') ?? '';
  if (tool.toLowerCase().contains('runcode')) {
    return app == null
        ? tr('코드를 실행할까요?', 'Run this code?')
        : tr('$app에서 코드를 실행할까요?', 'Let $app run this code?');
  }
  return app == null
      ? tr('대신 보낼까요?', 'Send this for you?')
      : tr('$app(으)로 보낼까요?', 'Send to $app?');
}

String cardSummary(Json card) {
  final subtitle = field(card, 'subtitle') ?? '';
  return switch (cardLayout(card)) {
    CardLayout.outbound => () {
      final calls = outboundCalls(card);
      return collapseCalls(calls, namingApps: outboundApp(calls) == null);
    }(),
    CardLayout.approval => firstLine(subtitle),
    CardLayout.standard => subtitle.trim(),
  };
}

bool cardHasDetails(Json card) {
  final full = (field(card, 'subtitle') ?? '').trim();
  if (full.isEmpty) return false;
  return switch (cardLayout(card)) {
    CardLayout.outbound => true,
    CardLayout.approval => full != cardSummary(card),
    CardLayout.standard => false,
  };
}

bool showsHeldNote(Json card) {
  if (words(card, 'held') == null) return false;
  final layout = cardLayout(card);
  if (layout == CardLayout.outbound) return false;
  if (cardPending(card)) return true;
  return layout == CardLayout.standard && field(card, 'heldCode') == null;
}

/// The option "allow" means: the one named Allow, else the first that is
/// not a refusal.
String? allowChoice(Json card) {
  final options = cardOptions(card);
  for (final option in options) {
    if (option.trim().toLowerCase() == 'allow') return option;
  }
  for (final option in options) {
    if (!isRefusal(option) && !_isAlways(option)) return option;
  }
  return null;
}

bool _isAlways(String option) =>
    option.trim().toLowerCase().startsWith('always');

/// Whether "always allow" can be offered: pending, a remembered grant key,
/// a bot's own chat (rooms cannot hold grants) and an allow choice.
bool offersAlwaysAllow(Json card, Conversation chat) =>
    cardPending(card) &&
    words(card, 'allowKey') != null &&
    !chat.room &&
    allowChoice(card) != null;

/// How long an allow holds beyond this one request.
enum AllowScope { turn, session, command, always }

/// The wider allows a pending card offers, narrowest first. The computer
/// marks each card with the ones it would keep.
List<AllowScope> allowScopes(
  Json card,
  Conversation chat, {
  required bool commands,
}) {
  if (!cardPending(card) ||
      allowChoice(card) == null ||
      object(card['skillRequest']) != null) {
    return const [];
  }
  final always = offersAlwaysAllow(card, chat);
  return [
    if (flag(card, 'allowTurn')) AllowScope.turn,
    if (!always && flag(card, 'allowSession')) AllowScope.session,
    if (!always &&
        commands &&
        words(object(card['commandAllowlist']), 'command') != null)
      AllowScope.command,
    if (always) AllowScope.always,
  ];
}

String allowScopeLabel(AllowScope scope) => switch (scope) {
  AllowScope.turn => tr('이번 작업 동안 허용', 'Allow for this task'),
  AllowScope.session => tr('이 세션 동안 허용', 'Allow for this session'),
  AllowScope.command => tr('이 명령 항상 허용', 'Always allow this command'),
  AllowScope.always => tr('항상 허용', 'Always allow'),
};

String allowScopeHint(AllowScope scope, Json card) => switch (scope) {
  AllowScope.turn => tr(
    '지금 하는 작업이 끝날 때까지 이 도구를 묻지 않고 써요.',
    'Uses this tool without asking until the current task ends.',
  ),
  AllowScope.session => tr(
    '봇의 세션이 끝날 때까지 이런 작업을 다시 묻지 않아요. 저장하지는 않아요.',
    "Doesn't ask about this again until the bot's session ends. Nothing is saved.",
  ),
  AllowScope.command => switch (words(
    object(card['commandAllowlist']),
    'cwd',
  )) {
    final cwd? => tr(
      '똑같은 명령을 $cwd 폴더에서 실행할 때는 승인 없이 실행해요.',
      'Runs this exact command in $cwd without approval.',
    ),
    null => tr(
      '똑같은 명령은 승인 없이 실행해요.',
      'Runs this exact command without approval.',
    ),
  },
  AllowScope.always => tr(
    '같은 도구를 다시 쓸 때는 승인 없이 실행해요.',
    'Future uses of this tool run without approval.',
  ),
};

/// The hash a skill approval echoes, only when the full text can be shown.
String? reviewedSha256(Json card) {
  final skill = object(card['skillRequest']);
  final hash = field(skill, 'sha256');
  if (skill == null || hash == null || words(skill, 'preview') == null) {
    return null;
  }
  return RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hash) ? hash : null;
}

/// What a settled card says happened, or null while it is still open.
CardOutcome? cardOutcome(Json card) {
  if (flag(card, 'expired')) {
    return (
      text: tr(
        '요청이 만료돼 답할 수 없어요.',
        'The request expired before you could answer.',
      ),
      positive: null,
    );
  }
  if (autoApplied(card)) {
    return flag(card, 'undone')
        ? (text: tr('되돌렸어요.', 'Undone.'), positive: null)
        : (
            text: tr(
              '묻지 않고 바로 적용된 변경이에요.',
              'This change applied without asking.',
            ),
            positive: true,
          );
  }
  final stored = field(card, 'answered');
  if (stored == null) {
    return flag(card, 'dismissed')
        ? (text: tr('닫은 요청이에요.', 'This request was closed.'), positive: null)
        : null;
  }
  final value = stored.trim().toLowerCase();
  switch (value) {
    case 'unavailable':
      return (
        text: tr(
          '요청이 이미 끝나 실행을 건너뛰었어요.',
          "The request ended before the action ran.",
        ),
        positive: null,
      );
    case 'answer':
      final said = answerWithoutPreamble(field(card, 'answeredText') ?? '');
      return (
        text: said.trim().isEmpty ? tr('답했어요.', 'Answered.') : said.trim(),
        positive: true,
      );
    case 'timeout' || 'timedout' || 'timed-out' || 'timed_out':
      return (
        text: tr('응답 시간이 지나 거절됐어요.', 'Denied because time ran out.'),
        positive: false,
      );
    case 'stopped' || 'interrupted' || 'cancelled' || 'canceled':
      return (
        text: tr('작업이 멈춰서 닫혔어요.', 'Closed because the task stopped.'),
        positive: false,
      );
  }
  final options = cardOptions(card);
  final bool positive;
  if (const {'allow', 'allowed', 'approve', 'approved'}.contains(value)) {
    positive = true;
  } else if (const {'deny', 'denied', 'reject', 'rejected'}.contains(value)) {
    positive = false;
  } else {
    final option = options
        .where((option) => option.toLowerCase() == value)
        .firstOrNull;
    if (option == null) return (text: stored, positive: null);
    positive = !isRefusal(option);
  }
  if (object(card['teamMemoryRequest']) != null ||
      field(card, 'tool') == 'propose_team_memory') {
    return positive
        ? (text: tr('팀 기억에 저장했어요.', 'Saved to team memory.'), positive: true)
        : (text: tr('건너뛰었어요.', 'Skipped.'), positive: false);
  }
  if (cardLayout(card) == CardLayout.standard) {
    final chosen = options
        .where((option) => isRefusal(option) != positive)
        .firstOrNull;
    final plain = positive ? 'allow' : 'deny';
    if (chosen != null && chosen.toLowerCase() != plain) {
      return (text: chosen, positive: positive);
    }
  }
  return positive
      ? (text: tr('허용했어요.', 'Allowed.'), positive: true)
      : (text: tr('거절했어요.', 'Denied.'), positive: false);
}

/// The answers in a question card's reply, "Opus, Monday", else its first line.
String answerGist(String said) {
  final answers = [
    for (final line in said.split('\n'))
      if (line.startsWith('A: ') && line.substring(3).trim().isNotEmpty)
        line.substring(3).trim(),
  ];
  return answers.isEmpty ? firstLine(said) : answers.join(', ');
}

/// What a settled card's folded line says: what happened, then what it was
/// about, such as "허용했어요 · git push origin main".
String settledTitle(Json card, CardOutcome outcome, {String? said}) {
  final answered = field(card, 'answered')?.trim().toLowerCase();
  final verb = switch (answered) {
    _ when flag(card, 'expired') => tr('시간이 지나 닫혔어요', 'Expired'),
    null => tr('닫은 요청이에요', 'Closed'),
    'answer' => tr('답했어요', 'Answered'),
    'unavailable' => tr('실행되지 않았어요', "Didn't run"),
    'timeout' ||
    'timedout' ||
    'timed-out' ||
    'timed_out' => tr('시간이 지나 거절됐어요', 'Denied, time ran out'),
    'stopped' ||
    'interrupted' ||
    'cancelled' ||
    'canceled' => tr('작업이 멈춰 닫혔어요', 'Closed, the task stopped'),
    _ => switch (outcome.text.trim().toLowerCase()) {
      'approve' => tr('승인했어요', 'Approved'),
      'reject' => tr('거절했어요', 'Rejected'),
      'skip' => tr('건너뛰었어요', 'Skipped'),
      'cancel' => tr('취소했어요', 'Cancelled'),
      'dismiss' => tr('닫았어요', 'Dismissed'),
      'always allow' => tr('항상 허용했어요', 'Always allowed'),
      _ when cardOptions(card).contains(outcome.text) => tr(
        '${optionLabel(outcome.text)} 선택',
        'Chose ${optionLabel(outcome.text)}',
      ),
      _ => outcome.text.replaceFirst(RegExp(r'\.$'), ''),
    },
  };
  final reply = answerWithoutPreamble(
    said ?? field(card, 'answeredText') ?? '',
  ).trim();
  final summary = cardSummary(card);
  final subject = switch (cardLayout(card)) {
    _ when answered == 'answer' && reply.isNotEmpty => answerGist(reply),
    CardLayout.standard => cardHeadline(card),
    _ => summary.isEmpty ? cardHeadline(card) : summary,
  };
  return '$verb · $subject';
}

/// Why the bot asks, in its own words: the description it gave the command
/// it wants to run, read from the tool call the card answers.
String? approvalReason(Json card, Json message, Iterable<Json> rows) {
  final parent = field(message, 'parentId');
  if (parent == null) return null;
  final row = rows.where((row) => field(row, 'id') == parent).firstOrNull;
  if (row == null || row['kind'] != 'activity') return null;
  final Object? input;
  try {
    input = jsonDecode(field(object(row['tool']), 'input') ?? '');
  } on FormatException {
    return null;
  }
  if (input is! Map) return null;
  final call = input['input'] is Map ? input['input'] as Map : input;
  final reason = call['description'];
  if (reason is! String || reason.trim().isEmpty) return null;
  final command = words(object(card['commandAllowlist']), 'command');
  if (command != null && call['command'] != command) return null;
  return reason.trim();
}

/// A change the computer applied on its own, such as a skill its automatic
/// conversation review wrote: a record of what happened, which nobody was
/// asked to allow.
bool autoApplied(Json card) =>
    flag(card, 'autoApplied') &&
    field(card, 'answered') == 'allow' &&
    words(card, 'held') == null;

/// The one line an applied change reads as.
String appliedLine(Json card) {
  final skill = object(card['skillRequest']);
  if (skill != null) {
    final name = words(skill, 'name') ?? cardHeadline(card);
    return switch (field(skill, 'action')) {
      'create' => tr('새 스킬을 익혔어요 · $name', 'Learned a new skill · $name'),
      'enable' => tr('스킬을 켰어요 · $name', 'Turned on a skill · $name'),
      'disable' => tr('스킬을 껐어요 · $name', 'Turned off a skill · $name'),
      'delete' => tr('스킬을 지웠어요 · $name', 'Removed a skill · $name'),
      _ => tr('스킬을 발전시켰어요 · $name', 'Improved a skill · $name'),
    };
  }
  if (object(card['teamMemoryRequest']) != null) {
    final title = (field(card, 'subtitle') ?? '').split(' — ').first.trim();
    return tr('팀 기억에 저장했어요 · $title', 'Saved to team memory · $title');
  }
  final title = cardHeadline(card);
  return tr('바로 적용했어요 · $title', 'Applied · $title');
}

/// One line for several applied changes in a row.
String appliedSummary(List<Json> cards) {
  if (cards.length == 1) return appliedLine(cards.single);
  final count = cards.length;
  final skills = [
    for (final card in cards) ?words(object(card['skillRequest']), 'name'),
  ];
  if (skills.length < count) {
    return tr('변경 $count건을 바로 적용했어요', 'Applied $count changes');
  }
  final names = skills.take(2).join(', ');
  final listed = count > 2
      ? tr('$names 외 ${count - 2}개', '$names and ${count - 2} more')
      : names;
  final actions = {
    for (final card in cards) field(object(card['skillRequest']), 'action'),
  };
  return switch (actions.length == 1 ? actions.single : null) {
    'create' => tr(
      '새 스킬 $count개를 익혔어요 · $listed',
      'Learned $count new skills · $listed',
    ),
    'update' => tr(
      '스킬 $count개를 발전시켰어요 · $listed',
      'Improved $count skills · $listed',
    ),
    _
        when actions.every(
          (action) => action == 'create' || action == 'update',
        ) =>
      tr(
        '스킬 $count개를 익히고 발전시켰어요 · $listed',
        'Learned and improved $count skills · $listed',
      ),
    _ => tr('스킬 $count개를 바꿨어요 · $listed', 'Changed $count skills · $listed'),
  };
}

/// Where a skill change came from, in words: the server sends
/// "learn:" plus the request, or "learn:automatic review of this conversation".
String skillSource(Json? skill) {
  final source = words(skill, 'source');
  if (source == null) return tr('알 수 없음', 'unknown');
  final request = source.startsWith('learn:')
      ? source.substring('learn:'.length).trim()
      : source;
  return switch (request) {
    'automatic review of this conversation' => tr(
      '대화를 마친 뒤 자동 검토',
      'Automatic review after the conversation',
    ),
    'conversation' || '' => tr('이 대화', 'This conversation'),
    _ => request,
  };
}

/// Whether an applied skill or team memory change can still be taken back.
bool canUndoApplied(Json card) {
  if (flag(card, 'undone') || words(card, 'requestId') == null) return false;
  final skill = object(card['skillRequest']);
  if (skill != null) {
    return const {
          'create',
          'enable',
          'disable',
        }.contains(field(skill, 'action')) ||
        skill['previous'] != null;
  }
  return object(card['teamMemoryRequest'])?['revision'] != null;
}

/// Who settled the card, as a short suffix, or null.
String? answeredByLine(Json card) {
  final by = object(card['answeredBy']);
  if (by == null) return null;
  final who = switch (field(by, 'kind')) {
    'session' => words(by, 'name'),
    'loopback' => tr('이 컴퓨터', 'This computer'),
    'worker' => tr('연결된 서비스', 'Connected service'),
    _ => null,
  };
  final call = field(by, 'via') == 'call' ? tr('통화로', 'By call') : null;
  final parts = [?who, ?call];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// Korean words for the fixed option labels the computer sends in English.
String optionLabel(String option, {bool once = false}) =>
    switch (option.trim().toLowerCase()) {
      'allow' => once ? tr('한 번 허용', 'Allow once') : tr('허용', 'Allow'),
      'deny' => tr('거절', 'Deny'),
      'always allow' => tr('항상 허용', 'Always allow'),
      'cancel' => tr('취소', 'Cancel'),
      'skip' => tr('건너뛰기', 'Skip'),
      'dismiss' => tr('닫기', 'Dismiss'),
      'approve' => tr('승인', 'Approve'),
      'reject' => tr('거절', 'Reject'),
      _ => option,
    };

/// An approval, outbound send, proposal or flat question card.
class OptionsCard extends StatefulWidget {
  const OptionsCard({
    super.key,
    required this.store,
    required this.chat,
    required this.message,
    required this.card,
    this.position,
  });

  final Workspace store;
  final Conversation chat;
  final Json message;
  final Json card;

  /// "n of m" when several requests wait in this chat.
  final (int, int)? position;

  @override
  State<OptionsCard> createState() => _OptionsCardState();
}

class _OptionsCardState extends State<OptionsCard> with CardAction {
  bool _details = false;
  final _typed = TextEditingController();

  Json get card => widget.card;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  Future<void> _respond(String behavior, {String? message, Json? more}) async {
    final id = words(card, 'requestId')!;
    final reviewed = reviewedSha256(card);
    if (behavior == 'allow' && object(card['skillRequest']) != null) {
      if (reviewed == null) {
        throw FormatException(
          tr(
            '요청 전체를 확인할 수 없어 승인할 수 없어요.',
            "Cannot approve because the full request is unavailable.",
          ),
        );
      }
      final api = widget.store.api ?? (throw const ApiError(401));
      final result = await api.call(
        'POST',
        '${widget.chat.threadPath}/respond',
        body: {
          'requestId': id,
          'behavior': behavior,
          'reviewedSha256': reviewed,
        },
      );
      if (result['outcome'] == 'unavailable') throw const ApiError(409);
      await widget.store.reload(widget.chat);
      return;
    }
    await widget.store.respond(
      widget.chat,
      id,
      behavior,
      answer: message,
      more: more,
    );
  }

  Future<void> _grant() async {
    final api = widget.store.api ?? (throw const ApiError(401));
    await api.call(
      'POST',
      '/api/bots/${routeId(widget.chat.id)}/always-allow',
      body: {
        'allowKey': words(card, 'allowKey'),
        'threadId': widget.chat.thread,
      },
    );
  }

  void _choose(String option) => act(() async {
    final behavior = behaviorFor(card, option);
    if (_isAlways(option) && offersAlwaysAllow(card, widget.chat)) {
      await _grant();
      await _respond('allow');
      return;
    }
    await _respond(behavior, message: behavior == 'answer' ? option : null);
  });

  void _allowFor(AllowScope scope) => act(() async {
    if (scope == AllowScope.always) await _grant();
    await _respond(
      behaviorFor(card, allowChoice(card)!),
      more: switch (scope) {
        AllowScope.turn => {'allowTurn': true},
        AllowScope.session => {'always': true},
        AllowScope.command => {'rememberCommand': true},
        AllowScope.always => null,
      },
    );
  });

  Future<void> _pickScope(List<AllowScope> scopes) async {
    final scope = await showModalBottomSheet<AllowScope>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final scope in scopes)
                ListTile(
                  title: Text(allowScopeLabel(scope)),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (scope == AllowScope.command)
                        Text(
                          words(object(card['commandAllowlist']), 'command')!,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            color: Theme.of(sheet).colorScheme.onSurface,
                          ),
                        ),
                      Text(allowScopeHint(scope, card)),
                    ],
                  ),
                  onTap: () => Navigator.pop(sheet, scope),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (scope != null && mounted) _allowFor(scope);
  }

  void _sendTyped() {
    final text = _typed.text.trim();
    if (text.isEmpty) return;
    act(() => _respond('answer', message: text)).then((done) {
      if (done) _typed.clear();
    });
  }

  Future<void> _cancelTurn() async {
    final sure = await confirm(
      context,
      title: tr('작업을 취소할까요?', 'Cancel this task?'),
      body: tr(
        '봇이 하던 작업을 멈춰요. 이 요청은 답하지 않은 채로 닫혀요.',
        'The bot stops what it was doing, and this request closes unanswered.',
      ),
      action: tr('작업 취소', 'Cancel task'),
      cancel: tr('계속하기', 'Keep going'),
      destructive: true,
    );
    if (sure && mounted) await act(() => widget.store.stop(widget.chat));
  }

  @override
  Widget build(BuildContext context) {
    final layout = cardLayout(card);
    final pending = cardPending(card);
    final live = pending && widget.store.connected;
    final theme = Theme.of(context);
    final question = card['requestType'] == 'question';
    // The helper's first hello: closing it only means the look around ended.
    final intro = widget.message['helperIntro'] == true;
    final asker = senderName(widget.message, widget.chat, widget.store);
    final label = switch (layout) {
      _ when intro => tr('$asker · 첫 인사', '$asker · Hello'),
      _ when autoApplied(card) => tr('바로 적용된 변경', 'Applied on its own'),
      CardLayout.approval when pending => tr(
        '$asker · 승인이 필요해요',
        '$asker · Needs your approval',
      ),
      CardLayout.outbound when pending => tr(
        '$asker · 보내기 전에 확인해 주세요',
        '$asker · Check before it sends',
      ),
      _ when pending && question => tr(
        '$asker · 질문이 있어요',
        '$asker · Asking you',
      ),
      _ when pending => tr('$asker · 확인이 필요해요', '$asker · Needs your review'),
      CardLayout.outbound => tr('보내기 요청', 'Request to send'),
      CardLayout.approval => tr('승인 요청', 'Approval request'),
      CardLayout.standard =>
        question ? tr('질문', 'Question') : tr('제안', 'Suggestion'),
    };
    final icon = switch (layout) {
      _ when intro => Icons.waving_hand_outlined,
      _ when autoApplied(card) => Icons.check_circle_outline,
      CardLayout.outbound => Icons.outbox_outlined,
      CardLayout.approval => Icons.verified_user_outlined,
      CardLayout.standard =>
        question ? Icons.help_outline : Icons.lightbulb_outline,
    };
    final summary = cardSummary(card);
    final outcome = intro ? null : cardOutcome(card);
    final scopes = allowScopes(
      card,
      widget.chat,
      commands: widget.store.abilities.has('botSettings'),
    );
    final skill = object(card['skillRequest']);
    final options = cardOptions(card);
    final position = widget.position;
    final reason = layout == CardLayout.approval
        ? approvalReason(card, widget.message, widget.store.messages)
        : null;
    final command =
        layout == CardLayout.approval &&
        object(card['commandAllowlist']) != null;
    final body = [
      CardTitle(cardHeadline(card)),
      if (reason != null) ...[
        const SizedBox(height: 4),
        Text(reason, style: theme.textTheme.bodyMedium),
      ],
      if (summary.isNotEmpty) ...[
        const SizedBox(height: 4),
        SelectableText(
          summary,
          style: command
              ? const TextStyle(fontFamily: 'monospace', fontSize: 13)
              : null,
        ),
      ],
      if (skill != null) _skill(skill),
      if (cardHasDetails(card)) ...[
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => setState(() => _details = !_details),
            icon: Icon(_details ? Icons.expand_less : Icons.expand_more),
            label: Text(
              _details
                  ? tr('자세히 숨기기', 'Hide details')
                  : tr('자세히 보기', 'Show details'),
            ),
          ),
        ),
        if (_details) _detailBox(context),
      ],
    ];
    final held = showsHeldNote(card)
        ? CardNote(
            words(card, 'held')!,
            icon: Icons.pause_circle_outline,
            color: cardAmber,
          )
        : null;
    if (!pending && outcome != null && !autoApplied(card)) {
      return SettledCard(
        title: settledTitle(card, outcome),
        detail: [asker, ?answeredByLine(card)].join(' · '),
        positive: outcome.positive,
        note: held,
        children: body,
      );
    }
    return CardFrame(
      request: true,
      icon: icon,
      label: label,
      tone: pending || intro
          ? theme.colorScheme.primary
          : theme.colorScheme.outline,
      trailing: position == null || !pending
          ? null
          : Text(
              tr(
                '요청 ${position.$1}/${position.$2}',
                'Request ${position.$1} of ${position.$2}',
              ),
              style: theme.textTheme.labelMedium,
            ),
      children: [
        ...body,
        ?held,
        if (pending && !widget.store.connected)
          CardNote(
            tr(
              '컴퓨터에 다시 연결하면 답할 수 있어요.',
              'Reconnect to your computer to answer.',
            ),
            icon: Icons.cloud_off_outlined,
          ),
        if (pending) ...[
          const SizedBox(height: 10),
          _buttons(layout, options, live, scopes),
          if (question && object(card['questionRequest']) == null)
            _typedAnswer(options.isNotEmpty, live),
          if (layout != CardLayout.standard)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: live && !sending ? _cancelTurn : null,
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                  visualDensity: VisualDensity.compact,
                ),
                child: Text(tr('작업 취소', 'Cancel task')),
              ),
            ),
        ] else if (outcome != null)
          CardNote(
            switch (answeredByLine(card)) {
              // "Allowed · Ada" reads as one line; the full stop would split it.
              final by? =>
                '${outcome.text.replaceFirst(RegExp(r'\.$'), '')} · $by',
              null => outcome.text,
            },
            centered: true,
            icon: switch (outcome.positive) {
              true => Icons.check_circle_outline,
              false => Icons.cancel_outlined,
              null => Icons.info_outline,
            },
          )
        else if (options.isNotEmpty && !intro)
          for (final option in options)
            CardNote(optionLabel(option), icon: Icons.chevron_right),
      ],
    );
  }

  Widget _buttons(
    CardLayout layout,
    List<String> options,
    bool live,
    List<AllowScope> scopes,
  ) {
    final always = scopes.contains(AllowScope.always);
    final reviewed = reviewedSha256(card) != null;
    final skill = object(card['skillRequest']) != null;
    final shown = [
      for (final option in options)
        if (!(always && _isAlways(option))) option,
    ];
    Widget button(String option) {
      final refusal = isRefusal(option);
      final enabled = live && !sending && (!skill || refusal || reviewed);
      final text = Text(
        optionLabel(option, once: scopes.isNotEmpty),
        textAlign: TextAlign.center,
      );
      final onPressed = enabled ? () => _choose(option) : null;
      // A refusal is the quiet way out, never a second green button.
      return refusal
          ? OutlinedButton(
              onPressed: onPressed,
              style: OutlinedButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.onSurface,
              ),
              child: text,
            )
          : FilledButton(onPressed: onPressed, child: text);
    }

    final only = scopes.length == 1 ? scopes.single : null;
    final widerButton = scopes.isEmpty
        ? null
        : OutlinedButton.icon(
            onPressed: !live || sending
                ? null
                : only == null
                ? () => _pickScope(scopes)
                : () => _allowFor(only),
            icon: Icon(only == null ? Icons.expand_more : Icons.done_all),
            label: Text(
              only == null
                  ? tr('다음부터 묻지 않기', 'Stop asking')
                  : allowScopeLabel(only),
            ),
          );
    if (layout == CardLayout.standard) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final option in shown) ...[
            button(option),
            const SizedBox(height: 8),
          ],
          ?widerButton,
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            for (final option in shown) button(option),
            if (sending)
              const Padding(
                padding: EdgeInsets.all(10),
                child: SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
          ],
        ),
        if (widerButton != null) ...[
          const SizedBox(height: 6),
          widerButton,
          if (only != null)
            Text(
              allowScopeHint(only, card),
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ],
    );
  }

  Widget _typedAnswer(bool hasOptions, bool live) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Row(
      children: [
        Expanded(
          child: TextField(
            controller: _typed,
            enabled: live && !sending,
            minLines: 1,
            maxLines: 4,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _sendTyped(),
            decoration: InputDecoration(
              isDense: true,
              hintText: hasOptions
                  ? tr('직접 답하기', 'Or write your own')
                  : tr('답을 입력해 주세요', 'Type your answer'),
            ),
          ),
        ),
        IconButton(
          tooltip: tr('답 보내기', 'Send answer'),
          onPressed: live && !sending ? _sendTyped : null,
          icon: const Icon(Icons.send),
        ),
      ],
    ),
  );

  Widget _skill(Json skill) {
    final hash = reviewedSha256(card);
    final preview = words(skill, 'preview');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CardNote(
          hash == null
              ? tr(
                  '요청 전체를 확인할 수 없어 거절만 할 수 있어요.',
                  "You can only decline because the full request is unavailable.",
                )
              : tr(
                  '전체 SKILL.md를 확인했어요 · SHA-256 ${hash.substring(0, 8)}',
                  'Checked the full SKILL.md · SHA-256 ${hash.substring(0, 8)}',
                ),
          icon: hash == null ? Icons.warning_amber : Icons.fact_check_outlined,
          color: hash == null ? cardAmber : null,
        ),
        CardNote(
          tr('출처: ${skillSource(skill)}', 'Source: ${skillSource(skill)}'),
        ),
        if (preview != null)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(tr('스킬 내용 보기', 'Show skill content')),
            children: [_box(context, preview)],
          ),
      ],
    );
  }

  Widget _detailBox(BuildContext context) {
    final command = object(card['commandAllowlist']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _box(context, (field(card, 'subtitle') ?? '').trim()),
        if (words(command, 'command') case final line?)
          CardNote(
            tr(
              '명령: $line${words(command, 'cwd') == null ? '' : '\n위치: ${words(command, 'cwd')}'}',
              'Command: $line${words(command, 'cwd') == null ? '' : '\nFolder: ${words(command, 'cwd')}'}',
            ),
          ),
      ],
    );
  }

  Widget _box(BuildContext context, String text) => Container(
    padding: const EdgeInsets.all(10),
    margin: const EdgeInsets.only(top: 4),
    constraints: const BoxConstraints(maxHeight: 280),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
    ),
    child: SingleChildScrollView(
      child: SelectableText(
        text,
        style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
      ),
    ),
  );
}

/// A change that applied on its own, as one quiet line: the full card opens
/// on tap, and the change can be undone while the computer still can.
class AppliedChange extends StatefulWidget {
  const AppliedChange({
    super.key,
    required this.store,
    required this.chat,
    required this.message,
    required this.card,
  });

  final Workspace store;
  final Conversation chat;
  final Json message;
  final Json card;

  @override
  State<AppliedChange> createState() => _AppliedChangeState();
}

class _AppliedChangeState extends State<AppliedChange> with CardAction {
  bool _open = false;

  Json get card => widget.card;

  void _undo() => act(() async {
    final api = widget.store.api ?? (throw const ApiError(401));
    try {
      await api.call(
        'POST',
        '${widget.chat.threadPath}/undo',
        body: {'requestId': words(card, 'requestId')},
      );
    } on ApiError catch (failure) {
      if (failure.body?['code'] != 'changed-since') rethrow;
      throw FormatException(
        tr(
          '그 뒤로 바뀌어서 여기서는 되돌릴 수 없어요.',
          "It has changed since, so it can't be undone here.",
        ),
      );
    }
    await widget.store.reload(widget.chat);
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final undone = flag(card, 'undone');
    final who = widget.chat.room
        ? words(object(widget.message['from']), 'name')
        : null;
    final line = [
      ?who,
      appliedLine(card),
      if (undone) tr('되돌림', 'Undone'),
    ].join(' · ');
    final quiet = TextStyle(fontSize: 13, color: scheme.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _open = !_open),
            // the same height with or without the undo button
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
              child: Row(
                children: [
                  Icon(
                    undone ? Icons.undo : Icons.check_circle_outline,
                    size: 16,
                    color: undone ? scheme.onSurfaceVariant : scheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      line,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: quiet,
                    ),
                  ),
                  if (canUndoApplied(card) &&
                      widget.store.connected &&
                      widget.store.abilities.undo)
                    TextButton(
                      onPressed: sending ? null : _undo,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        textStyle: const TextStyle(fontSize: 13),
                      ),
                      child: Text(
                        sending
                            ? tr('되돌리는 중…', 'Undoing…')
                            : tr('되돌리기', 'Undo'),
                      ),
                    ),
                  Icon(
                    _open ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: _open
              ? OptionsCard(
                  store: widget.store,
                  chat: widget.chat,
                  message: widget.message,
                  card: card,
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}
