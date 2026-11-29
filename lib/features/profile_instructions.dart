import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'profile_rules.dart';
import 'profile_ui.dart';

/// The bot's standing instructions (`soul`), edited as one text and saved
/// with PATCH /api/bots/:id/profile.
class InstructionsPage extends StatefulWidget {
  const InstructionsPage({
    super.key,
    required this.store,
    required this.botId,
    this.api,
  });
  final Workspace store;
  final String botId;
  final MausApi? api;

  @override
  State<InstructionsPage> createState() => _InstructionsPageState();
}

class _InstructionsPageState extends State<InstructionsPage> {
  late final TextEditingController text;
  late final MausApi? _openedApi;
  late String saved;
  bool saving = false;
  bool changedOnComputer = false;
  bool _connectionChanged = false;

  MausApi? get _api => widget.api ?? widget.store.api;

  String _soul() => field(widget.store.bots[widget.botId], 'soul') ?? '';

  @override
  void initState() {
    super.initState();
    _openedApi = _api;
    saved = _soul();
    text = TextEditingController(text: saved)..addListener(_redraw);
    widget.store.addListener(_sync);
  }

  @override
  void dispose() {
    widget.store.removeListener(_sync);
    text.dispose();
    super.dispose();
  }

  void _redraw() => setState(() {});

  void _sync() {
    if (_connectionChanged) return;
    if (!identical(_openedApi, _api)) {
      setState(() {
        _connectionChanged = true;
        saved = '';
        text.clear();
      });
      return;
    }
    final latest = _soul();
    if (latest == saved || !mounted) return;
    setState(() {
      if (text.text == saved) {
        text.text = latest;
      } else {
        changedOnComputer = true;
      }
      saved = latest;
    });
  }

  bool get _dirty => text.text != saved;
  int get _bytes => instructionBytes(text.text.trim());
  bool get _tooLong => _bytes > instructionsLimit;

  Future<void> _save() async {
    final api = _openedApi;
    if (api == null || _connectionChanged || saving || !_dirty || _tooLong) {
      return;
    }
    final value = text.text.trim();
    setState(() => saving = true);
    try {
      final result = await api.call(
        'PATCH',
        '/api/bots/${routeId(widget.botId)}/profile',
        body: {'soul': value},
      );
      if (!mounted || _connectionChanged) return;
      saved = field(object(result['bot']), 'soul') ?? value;
      text.text = saved;
      changedOnComputer = false;
      applyBot(
        widget.store,
        result['bot'] ?? {'id': widget.botId, 'soul': value},
      );
      Navigator.of(context).pop();
    } catch (failure) {
      if (mounted && !_connectionChanged) {
        final reason = featureFailure(
          failure,
          forbidden: tr(
            '이 연결에서는 봇 설정을 바꿀 권한이 없어요.',
            'This connection can\'t change bot settings.',
          ),
        );
        notice(
          context,
          tr(
            '지시사항을 저장하지 못했어요. $reason',
            'Couldn\'t save the instructions. $reason',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _leave() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('저장하지 않고 나갈까요?', 'Leave without saving?')),
        content: Text(
          tr(
            '고친 지시사항은 저장되지 않아요.',
            'Your changes to the instructions won\'t be saved.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(tr('계속 쓰기', 'Keep editing')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(tr('나가기', 'Leave')),
          ),
        ],
      ),
    );
    if (discard == true && mounted) {
      text.text = saved;
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_dirty,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) _leave();
    },
    child: Scaffold(
      appBar: AppBar(
        title: Text(tr('지시사항', 'Instructions')),
        actions: [
          TextButton(
            onPressed: _openedApi != null && _dirty && !_tooLong && !saving
                ? _save
                : null,
            child: Text(saving ? tr('저장 중…', 'Saving…') : tr('저장', 'Save')),
          ),
        ],
      ),
      body: _connectionChanged
          ? StateMessage(
              icon: Icons.link_off,
              text: tr(
                '컴퓨터가 바뀌었어요. 현재 컴퓨터에서 봇 설정을 다시 열어 주세요.',
                'The computer changed. Open the bot settings again on the current computer.',
              ),
            )
          : SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      tr(
                        '이 봇이 모든 대화에서 따르는 기본 지시예요. 성격, 말투, 하는 일, 지켜야 할 규칙을 적어 주세요.',
                        'The standing instructions this bot follows in every chat. Describe its personality, tone, job, and rules to keep.',
                      ),
                      style: quiet,
                    ),
                    if (changedOnComputer) ...[
                      const SizedBox(height: 10),
                      ChangedOnComputerBanner(
                        onReload: () => setState(() {
                          text.text = saved;
                          changedOnComputer = false;
                        }),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Expanded(
                      child: TextField(
                        controller: text,
                        readOnly: saving || _openedApi == null,
                        expands: true,
                        maxLines: null,
                        minLines: null,
                        textAlignVertical: TextAlignVertical.top,
                        keyboardType: TextInputType.multiline,
                        decoration: InputDecoration(
                          hintText: tr(
                            '출처를 밝히고 결론부터 짧게 말해 줘.',
                            'Cite your sources and give the answer first, briefly.',
                          ),
                          errorText: _tooLong
                              ? tr(
                                  '지시사항이 너무 길어요. 조금 줄여 주세요.',
                                  'The instructions are too long. Shorten them a little.',
                                )
                              : null,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      tr(
                        '$_bytes / $instructionsLimit 바이트',
                        '$_bytes / $instructionsLimit bytes',
                      ),
                      textAlign: TextAlign.end,
                      style: quiet.copyWith(
                        color: _tooLong ? const Color(0xffb3261e) : null,
                      ),
                    ),
                  ],
                ),
              ),
            ),
    ),
  );
}
