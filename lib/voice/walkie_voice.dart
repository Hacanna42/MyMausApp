import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import 'read_aloud.dart';

/// How a Walkie conversation runs, from the push-to-talk settings.
class WalkieOptions {
  const WalkieOptions({
    this.reviewsFirst = false,
    this.keepsListening = true,
    this.speaksProgress = true,
  });

  /// Shows what was heard for a send or discard instead of sending it.
  final bool reviewsFirst;

  /// Listens again once the reply has been read.
  final bool keepsListening;

  /// Says what the bot is doing while it works.
  final bool speaksProgress;

  static const reviewKey = 'mymaus.walkie.review';
  static const listenKey = 'mymaus.walkie.keepListening';
  static const progressKey = 'mymaus.walkie.progress';

  static Future<WalkieOptions> load() async {
    final prefs = await SharedPreferences.getInstance();
    return WalkieOptions(
      reviewsFirst: prefs.getBool(reviewKey) ?? false,
      keepsListening: prefs.getBool(listenKey) ?? true,
      speaksProgress: prefs.getBool(progressKey) ?? true,
    );
  }

  static Future<void> save(String key, bool value) async {
    if (!await (await SharedPreferences.getInstance()).setBool(key, value)) {
      throw StateError('Could not save Walkie setting $key');
    }
  }
}

class WalkieVoice {
  static const _key = 'mymaus.walkie.agentVoice';
  static const _botKey = 'mymaus.walkie.botVoice.';

  static Future<bool> usesBotVoice() async =>
      (await SharedPreferences.getInstance()).getBool(_key) ?? true;

  static Future<void> setUsesBotVoice(bool enabled) async {
    if (!await (await SharedPreferences.getInstance()).setBool(_key, enabled)) {
      throw StateError('Could not save Walkie voice preference');
    }
  }

  /// The voice picked on this phone for [botId]: a computer voice id or a
  /// [PhoneVoice] id, or null to follow the computer. The computer takes a
  /// bot's voice only from itself, so the pick stays on this phone.
  static Future<String?> chosenFor(String botId) async {
    final id = (await SharedPreferences.getInstance()).getString(
      '$_botKey$botId',
    );
    return id == null || id.isEmpty ? null : id;
  }

  /// Picks [voiceId] for [botId] on this phone; null follows the computer.
  static Future<void> choose(String botId, String? voiceId) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = voiceId == null || voiceId.isEmpty
        ? await prefs.remove('$_botKey$botId')
        : await prefs.setString('$_botKey$botId', voiceId);
    if (!saved) throw StateError('Could not save the voice for $botId');
  }

  /// The voice Walkie reads [botId]'s answers in: this phone's pick, else
  /// the one picked on the computer ([computerVoice]). Null is the
  /// computer's default voice.
  static Future<String?> voiceFor(String botId, String? computerVoice) async {
    if (!await usesBotVoice()) return null;
    return await chosenFor(botId) ?? computerVoice;
  }
}

/// [id]'s place among [voices] as a name, since engine names are codes.
String _phoneLabel(List<PhoneVoice>? voices, String id) {
  final index = voices?.indexWhere((voice) => voice.id == id) ?? -1;
  return index < 0
      ? tr('휴대폰 목소리', 'Phone voice')
      : tr('휴대폰 목소리 ${index + 1}', 'Phone voice ${index + 1}');
}

String get _sample => tr(
  '안녕하세요. 눌러 말하기에서는 이렇게 답변을 읽어 줘요.',
  'Hello. This is how replies sound in push to talk.',
);

class WalkieVoicePage extends StatefulWidget {
  const WalkieVoicePage({
    super.key,
    required this.api,
    this.voiceId,
    this.botId,
    this.botName,
  });

  final MausApi? api;

  /// The voice picked for the bot on the computer.
  final String? voiceId;

  /// The bot whose voice can be picked here, when opened from its Walkie.
  final String? botId;
  final String? botName;

  @override
  State<WalkieVoicePage> createState() => _WalkieVoicePageState();
}

enum _VoiceStatus { checking, configured, missing, unreachable }

