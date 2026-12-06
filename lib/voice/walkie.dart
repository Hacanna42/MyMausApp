import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../app_language.dart';
import '../chat/cards_approval.dart';
import '../chat/cards_question.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'dictation.dart';
import 'read_aloud.dart';
import 'voice_output.dart';
import 'walkie_turns.dart';
import 'walkie_voice.dart';

export 'walkie_turns.dart' show newReplies;

/// User-facing walkie copy (`walkie.*`).
class WalkieCopy {
  WalkieCopy._();
  static String get button => tr('눌러 말하기', 'Push to talk');
  static String get hold => tr(
    '한 번 눌러 말하고 멈추면 자동으로 보내요. 버튼을 누른 채로 말할 수도 있어요.',
    'Tap and speak. The message sends when you stop. You can also hold the button to talk.',
  );
  static String get holdReview => tr(
    '버튼을 누르거나 누른 채로 말하세요. 보내기 전에 받아쓴 내용을 확인할 수 있어요.',
    'Tap or hold to speak, then review the transcript before sending.',
  );
  static String get tapToSend =>
      tr('다 말했으면 버튼을 눌러 바로 보내요.', 'Done? Tap the button to send now.');
  static String get idle => tr('버튼을 눌러 말해 주세요', 'Tap the button and talk');
  static String get listening => tr('듣고 있어요…', 'Listening…');
  static String get review => tr('받아쓴 내용을 확인해 주세요', 'Review the transcript');
  static String get sending => tr('보내고 있어요…', 'Sending…');
  static String get waiting => tr('답을 기다리고 있어요…', 'Waiting for a reply…');
  static String get speaking => tr('답을 읽고 있어요', 'Reading the reply');
  static String get nothingHeard => tr(
    '말소리가 들리지 않았어요. 버튼을 누르고 다시 말해 주세요.',
    'No speech detected. Tap the button and try again.',
  );
  static String get quiet => tr(
    '한동안 말소리가 없어 듣기를 멈췄어요. 이어서 말하려면 버튼을 누르세요.',
    'Listening stopped after a pause. Tap the button to keep talking.',
  );
  static String get answerOnScreen =>
      tr('화면의 카드에서 답해 주세요.', 'Please answer on the card.');
  static String get cardClosed =>
      tr('이 카드는 이미 닫혔어요.', 'That card was already closed.');
  static String get sendFailed =>
      tr('메시지를 보내지 못했어요.', 'Couldn\'t send the message.');
  static String get replay => tr('다시 듣기', 'Play again');
  static String get stopReading => tr('그만 읽기', 'Stop reading');
  static String get end => tr('대화 끝내기', 'End');
  static String get me => tr('나', 'You');
}

enum WalkiePhase { idle, listening, draft, sending, waiting, speaking }

/// Push-to-talk with one bot, held like a walkie-talkie or tapped like a
/// call: a tap listens until the person stops talking, sends what was
/// heard, says now and then what the bot is doing, reads its answer and
/// listens again. A card that waits on the person is read out and answered
/// by voice: yes or no for an approval, an option or the words for a
/// question.
///
/// Speech is split by the computer's `/api/tts/prepare` (secrets redacted)
/// and read through [ReadAloud], which uses `/api/tts/voices|speak` with the
/// phone's own voice as the fallback. The microphone stays closed while
/// anything is read, so the bot never hears itself; a tap interrupts.
class Walkie extends ChangeNotifier {
  Walkie(
    this.store,
    this.chat, {
    this.voiceId,
    Future<void> Function(String)? speak,
    WalkieOptions? options,
    @visibleForTesting this.testMic = false,
  }) : _speak = speak,
       options = options ?? const WalkieOptions() {
    store.addListener(check);
    if (options == null) {
      unawaited(
        WalkieOptions.load().then((loaded) {
          if (!_disposed) this.options = loaded;
        }, onError: (Object _) {}),
      );
    }
  }

  final Workspace store;
  final Conversation chat;
  final String? voiceId;
  final Future<void> Function(String)? _speak;

  /// Listening only pretends to open the microphone: tests hand over what
  /// was heard with [heardForTest].
  final bool testMic;
  WalkieOptions options;

