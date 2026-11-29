import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../app_language.dart';
import '../chat/transcript.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'dictation.dart';
import 'read_aloud.dart';
import 'voice_output.dart';
import 'walkie_voice.dart';

/// User-facing walkie copy (`walkie.*`).
class WalkieCopy {
  WalkieCopy._();
  static String get button => tr('눌러 말하기', 'Push to talk');
  static String get hold => tr(
    '누른 채 말하고, 손을 떼면 받아쓴 내용을 확인해요.',
    'Hold to talk, then let go to check what was heard.',
  );
  static String get idle => tr('버튼을 누른 채로 말해 주세요', 'Hold the button and talk');
  static String get listening => tr('듣고 있어요…', 'Listening…');
  static String get review => tr('받아쓴 내용을 확인해 주세요', 'Check what was heard');
  static String get sending => tr('보내고 있어요…', 'Sending…');
  static String get waiting => tr('답을 기다리고 있어요…', 'Waiting for a reply…');
  static String get speaking => tr('답을 읽고 있어요', 'Reading the reply');
  static String get nothingHeard => tr(
    '아무 말도 듣지 못했어요. 버튼을 누른 채로 말해 주세요.',
    'Didn\'t hear anything. Hold the button while you talk.',
  );
  static String get sendFailed =>
      tr('메시지를 보내지 못했어요.', 'Couldn\'t send the message.');
  static String get replay => tr('다시 듣기', 'Play again');
  static String get stopReading => tr('그만 읽기', 'Stop reading');
  static String get me => tr('나', 'You');
}

enum WalkiePhase { idle, listening, draft, sending, waiting, speaking }

/// The bot's replies that are not in [seen], oldest first.
List<String> newReplies(List<Json> messages, Set<String> seen) => [
  for (final message in messages)
    if (message['role'] == 'bot' &&
        (message['kind'] ?? 'text') == 'text' &&
        !seen.contains(message['id']))
      copyableText(message).trim(),
].where((text) => text.isNotEmpty).toList();

/// Push-to-talk with one bot: hold to dictate, confirm the transcript, then
/// hear the bot's answer read aloud once its turn is done.
/// Speech is split by the computer's `/api/tts/prepare` (secrets redacted)
/// and read through [ReadAloud], which uses `/api/tts/voices|speak` with the
/// phone's own voice as the fallback.
class Walkie extends ChangeNotifier {
  Walkie(
    this.store,
    this.chat, {
    this.voiceId,
    Future<void> Function(String)? speak,
  }) : _speak = speak {
    store.addListener(check);
  }

  final Workspace store;
  final Conversation chat;
  final String? voiceId;
  final Future<void> Function(String)? _speak;

  static final _speech = SpeechToText();

  WalkiePhase phase = WalkiePhase.idle;
  String heard = '';
  String reply = '';
  String? note;

  Set<String>? _seen;
  String? _sendId;
  String? _queueId;
  bool _held = false;
  bool _recording = false;
  int _generation = 0;
  String _transcript = '';
  String? _localeId;
  bool _retriedLanguage = false;
  Completer<void>? _final;
  bool _disposed = false;

  bool get canRecord =>
      !_disposed &&
      identical(store.active, chat) &&
      (phase == WalkiePhase.idle || phase == WalkiePhase.speaking);

  /// The bot's last answer in this chat, for replaying on open.
  String get lastReply {
    if (!identical(store.active, chat)) return '';
    for (final message in store.messages.reversed) {
      if (message['role'] == 'user') return '';
      final text = newReplies([message], const {});
      if (text.isNotEmpty) return text.single;
    }
    return '';
  }

  void _set(WalkiePhase next, {String? note}) {
    if (_disposed) return;
    phase = next;
    this.note = note;
    notifyListeners();
  }

  void _fail(String message) {
    _generation++;
    _held = _recording = false;
    _final = null;
    VoiceOutput.release(this);
    unawaited(_speech.cancel().catchError((Object _) {}));
    _set(WalkiePhase.idle, note: message);
  }

