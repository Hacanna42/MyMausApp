import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import 'read_aloud.dart';

class WalkieVoice {
  static const _key = 'mymaus.walkie.agentVoice';

  static Future<bool> usesBotVoice() async =>
      (await SharedPreferences.getInstance()).getBool(_key) ?? true;

  static Future<void> setUsesBotVoice(bool enabled) async {
    if (!await (await SharedPreferences.getInstance()).setBool(_key, enabled)) {
      throw StateError('Could not save Walkie voice preference');
    }
  }
}

class WalkieVoicePage extends StatefulWidget {
  const WalkieVoicePage({super.key, required this.api, this.voiceId});

  final MausApi? api;
  final String? voiceId;

  @override
  State<WalkieVoicePage> createState() => _WalkieVoicePageState();
}

enum _VoiceStatus { checking, configured, missing, unreachable }

class _WalkieVoicePageState extends State<WalkieVoicePage> {
  static String get _sample => tr(
    '안녕하세요. 눌러 말하기에서는 이렇게 답변을 읽어 줘요.',
    'Hello. This is how replies sound in push to talk.',
  );
  bool? _botVoice;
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
      if (mounted) setState(() => _botVoice = botVoice);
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
    if (mounted) setState(() => _status = status);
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
        voiceId: _botVoice == false ? null : widget.voiceId,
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
    appBar: AppBar(title: Text(tr('눌러 말하기 음성 설정', 'Push to talk voice'))),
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
                '컴퓨터에 음성이 설정돼 있어요.',
                'Your computer has a voice set up.',
              ),
              _VoiceStatus.missing => tr(
                '컴퓨터에 음성이 설정돼 있지 않아요. 휴대폰 목소리로 읽어요.',
                'Your computer has no voice set up. Replies use the phone\'s voice.',
              ),
              _VoiceStatus.unreachable => tr(
                '컴퓨터에 연결할 수 없어요. 휴대폰 목소리로 읽어요.',
                'Can\'t reach your computer. Replies use the phone\'s voice.',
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
                '끄면 컴퓨터의 기본 목소리를 사용해요.',
                'When off, the computer\'s default voice is used.',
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
        ],
      ),
    ),
  );
}
