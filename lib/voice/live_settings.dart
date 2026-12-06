import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';

enum CallOutput {
  speaker,
  earpiece;

  String get label => switch (this) {
    CallOutput.speaker => tr('스피커', 'Speaker'),
    CallOutput.earpiece => tr('수화기', 'Earpiece'),
  };

  static const _key = 'mymaus.live.output';

  static Future<CallOutput> load() async =>
      (await SharedPreferences.getInstance()).getString(_key) == earpiece.name
      ? earpiece
      : speaker;

  Future<void> save() async {
    if (!await (await SharedPreferences.getInstance()).setString(_key, name)) {
      throw StateError('Could not save call output');
    }
  }
}

class LiveSettingsPage extends StatefulWidget {
  const LiveSettingsPage({
    super.key,
    required this.store,
    this.onOutputChanged,
  });

  final Workspace store;
  final Future<void> Function(CallOutput)? onOutputChanged;

  @override
  State<LiveSettingsPage> createState() => _LiveSettingsPageState();
}

class _LiveSettingsPageState extends State<LiveSettingsPage> {
  static const _openAiVoices = [
    'marin',
    'cedar',
    'alloy',
    'ash',
    'ballad',
    'coral',
    'echo',
    'sage',
    'shimmer',
    'verse',
    'gleam',
    'meridian',
    'quartz',
    'ripple',
    'vesper',
    'willow',
    'stone',
    'delta',
    'cinder',
    'beacon',
    'bossa',
    'tempo',
    'nuri',
    'juni',
    'flitz',
    'brise',
    'sillage',
    'nira',
    'harema',
    'shida',
    'noeul',
  ];
  static const _geminiVoices = [
    'Puck',
    'Charon',
    'Kore',
    'Fenrir',
    'Aoede',
    'Leda',
    'Orus',
    'Zephyr',
  ];