  /// The button went down: stop reading and start listening.
  Future<void> press() async {
    if (!canRecord) return;
    _held = true;
    final generation = ++_generation;
    _transcript = '';
    heard = '';
    _final = null;
    _set(WalkiePhase.listening);
    await ReadAloud.stop();
    if (generation != _generation || !_held) return;
    unawaited(HapticFeedback.selectionClick());
    try {
      final ready = await _speech.initialize(
        onError: _onError,
        onStatus: _onStatus,
        options: [SpeechToText.androidNoBluetooth],
      );
      if (generation != _generation || !_held) return;
      _speech.errorListener = _onError;
      _speech.statusListener = _onStatus;
      if (!ready) {
        final permitted = await _speech.hasPermission.catchError((_) => false);
        if (generation == _generation && _held) {
          _fail(
            permitted ? DictationCopy.unavailable : DictationCopy.micDenied,
          );
        }
        return;
      }
      final language = await DictationLanguage.load();
      if (generation != _generation || !_held) return;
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

  /// The button came up: finish the phrase and show it for review.
  Future<void> release() async {
    if (!_held || phase != WalkiePhase.listening) return;
    _held = false;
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
    _recording = false;
    _final = null;
    VoiceOutput.release(this);
    reviewTranscript(_transcript);
  }

  /// Stops listening, waiting and reading.
  Future<void> cancel() async {
    _held = _recording = false;
    _generation++;
    _seen = _sendId = _queueId = null;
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
    _transcript = DictationText.updateTranscript(
      _transcript,
      result.recognizedWords,
    );
    heard = _transcript;
    notifyListeners();
    if (result.finalResult && !(_final?.isCompleted ?? true)) {
      _final!.complete();
    }
  }

  void _onStatus(String status) {
    // The microphone can stop before the recognizer has returned its result.
    if (status == SpeechToText.doneStatus) {
      if (!(_final?.isCompleted ?? true)) _final!.complete();
    }
  }

  void _onError(SpeechRecognitionError error) {
    if (phase != WalkiePhase.listening) return;
    if (DictationLanguage.turnedDown(error.errorMsg) &&
        !_retriedLanguage &&
        _held) {
      unawaited(_retryAnyLanguage());
      return;
    }
    if (!(_final?.isCompleted ?? true)) _final!.complete();
    final message = DictationText.errorMessage(error.errorMsg);
    // No match is handled when the person lets go.
    if (message != null) _fail(message);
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
    if (generation != _generation || !_held) return;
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

  /// Reads the answer once the bot's turn is over.
  @visibleForTesting
  void check() {
    final seen = _seen;
    if (seen == null ||
        phase != WalkiePhase.waiting ||
        !identical(store.active, chat) ||
        store.busy(chat)) {
      return;
    }
    final sendId = _sendId;
    final queueId = _queueId;
    final sentAt = store.messages.indexWhere(
      (message) =>
          message['role'] == 'user' &&
          (sendId != null && message['sendId'] == sendId ||
              queueId != null && message['queueId'] == queueId),
    );
    if (queueId != null && sentAt < 0) return;
    final replies = newReplies(store.messages.skip(sentAt + 1).toList(), seen);
    if (replies.isEmpty) return;
    _seen = _sendId = _queueId = null;
    unawaited(read(replies.join('\n\n')));
  }

  /// Reads [text] aloud in the bot's voice.
  Future<void> read(String text) async {
    if (_disposed || !identical(store.active, chat)) return;
    reply = text;
    final generation = ++_generation;
    _set(WalkiePhase.speaking);
    try {
      if (_speak case final speak?) {
        await speak(text);
      } else {
        final voice = await WalkieVoice.usesBotVoice() ? voiceId : null;
        if (generation != _generation || !identical(store.active, chat)) return;
        final prepared = await _prepared(text, voice);
        if (generation != _generation || !identical(store.active, chat)) return;
        await ReadAloud.speak(prepared, api: store.api, voiceId: voice);
      }
    } catch (_) {
      // The reply stays on screen.
    }
    if (generation == _generation && phase == WalkiePhase.speaking) {
      _set(WalkiePhase.idle);
    }
  }

  /// The computer's spoken form of [text]; the text itself on older computers.
  Future<String> _prepared(String text, String? voice) async {
    final api = store.api;
    if (api == null) return text;
    try {
      final result = await api.call(
        'POST',
        '/api/tts/prepare',
        body: {'text': ReadAloud.plainText(text), 'voiceId': ?voice},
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
          builder: (_) =>
              WalkieVoicePage(api: widget.store.api, voiceId: widget.voiceId),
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
                    if (_pointer != null || !walkie.canRecord) return;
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
                  WalkieCopy.hold,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ),
            const SizedBox(height: 28),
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
