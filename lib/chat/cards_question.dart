import 'dart:convert';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'cards_approval.dart';
import 'cards_kit.dart';
import 'message_row.dart' show senderName;

/// The lead-in the computer's own question card puts on an answer.
const answerPreamble = 'The user answered your questions.';
const _jsonAnswersPrefix = '$answerPreamble\n\nAnswers (JSON):\n';

typedef AskOption = ({String label, String? description});
typedef AskQuestion = ({
  String question,
  String? header,
  bool multiple,
  List<AskOption> options,
});

/// `card.questionRequest.questions`, skipping any without question text.
List<AskQuestion> askQuestions(Json card) => [
  for (final item in objects(object(card['questionRequest'])?['questions']))
    if (words(item, 'question') case final question?)
      (
        question: question,
        header: words(item, 'header'),
        multiple: flag(item, 'multiSelect'),
        options: [
          for (final option in objects(item['options']))
            if (words(option, 'label') case final label?)
              (label: label, description: words(option, 'description')),
        ],
      ),
];

/// The answer text, byte-for-byte what the computer's question card sends.
String formatQuestionAnswers(
  List<AskQuestion> questions,
  List<List<String>> answers,
) {
  final pairs = <List<String>>[];
  for (var index = 0; index < questions.length; index++) {
    final picked = (index < answers.length ? answers[index] : const <String>[])
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList();
    if (picked.isEmpty) continue;
    pairs.add([questions[index].question, picked.join(', ')]);
  }
  if (pairs.isEmpty) return '';
  if (pairs.any(
    (pair) => pair.any((value) => value.contains(RegExp(r'[\r\n]'))),
  )) {
    return '$_jsonAnswersPrefix${jsonEncode(pairs)}';
  }
  return '$answerPreamble\n\n${_answerBlocks(pairs)}';
}

String _answerBlocks(List<List<String>> pairs) =>
    pairs.map((pair) => 'Q: ${pair[0]}\nA: ${pair[1]}').join('\n\n');

String answerWithoutPreamble(String answer) {
  if (answer.startsWith(_jsonAnswersPrefix)) {
    try {
      final decoded = jsonDecode(answer.substring(_jsonAnswersPrefix.length));
      if (decoded is List &&
          decoded.every(
            (pair) =>
                pair is List &&
                pair.length == 2 &&
                pair.every((value) => value is String),
          )) {
        return _answerBlocks([
          for (final pair in decoded) (pair as List).cast<String>(),
        ]);
      }
    } on FormatException {
      // An older or malformed payload can still be shown as plain text.
    }
  }
  return answer.startsWith('$answerPreamble\n\n')
      ? answer.substring(answerPreamble.length + 2)
      : answer;
}

