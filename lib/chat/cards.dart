import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../workspace.dart';
import 'app_card.dart';
import 'cards_approval.dart';
import 'cards_kit.dart';
import 'cards_question.dart';
import 'cards_receipts.dart';
import 'cards_requests.dart';
import 'widget_card.dart';

export 'cards_receipts.dart' show openTranscriptThread;

/// Creates cards for visible rows and shares request numbering across them.
class TranscriptCards {
  TranscriptCards(this.store, this.chat);

  final Workspace store;
  final Conversation chat;
  late final _positions = _pendingPositions();

  static bool showsMessage(Json message, {required bool room}) {
    if (signInPayload(message) != null) return true;
    return switch (message['kind']) {
      'activity' =>
        _claudeUpdate(message, room: room) || _turnFailure(message) != null,
      'compaction' => object(message['compaction'])?['by'] == 'person',
      'digest' => false,
      _ => message['aside'] != true,
    };
  }

  static bool _claudeUpdate(Json message, {required bool room}) =>
      !room && flag(object(message['tool']), 'claudeUpdate');

  static String? _turnFailure(Json message) {
    final tool = object(message['tool']);
    if (tool?['ok'] != false || tool?['partial'] == true) return null;
    if (tool?['setup'] == true) {
      return tr(
        '컴퓨터에서 모델 연결을 확인해 주세요.',
        'Check the model connection on your computer.',
      );
    }
    if (tool?['limitResetsAt'] is num) {
      return tr('모델 사용 한도에 도달했어요.', 'The model reached its usage limit.');
    }
    if (tool?['terminal'] == true ||
        field(tool, 'name')?.startsWith('error:') == true) {
      return tr('답변이 도중에 끊겼어요.', "The reply stopped before it finished.");
    }
    return null;
  }

  /// Changes that applied on their own; a run of them folds into one line.
  static bool folds(Json message) {
    final card = message['kind'] == 'options' ? object(message['card']) : null;
    return card != null && autoApplied(card);
  }

  /// A run of [folds] messages: one applied line, or several behind a chip.
  Widget? fold(List<Json> run, {bool open = false}) {
    if (run.length == 1) return build(run.single);
    final cards = [for (final message in run) object(message['card'])!];
    return FoldedCards(
      key: ValueKey('fold:${chat.thread}:${field(run.first, 'id')}'),
      icon: cards.every((card) => flag(card, 'undone'))
          ? Icons.undo
          : Icons.check_circle_outline,
      label: appliedSummary(cards),
      open: open,
      children: [for (final message in run) ?build(message)],
    );
  }

  /// Returns null for ordinary messages and cards with missing payloads.
  Widget? build(Json message) {
    final kind = field(message, 'kind');
    final key = ValueKey(
      'card:${chat.thread}:${field(message, 'id') ?? message.hashCode}',
    );
    if (signInPayload(message) case final signIn?) {
      return SignInCard(
        key: key,
        store: store,
        chat: chat,
        message: message,
        signIn: signIn,
      );
    }
    switch (kind) {
      case 'options':
        final card = object(message['card']);
        if (card == null) return null;
        if (autoApplied(card)) {
          return AppliedChange(
            key: key,
            store: store,
            chat: chat,
            message: message,
            card: card,
          );
        }
        final position = cardPending(card)
            ? _positions[field(message, 'id')]
            : null;
        if (askQuestions(card).isNotEmpty) {
          return QuestionCard(
            key: key,
            store: store,
            chat: chat,
            message: message,
            card: card,
            position: position,
          );
        }
        return OptionsCard(
          key: key,
          store: store,
          chat: chat,
          message: message,
          card: card,
          position: position,
        );
      case 'connector':
        final connector = object(message['connector']);
        if (connector == null) return null;
        return ConnectorCard(
          key: key,
          store: store,
          chat: chat,
          message: message,
          connector: connector,
        );
      case 'secret':
        final secret = object(message['secret']);
        if (secret == null) return null;
        return SecretCard(
          key: key,
          store: store,
          chat: chat,
          message: message,
          secret: secret,
        );
      case 'widget':
        final payload = object(message['widget']);
        if (object(payload?['root']) == null) return null;
        return WidgetCard(
          key: ValueKey('${key.value}:${payload!['rev'] ?? 0}'),
          store: store,
          chat: chat,
          message: message,
          payload: payload,
        );
      case 'app':
        final app = object(message['app']);
        if (app == null) return null;
        return AppCard(
          key: ValueKey('${key.value}:${field(app, 'doc')}'),
          store: store,
          chat: chat,
          message: message,
          app: app,
        );
      case 'compaction':
        final compaction = object(message['compaction']);
        return compaction?['by'] == 'person'
            ? CompactionCard(key: key, compaction: compaction!)
            : null;
      case 'routine.run':
        final run = object(message['routineRun']);
        return run == null
            ? null
            : RoutineRunCard(key: key, store: store, chat: chat, run: run);
      case 'goal.run':
        final run = object(message['goalRun']);
        return run == null ? null : GoalRunCard(key: key, run: run);
      case 'screen':
        return ScreenCard(key: key, store: store, chat: chat, message: message);
      case 'activity':
        if (_claudeUpdate(message, room: chat.room)) {
          return ClaudeUpdateCard(
            key: key,
            store: store,
            chat: chat,
            message: message,
          );
        }
        if (_turnFailure(message) case final failure?) {
          return CardNote(failure, icon: Icons.error_outline, color: cardRed);
        }
    }
    return null;
  }

  Map<String?, (int, int)> _pendingPositions() {
    final open = [
      for (final row in store.messages)
        if (row['kind'] == 'options' && cardPending(object(row['card']) ?? {}))
          field(row, 'id'),
    ];
    if (open.length < 2) return const {};
    final positions = <String?, (int, int)>{};
    for (final (index, id) in open.indexed) {
      positions.putIfAbsent(id, () => (index + 1, open.length));
    }
    return positions;
  }
}