  static final _speech = SpeechToText();

  /// Quiet after words that ends the person's turn when they tapped.
  static const endOfTurn = Duration(milliseconds: 1200);

  /// How long a tap or a new round waits for the first word.
  static const patience = Duration(seconds: 8);

  /// How often a working bot's progress is said.
  static const progressEvery = Duration(seconds: 30);

  WalkiePhase phase = WalkiePhase.idle;
  String heard = '';
  String reply = '';
  String? note;

  /// The bot's newest step while it works.
  String? progress;

  /// Listening ends on its own, when the person stops talking.
  bool handsFree = false;

  Set<String>? _seen;
  String? _sendId;
  String? _queueId;
  AskedCard? _asked;
  int _tries = 0;
  bool _held = false;
  bool _wanted = false;
  bool _again = false;
  bool _heldLong = false;
  Timer? _hold;
  bool _recording = false;
  int _generation = 0;
  String _transcript = '';
  String? _localeId;
  bool _retriedLanguage = false;
  Completer<void>? _final;
  Timer? _endOfTurn;
  Timer? _patience;
  Timer? _progress;
  bool _disposed = false;

  bool get canRecord =>
      !_disposed &&
      identical(store.active, chat) &&
      (phase == WalkiePhase.idle || phase == WalkiePhase.speaking);

  /// The bot's last answer in this chat, for replaying on open.
  String get lastReply {
    if (!identical(store.active, chat)) return '';
    final messages = store.messages;
    final asked = messages.lastIndexWhere((m) => m['role'] == 'user');
    return newReplies(messages.skip(asked + 1).toList(), const {}).lastOrNull ??
        '';
  }

  void _set(WalkiePhase next, {String? note}) {
    if (_disposed) return;
    phase = next;
    this.note = note;
    if (next == WalkiePhase.waiting) {
      if (options.speaksProgress) {
        _progress ??= Timer.periodic(progressEvery, (_) => _sayProgress());
      }
    } else {
      _progress?.cancel();
      _progress = null;
      progress = null;
    }
    notifyListeners();
  }

  void _stopTimers() {
    _endOfTurn?.cancel();
    _patience?.cancel();
    _endOfTurn = _patience = null;
  }

  void _fail(String message) {
    _generation++;
    _held = _wanted = _recording = handsFree = false;
    _asked = null;
    _final = null;
    _stopTimers();
    VoiceOutput.release(this);
    unawaited(_speech.cancel().catchError((Object _) {}));
    _set(WalkiePhase.idle, note: message);
  }

  /// The button went down: stop reading and start listening. Let go at once
  /// and listening goes on until the person stops talking.
  Future<void> press() async {
    if (!canRecord) return;
    _held = _wanted = true;
    handsFree = _again = _heldLong = false;
    _asked = null;
    _hold?.cancel();
    _hold = Timer(const Duration(milliseconds: 400), () => _heldLong = true);
    await _open(++_generation);
  }

  /// Opens the microphone for a new round without a press: after a reply,
  /// or for the answer to a card.
  void _listenAgain() {
    _held = false;
    _wanted = handsFree = _again = true;
    unawaited(_open(++_generation));
  }

  Future<void> _open(int generation) async {
    _transcript = '';
    heard = '';
    _final = null;
    _stopTimers();
    if (handsFree) _waitForWords(generation);
    _set(WalkiePhase.listening);
    await ReadAloud.stop();
    if (generation != _generation || !_wanted) return;
    unawaited(HapticFeedback.selectionClick());
    if (testMic) return;
    try {
      final ready = await _speech.initialize(
        onError: _onError,
        onStatus: _onStatus,
        options: [SpeechToText.androidNoBluetooth],
      );
      if (generation != _generation || !_wanted) return;
      _speech.errorListener = _onError;
      _speech.statusListener = _onStatus;
      if (!ready) {
        final permitted = await _speech.hasPermission.catchError((_) => false);
        if (generation == _generation && _wanted) {
          _fail(
            permitted ? DictationCopy.unavailable : DictationCopy.micDenied,
          );
        }
        return;
      }
      final language = await DictationLanguage.load();
      if (generation != _generation || !_wanted) return;
      _localeId = DictationLanguage.localeFor(language);
      _retriedLanguage = false;
      VoiceOutput.claim(this, cancel);
      _recording = true;
      _final = Completer<void>();
      await _listen(generation);
    } on PlatformException {
      if (generation == _generation) _fail(DictationCopy.unavailable);
    } catch (_) {
      if (generation == _generation) _fail(DictationCopy.micFailed);
    }
  }

