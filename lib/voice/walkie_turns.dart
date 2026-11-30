import '../app_language.dart';
import '../chat/cards_approval.dart';
import '../chat/cards_kit.dart' show words;
import '../chat/cards_question.dart';
import '../chat/transcript.dart';
import '../protocol.dart';
import 'read_aloud.dart';

/// The bot's answers that are not in [seen], oldest first.
///
/// A turn's answer is the text the computer marks `turnTerminal`, or the
/// turn's last text on computers that do not mark it. What the bot said
/// between its steps is never read aloud.
List<String> newReplies(List<Json> messages, Set<String> seen) {
  final answers = <String, Json>{};
  for (final message in messages) {
    final turn = _replyTurn(message);
    if (turn == null) continue;
    if (answers[turn]?['turnTerminal'] == true) continue;
    answers[turn] = message;
  }
  return [
    for (final message in messages)
      if (_replyTurn(message) case final turn?
          when (turn.isEmpty || identical(answers[turn], message)) &&
              !seen.contains(message['id']))
        copyableText(message).trim(),
  ].where((text) => text.isNotEmpty).toList();
}

/// The turn a bot text belongs to, '' for one outside any turn, or null
/// for anything that is not a bot's text.
String? _replyTurn(Json message) {
  if (message['role'] != 'bot' ||
      (message['kind'] ?? 'text') != 'text' ||
      message['aside'] == true) {
    return null;
  }
  return field(message, 'turnId') ?? '';
}

/// Whether one of [messages] is the settled answer of a turn.
bool answersTurn(List<Json> messages, Set<String> seen) => messages.any(
  (message) =>
      message['turnTerminal'] == true &&
      _replyTurn(message) != null &&
      !seen.contains(message['id']),
);

/// How a card that waits on the person can be answered by voice.
enum CardVoice {
  /// Yes or no: an approval.
  decision,

  /// One of the card's options, or the words themselves.
  choice,

  /// The one question of a question card.
  question,

  /// Only on the screen: several questions, a skill or an outgoing call.
  screen,
}

typedef AskedCard = ({String id, Json card, CardVoice voice, String prompt});

/// The first card in [messages] that waits on the person and is not in
/// [seen], with what to say for it.
AskedCard? askedCard(List<Json> messages, Set<String> seen) {
  for (final message in messages) {
    final card = object(message['card']);
    final id = card == null ? null : words(card, 'requestId');
    if (card == null ||
        id == null ||
        !cardPending(card) ||
        seen.contains(message['id'])) {
      continue;
    }
    final title = ReadAloud.plainText(
      words(card, 'title') ?? words(card, 'subtitle') ?? '',
    );
    if (object(card['outboundRequest']) != null ||
        object(card['skillRequest']) != null ||
        object(card['teamMemoryRequest']) != null) {
      return (
        id: id,
        card: card,
        voice: CardVoice.screen,
        prompt: _sentence(title, WalkieAsk.onScreen),
      );
    }
    if (card['questionRequest'] != null) {
      final questions = askQuestions(card);
      if (questions.length != 1) {
        return (
          id: id,
          card: card,
          voice: CardVoice.screen,
          prompt: _sentence(title, WalkieAsk.severalQuestions),
        );
      }
      final question = questions.single;
      return (
        id: id,
        card: card,
        voice: CardVoice.question,
        prompt: _sentence(
          question.question,
          WalkieAsk.pick([for (final option in question.options) option.label]),
        ),
      );
    }
    if (cardLayout(card) == CardLayout.approval) {
      return (
        id: id,
        card: card,
        voice: CardVoice.decision,
        prompt: _sentence(title, WalkieAsk.allow),
      );
    }
    return (
      id: id,
      card: card,
      voice: CardVoice.choice,
      prompt: _sentence(title, WalkieAsk.pick(cardOptions(card))),
    );
  }
  return null;
}

String _sentence(String lead, String ask) {
  final head = lead.trim();
  if (head.isEmpty) return ask;
  if (ask.isEmpty) return head;
  return RegExp(r'[.?!。…]$').hasMatch(head) ? '$head $ask' : '$head. $ask';
}

/// What Walkie says to ask for an answer.
class WalkieAsk {
  WalkieAsk._();
  static String get allow =>
      tr('허용할까요? 네 또는 아니요로 답해 주세요.', 'Should I allow it? Answer yes or no.');
  static String get yesOrNo =>
      tr('네 또는 아니요로만 답해 주세요.', 'Please answer just yes or no.');
  static String get onScreen =>
      tr('이건 화면에서 확인해 주세요.', 'Please check this one on the screen.');
  static String get severalQuestions => tr(
    '질문이 여러 개라 화면에서 답해 주세요.',
    'There are several questions, so please answer on the screen.',
  );

  /// "Mint, sky or lemon?" for up to five [options]; nothing without any.
  static String pick(List<String> options) {
    final named = [
      for (final option in options.take(5))
        if (option.trim().isNotEmpty) option.trim(),
    ];
    if (named.isEmpty) return '';
    if (named.length == 1) {
      return tr(
        '${named.single}(이)라고 답할 수 있어요.',
        'You can say ${named.single}.',
      );
    }
    final head = named.sublist(0, named.length - 1).join(', ');
    return tr(
      '${named.join(', ')} 중에 골라 주세요.',
      'Choose $head or ${named.last}.',
    );
  }
}