  MausApi? _api;
  CallOutput? _output;
  Json? _live;
  bool _loading = true;
  bool _saving = false;
  bool _savingOutput = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final output = await CallOutput.load();
      if (mounted) setState(() => _output = output);
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr(
            '이 휴대폰의 출력 설정을 읽지 못했어요.',
            'Couldn\'t read this phone\'s sound output setting.',
          ),
        );
      }
    }
    final api = widget.store.api;
    Json? settings;
    try {
      if (api != null) {
        settings = object((await api.call('GET', '/api/config'))['live']);
      }
    } catch (_) {
      // The output selection stays available while the computer is offline.
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (identical(api, widget.store.api)) {
        _api = api;
        _live = settings;
      }
    });
  }

  Future<void> _changeOutput(CallOutput? selected) async {
    if (selected == null || selected == _output || _savingOutput) return;
    setState(() => _savingOutput = true);
    try {
      await selected.save();
      if (mounted) setState(() => _output = selected);
      await widget.onOutputChanged?.call(selected);
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr('출력 설정을 적용하지 못했어요.', 'Couldn\'t change the sound output.'),
        );
      }
    } finally {
      if (mounted) setState(() => _savingOutput = false);
    }
  }

  Future<void> _save(Json patch) async {
    final api = _api;
    if (api == null || _saving) return;
    if (!identical(api, widget.store.api)) {
      notice(
        context,
        tr(
          '연결된 컴퓨터가 바뀌었어요. 통화 설정을 다시 열어 주세요.',
          'You switched computers. Open call settings again.',
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final result = await api.call('PATCH', '/api/live/settings', body: patch);
      final updated = object(result['live']);
      if (updated == null) throw const FormatException('Missing live settings');
      if (mounted && identical(api, widget.store.api)) {
        setState(() => _live = updated);
      }
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr(
            '컴퓨터에 통화 설정을 저장하지 못했어요.',
            'Couldn\'t save call settings on your computer.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final live = _live;
    final provider = field(live, 'provider') ?? 'openai';
    final voiceKey = provider == 'gemini' ? 'geminiVoice' : 'voice';
    final voice = field(live, voiceKey) ?? '';
    final showVoice = const {
      'openai',
      'azure',
      'gemini',
      'custom',
    }.contains(provider);
    final voices = {
      '',
      ...(provider == 'gemini' ? _geminiVoices : _openAiVoices),
      voice,
    };
    final storedIdle = live?['idleMinutes'];
    final idle = storedIdle is int && storedIdle >= 1 && storedIdle <= 60
        ? storedIdle
        : 5;
    final choices = {1, 3, 5, 10, 15, 30, 60, idle}.toList()..sort();
    return Scaffold(
      appBar: AppBar(title: Text(tr('실시간 통화 설정', 'Call settings'))),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: [
            ListTile(
              leading: const Icon(Icons.volume_up_outlined),
              title: Text(tr('소리 출력', 'Sound output')),
              subtitle: Text(
                tr(
                  '이 휴대폰에만 적용돼요. 헤드셋이 연결돼 있으면 헤드셋으로 들려요.',
                  'Applies to this phone. Audio plays through your headset when one is connected.',
                ),
              ),
              trailing: DropdownButton<CallOutput>(
                value: _output,
                onChanged: _output == null || _savingOutput
                    ? null
                    : _changeOutput,
                items: [
                  for (final output in CallOutput.values)
                    DropdownMenuItem(value: output, child: Text(output.label)),
                ],
              ),
            ),
            const Divider(),
            if (_loading)
              ListTile(
                title: Text(
                  tr(
                    '컴퓨터의 통화 설정을 읽고 있어요…',
                    'Loading call settings from your computer…',
                  ),
                ),
              )
            else if (live == null)
              ListTile(
                title: Text(
                  tr(
                    '컴퓨터의 통화 설정을 읽을 수 없어요.',
                    'Can\'t read call settings from your computer.',
                  ),
                ),
              )
            else ...[
              ListTile(
                leading: const Icon(Icons.key_outlined),
                title: Text(tr('통화 공급자 연결', 'Call provider')),
                subtitle: Text(
                  live['configured'] == true
                      ? tr('컴퓨터에 설정돼 있어요.', 'Set this up on your computer.')
                      : tr(
                          '연결 정보는 컴퓨터에서 설정해 주세요.',
                          'Set up the provider on your computer.',
                        ),
                ),
              ),
              if (showVoice)
                ListTile(
                  title: Text(tr('통화 목소리', 'Call voice')),
                  subtitle: Text(
                    tr('다음 통화부터 적용돼요.', 'Applies from your next call.'),
                  ),
                  trailing: DropdownButton<String>(
                    value: voice,
                    onChanged: _saving
                        ? null
                        : (next) {
                            if (next != null) {
                              unawaited(_save({voiceKey: next}));
                            }
                          },
                    items: [
                      for (final id in voices)
                        DropdownMenuItem(
                          value: id,
                          child: Text(
                            id.isEmpty
                                ? tr('기본', 'Default')
                                : '${id[0].toUpperCase()}${id.substring(1)}',
                          ),
                        ),
                    ],
                  ),
                ),
              SwitchListTile(
                title: Text(
                  tr('입력한 메시지의 답도 읽기', 'Also read replies when I type'),
                ),
                subtitle: Text(
                  tr(
                    '끄면 통화 중에 입력한 메시지와 그 답변을 음성 서비스에 보내지 않아요.',
                    'Turn this off to keep messages you type during the call and their replies from going to the voice provider.',
                  ),
                ),
                value: live['readTypedReplies'] == true,
                onChanged: _saving
                    ? null
                    : (enabled) => _save({'readTypedReplies': enabled}),
              ),
              ListTile(
                title: Text(tr('말이 없으면 통화 종료', 'End call after silence')),
                trailing: DropdownButton<int>(
                  value: idle,
                  onChanged: _saving
                      ? null
                      : (next) {
                          if (next != null) {
                            unawaited(_save({'idleMinutes': next}));
                          }
                        },
                  items: [
                    for (final minutes in choices)
                      DropdownMenuItem(
                        value: minutes,
                        child: Text(tr('$minutes분', '$minutes min')),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