  Future<void> _listen(int generation) => _speech.listen(
    onResult: (result) => _onResult(generation, result),
    listenOptions: SpeechListenOptions(
      partialResults: true,
      cancelOnError: true,
      listenMode: ListenMode.dictation,
      localeId: _localeId,
      pauseFor: const Duration(seconds: 30),
      listenFor: const Duration(minutes: 1),
    ),
  );

  void _waitForWords(int generation) {
    _patience?.cancel();
    _patience = Timer(patience, () {
      if (generation != _generation ||
          phase != WalkiePhase.listening ||
          heard.trim().isNotEmpty) {
        return;
      }
      final again = _again;
      unawaited(cancel());
      _set(
        WalkiePhase.idle,
        note: again ? WalkieCopy.quiet : WalkieCopy.nothingHeard,
      );
    });
  }

  /// The button came up. A tap keeps listening hands-free; after a hold
  /// the phrase is finished and sent, or shown for review.
  Future<void> release() async {
    if (!_held || phase != WalkiePhase.listening) return;
    _held = false;
    _hold?.cancel();
    if (!_heldLong) {
      handsFree = true;
      if (heard.trim().isEmpty) {
        _waitForWords(_generation);
      } else {
        _heardMore(_generation);
      }
      notifyListeners();
      return;
    }
    await finish();
  }

  /// Ends the person's turn now and takes what was heard.
  Future<void> finish() async {
    if (phase != WalkiePhase.listening || !_wanted) return;
    _held = _wanted = false;
    _stopTimers();
    final generation = _generation;
    final done = _final;
    if (_recording && done != null) {
      try {
        await _speech.stop();
      } catch (_) {
        // The platform may already have ended recognition.
      }
      await done.future.timeout(
        const Duration(milliseconds: 1500),
        onTimeout: () {},
      );
    }
    if (generation != _generation || phase != WalkiePhase.listening) return;
    _generation++;
    _recording = handsFree = false;
    _final = null;
    VoiceOutput.release(this);
    _take(_transcript);
  }

  @visibleForTesting
  Future<void> heardForTest(String words) async {
    _transcript = words;
    heard = words;
    await finish();
  }

  void _take(String transcript) {
    final text = transcript.trim();
    if (_asked case final asked?) {
      if (text.isEmpty) {
        _asked = null;
        heard = '';
        return _set(WalkiePhase.idle, note: WalkieCopy.answerOnScreen);
      }
      heard = text;
      unawaited(_answer(asked, text));
      return;
    }
    if (text.isEmpty) {
      heard = '';
      return _set(
        WalkiePhase.idle,
        note: _again ? WalkieCopy.quiet : WalkieCopy.nothingHeard,
      );
    }
    reviewTranscript(text);
    if (!options.reviewsFirst) unawaited(confirmDraft());
  }

  /// Stops listening, waiting and reading.
  Future<void> cancel() async {
    _held = _wanted = _recording = handsFree = false;
    _generation++;
    _seen = _sendId = _queueId = null;
    _asked = null;
    _stopTimers();
    if (phase == WalkiePhase.listening || phase == WalkiePhase.draft) {
      heard = '';
    }
    _final = null;
    VoiceOutput.release(this);
    unawaited(_speech.cancel().catchError((Object _) {}));
    _set(WalkiePhase.idle);
    await ReadAloud.stop();
  }

