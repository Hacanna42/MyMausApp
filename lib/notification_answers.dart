import 'chat/cards_approval.dart';
import 'chat/cards_question.dart';
import 'protocol.dart';

Json? _textQuestion(Json? row) {
  final card = object(row?['card']);
  if (row?['kind'] != 'options' ||
      card == null ||
      !cardPending(card) ||
      card['requestType'] != 'question' ||
      card['fixedOptions'] == true ||
      card['tool'] != null) {
    return null;
  }
  if (object(card['questionRequest']) case final request?) {
    final questions = objects(request['questions']);
    if (questions.length != 1 ||
        questions.single['multiSelect'] == true ||
        questions.single['custom'] == false ||
        askQuestions(card).length != 1) {
      return null;
    }
  }
  return card;
}

String _singleLine(String value) =>
    value.trim().replaceAll(RegExp(r'\s+'), ' ');

/// Older servers omit the request ID in notifications. Attach an inline reply
/// only when the fresh card in that thread has the exact same plain summary.
Json? inlineQuestion(Json notification, Json? row) {
  final card = _textQuestion(row);
  final summary = _singleLine(field(card, 'subtitle') ?? '');
  final body = field(notification, 'body');
  final at = notification['at'];
  final cardAt = row?['at'];
  final message = field(row, 'id');
  final group = field(notification, 'groupId');
  final sender = field(object(row?['from']), 'botId');
  if (notification['kind'] != 'question' ||
      notification['routine'] == true ||
      (group != null && (sender == null || sender != notification['botId'])) ||
      card == null ||
      message == null ||
      summary.isEmpty ||
      summary.length > 140 ||
      body != summary ||
      at is! num ||
      cardAt is! num ||
      at < cardAt ||
      at - cardAt > 2500) {
    return null;
  }
  return {
    'request': card['requestId'],
    'messageId': message,
    'preview': summary,
  };
}

Future<bool> submitNotificationAnswer(
  MausApi api,
  Json target, {
  required bool Function() isCurrent,
}) async {
  final thread = field(target, 'thread');
  final message = field(target, 'messageId');
  final request = field(target, 'request');
  final preview = field(target, 'preview');
  final text = field(target, 'answer')?.trim();
  if (!isCurrent() ||
      thread == null ||
      message == null ||
      request == null ||
      preview == null ||
      text == null ||
      text.isEmpty ||
      text.length > 2000) {
    return false;
  }
  try {
    final threadPath = '/api/threads/${routeId(thread)}';
    const deadline = Duration(seconds: 4);
    final transcript = await api
        .call(
          'GET',
          '$threadPath/messages',
          query: {'limit': '40'},
          timeout: deadline,
        )
        .timeout(deadline);
    final matching = objects(transcript['messages']).where((row) {
      final card = object(row['card']);
      return card != null &&
          cardPending(card) &&
          _singleLine(field(card, 'subtitle') ?? '') == preview;
    }).toList();
    final row = matching.length == 1 && matching.single['id'] == message
        ? matching.single
        : null;
    final card = _textQuestion(row);
    if (card == null ||
        card['requestId'] != request ||
        _singleLine(field(card, 'subtitle') ?? '') != preview ||
        !isCurrent()) {
      return false;
    }
    final questions = askQuestions(card);
    final answer = questions.isEmpty
        ? text
        : formatQuestionAnswers(questions, [
            [text],
          ]);
    final result = await api
        .call(
          'POST',
          '$threadPath/respond',
          body: {'requestId': request, 'behavior': 'answer', 'message': answer},
          timeout: deadline,
        )
        .timeout(deadline);
    return result['outcome'] != 'unavailable';
  } catch (_) {
    return false;
  }
}