class _WalkieVoicePageState extends State<WalkieVoicePage> {
  bool? _botVoice;
  String? _chosen;
  List<ComputerVoice>? _voices;
  List<PhoneVoice>? _phoneVoices;
  WalkieOptions? _options;
  bool _saving = false;
  bool _previewing = false;
  _VoiceStatus _status = _VoiceStatus.checking;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final botVoice = await WalkieVoice.usesBotVoice();
      final options = await WalkieOptions.load();
      final bot = widget.botId;
      final chosen = bot == null ? null : await WalkieVoice.chosenFor(bot);
      if (mounted) {
        setState(() {
          _botVoice = botVoice;
          _options = options;
          _chosen = chosen;
        });
      }
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr('음성 설정을 읽지 못했어요.', 'Couldn\'t load voice settings.'),
        );
      }
    }
    final api = widget.api;
    var status = _VoiceStatus.unreachable;
    if (api != null) {
      try {
        final setup = await ReadAloud.computerSetup(api);
        if (setup.configured) {
          status = _VoiceStatus.configured;
        } else {
          status = _VoiceStatus.missing;
        }
      } catch (_) {
        // The sample can still use the phone's speech engine.
      }
    }
    var voices = const <ComputerVoice>[];
    var phoneVoices = const <PhoneVoice>[];
    if (widget.botId != null) {
      if (api != null && status == _VoiceStatus.configured) {
        try {
          voices = await ReadAloud.computerVoices(api);
        } catch (_) {
          // Only the computer's own pick is left to follow.
        }
      }
      try {
        phoneVoices = await ReadAloud.phoneVoices();
      } catch (_) {
        // No speech engine to list: the computer's voices are left.
      }
    }
    if (mounted) {
      setState(() {
        _status = status;
        _voices = voices;
        _phoneVoices = phoneVoices;
      });
    }
  }

  String _label(String id) => PhoneVoice.parse(id) != null
      ? _phoneLabel(_phoneVoices, id)
      : _voices?.where((voice) => voice.id == id).firstOrNull?.label ?? id;

  bool get _canPick =>
      _botVoice == true &&
      (_voices?.isNotEmpty == true || _phoneVoices?.isNotEmpty == true);

  String get _botVoiceLine {
    if (_botVoice == false) {
      return tr(
        '봇별로 목소리를 고르려면 ‘봇마다 다른 목소리’를 켜 주세요.',
        'Turn on a different voice for each bot to pick its voice.',
      );
    }
    if (_voices == null || _phoneVoices == null) {
      return tr('목소리를 확인하는 중이에요.', 'Checking voices.');
    }
    if (_chosen case final chosen?) {
      return tr(
        '${_label(chosen)} · 이 휴대폰에서 골랐어요',
        '${_label(chosen)} · Picked on this phone',
      );
    }
    if (!_canPick) {
      return tr('선택할 수 있는 목소리가 없어요.', 'No voices available.');
    }
    if (_status != _VoiceStatus.configured) {
      return tr('휴대폰의 기본 목소리', 'The phone\'s default voice');
    }
    final own = widget.voiceId?.trim() ?? '';
    return own.isEmpty
        ? tr('컴퓨터의 기본 목소리', 'Your computer\'s default voice')
        : tr('${_label(own)} · 컴퓨터 설정', '${_label(own)} · From your computer');
  }

  Future<void> _pickVoice() async {
    final bot = widget.botId;
    if (bot == null) return;
    if (_previewing) await ReadAloud.stop();
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => BotVoicePage(
          api: widget.api,
          name: widget.botName ?? tr('봇', 'Bot'),
          voices: _voices ?? const [],
          phoneVoices: _phoneVoices ?? const [],
          computerReady: _status == _VoiceStatus.configured,
          computerVoice: widget.voiceId,
          chosen: _chosen,
          onChoose: (voice) async {
            await WalkieVoice.choose(bot, voice);
            if (mounted) setState(() => _chosen = voice);
          },
        ),
      ),
    );
  }

  Future<void> _save(bool enabled) async {
    setState(() => _saving = true);
    try {
      await WalkieVoice.setUsesBotVoice(enabled);
      if (mounted) setState(() => _botVoice = enabled);
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr('음성 설정을 저장하지 못했어요.', 'Couldn\'t save voice settings.'),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveOption(String key, bool value) async {
    final options = _options;
    if (options == null) return;
    setState(() {
      _saving = true;
      _options = WalkieOptions(
        reviewsFirst: key == WalkieOptions.reviewKey
            ? value
            : options.reviewsFirst,
        keepsListening: key == WalkieOptions.listenKey
            ? value
            : options.keepsListening,
        speaksProgress: key == WalkieOptions.progressKey
            ? value
            : options.speaksProgress,
      );
    });
    try {
      await WalkieOptions.save(key, value);
    } catch (_) {
      if (mounted) {
        setState(() => _options = options);
        notice(context, tr('설정을 저장하지 못했어요.', 'Couldn\'t save the setting.'));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _option(
    String key,
    bool Function(WalkieOptions) value,
    IconData icon,
    String title,
    String subtitle,
  ) {
    final options = _options;
    return SwitchListTile(
      secondary: Icon(icon),
      value: options == null ? value(const WalkieOptions()) : value(options),
      onChanged: options == null || _saving
          ? null
          : (on) => _saveOption(key, on),
      title: Text(title),
      subtitle: Text(subtitle),
    );
  }

  Future<void> _preview() async {
    if (_previewing) {
      await ReadAloud.stop();
      return;
    }
    setState(() => _previewing = true);
    try {
      await ReadAloud.speak(
        _sample,
        api: widget.api,
        voiceId: _botVoice == false ? null : _chosen ?? widget.voiceId,
      );
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr('음성 샘플을 재생하지 못했어요.', 'Couldn\'t play the voice sample.'),
        );
      }
    } finally {
      if (mounted) setState(() => _previewing = false);
    }
  }

  @override
  void dispose() {
    if (_previewing) unawaited(ReadAloud.stop());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('눌러 말하기 설정', 'Push to talk settings'))),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          ListTile(
            leading: const Icon(Icons.computer_outlined),
            title: Text(tr('컴퓨터의 목소리', 'Computer voice')),
            subtitle: Text(switch (_status) {
              _VoiceStatus.checking => tr(
                '컴퓨터를 확인하는 중이에요.',
                'Checking your computer.',
              ),
              _VoiceStatus.configured => tr(
                '컴퓨터에 읽어 줄 목소리가 설정돼 있어요.',
                'Your computer has a voice for reading replies.',
              ),
              _VoiceStatus.missing => tr(
                '컴퓨터에 설정한 목소리가 없어 휴대폰 목소리로 읽어요.',
                "Replies use your phone's voice because your computer has no voice set up.",
              ),
              _VoiceStatus.unreachable => tr(
                '컴퓨터에 연결할 수 없어 휴대폰 목소리로 읽어요.',
                "Replies use your phone's voice while the computer is unreachable.",
              ),
            }),
          ),
          const Divider(),
          SwitchListTile(
            secondary: const Icon(Icons.record_voice_over_outlined),
            value: _botVoice ?? true,
            onChanged: _botVoice == null || _saving ? null : _save,
            title: Text(tr('봇마다 다른 목소리', 'A different voice for each bot')),
            subtitle: Text(
              tr(
                '끄면 컴퓨터의 기본 목소리로 읽어요.',
                "Turn this off to use your computer's default voice.",
              ),
            ),
          ),
          ListTile(
            leading: Icon(
              _previewing
                  ? Icons.stop_circle_outlined
                  : Icons.play_circle_outline,
            ),
            title: Text(
              _previewing
                  ? tr('샘플 멈추기', 'Stop sample')
                  : tr('샘플 들어 보기', 'Play a sample'),
            ),
            onTap: _botVoice == null ? null : _preview,
          ),
          if (widget.botId != null)
            ListTile(
              key: const Key('walkie-bot-voice'),
              leading: const Icon(Icons.graphic_eq),
              title: Text(
                tr(
                  '${widget.botName ?? '봇'}의 목소리',
                  '${widget.botName ?? 'Bot'}\'s voice',
                ),
              ),
              subtitle: Text(_botVoiceLine),
              trailing: const Icon(Icons.chevron_right),
              enabled: _canPick,
              onTap: _pickVoice,
            ),
          const Divider(),
          _option(
            WalkieOptions.reviewKey,
            (options) => options.reviewsFirst,
            Icons.rate_review_outlined,
            tr('보내기 전에 확인하기', 'Check before sending'),
            tr(
              '끄면 말을 마치는 대로 바로 보내요.',
              'When off, what you say is sent as soon as you finish.',
            ),
          ),
          _option(
            WalkieOptions.listenKey,
            (options) => options.keepsListening,
            Icons.hearing_outlined,
            tr('답을 다 읽으면 이어서 듣기', 'Listen again after the reply'),
            tr(
              '통화하듯 이어서 말하세요. 말소리가 한동안 들리지 않으면 듣기를 멈춰요.',
              'Keep talking as you would on a call. The app stops listening after a quiet pause.',
            ),
          ),
          _option(
            WalkieOptions.progressKey,
            (options) => options.speaksProgress,
            Icons.campaign_outlined,
            tr('작업 중에 진행 상황 알려 주기', 'Say what the bot is doing'),
            tr(
              '봇이 오래 작업하면 30초마다 짧게 알려 줘요.',
              'While the bot works, a short update every 30 seconds.',
            ),
          ),
        ],
      ),
    ),
  );
}