final _yes = RegExp(
  r'^(네+|넵|예|응+|웅|그래|좋아|오케이|콜|허용)'
  r'(요|해|해요|해줘|해줘요|해주세요|할게|할게요|해도돼|해도돼요|돼|돼요|좋아|좋아요|그래|그래요|허용|허용해|허용해줘|허용해주세요|허용할게요)*$',
);
final _no = RegExp(
  r'^(아니+|아니요|아니오|아뇨|안돼|싫어|거절|하지마|취소|노)'
  r'(요|야|해|해요|해줘|해주세요|할게요|돼|돼요|안돼|안돼요|거절|거절해|거절해줘|거절할게요|하지마|하지마요|싫어|싫어요|취소|취소해|취소해줘)*$',
);
final _yesEn = RegExp(
  r'^(yes|yeah|yep|yup|sure|ok|okay|allow|allow it|go ahead|do it)( please)?$',
);
final _noEn = RegExp(
  r'^(no|nope|deny|deny it|cancel|stop|dont|do not)( thanks| thank you| please)?$',
);

/// What a short spoken answer decides: true for yes, false for no, null
/// when it is not plainly one or the other. A sentence that only contains
/// a yes is not consent.
bool? spokenDecision(String heard) {
  final spaced = heard
      .toLowerCase()
      .replaceAll("'", '')
      .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (spaced.isEmpty) return null;
  final compact = spaced.replaceAll(' ', '');
  final yes = _yes.hasMatch(compact) || _yesEn.hasMatch(spaced);
  final no = _no.hasMatch(compact) || _noEn.hasMatch(spaced);
  if (yes == no) return null;
  return yes;
}

const _ordinalsKo = ['첫', '두', '세', '네', '다섯'];
const _ordinalsEn = ['first', 'second', 'third', 'fourth', 'fifth'];

/// The option a spoken answer names, by its words or its place ("두 번째",
/// "2번", "the second one"), or null.
String? spokenOption(String heard, List<String> options) {
  final said = _compact(heard);
  if (said.isEmpty || options.isEmpty) return null;
  final longestFirst = [...options]
    ..sort((a, b) => _compact(b).length.compareTo(_compact(a).length));
  for (final option in longestFirst) {
    final name = _compact(option);
    if (name.isNotEmpty && said.contains(name)) return option;
  }
  int? place;
  final ko = RegExp(r'(첫|두|세|네|다섯)\s*번째').firstMatch(heard);
  if (ko != null) place = _ordinalsKo.indexOf(ko[1]!);
  final number = RegExp(r'(\d)\s*번').firstMatch(heard);
  if (place == null && number != null) place = int.parse(number[1]!) - 1;
  final en = RegExp(
    r'\b(first|second|third|fourth|fifth)\b',
  ).firstMatch(heard.toLowerCase());
  if (place == null && en != null) place = _ordinalsEn.indexOf(en[1]!);
  final numbered = RegExp(
    r'\b(?:option|number)\s*(\d)\b',
  ).firstMatch(heard.toLowerCase());
  if (place == null && numbered != null) place = int.parse(numbered[1]!) - 1;
  if (place == null || place < 0 || place >= options.length) return null;
  return options[place];
}

String _compact(String text) =>
    text.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

/// One line on what the bot is doing, from its newest step in [messages].
String progressLine(List<Json> messages) {
  for (final message in messages.reversed) {
    if (message['kind'] != 'activity') continue;
    final step = _step(object(message['tool']));
    if (step != null) {
      return tr('아직 작업 중이에요. 지금은 $step.', 'Still working: $step.');
    }
  }
  return tr('아직 작업 중이에요.', 'Still working.');
}

const _stepsKo = {
  'running a command': '명령을 실행하고 있어요',
  'reading a file': '파일을 읽고 있어요',
  'writing a file': '파일을 쓰고 있어요',
  'editing a file': '파일을 고치고 있어요',
  'searching': '찾아보고 있어요',
  'searching the web': '웹에서 찾아보고 있어요',
  'reading a page': '웹페이지를 읽고 있어요',
  'looking at the screen': '화면을 보고 있어요',
  'using the computer': '컴퓨터를 조작하고 있어요',
  'opening a page': '페이지를 열고 있어요',
  "checking who's around": '팀원을 확인하고 있어요',
  'working on an automation': '자동화를 만들고 있어요',
  'checking automations': '자동화를 확인하고 있어요',
  'deleting an automation': '자동화를 지우고 있어요',
  'asking a teammate': '팀원에게 물어보고 있어요',
};

/// The computer's spoken phrase for a step (`tool.spoken`), in the app's
/// language, or a phrase from the tool's name.
String? _step(Json? tool) {
  if (tool == null) return null;
  final name = (field(tool, 'name') ?? '').toLowerCase();
  if (name.startsWith('error:') || name.startsWith('notice:')) return null;
  final spoken = words(tool, 'spoken');
  if (spoken != null && _stepsKo.containsKey(spoken)) {
    return tr(_stepsKo[spoken]!, spoken);
  }
  if (name.contains('mobile_') || name.contains('mcp__phone__')) {
    return name.contains('screenshot') || name.contains('read_screen')
        ? tr('휴대폰 화면을 보고 있어요', 'looking at the phone')
        : tr('휴대폰을 조작하고 있어요', 'using the phone');
  }
  if (name.contains('browser')) {
    return tr('브라우저를 조작하고 있어요', 'using the browser');
  }
  return null;
}
