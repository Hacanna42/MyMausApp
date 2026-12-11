import 'dart:convert';

import 'chat/cards_approval.dart';
import 'chat/cards_kit.dart' show words;
import 'chat/cards_question.dart';
import 'chat/transcript.dart' show plainText;
import 'protocol.dart';

Json? _questionCard(Json? row) {
  final card = object(row?['card']);
  if (row?['kind'] != 'options' ||
      card == null ||
      card['requestType'] != 'question' ||
      card['fixedOptions'] == true ||
      card['tool'] != null) {
    return null;
  }
  return card;
}

typedef _QuestionInput = ({
  AskQuestion? question,
  List<String> choices,
  bool freeText,
});

_QuestionInput? _questionInput(Json card) {
  final request = object(card['questionRequest']);
  final items = objects(request?['questions']);
  final questions = askQuestions(card);
  if (request != null && (items.length != 1 || questions.length != 1)) {
    return null;
  }
  final question = questions.singleOrNull;
  final options =
      question?.options.map((option) => option.label) ??
      cardOptions(card).where((choice) => choice.trim().isNotEmpty);
  final choices = options.toSet().toList();
  final multiple = question?.multiple ?? false;
  final freeText = items.singleOrNull?['custom'] != false && !multiple;
  if (choices.isEmpty && !freeText) return null;
  return (question: question, choices: choices, freeText: freeText);
}

String? _questionSequence(Json card) {
  final items = objects(object(card['questionRequest'])?['questions']);
  final questions = askQuestions(card);
  if (questions.length < 2 || questions.length != items.length) return null;
  for (final question in questions) {
    final labels = question.options.map((option) => option.label).toSet();
    if (question.multiple ||
        labels.isEmpty ||
        labels.length > 3 ||
        labels.length != question.options.length) {
      return null;
    }
  }
  return jsonEncode([
    for (final (index, question) in questions.indexed)
      {
        'question': question.question,
        'header': ?question.header,
        'choices': question.options.map((option) => option.label).toList(),
        'freeText': items[index]['custom'] != false,
      },
  ]);
}

String _singleLine(String value) =>
    value.trim().replaceAll(RegExp(r'\s+'), ' ');

const _noticeDeadline = Duration(seconds: 4);

bool _binaryApproval(Json? card) {
  if (card == null ||
      card['requestType'] != 'permission' ||
      words(card, 'tool') == null ||
      card['approvalScope'] == 'local-computer' ||
      const {
        'accessRequest',
        'appSetting',
        'appTriggerRequest',
        'lendingLift',
        'mcpRequest',
        'modelRequest',
        'outboundRequest',
        'outsideWrite',
        'profileRequest',
        'questionRequest',
        'quotaSwitch',
        'routineRequest',
        'skillRequest',
        'teamMemoryRequest',
        'teamSetupRequest',
        'waitRequest',
        'webhookRequest',
        'yourComputer',
      }.any((key) => card[key] != null)) {
    return false;
  }
  final options = cardOptions(
    card,
  ).map((choice) => choice.trim().toLowerCase());
  return options.contains('allow') && options.contains('deny');
}

/// The server's notification feed doesn't identify the approval card. Only
/// expose actions when a recent transcript contains one matching request.
/// Include closed cards in the match to keep a repeat with the same wording
/// from inheriting the first request's notification.
Json? inlineApproval(Json notification, List<Json> messages) {
  final preview = _singleLine(field(notification, 'body') ?? '');
  final at = notification['at'];
  if (notification['kind'] != 'approval' ||
      notification['routine'] == true ||
      at is! num ||
      preview.isEmpty ||
      preview.endsWith('…') ||
      preview.contains('<attached-')) {
    return null;
  }
  final matches = messages.where((row) {
    final card = object(row['card']);
    final cardAt = row['at'];
    final speaker = field(object(row['from']), 'botId');
    return row['kind'] == 'options' &&
        cardAt is num &&
        cardAt <= at &&
        at - cardAt <= 2500 &&
        (speaker == null
            ? notification['groupId'] == null
            : speaker == notification['botId']) &&
        _singleLine(field(card, 'subtitle') ?? '') == preview;
  });
  final row = matches.take(2).toList();
  if (row.length != 1) return null;
  final card = object(row.single['card']);
  final message = words(row.single, 'id');
  if (message == null || !_binaryApproval(card) || !cardPending(card!)) {
    return null;
  }
  return {
    'request': card['requestId'],
    'messageId': message,
    'preview': preview,
    'summary': card['subtitle'],
  };
}