/// Picks one bot's Walkie voice from the computer's and the phone's voices,
/// each with a sample to hear first.
class BotVoicePage extends StatefulWidget {
  const BotVoicePage({
    super.key,
    required this.api,
    required this.name,
    required this.voices,
    required this.onChoose,
    this.phoneVoices = const [],
    this.computerReady = true,
    this.computerVoice,
    this.chosen,
  });

  final MausApi? api;
  final String name;
  final List<ComputerVoice> voices;
  final List<PhoneVoice> phoneVoices;

  /// Whether the computer can speak; without it replies read on the phone.
  final bool computerReady;

  /// The voice picked for the bot on the computer, followed without a pick.
  final String? computerVoice;

  /// The voice picked on this phone.
  final String? chosen;
  final Future<void> Function(String? voice) onChoose;

  @override
  State<BotVoicePage> createState() => _BotVoicePageState();
}

class _BotVoicePageState extends State<BotVoicePage> {
  /// The row whose sample plays: a voice id, '' for the computer's pick.
  String? _playing;
  int _sampleRun = 0;
  late String? _chosen = widget.chosen;
  bool _saving = false;

  String get _computerLine {
    if (!widget.computerReady) {
      return tr('휴대폰의 기본 목소리', 'The phone\'s default voice');
    }
    final own = widget.computerVoice?.trim() ?? '';
    if (own.isEmpty) return tr('컴퓨터의 기본 목소리', 'Your computer\'s default voice');
    final label =
        widget.voices.where((voice) => voice.id == own).firstOrNull?.label ??
        own;
    return tr('컴퓨터에서 고른 $label', '$label, picked on your computer');
  }

