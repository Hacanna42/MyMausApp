import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../app_language.dart';
import '../ui_common.dart';
import 'voice_output.dart';

/// User-facing dictation copy (`dictation.*`).
class DictationCopy {
  DictationCopy._();
  static String get start => tr('받아쓰기 시작', 'Start dictation');
  static String get stop => tr('받아쓰기 중지', 'Stop dictation');
  static String get failed =>
      tr('말씀하신 내용을 받아쓰지 못했어요.', 'Couldn\'t catch what you said.');
  static String get micDenied => tr(
    '받아쓰기를 하려면 마이크 권한이 필요해요. 설정에서 MyMausApp의 마이크를 허용해 주세요.',
    'Dictation needs the microphone. Allow the microphone for MyMausApp in Settings.',
  );
  static String get micFailed =>
      tr('마이크를 시작하지 못했어요.', "The microphone didn't start.");
  static String get speechDenied => tr(
    '음성 인식 권한이 꺼져 있어요. 설정에서 허용해 주세요.',
    'Speech recognition is turned off. Allow it in Settings.',
  );
  static String get unavailable => tr(
    '이 기기에서는 이 언어로 받아쓰기를 할 수 없어요.',
    'Dictation in this language isn\'t available on this phone.',
  );
  static String get languageTitle => tr('받아쓰기 언어', 'Dictation language');
  static String get languageAuto =>
      tr('자동 (기기 언어)', 'Automatic (phone language)');
  static String get languageHint => tr(
    '마이크 버튼을 길게 누르면 받아쓰기 언어를 바꿀 수 있어요.',
    'Press and hold the mic button to change the dictation language.',
  );
}

/// The text half of dictation, ported from OpenMausBot's `core/Dictation.kt`.
/// Pure functions so they can be tested without a recognizer.
class DictationText {
  DictationText._();

  /// Typed text frozen when the mic went on, plus the current transcript.
  static String draft(String base, String transcript) {
    final typed = base.trim();
    final spoken = transcript.trim();
    if (spoken.isEmpty) return typed;
    if (typed.isEmpty) return spoken;
    return '$typed $spoken';
  }

  /// Merges a new partial into the accumulated transcript. Revisions of the
  /// same segment replace it; a fresh segment after a pause is appended.
  static String updateTranscript(String current, String next) {
    final now = current.trim();
    final incoming = next.trim();
    if (incoming.isEmpty) return now;
    if (now.isEmpty) return incoming;
    if (incoming.startsWith(now)) return incoming;
    if (now.startsWith(incoming)) return now;
    final a = now.split(' ').where((w) => w.isNotEmpty).toList();
    final b = incoming.split(' ').where((w) => w.isNotEmpty).toList();
    var common = 0;
    while (common < a.length &&
        common < b.length &&
        a[common].toLowerCase() == b[common].toLowerCase()) {
      common++;
    }
    if (common >= 2 && common * 2 >= a.length) return incoming;
    return draft(now, incoming);
  }

  /// Maps a speech_to_text error code to copy, or null when the session
  /// should simply end quietly (nothing was heard).
  static String? errorMessage(String code) => switch (code) {
    'error_permission' => DictationCopy.micDenied,
    'error_no_match' || 'error_speech_timeout' => null,
    'error_audio_error' ||
    'error_recognizer_busy' ||
    'error_busy' => DictationCopy.micFailed,
    'error_language_not_supported' ||
    'error_language_unavailable' => DictationCopy.unavailable,
    _ => DictationCopy.failed,
  };
}

/// The persisted recognizer language. An empty id means "automatic":
/// the recognizer uses the phone's own language.
class DictationLanguage {
  DictationLanguage._();
  static const _key = 'mymaus.dictation.locale';
  static const auto = '';

  static List<(String, String)> get options => [
    (auto, DictationCopy.languageAuto),
    ('ko-KR', tr('한국어', 'Korean')),
    ('en-US', 'English'),
  ];