  void _onResult(int generation, SpeechRecognitionResult result) {
    if (generation != _generation || _disposed) return;
    final before = _transcript;
    _transcript = DictationText.updateTranscript(
      _transcript,
      result.recognizedWords,
    );
    heard = _transcript;
    notifyListeners();
    if (result.finalResult && !(_final?.isCompleted ?? true)) {
      _final!.complete();
    }
    if (!handsFree || _held || heard.trim().isEmpty) return;
    if (result.finalResult) {
      unawaited(finish());
    } else if (_transcript != before) {
      _heardMore(generation);
    }
  }

  /// Words arrived: the turn ends after [endOfTurn] without more.
  void _heardMore(int generation) {
    _patience?.cancel();
    _patience = null;
    _endOfTurn?.cancel();
    _endOfTurn = Timer(endOfTurn, () {
      if (generation == _generation) unawaited(finish());
    });
  }

  void _onStatus(String status) {
    // The microphone can stop before the recognizer has returned its result.
    if (status == SpeechToText.doneStatus) {
      if (!(_final?.isCompleted ?? true)) _final!.complete();
      if (handsFree && !_held && phase == WalkiePhase.listening) {
        unawaited(finish());
      }
    }
  }

  void _onError(SpeechRecognitionError error) {
    if (phase != WalkiePhase.listening) return;
    if (DictationLanguage.turnedDown(error.errorMsg) &&
        !_retriedLanguage &&
        _wanted) {
      unawaited(_retryAnyLanguage());
      return;
    }
    if (!(_final?.isCompleted ?? true)) _final!.complete();
    final message = DictationText.errorMessage(error.errorMsg);
    if (message != null) return _fail(message);
    // No match: a hold is handled when the person lets go.
    if (handsFree && !_held) unawaited(finish());
  }

  /// The language isn't installed: listens again and lets the phone's speech
  /// service choose. The first session has already reported its end.
  Future<void> _retryAnyLanguage() async {
    _retriedLanguage = true;
    _localeId = DictationLanguage.anyLanguage;
    _final = Completer<void>();
    final generation = _generation;
    // The plugin cancels the turned-down session right after the error.
    await Future<void>.delayed(DictationLanguage.retryAfter);
    if (generation != _generation || !_wanted) return;
    try {
      await _listen(generation);
    } catch (_) {
      if (generation == _generation) _fail(DictationCopy.unavailable);
    }
  }

  @visibleForTesting
  void reviewTranscript(String transcript) {
    heard = transcript.trim();
    if (heard.isEmpty) {
      return _set(WalkiePhase.idle, note: WalkieCopy.nothingHeard);
    }
    _sendId = requestId();
    _set(WalkiePhase.draft);
  }

  void discardDraft() {
    if (phase != WalkiePhase.draft) return;
    heard = '';
    _sendId = null;
    _set(WalkiePhase.idle);
  }

  /// Sends the reviewed transcript. A retry uses the same send ID.
  Future<void> confirmDraft() async {
    final sendId = _sendId;
    if (phase != WalkiePhase.draft || sendId == null || _disposed) return;
    final generation = ++_generation;
    reply = '';
    _seen = {for (final message in store.messages) ?field(message, 'id')};
    _set(WalkiePhase.sending);
    try {
      final receipt = await store.send(chat, heard, sendId);
      if (generation != _generation) return;
      _queueId = receipt.queueId;
    } catch (error) {
      if (generation != _generation) return;
      _seen = null;
      final detail = error is ApiError ? error.detail : null;
      return _set(
        WalkiePhase.draft,
        note: detail == null
            ? WalkieCopy.sendFailed
            : '${WalkieCopy.sendFailed} $detail',
      );
    }
    if (phase == WalkiePhase.sending) _set(WalkiePhase.waiting);
    check();
  }

  @visibleForTesting
  void waitingForTest(Set<String> seen) {
    _seen = seen;
    _set(WalkiePhase.waiting);
  }

  /// The messages since the one sent, or null while a queued message has
  /// not reached the chat yet.
  List<Json>? _sinceSent() {
    final sendId = _sendId;
    final queueId = _queueId;
    final sentAt = store.messages.indexWhere(
      (message) =>
          message['role'] == 'user' &&
          (sendId != null && message['sendId'] == sendId ||
              queueId != null && message['queueId'] == queueId),
    );
    if (queueId != null && sentAt < 0) return null;
    return store.messages.skip(sentAt + 1).toList();
  }