/// A provider's structured question set: one tab per question, pick one or
/// many, or answer in words.
class QuestionCard extends StatefulWidget {
  const QuestionCard({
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
  final (int, int)? position;

  @override
  State<QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<QuestionCard> with CardAction {
  late final List<AskQuestion> _questions = askQuestions(widget.card);
  late final _picks = [for (final _ in _questions) <int>{}];
  late final _otherOn = [for (final q in _questions) q.options.isEmpty];
  late final _other = [for (final _ in _questions) TextEditingController()];
  int _tab = 0;
  String? _sent;

  @override
  void dispose() {
    for (final controller in _other) {
      controller.dispose();
    }
    super.dispose();
  }

  bool _answered(int index) =>
      _picks[index].isNotEmpty ||
      (_otherOn[index] && _other[index].text.trim().isNotEmpty);

  List<String> _answer(int index) => [
    for (final pick in _picks[index].toList()..sort())
      _questions[index].options[pick].label,
    if (_otherOn[index]) _other[index].text,
  ];

  void _pick(int option) => setState(() {
    final question = _questions[_tab];
    final picks = _picks[_tab];
    if (question.multiple) {
      if (!picks.remove(option)) picks.add(option);
      return;
    }
    picks
      ..clear()
      ..add(option);
    _otherOn[_tab] = false;
    final next = List.generate(
      _questions.length,
      (step) => (_tab + 1 + step) % _questions.length,
    ).where((index) => !_answered(index)).firstOrNull;
    if (next != null) _tab = next;
  });

  void _toggleOther() => setState(() {
    final on = !_otherOn[_tab];
    _otherOn[_tab] = on;
    if (on && !_questions[_tab].multiple) _picks[_tab].clear();
  });

  void _submit() {
    final text = formatQuestionAnswers(_questions, [
      for (var index = 0; index < _questions.length; index++) _answer(index),
    ]);
    if (text.isEmpty) return;
    act(
      () => widget.store.respond(
        widget.chat,
        words(widget.card, 'requestId')!,
        'answer',
        answer: text,
      ),
    ).then((done) {
      if (done && mounted) setState(() => _sent = text);
    });
  }

  @override
  Widget build(BuildContext context) {
    final card = widget.card;
    final theme = Theme.of(context);
    final pending = cardPending(card) && _sent == null;
    final live = pending && widget.store.connected && !sending;
    final asker = senderName(widget.message, widget.chat, widget.store);
    final composed =
        field(object(card['questionRequest']), 'origin') == 'output';
    final position = widget.position;
    if (!pending) {
      final outcome =
          cardOutcome(card) ??
          (text: tr('답했어요.', 'Answered.'), positive: true as bool?);
      final sent = words(card, 'answeredText') ?? _sent;
      final said = answerWithoutPreamble(sent ?? '').trim();
      final answered = field(card, 'answered') != null || _sent != null;
      return SettledCard(
        title: answered
            ? settledTitle(
                {...card, 'answered': field(card, 'answered') ?? 'answer'},
                outcome,
                said: sent,
              )
            : settledTitle(card, outcome),
        detail: [asker, ?answeredByLine(card)].join(' · '),
        positive: said.isNotEmpty ? true : outcome.positive,
        children: [
          for (final question in _questions)
            Text(question.question, style: theme.textTheme.bodyMedium),
          if (said.isNotEmpty)
            CardNote(said, icon: Icons.check_circle_outline)
          else
            CardNote(outcome.text, icon: Icons.info_outline),
        ],
      );
    }
    final question = _questions[_tab];
    final done = [
      for (var index = 0; index < _questions.length; index++)
        if (_answered(index)) index,
    ];
    final ready = done.length == _questions.length;
    return CardFrame(
      request: true,
      icon: Icons.help_outline,
      label: tr('$asker · 질문이 있어요', '$asker · Asking you'),
      trailing: position == null
          ? null
          : Text(
              tr(
                '요청 ${position.$1}/${position.$2}',
                'Request ${position.$1} of ${position.$2}',
              ),
              style: theme.textTheme.labelMedium,
            ),
      children: [
        if (_questions.length > 1) ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var index = 0; index < _questions.length; index++)
                ChoiceChip(
                  label: Text(
                    _questions[index].header ??
                        tr('질문 ${index + 1}', 'Question ${index + 1}'),
                  ),
                  avatar: _answered(index)
                      ? const Icon(Icons.check, size: 16)
                      : null,
                  selected: index == _tab,
                  showCheckmark: false,
                  onSelected: (_) => setState(() => _tab = index),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            tr(
              '${done.length}/${_questions.length}개 답했어요',
              'Answered ${done.length} of ${_questions.length}',
            ),
            style: theme.textTheme.bodySmall,
          ),
        ],
        if (composed)
          CardNote(
            tr('에이전트가 작성한 질문이에요', 'Written by the agent'),
            icon: Icons.auto_awesome,
          ),
        const SizedBox(height: 6),
        CardTitle(question.question),
        if (question.multiple)
          CardNote(tr('해당하는 것을 모두 골라 주세요', 'Pick one or more')),
        const SizedBox(height: 4),
        for (var index = 0; index < question.options.length; index++)
          _row(
            selected: _picks[_tab].contains(index),
            multiple: question.multiple,
            title: question.options[index].label,
            subtitle: question.options[index].description,
            onTap: live ? () => _pick(index) : null,
          ),
        if (question.options.isNotEmpty)
          _row(
            selected: _otherOn[_tab],
            multiple: question.multiple,
            title: tr('기타', 'Other'),
            onTap: live ? _toggleOther : null,
          ),
        if (_otherOn[_tab])
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: TextField(
              key: ValueKey('other-$_tab'),
              controller: _other[_tab],
              enabled: live,
              minLines: 1,
              maxLines: 4,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                isDense: true,
                hintText: question.options.isEmpty
                    ? tr('답을 입력해 주세요', 'Type your answer')
                    : tr('직접 입력하기', 'Type your own'),
              ),
            ),
          ),
        if (!widget.store.connected)
          CardNote(
            tr(
              '컴퓨터에 다시 연결하면 답할 수 있어요.',
              'Reconnect to your computer to answer.',
            ),
            icon: Icons.cloud_off_outlined,
          ),
        const SizedBox(height: 10),
        Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            if (_questions.length > 1 && _tab < _questions.length - 1)
              TextButton(
                onPressed: () => setState(() => _tab++),
                child: Text(tr('다음', 'Next')),
              ),
            if (sending)
              const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            FilledButton(
              onPressed: live && ready ? _submit : null,
              child: Text(
                _questions.length > 1
                    ? tr('모두 보내기', 'Send all')
                    : tr('답 보내기', 'Send answer'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _row({
    required bool selected,
    required bool multiple,
    required String title,
    String? subtitle,
    VoidCallback? onTap,
  }) {
    final icon = multiple
        ? (selected ? Icons.check_box : Icons.check_box_outline_blank)
        : (selected
              ? Icons.radio_button_checked
              : Icons.radio_button_unchecked);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      selected: selected,
      selectedColor: moss,
      leading: Icon(icon),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle),
      onTap: onTap,
      enabled: onTap != null || selected,
    );
  }
}