  /// Lets the phone's speech service choose the language, for a retry after
  /// it turned down the one named.
  static const anyLanguage = '';

  /// What the recognizer is told for a saved [id]: automatic names the
  /// phone's own language rather than leaving it to the speech service,
  /// which often listens for English on a phone set to Korean.
  static String? localeFor(String id) => id == auto ? null : id;

  /// How long a retry after a turned-down language waits for the plugin to
  /// close the first session.
  static const retryAfter = Duration(milliseconds: 300);

  /// Whether the speech service turned down the language it was told.
  static bool turnedDown(String errorCode) =>
      errorCode == 'error_language_not_supported' ||
      errorCode == 'error_language_unavailable';

  static Future<String> load() async {
    final value = (await SharedPreferences.getInstance()).getString(_key);
    return options.any((o) => o.$1 == value) ? value! : auto;
  }

  static Future<void> save(String id) async {
    final prefs = await SharedPreferences.getInstance();
    if (id == auto) {
      await prefs.remove(_key);
    } else {
      await prefs.setString(_key, id);
    }
  }

  /// Shows the language picker and saves the choice.
  static Future<void> choose(BuildContext context) async {
    final current = await load();
    if (!context.mounted) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: RadioGroup<String>(
          groupValue: current,
          onChanged: (value) => Navigator.pop(sheet, value),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: Text(
                  DictationCopy.languageTitle,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              for (final (id, label) in options)
                RadioListTile<String>(value: id, title: Text(label)),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (picked != null) await save(picked);
  }
}

/// A mic button that dictates into [controller].
///
/// Tap to start or stop; long-press to choose the language. Text already in
/// the field is kept and the spoken words follow it, replaced live as the
/// recognizer revises its partial results. Stops on its own when a phrase is
/// finished, when the app goes to the background, or when another voice
/// (read-aloud, a voice note) takes the speaker.
class DictationButton extends StatefulWidget {
  const DictationButton({
    super.key,
    required this.controller,
    this.enabled = true,
    this.onListeningChanged,
  });

  final TextEditingController controller;
  final bool enabled;

  /// Called with true while the mic is starting or listening. Composer
  /// screens may use it to make the field read-only during dictation.
  final ValueChanged<bool>? onListeningChanged;

  @override
  State<DictationButton> createState() => _DictationButtonState();
}

class _DictationButtonState extends State<DictationButton>
    with WidgetsBindingObserver {
  static final _speech = SpeechToText();

  bool _starting = false;
  bool _listening = false;
  int _generation = 0;
  String _base = '';
  String _transcript = '';
  String? _localeId;
  bool _retriedLanguage = false;

  bool get _active => _starting || _listening;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _active) unawaited(_stop());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_active) {
      _generation++;
      unawaited(_speech.cancel().catchError((Object _) {}));
      VoiceOutput.release(this);
    }
    super.dispose();
  }

  void _set({bool? starting, bool? listening}) {
    final before = _active;
    if (!mounted) return;
    setState(() {
      _starting = starting ?? _starting;
      _listening = listening ?? _listening;
    });
    if (before != _active) widget.onListeningChanged?.call(_active);
  }

  void _fail(String? message) {
    if (message != null && mounted) notice(context, message);
  }

  Future<void> _toggle() async {
    if (_active) return _stop();
    await _start();
  }

  Future<void> _start() async {
    final generation = ++_generation;
    _base = widget.controller.text.trim();
    _transcript = '';
    _retriedLanguage = false;
    _set(starting: true, listening: false);
    unawaited(HapticFeedback.selectionClick());
    try {
      final ready = await _speech.initialize(
        onError: _onError,
        onStatus: _onStatus,
        options: [SpeechToText.androidNoBluetooth],
      );
      // The plugin keeps the listeners from its first initialize; point them
      // at this button every time.
      _speech.errorListener = _onError;
      _speech.statusListener = _onStatus;
      if (generation != _generation) return;
      if (!ready) {
        final permitted = await _speech.hasPermission.catchError((_) => false);
        _set(starting: false, listening: false);
        _fail(permitted ? DictationCopy.unavailable : DictationCopy.micDenied);
        return;
      }
      _localeId = DictationLanguage.localeFor(await DictationLanguage.load());
      if (generation != _generation) return;
      VoiceOutput.claim(this, _stop);
      await _listen(generation);
    } on PlatformException {
      if (generation != _generation) return;
      _set(starting: false, listening: false);
      _fail(DictationCopy.unavailable);
    } catch (_) {
      if (generation != _generation) return;
      _set(starting: false, listening: false);
      _fail(DictationCopy.micFailed);
    }
  }

  Future<void> _listen(int generation) async {
    await _speech.listen(
      onResult: (result) => _onResult(generation, result),
      listenOptions: SpeechListenOptions(
        partialResults: true,
        cancelOnError: true,
        listenMode: ListenMode.dictation,
        localeId: _localeId,
        pauseFor: const Duration(seconds: 4),
        listenFor: const Duration(minutes: 2),
      ),
    );
    if (generation == _generation && _speech.isListening) {
      _set(starting: false, listening: true);
    }
  }

  Future<void> _stop() async {
    _generation++;
    VoiceOutput.release(this);
    _set(starting: false, listening: false);
    try {
      await _speech.stop();
    } catch (_) {
      // Already stopped.
    }
  }

  void _onResult(int generation, SpeechRecognitionResult result) {
    if (generation != _generation || !mounted) return;
    _transcript = DictationText.updateTranscript(
      _transcript,
      result.recognizedWords,
    );
    final text = DictationText.draft(_base, _transcript);
    widget.controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    if (result.finalResult) {
      _generation++;
      VoiceOutput.release(this);
      _set(starting: false, listening: false);
    }
  }

  void _onStatus(String status) {
    if (!mounted || !_active) return;
    if (status == SpeechToText.listeningStatus) {
      _set(starting: false, listening: true);
    } else if (status == SpeechToText.doneStatus ||
        (status == SpeechToText.notListeningStatus && _listening)) {
      _generation++;
      VoiceOutput.release(this);
      _set(starting: false, listening: false);
    }
  }

  void _onError(SpeechRecognitionError error) {
    if (!mounted) return;
    final code = error.errorMsg;
    // The session has already reported its end by now, so this is checked
    // before whether it is still active.
    if (DictationLanguage.turnedDown(code) && !_retriedLanguage) {
      unawaited(_retryAnyLanguage());
      return;
    }
    if (!_active) return;
    _generation++;
    VoiceOutput.release(this);
    _set(starting: false, listening: false);
    _fail(DictationText.errorMessage(code));
  }

  /// The language isn't installed: listens again and lets the phone's speech
  /// service choose.
  Future<void> _retryAnyLanguage() async {
    _retriedLanguage = true;
    _localeId = DictationLanguage.anyLanguage;
    final generation = ++_generation;
    _set(starting: true, listening: false);
    VoiceOutput.claim(this, _stop);
    // The plugin cancels the turned-down session right after the error.
    await Future<void>.delayed(DictationLanguage.retryAfter);
    if (generation != _generation || !mounted) return;
    try {
      await _listen(generation);
    } catch (_) {
      if (generation != _generation) return;
      _generation++;
      VoiceOutput.release(this);
      _set(starting: false, listening: false);
      _fail(DictationCopy.unavailable);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return GestureDetector(
      onLongPress: widget.enabled && !_active
          ? () => DictationLanguage.choose(context)
          : null,
      child: IconButton(
        onPressed: widget.enabled || _active ? _toggle : null,
        tooltip: _active ? DictationCopy.stop : DictationCopy.start,
        style: _listening
            ? IconButton.styleFrom(
                backgroundColor: colors.errorContainer,
                foregroundColor: colors.onErrorContainer,
              )
            : null,
        icon: _starting
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(_listening ? Icons.mic : Icons.mic_none_outlined),
      ),
    );
  }
}