  /// Reads the answer once the bot has settled its turn, and a card that
  /// waits on the person as soon as it opens.
  @visibleForTesting
  void check() {
    final seen = _seen;
    if (seen == null ||
        phase != WalkiePhase.waiting ||
        !identical(store.active, chat)) {
      return;
    }
    final since = _sinceSent();
    if (since == null) return;
    final settled = !store.busy(chat) || answersTurn(since, seen);
    final asked = askedCard(since, seen);
    final replies = settled ? newReplies(since, seen) : const <String>[];
    if (replies.isEmpty && asked == null) {
      final step = progressLine(since);
      if (step != progress) {
        progress = step;
        notifyListeners();
      }
      return;
    }
    _seen = {for (final message in store.messages) ?field(message, 'id')};
    _sendId = _queueId = null;
    _asked = asked?.voice == CardVoice.screen ? null : asked;
    _tries = 0;
    unawaited(
      read([...replies, ?asked?.prompt].join('\n\n'), conversation: true),
    );
  }

  Future<void> _sayProgress() async {
    if (phase != WalkiePhase.waiting || _disposed) return;
    final since = _sinceSent();
    if (since == null) return;
    final line = progressLine(since);
    progress = line;
    notifyListeners();
    try {
      await _say(line);
    } catch (_) {
      // Progress is a courtesy; the answer is still read.
    }
  }

  /// Answers the card the bot asked with what the person said.
  Future<void> _answer(AskedCard asked, String said) async {
    final card = asked.card;
    String behavior;
    String? message;
    switch (asked.voice) {
      case CardVoice.decision:
        final yes = spokenDecision(said);
        if (yes == null) {
          if (++_tries >= 2) {
            _asked = null;
            return _set(WalkiePhase.idle, note: WalkieCopy.answerOnScreen);
          }
          return read(WalkieAsk.yesOrNo);
        }
        final option = yes
            ? allowChoice(card) ?? 'allow'
            : cardOptions(card).where(isRefusal).firstOrNull ?? 'deny';
        behavior = behaviorFor(card, option);
        message = behavior == 'answer' ? option : null;
      case CardVoice.question:
        final questions = askQuestions(card);
        final pick = spokenOption(said, [
          for (final option in questions.single.options) option.label,
        ]);
        behavior = 'answer';
        message = formatQuestionAnswers(questions, [
          [pick ?? said],
        ]);
      case CardVoice.choice:
        final option = spokenOption(said, cardOptions(card));
        behavior = option == null ? 'answer' : behaviorFor(card, option);
        message = option == null
            ? said
            : behavior == 'answer'
            ? option
            : null;
      case CardVoice.screen:
        _asked = null;
        return _set(WalkiePhase.idle, note: WalkieCopy.answerOnScreen);
    }
    _asked = null;
    final generation = ++_generation;
    _set(WalkiePhase.sending);
    try {
      await store.respond(chat, asked.id, behavior, answer: message);
    } catch (error) {
      if (generation != _generation) return;
      return _set(
        WalkiePhase.idle,
        note: error is ApiError && error.status == 409
            ? WalkieCopy.cardClosed
            : WalkieCopy.sendFailed,
      );
    }
    if (generation != _generation || phase != WalkiePhase.sending) return;
    _seen = {for (final message in store.messages) ?field(message, 'id')};
    _set(WalkiePhase.waiting);
    check();
  }

  /// Reads [text] aloud in the bot's voice. After an answer the bot sent
  /// ([conversation]) or a card's question, listens again.
  Future<void> read(String text, {bool conversation = false}) async {
    if (_disposed || !identical(store.active, chat)) return;
    reply = text;
    final generation = ++_generation;
    _set(WalkiePhase.speaking);
    try {
      await _say(text, generation: generation);
    } catch (_) {
      // The reply stays on screen.
    }
    if (generation != _generation || phase != WalkiePhase.speaking) return;
    if (_asked != null || conversation && options.keepsListening) {
      return _listenAgain();
    }
    _set(WalkiePhase.idle);
  }

