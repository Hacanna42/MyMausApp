import '../app_language.dart';
import '../protocol.dart';
import 'cards_requests.dart' show signInPayload;
import 'transcript.dart';

/// A turn's in-between messages, folded behind one line. [whole]
/// is false while the turn began before the oldest loaded message, so
/// earlier texts may still be on the computer.
typedef TurnFold = ({String turn, List<Json> items, num elapsed, bool whole});

/// What a bot wrote between its steps, kept out of the chat as a pile of
/// bubbles the way the official apps do.
///
/// The computer marks the last text of a settled turn `turnTerminal`. Every
/// earlier text of that turn folds into the "Worked for" line in front of
/// the answer. While the bot still works on the turn answering the latest
/// message, those texts sit in the working bubble's fold and the newest
/// becomes its status line. A turn that ends without the mark (an older
/// computer, a crash) is no longer busy, so its texts show as bubbles and
/// nothing it said is lost.
class Narration {
  Narration(List<Json> messages, {required bool busy}) {
    final open = <String, List<Json>>{};
    final startedAt = <String, num>{};
    final whole = _reachedStarts(messages);
    num? lastUserAt;
    var lastUser = -1;
    for (final (index, message) in messages.indexed) {
      if (message['role'] == 'user') {
        lastUserAt = _at(message);
        lastUser = index;
        latestUserId = message['id'];
      }
      final turn = _turn(message);
      if (turn == null) continue;
      if (message['turnTerminal'] == true) {
        final items = open.remove(turn);
        if (items == null || items.isEmpty) continue;
        folds[items.first['id']] = (
          turn: turn,
          items: items,
          elapsed: (_at(message) - (startedAt[turn] ?? _at(items.first))).clamp(
            0,
            double.infinity,
          ),
          whole: whole.contains(turn),
        );
        for (final item in items) {
          folded[item['id']] = items.first['id'];
        }
      } else {
        startedAt.putIfAbsent(turn, () => lastUserAt ?? _at(message));
        (open[turn] ??= []).add(message);
      }
    }
    if (!busy) return;
    final said = [
      for (final message in messages.skip(lastUser + 1))
        if (_turn(message) != null) message,
    ];
    final turn = _turn(said.lastOrNull);
    if (turn == null) return;
    final live = [
      for (final message in said)
        if (_turn(message) == turn) message,
    ];
    if (live.any((message) => message['turnTerminal'] == true)) return;
    hidden.addAll([for (final message in live) message['id']]);
    working = (
      turn: turn,
      items: live,
      elapsed: 0,
      whole: whole.contains(turn),
    );
    latest = statusLine(field(live.lastOrNull, 'text') ?? '');
  }

  /// Folded turns by the id of their first message, which shows the fold.
  final folds = <Object?, TurnFold>{};

  /// The fold each folded message sits in, by message id.
  final folded = <Object?, Object?>{};

  /// Messages of the turn still being worked on, left out of the chat.
  final hidden = <Object?>{};

  TurnFold? working;
  Object? latestUserId;

  /// The newest of [hidden], as one line.
  String? latest;

  /// Whether the transcript leaves [message] out: folded behind its turn's
  /// line, or still being written.
  bool leavesOut(Json message) {
    final id = message['id'];
    return hidden.contains(id) || (folded.containsKey(id) && folds[id] == null);
  }

  /// Whether [messages] reach back to where [turn] began: a person's
  /// message or another turn comes before its first row. Pages run in
  /// order, so then none of the turn is left on the computer.
  static bool reachesStart(List<Json> messages, String turn) =>
      _reachedStarts(messages).contains(turn);

  static Set<String> _reachedStarts(List<Json> messages) {
    final seen = <String>{};
    final reached = <String>{};
    var person = false;
    for (final message in messages) {
      final turn = field(message, 'turnId');
      if (turn != null && turn.isNotEmpty && seen.add(turn)) {
        if (person || seen.length > 1) reached.add(turn);
      }
      if (message['role'] == 'user') person = true;
    }
    return reached;
  }

  /// A bot's text inside a turn that can fold. Texts that carry files or a
  /// sign-in stay on their own, since the person may need them.
  static String? _turn(Json? message) {
    if (message == null ||
        message['role'] != 'bot' ||
        (message['kind'] ?? 'text') != 'text' ||
        message['aside'] == true ||
        message['id'] == null ||
        signInPayload(message) != null ||
        messageAttachments(message).isNotEmpty) {
      return null;
    }
    final turn = field(message, 'turnId');
    return turn == null || turn.isEmpty ? null : turn;
  }

  static num _at(Json message) =>
      message['at'] is num ? message['at'] as num : 0;
}

/// The working bubble's one line from a bot's words so far: the last line
/// with text, its end kept when it runs long.
String? statusLine(String text) {
  final lines = plainText(
    text,
  ).split('\n').map((line) => line.trim()).where((line) => line.isNotEmpty);
  final line = lines.lastOrNull;
  if (line == null) return null;
  const keep = 80;
  return line.length <= keep
      ? line
      : '…${line.substring(line.length - keep).trimLeft()}';
}

/// "Worked for 3m 05s", from milliseconds.
String workedLabel(num elapsed) {
  if (elapsed < 1000) return tr('작업했어요', 'Worked');
  final seconds = elapsed ~/ 1000;
  final hours = seconds ~/ 3600;
  final minutes = seconds ~/ 60 % 60;
  final rest = seconds % 60;
  final duration = hours > 0
      ? tr('$hours시간 $minutes분', '${hours}h ${minutes}m')
      : minutes > 0
      ? tr(
          '$minutes분 $rest초',
          '${minutes}m ${rest.toString().padLeft(2, '0')}s',
        )
      : tr('$rest초', '${rest}s');
  return tr('$duration 동안 작업했어요', 'Worked for $duration');
}
