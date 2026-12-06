import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import 'voice_http.dart';
import 'voice_output.dart';

/// One voice the computer offers (`GET /api/tts/voices`).
class ComputerVoice {
  const ComputerVoice(this.id, this.label, [this.description]);
  final String id;
  final String label;
  final String? description;
}

/// One voice of the phone's own speech engine.
class PhoneVoice {
  const PhoneVoice(this.name, this.locale, {this.network = false});
  final String name;
  final String locale;

  /// Speaks only with an internet connection.
  final bool network;

  static const _prefix = 'phone:';

  /// How a pick of this voice is saved: `phone:<locale>:<name>`.
  String get id => '$_prefix$locale:$name';

  /// The phone voice saved as [id], or null for a computer voice.
  static PhoneVoice? parse(String? id) {
    if (id == null || !id.startsWith(_prefix)) return null;
    final rest = id.substring(_prefix.length);
    final cut = rest.indexOf(':');
    if (cut <= 0 || cut == rest.length - 1) return null;
    return PhoneVoice(rest.substring(cut + 1), rest.substring(0, cut));
  }
}

/// Reads a reply aloud.
///
/// When a [MausApi] is given, the computer can speak (its TTS is configured
/// and a voice is known: the bot's own `voice`, or the workspace default
/// from `GET /api/config` → `tts.voice`) and the person has not turned the
/// computer voice off, the text is synthesized on the computer with
/// `POST /api/tts/speak` and played here — the same route OpenMausBot's app
/// uses for voice previews. Otherwise, or if that fails before any audio
/// played, the phone's own text-to-speech engine reads it. A [PhoneVoice]
/// id always reads on the phone, in that voice.
class ReadAloud {
  ReadAloud._();

  static const _preferKey = 'mymaus.readAloud.computerVoice';

  /// True while something is being read aloud.
  static final speaking = ValueNotifier<bool>(false);

  /// The text currently being read, so a button can tell it is the one.
  static String? current;

  static final _owner = Object();
  static FlutterTts? _tts;
  static AudioPlayer? _player;
  static int _generation = 0;
  static final _configs = <String, (DateTime, String?)>{};

  /// Whether a [PhoneVoice] replaced the engine's own default voice.
  static bool _phoneVoiceSet = false;

  /// Whether the computer voice is preferred when available (default on).
  static Future<bool> prefersComputer() async =>
      (await SharedPreferences.getInstance()).getBool(_preferKey) ?? true;

  static Future<void> setPrefersComputer(bool value) async =>
      (await SharedPreferences.getInstance()).setBool(_preferKey, value);

  static Future<({bool configured, String? voice})> computerSetup(
    MausApi api,
  ) async {
    final config = await api.call('GET', '/api/config');
    final tts = object(config['tts']);
    return (
      configured:
          tts?['configured'] == true || tts?['apiKeyConfigured'] == true,
      voice: field(tts, 'voice'),
    );
  }

  /// Voices the computer can speak with, or an empty list.
  static Future<List<ComputerVoice>> computerVoices(MausApi api) async {
    final result = await api.call('GET', '/api/tts/voices');
    return [
      for (final row in objects(result['voices']))
        if (field(row, 'id') case final id? when id.isNotEmpty)
          ComputerVoice(
            id,
            field(row, 'label') ?? id,
            field(row, 'description'),
          ),
    ];
  }

  /// The phone's installed voices in this app's language, the ones that
  /// work offline first.
  static Future<List<PhoneVoice>> phoneVoices() async {
    final language = appLanguage == AppLanguage.en ? 'en' : 'ko';
    // An engine that never binds would leave the list loading for good.
    final rows = await (_tts ??= FlutterTts()).getVoices.timeout(
      const Duration(seconds: 5),
    );
    final voices = [
      for (final row in rows is List ? rows : const [])
        if (row is Map)
          if ((row['name'], row['locale'])
              case (final String name, final String locale)
              when name.isNotEmpty &&
                  locale.toLowerCase().split(RegExp('[-_]')).first ==
                      language &&
                  !'${row['features'] ?? ''}'.contains('notInstalled'))
            PhoneVoice(
              name,
              locale,
              network: '${row['network_required']}' == '1',
            ),
    ];
    voices.sort(
      (a, b) => a.network != b.network
          ? (a.network ? 1 : -1)
          : a.name.compareTo(b.name),
    );
    return voices;
  }

  /// Computer TTS audio (mp3) for one short [text] in [voiceId].
  static Future<Uint8List> computerSpeech(
    MausApi api,
    String text,
    String voiceId,
  ) => RawRequest.bytes(
    api,
    'POST',
    '/api/tts/speak',
    body: {'text': text, 'voiceId': voiceId},
    maxBytes: 10 * 1024 * 1024,
  );