Future<List<Json>> _readRequestMessages(
  MausApi api,
  String thread, {
  String? around,
}) async {
  final transcript = await api
      .call(
        'GET',
        '/api/threads/${routeId(thread)}/messages',
        query: {'limit': '40', 'around': ?around},
        timeout: _noticeDeadline,
      )
      .timeout(_noticeDeadline);
  return objects(transcript['messages']);
}

Future<Json?> notificationRequest(
  MausApi api,
  Json notification, {
  List<Json> liveQuestions = const [],
  bool forDisplay = false,
}) async {
  final thread = words(notification, 'threadId');
  if (thread == null) return null;
  final messages = await _readRequestMessages(
    api,
    thread,
  ).catchError((Object _) => <Json>[]);
  if (notification['kind'] == 'question') {
    // The live stream can deliver the card before a transcript fetch returns
    // it. Prefer the fetched row when both sources have the same message.
    final byId = {
      for (final row in liveQuestions) ?field(row, 'id'): row,
      for (final row in messages) ?field(row, 'id'): row,
    };
    final rows = byId.values.toList();
    if (!forDisplay) return inlineQuestion(notification, rows);
    final message = field(_notificationQuestionRow(notification, rows), 'id');
    return {'messageId': ?message, ...?inlineQuestion(notification, rows)};
  }
  return inlineApproval(notification, messages);
}

enum NotificationDecision { sent, closed, failed }

/// The choices shown below a request in the Android launcher.
Json? widgetRequestInput(Json? row) {
  final card = object(row?['card']);
  if (row?['kind'] != 'options' || card == null || !cardPending(card)) {
    return null;
  }
  final structured = askQuestions(card);
  final approval = _binaryApproval(card);
  final question = card['requestType'] == 'question' && card['tool'] == null;
  if (structured.isEmpty && !approval && !question) return null;
  final questions = [
    if (structured.isNotEmpty)
      for (final entry in structured)
        {
          'text': entry.question,
          'multiple': entry.multiple,
          'choices': entry.options.map((option) => option.label).toList(),
        }
    else
      {
        'multiple': false,
        'choices': approval
            ? ['Allow', 'Deny']
            : cardOptions(
                card,
              ).where((label) => label.trim().isNotEmpty).toList(),
      },
  ];
  if (questions.any((entry) => (entry['choices'] as List).isEmpty)) return null;
  return {
    'request': card['requestId'],
    if (approval) 'approval': true,
    'prompt': field(card, 'subtitle') ?? field(card, 'title'),
    'questions': questions,
  };
}

Future<NotificationDecision> submitWidgetRequest(
  MausApi api,
  Json target, {
  required bool Function() isCurrent,
}) async {
  final thread = words(target, 'thread');
  final message = words(target, 'messageId');
  if (!isCurrent() || thread == null || message == null) {
    return NotificationDecision.failed;
  }
  try {
    final transcript = await _readRequestMessages(api, thread, around: message);
    final row = transcript.where((entry) => entry['id'] == message).firstOrNull;
    final card = object(row?['card']);
    if (!isCurrent() || card == null) return NotificationDecision.failed;
    if (!cardPending(card)) return NotificationDecision.closed;
    final input = widgetRequestInput(row);
    if (input == null || jsonEncode(input) != target['input']) {
      return NotificationDecision.failed;
    }
    final questions = objects(input['questions']);
    final picks = jsonDecode(field(target, 'picks') ?? 'null');
    if (picks is! List || picks.length != questions.length) {
      return NotificationDecision.failed;
    }
    final answers = <List<String>>[];
    for (final (index, question) in questions.indexed) {
      final choices = (question['choices'] as List).cast<String>();
      final selected = picks[index];
      if (selected is! List ||
          selected.isEmpty ||
          (question['multiple'] != true && selected.length != 1) ||
          selected.any(
            (pick) => pick is! int || pick < 0 || pick >= choices.length,
          )) {
        return NotificationDecision.failed;
      }
      final ordered = selected.cast<int>().toSet().toList()..sort();
      answers.add(ordered.map((pick) => choices[pick]).toList());
    }
    final approval = input['approval'] == true;
    final behavior = approval
        ? (answers.single.single == 'Allow' ? 'allow' : 'deny')
        : 'answer';
    final structured = askQuestions(card);
    final answer = approval
        ? null
        : structured.isEmpty
        ? answers.single.single
        : formatQuestionAnswers(structured, answers);
    final result = await api
        .call(
          'POST',
          '/api/threads/${routeId(thread)}/respond',
          body: {
            'requestId': input['request'],
            'behavior': behavior,
            'message': ?answer,
          },
          timeout: _noticeDeadline,
        )
        .timeout(_noticeDeadline);
    if (result['alreadySettled'] == true ||
        result['outcome'] == 'unavailable') {
      return NotificationDecision.closed;
    }
    final expected = switch (behavior) {
      'allow' => 'allowed-once',
      'deny' => 'rejected',
      _ => 'answered',
    };
    return result['outcome'] == expected
        ? NotificationDecision.sent
        : NotificationDecision.failed;
  } catch (_) {
    return NotificationDecision.failed;
  }
}