  Future<void> _play(String row, String? voice) async {
    if (_playing == row) {
      await ReadAloud.stop();
      return;
    }
    final run = ++_sampleRun;
    setState(() => _playing = row);
    try {
      await ReadAloud.speak(_sample, api: widget.api, voiceId: voice);
    } catch (_) {
      if (mounted && run == _sampleRun) {
        notice(
          context,
          tr('음성 샘플을 재생하지 못했어요.', 'Couldn\'t play the voice sample.'),
        );
      }
    } finally {
      if (mounted && run == _sampleRun) setState(() => _playing = null);
    }
  }

  Future<void> _choose(String? voice) async {
    if (_saving || voice == _chosen) return;
    final before = _chosen;
    setState(() {
      _saving = true;
      _chosen = voice;
    });
    try {
      await widget.onChoose(voice);
    } catch (_) {
      if (mounted) {
        setState(() => _chosen = before);
        notice(context, tr('목소리를 저장하지 못했어요.', 'Couldn\'t save the voice.'));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    if (_playing != null) unawaited(ReadAloud.stop());
    super.dispose();
  }

  Widget _row({
    required String row,
    required String? voice,
    required String title,
    String? subtitle,
  }) {
    final picked = voice == _chosen;
    final playing = _playing == row;
    return ListTile(
      key: Key('voice-$row'),
      leading: Icon(
        picked ? Icons.radio_button_checked : Icons.radio_button_unchecked,
        color: picked ? Theme.of(context).colorScheme.primary : null,
      ),
      title: Text(title),
      subtitle: subtitle == null || subtitle.isEmpty
          ? null
          : Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      selected: picked,
      onTap: _saving ? null : () => _choose(voice),
      trailing: IconButton(
        key: Key('voice-sample-$row'),
        tooltip: playing
            ? tr('샘플 멈추기', 'Stop sample')
            : tr('샘플 들어 보기', 'Play a sample'),
        icon: Icon(
          playing ? Icons.stop_circle_outlined : Icons.play_circle_outline,
        ),
        onPressed: () => _play(row, voice ?? widget.computerVoice),
      ),
    );
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
        color: Theme.of(context).colorScheme.primary,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(tr('${widget.name}의 목소리', '${widget.name}\'s voice')),
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              tr(
                '눌러 말하기에서 이 봇의 답을 읽을 때 써요. 이 휴대폰에만 적용돼요.',
                "This voice reads the bot's push-to-talk replies on this phone.",
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          _row(
            row: '',
            voice: null,
            title: widget.computerReady
                ? tr('컴퓨터 설정 따르기', 'Follow your computer')
                : tr('기본 목소리', 'Default voice'),
            subtitle: _computerLine,
          ),
          if (widget.computerReady) ...[
            const Divider(),
            _heading(tr('컴퓨터 목소리', 'Computer voices')),
            if (widget.voices.isEmpty)
              ListTile(
                title: Text(
                  tr(
                    '컴퓨터에서 목소리 목록을 받지 못했어요.',
                    'Couldn\'t get the voices from your computer.',
                  ),
                ),
              ),
            for (final voice in widget.voices)
              _row(
                row: voice.id,
                voice: voice.id,
                title: voice.label,
                subtitle: voice.description,
              ),
          ],
          if (widget.phoneVoices.isNotEmpty) ...[
            const Divider(),
            _heading(tr('휴대폰 목소리', 'Phone voices')),
            for (final voice in widget.phoneVoices)
              _row(
                row: voice.id,
                voice: voice.id,
                title: _phoneLabel(widget.phoneVoices, voice.id),
                subtitle: voice.network
                    ? tr('인터넷이 연결돼 있어야 읽어요', 'Needs an internet connection')
                    : null,
              ),
          ],
        ],
      ),
    ),
  );
}