  Future<void> _say(String text, {int? generation}) async {
    bool current() =>
        (generation == null || generation == _generation) &&
        identical(store.active, chat);
    if (_speak case final speak?) return speak(text);
    final voice = await WalkieVoice.voiceFor(chat.id, voiceId);
    if (!current()) return;
    final prepared = await _prepared(text, voice);
    if (!current()) return;
    await ReadAloud.speak(prepared, api: store.api, voiceId: voice);
  }

  /// The computer's spoken form of [text]; the text itself on older computers.
  Future<String> _prepared(String text, String? voice) async {
    final api = store.api;
    if (api == null) return text;
    final computerVoice = PhoneVoice.parse(voice) == null ? voice : null;
    try {
      final result = await api.call(
        'POST',
        '/api/tts/prepare',
        body: {'text': ReadAloud.plainText(text), 'voiceId': ?computerVoice},
        timeout: const Duration(seconds: 8),
      );
      final parts = (result['utterances'] as List?)?.whereType<String>().where(
        (s) => s.trim().isNotEmpty,
      );
      if (parts == null || parts.isEmpty) return text;
      return parts.join('\n\n');
    } catch (_) {
      return text;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(check);
    _stopTimers();
    _progress?.cancel();
    _hold?.cancel();
    if (phase != WalkiePhase.idle) {
      _generation++;
      VoiceOutput.release(this);
      unawaited(_speech.cancel().catchError((Object _) {}));
      unawaited(ReadAloud.stop());
    }
    super.dispose();
  }
}

/// Full-screen push-to-talk with one bot.
class WalkiePage extends StatefulWidget {
  const WalkiePage({
    super.key,
    required this.store,
    required this.chat,
    required this.name,
    this.voiceId,
    this.openConversation = false,
  });

  final Workspace store;
  final Conversation chat;
  final String name;
  final String? voiceId;

  /// Opens and owns the conversation when launched outside the chat screen.
  final bool openConversation;

  @override
  State<WalkiePage> createState() => _WalkiePageState();
}

class _WalkiePageState extends State<WalkiePage> {
  late final walkie = Walkie(
    widget.store,
    widget.chat,
    voiceId: widget.voiceId,
  );
  late bool _loading = widget.openConversation;
  String? _loadError;
  int? _pointer;