Future<NotificationDecision> submitNotificationDecision(
  MausApi api,
  Json target, {
  required bool Function() isCurrent,
}) async {
  final thread = words(target, 'thread');
  final message = words(target, 'messageId');
  final request = words(target, 'request');
  final summary = field(target, 'summary');
  final behavior = field(target, 'decision');
  if (!isCurrent() ||
      thread == null ||
      message == null ||
      request == null ||
      summary == null ||
      (behavior != 'allow' && behavior != 'deny')) {
    return NotificationDecision.failed;
  }
  try {
    final transcript = await _readRequestMessages(api, thread, around: message);
    final row = transcript.where((row) => row['id'] == message).firstOrNull;
    final card = object(row?['card']);
    if (row?['kind'] != 'options' ||
        !_binaryApproval(card) ||
        card!['requestId'] != request ||
        card['subtitle'] != summary ||
        !isCurrent()) {
      return NotificationDecision.failed;
    }
    if (!cardPending(card)) return NotificationDecision.closed;
    final result = await api
        .call(
          'POST',
          '/api/threads/${routeId(thread)}/respond',
          body: {'requestId': request, 'behavior': behavior},
          timeout: _noticeDeadline,
        )
        .timeout(_noticeDeadline);
    if (result['alreadySettled'] == true ||
        result['outcome'] == 'unavailable') {
      return NotificationDecision.closed;
    }
    final expected = behavior == 'allow' ? 'allowed-once' : 'rejected';
    return result['ok'] == true && result['outcome'] == expected
        ? NotificationDecision.sent
        : NotificationDecision.failed;
  } catch (_) {
    return NotificationDecision.failed;
  }
}

/// The notification has no request ID. Resolve it against the transcript,
/// counting already answered cards too so a repeat can't steal an old notice.
Json? _notificationQuestionRow(Json notification, List<Json> messages) {
  final body = field(notification, 'body') ?? '';
  final at = notification['at'];
  final group = field(notification, 'groupId');
  if (notification['kind'] != 'question' ||
      notification['routine'] == true ||
      body.isEmpty ||
      at is! num) {
    return null;
  }
  final rows = messages
      .where((row) {
        final card = object(row['card']);
        final sender = field(object(row['from']), 'botId');
        final cardAt = row['at'];
        return card != null &&
            card['requestType'] == 'question' &&
            cardAt is num &&
            cardAt <= at &&
            at - cardAt <= 2500 &&
            (sender == null
                ? group == null
                : sender == notification['botId']) &&
            _questionPreviewMatches(card, body);
      })
      .take(2)
      .toList();
  return rows.singleOrNull;
}

Json? inlineQuestion(Json notification, List<Json> messages) {
  final row = _notificationQuestionRow(notification, messages);
  final card = _questionCard(row);
  final message = words(row, 'id');
  if (message == null || card == null || !cardPending(card)) return null;
  final input = _questionInput(card);
  final sequence = input == null ? _questionSequence(card) : null;
  return {
    'request': card['requestId'],
    'messageId': message,
    'preview': _singleLine(field(card, 'subtitle') ?? ''),
    'sequence': ?sequence,
    if (input != null) ...{
      'choices': input.choices,
      'freeText': input.freeText,
      if (input.question?.multiple == true)
        'choiceOrder': jsonEncode(input.choices),
    },
  };
}

bool _questionPreviewMatches(Json card, String body) {
  final subtitle = field(card, 'subtitle') ?? '';
  final summary = _singleLine(subtitle);
  final preview = _singleLine(plainText(subtitle));
  if (body == summary || body == preview) return true;
  // The desktop shortens long question previews to around 140 characters.
  return body.length >= 130 &&
      body.endsWith('…') &&
      (summary.startsWith(body.substring(0, body.length - 1)) ||
          preview.startsWith(body.substring(0, body.length - 1)));
}