  /// Reads [markdown] aloud. Stops whatever was being read before.
  ///
  /// [voiceId] is the bot's own voice (`bot['voice']`) when known, or a
  /// [PhoneVoice] id.
  static Future<void> speak(
    String markdown, {
    MausApi? api,
    String? voiceId,
  }) async {
    await stop();
    final text = plainText(markdown);
    if (text.isEmpty) return;
    final generation = ++_generation;
    current = markdown;
    speaking.value = true;
    VoiceOutput.claim(_owner, stop);
    final phone = PhoneVoice.parse(voiceId);
    try {
      var rest = text;
      if (phone == null && api != null && await prefersComputer()) {
        final voice = await _computerVoice(api, voiceId);
        if (generation != _generation) return;
        if (voice != null) {
          rest = await _speakOnComputer(api, voice, text, generation);
        }
      }
      if (generation != _generation || rest.isEmpty) return;
      await _speakOnPhone(rest, generation, phone);
    } finally {
      if (generation == _generation) {
        current = null;
        speaking.value = false;
        VoiceOutput.release(_owner);
      }
    }
  }

  /// Stops reading aloud.
  static Future<void> stop() async {
    _generation++;
    current = null;
    speaking.value = false;
    VoiceOutput.release(_owner);
    final player = _player;
    _player = null;
    await player?.dispose().catchError((Object _) {});
    await _tts?.stop().catchError((Object _) {});
  }

  static Future<String?> _computerVoice(MausApi api, String? voiceId) async {
    final cached = _configs[api.origin.origin];
    String? fallback;
    if (cached != null &&
        DateTime.now().difference(cached.$1) < const Duration(minutes: 5)) {
      fallback = cached.$2;
    } else {
      try {
        final setup = await computerSetup(api);
        fallback = setup.configured ? (setup.voice ?? '') : null;
      } catch (_) {
        fallback = null;
      }
      _configs[api.origin.origin] = (DateTime.now(), fallback);
    }
    // null: the computer cannot speak at all.
    if (fallback == null) return null;
    final own = voiceId?.trim() ?? '';
    if (own.isNotEmpty) return own;
    return fallback.isEmpty ? null : fallback;
  }

  /// Plays [text] in computer-voice chunks. Returns what is left to read on
  /// the phone: everything if the first chunk failed, nothing on success.
  static Future<String> _speakOnComputer(
    MausApi api,
    String voice,
    String text,
    int generation,
  ) async {
    final parts = speechParts(text);
    Directory? folder;
    try {
      folder = await getTemporaryDirectory();
    } catch (_) {
      return text;
    }
    Future<Uint8List>? next = computerSpeech(api, parts.first, voice);
    for (var index = 0; index < parts.length; index++) {
      Uint8List audio;
      try {
        audio = await next!;
      } catch (_) {
        if (generation != _generation) return '';
        return parts.skip(index).join(' ');
      }
      if (generation != _generation) return '';
      next = index + 1 < parts.length
          ? computerSpeech(api, parts[index + 1], voice)
          : null;
      unawaited(next?.then((_) {}, onError: (Object _) {}));
      final file = File(
        '${folder.path}/mymaus-read-${DateTime.now().microsecondsSinceEpoch}.mp3',
      );
      try {
        await file.writeAsBytes(audio, flush: true);
        final player = AudioPlayer();
        _player = player;
        await player.setFilePath(file.path);
        if (generation != _generation) return '';
        await player.play();
        await player.playerStateStream.firstWhere(
          (s) => s.processingState == ProcessingState.completed,
        );
        if (identical(_player, player)) _player = null;
        await player.dispose();
      } catch (_) {
        if (generation != _generation) return '';
        return parts.skip(index).join(' ');
      } finally {
        unawaited(file.delete().then((_) {}, onError: (Object _) {}));
      }
      if (generation != _generation) return '';
    }
    return '';
  }

  static Future<void> _speakOnPhone(
    String text,
    int generation, [
    PhoneVoice? voice,
  ]) async {
    final tts = _tts ??= FlutterTts();
    try {
      await tts.awaitSpeakCompletion(true);
      if (voice != null &&
          await tts.setVoice({'name': voice.name, 'locale': voice.locale}) ==
              1) {
        _phoneVoiceSet = true;
      } else {
        // The engine keeps a voice set before; this reply has none.
        if (_phoneVoiceSet) {
          await tts.clearVoice().catchError((Object _) {});
          _phoneVoiceSet = false;
        }
        if (RegExp(r'[가-힣]').hasMatch(text)) await tts.setLanguage('ko-KR');
      }
      for (final part in chunks(text, 3500)) {
        if (generation != _generation) return;
        await tts.speak(part);
      }
    } catch (_) {
      // No engine on this phone: nothing more to do.
    }
  }

  /// [text] in pieces for the computer's voice: a short first piece, so
  /// the first words play while the rest is still being made.
  static List<String> speechParts(String text) {
    final whole = text.trim();
    if (whole.isEmpty) return const [];
    final head = chunks(whole, 160).first;
    final rest = whole.substring(head.length).trim();
    return [head, if (rest.isNotEmpty) ...chunks(rest, 480)];
  }