  @override
  void initState() {
    super.initState();
    if (widget.openConversation) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_open());
      });
    }
  }

  Future<void> _open() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      await widget.store.open(widget.chat);
    } catch (error) {
      _loadError = readable(error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    walkie.dispose();
    if (widget.openConversation) widget.store.leave(widget.chat);
    super.dispose();
  }

  String get _status => switch (walkie.phase) {
    WalkiePhase.idle => WalkieCopy.idle,
    WalkiePhase.listening => WalkieCopy.listening,
    WalkiePhase.draft => WalkieCopy.review,
    WalkiePhase.sending => WalkieCopy.sending,
    WalkiePhase.waiting => WalkieCopy.waiting,
    WalkiePhase.speaking => WalkieCopy.speaking,
  };

  void _voiceSettings() {
    if (walkie.phase == WalkiePhase.speaking) walkie.cancel();
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => WalkieVoicePage(
            api: widget.store.api,
            voiceId: widget.voiceId,
            botId: widget.chat.id,
            botName: widget.name,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.name),
      actions: [
        ListenableBuilder(
          listenable: walkie,
          builder: (_, _) => IconButton(
            tooltip: tr('음성 설정', 'Voice settings'),
            icon: const Icon(Icons.tune),
            onPressed:
                walkie.phase == WalkiePhase.idle ||
                    walkie.phase == WalkiePhase.speaking
                ? _voiceSettings
                : null,
          ),
        ),
      ],
    ),
    body: SafeArea(child: _body(context)),
  );

  Widget _body(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_loadError case final error?) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(error, textAlign: TextAlign.center),
              TextButton(onPressed: _open, child: Text(tr('다시 시도', 'Retry'))),
            ],
          ),
        ),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: walkie,
      builder: (context, _) {
        final listening = walkie.phase == WalkiePhase.listening;
        final draft = walkie.phase == WalkiePhase.draft;
        final answer = walkie.reply.isNotEmpty
            ? walkie.reply
            : walkie.lastReply;
        return Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                children: [
                  if (answer.isNotEmpty)
                    _Said(
                      who: widget.name,
                      text: answer,
                      action: walkie.phase == WalkiePhase.speaking
                          ? TextButton.icon(
                              onPressed: walkie.cancel,
                              icon: const Icon(Icons.stop_rounded),
                              label: Text(WalkieCopy.stopReading),
                            )
                          : TextButton.icon(
                              onPressed: walkie.phase == WalkiePhase.idle
                                  ? () => walkie.read(answer)
                                  : null,
                              icon: const Icon(Icons.volume_up_outlined),
                              label: Text(WalkieCopy.replay),
                            ),
                    ),
                  if (walkie.heard.isNotEmpty)
                    _Said(who: WalkieCopy.me, text: walkie.heard, mine: true),
                ],
              ),
            ),
            Text(
              _status,
              key: const Key('walkie-status'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (walkie.phase == WalkiePhase.waiting && walkie.progress != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 6, 24, 0),
                child: Text(
                  walkie.progress!,
                  key: const Key('walkie-progress'),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ),
            if (walkie.note case final note?)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                child: Text(
                  note,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.error),
                ),
              ),
            const SizedBox(height: 20),
            if (draft)
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: walkie.discardDraft,
                    child: Text(tr('버리기', 'Discard')),
                  ),
                  FilledButton(
                    onPressed: walkie.confirmDraft,
                    child: Text(tr('보내기', 'Send')),
                  ),
                ],
              )
            else
              Semantics(
                button: true,
                enabled: walkie.canRecord || listening,
                label: WalkieCopy.button,
                child: Listener(
                  onPointerDown: (event) {
                    if (_pointer != null) return;
                    // A tap while listening hands-free sends at once.
                    if (listening && walkie.handsFree) {
                      unawaited(walkie.finish());
                      return;
                    }
                    if (!walkie.canRecord) return;
                    _pointer = event.pointer;
                    unawaited(walkie.press());
                  },
                  onPointerUp: (event) {
                    if (_pointer != event.pointer) return;
                    _pointer = null;
                    unawaited(walkie.release());
                  },
                  onPointerCancel: (event) {
                    if (_pointer != event.pointer) return;
                    _pointer = null;
                    unawaited(walkie.cancel());
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    width: listening ? 148 : 132,
                    height: listening ? 148 : 132,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: listening
                          ? scheme.primary
                          : scheme.primaryContainer,
                    ),
                    child: Icon(
                      listening ? Icons.mic : Icons.mic_none,
                      size: 56,
                      color: listening
                          ? scheme.onPrimary
                          : scheme.onPrimaryContainer,
                    ),
                  ),
                ),
              ),
            if (walkie.canRecord || listening)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Text(
                  listening && walkie.handsFree
                      ? WalkieCopy.tapToSend
                      : walkie.options.reviewsFirst
                      ? WalkieCopy.holdReview
                      : WalkieCopy.hold,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ),
            SizedBox(
              height: 48,
              child:
                  listening && walkie.handsFree ||
                      walkie.phase == WalkiePhase.sending ||
                      walkie.phase == WalkiePhase.waiting
                  ? TextButton(
                      onPressed: walkie.cancel,
                      child: Text(WalkieCopy.end),
                    )
                  : null,
            ),
          ],
        );
      },
    );
  }
}

class _Said extends StatelessWidget {
  const _Said({
    required this.who,
    required this.text,
    this.mine = false,
    this.action,
  });

  final String who;
  final String text;
  final bool mine;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        elevation: 0,
        color: mine ? scheme.secondaryContainer : scheme.surfaceContainerHigh,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(who, style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 4),
              Text(
                text,
                maxLines: mine ? null : 12,
                overflow: mine ? null : TextOverflow.ellipsis,
              ),
              ?action,
            ],
          ),
        ),
      ),
    );
  }
}