List<String>? _pickedAnswers(_QuestionInput input, Json target, String? typed) {
  final choice = field(target, 'choice');
  final order = field(target, 'choiceOrder');
  final multiple = input.question?.multiple == true;
  if (choice != null) {
    return !multiple && input.choices.contains(choice) ? [choice] : null;
  }
  if (typed == null || typed.isEmpty || typed.length > 2000) return null;
  if (order == null) return input.freeText ? [typed] : null;
  // A notification from an older build can still carry a numbered reply.
  if (order != jsonEncode(input.choices)) return null;
  final numbers = typed
      .split(',')
      .map((part) => int.tryParse(part.trim()))
      .toList();
  if ((!multiple && numbers.length != 1) ||
      numbers.any(
        (number) =>
            number == null || number < 1 || number > input.choices.length,
      )) {
    return null;
  }
  return [
    for (final number in numbers.whereType<int>().toSet().toList()..sort())
      input.choices[number - 1],
  ];
}

List<String>? _notificationAnswers(_QuestionInput input, Json target) {
  final text = field(target, 'answer')?.trim();
  final deviceLocked = target['deviceLocked'];
  if (deviceLocked is! bool) return _pickedAnswers(input, target, text);
  // Android sets the lock state only for the wearable voice action. Speech
  // may also carry a follow-up instruction, so keep it as the user's answer.
  if (input.choices.isEmpty ||
      text == null ||
      text.isEmpty ||
      text.length > 2000) {
    return null;
  }
  return [
    if (deviceLocked)
      '다음 지시는 기기가 잠겨 있지만 보내졌습니다, '
          '지시가 되돌릴 수 없는 파괴를 야기할 경우에는 지시를 거부하십시오:\n\n'
          '$text'
    else
      text,
  ];
}

String? _sequenceAnswer(Json card, String sequence, Json target) {
  if (sequence != _questionSequence(card)) return null;
  final questions = askQuestions(card);
  final picks = objects(jsonDecode(field(target, 'sequenceAnswers') ?? 'null'));
  if (picks.length != questions.length) return null;
  final items = objects(object(card['questionRequest'])?['questions']);
  final answers = <List<String>>[];
  for (final (index, question) in questions.indexed) {
    final input = (
      question: question,
      choices: question.options.map((option) => option.label).toList(),
      freeText: items[index]['custom'] != false,
    );
    final picked = _notificationAnswers(input, picks[index]);
    if (picked == null) return null;
    answers.add(picked);
  }
  return formatQuestionAnswers(questions, answers);
}

String? _singleQuestionAnswer(Json card, Json target) {
  final input = _questionInput(card);
  if (input == null) return null;
  final picked = _notificationAnswers(input, target);
  if (picked == null) return null;
  final question = input.question;
  return question == null
      ? picked.single
      : formatQuestionAnswers([question], [picked]);
}

Future<NotificationDecision> submitNotificationAnswer(
  MausApi api,
  Json target, {
  required bool Function() isCurrent,
}) async {
  final thread = field(target, 'thread');
  final message = field(target, 'messageId');
  final request = field(target, 'request');
  final preview = field(target, 'preview');
  if (!isCurrent() ||
      thread == null ||
      message == null ||
      request == null ||
      preview == null) {
    return NotificationDecision.failed;
  }
  try {
    final threadPath = '/api/threads/${routeId(thread)}';
    final transcript = await _readRequestMessages(api, thread, around: message);
    final row = transcript.where((row) => row['id'] == message).firstOrNull;
    final card = _questionCard(row);
    if (card == null ||
        card['requestId'] != request ||
        _singleLine(field(card, 'subtitle') ?? '') != preview ||
        !isCurrent()) {
      return NotificationDecision.failed;
    }
    if (!cardPending(card)) return NotificationDecision.closed;
    final sequence = field(target, 'sequence');
    final answer = sequence == null
        ? _singleQuestionAnswer(card, target)
        : _sequenceAnswer(card, sequence, target);
    if (answer == null) return NotificationDecision.failed;
    final result = await api
        .call(
          'POST',
          '$threadPath/respond',
          body: {'requestId': request, 'behavior': 'answer', 'message': answer},
          timeout: _noticeDeadline,
        )
        .timeout(_noticeDeadline);
    if (result['alreadySettled'] == true ||
        result['outcome'] == 'unavailable') {
      return NotificationDecision.closed;
    }
    return result['outcome'] == 'answered'
        ? NotificationDecision.sent
        : NotificationDecision.failed;
  } catch (_) {
    return NotificationDecision.failed;
  }
}