  /// Splits [text] into pieces of at most [limit] characters, preferring
  /// sentence, then word, boundaries.
  static List<String> chunks(String text, int limit) {
    final out = <String>[];
    var rest = text.trim();
    while (rest.length > limit) {
      var cut = -1;
      for (final mark in const ['\n', '. ', '! ', '? ', '。', '다. ', '요. ']) {
        final at = rest.lastIndexOf(mark, limit - mark.length);
        if (at > limit ~/ 3) {
          cut = at + mark.length;
          break;
        }
      }
      if (cut < 0) {
        final space = rest.lastIndexOf(' ', limit);
        cut = space > limit ~/ 3 ? space + 1 : limit;
      }
      out.add(rest.substring(0, cut).trim());
      rest = rest.substring(cut).trim();
    }
    if (rest.isNotEmpty) out.add(rest);
    return out;
  }

  /// Markdown reduced to what should be spoken: no code blocks, markup,
  /// link targets, attachment tags or bare URLs.
  static String plainText(String markdown) {
    var text = markdown.replaceAll('\r\n', '\n');
    text = text.replaceAll(
      RegExp(r'<attached-(?:image|file)\b[^>]*/>', multiLine: true),
      '',
    );
    text = text.replaceAll(RegExp(r'```[\s\S]*?(```|$)'), ' ');
    text = text.replaceAll(RegExp(r'<[^>\n]+>'), '');
    text = text.replaceAllMapped(
      RegExp(r'!\[([^\]]*)\]\([^)]*\)'),
      (m) => m[1]!,
    );
    text = text.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\([^)]*\)'),
      (m) => m[1]!,
    );
    text = text.replaceAll(RegExp(r'https?://\S+'), '');
    text = text.replaceAllMapped(RegExp(r'`([^`]*)`'), (m) => m[1]!);
    text = text.replaceAll(RegExp(r'^\s{0,3}#{1,6}\s*', multiLine: true), '');
    text = text.replaceAll(RegExp(r'^\s*>\s?', multiLine: true), '');
    text = text.replaceAll(
      RegExp(r'^\s*[-*+]\s+\[[ xX]\]\s+', multiLine: true),
      '',
    );
    text = text.replaceAll(RegExp(r'^\s*[-*+]\s+', multiLine: true), '');
    text = text.replaceAll(RegExp(r'^\s*([-*_]\s*){3,}$', multiLine: true), '');
    text = text.replaceAll(
      RegExp(r'^\s*\|?[\s:|-]+\|[\s:|-]*$', multiLine: true),
      '',
    );
    text = text.replaceAll('|', ' ');
    text = text.replaceAllMapped(
      RegExp(r'(\*\*|__|\*|_|~~)(\S(?:.*?\S)?)\1'),
      (m) => m[2]!,
    );
    text = text.replaceAll(RegExp(r'[ \t]+'), ' ');
    text = text.replaceAll(RegExp(r'\n{2,}'), '\n');
    return text
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
  }
}

/// An icon button that reads [text] aloud, or stops if it is already.
class ReadAloudButton extends StatelessWidget {
  const ReadAloudButton({
    super.key,
    required this.text,
    this.api,
    this.voiceId,
    this.iconSize,
  });

  final String text;
  final MausApi? api;
  final String? voiceId;
  final double? iconSize;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: ReadAloud.speaking,
    builder: (context, speaking, _) {
      final mine = speaking && ReadAloud.current == text;
      return IconButton(
        iconSize: iconSize,
        visualDensity: VisualDensity.compact,
        tooltip: mine
            ? tr('읽기 멈추기', 'Stop reading')
            : tr('소리 내어 읽기', 'Read aloud'),
        onPressed: () => mine
            ? ReadAloud.stop()
            : ReadAloud.speak(text, api: api, voiceId: voiceId),
        icon: Icon(
          mine ? Icons.stop_circle_outlined : Icons.volume_up_outlined,
        ),
      );
    },
  );
}

/// A settings row: read aloud with the computer's voice when it has one.
class ReadAloudVoiceTile extends StatefulWidget {
  const ReadAloudVoiceTile({super.key});

  @override
  State<ReadAloudVoiceTile> createState() => _ReadAloudVoiceTileState();
}

class _ReadAloudVoiceTileState extends State<ReadAloudVoiceTile> {
  bool? _value;

  @override
  void initState() {
    super.initState();
    unawaited(
      ReadAloud.prefersComputer().then((v) {
        if (mounted) setState(() => _value = v);
      }),
    );
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
    value: _value ?? true,
    onChanged: _value == null
        ? null
        : (v) async {
            setState(() => _value = v);
            try {
              await ReadAloud.setPrefersComputer(v);
            } catch (_) {
              if (context.mounted) {
                notice(
                  context,
                  tr('설정을 저장하지 못했어요.', 'Couldn\'t save the setting.'),
                );
              }
            }
          },
    secondary: const Icon(Icons.record_voice_over_outlined),
    title: Text(tr('컴퓨터 목소리로 읽기', 'Read with the computer\'s voice')),
    subtitle: Text(
      tr(
        '컴퓨터에 봇 목소리가 설정돼 있으면 그 목소리로 읽어요. 설정이 없으면 휴대폰 목소리로 읽어요.',
        "MyMausApp reads replies in the bot's voice if it's set up on your computer. Otherwise it uses your phone's voice.",
      ),
    ),
  );
}
