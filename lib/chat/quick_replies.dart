import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';

/// One tap-to-send prompt above the composer.
class QuickReply {
  const QuickReply(this.id, this.title, this.prompt, this.icon);
  final String id;
  final String title;
  final String prompt;
  final String icon;

  Json toJson() => {'id': id, 'title': title, 'prompt': prompt, 'icon': icon};

  static QuickReply? fromJson(Json row) {
    final title = field(row, 'title')?.trim() ?? '';
    final prompt = field(row, 'prompt')?.trim() ?? '';
    if (title.isEmpty || prompt.isEmpty) return null;
    return QuickReply(
      field(row, 'id') ?? requestId(),
      title,
      prompt,
      quickReplyIcons.containsKey(field(row, 'icon'))
          ? field(row, 'icon')!
          : 'send',
    );
  }
}

const quickReplyIcons = <String, IconData>{
  'next': Icons.arrow_forward,
  'diff': Icons.difference_outlined,
  'tests': Icons.science_outlined,
  'explain': Icons.lightbulb_outline,
  'build': Icons.build_outlined,
  'bug': Icons.bug_report_outlined,
  'document': Icons.description_outlined,
  'terminal': Icons.terminal,
  'send': Icons.send_outlined,
  'search': Icons.search,
  'history': Icons.history,
  'list': Icons.checklist,
};

/// The starting list in the app's language. Each language keeps one const
/// list, so the same language always yields the same (equal) replies.
List<QuickReply> get defaultQuickReplies => appLanguage == AppLanguage.en
    ? _defaultQuickRepliesEn
    : _defaultQuickRepliesKo;

const _defaultQuickRepliesEn = [
  QuickReply(
    'default.diff',
    'Show changes',
    'Show me the latest git diff.',
    'diff',
  ),
  QuickReply(
    'default.tests',
    'Run tests',
    'Please run all the automated tests.',
    'tests',
  ),
  QuickReply(
    'default.explain',
    'Explain steps',
    'Please explain the changes in detail.',
    'explain',
  ),
  QuickReply('default.next', 'Next steps', 'What should we do next?', 'next'),
];

const _defaultQuickRepliesKo = [
  QuickReply('default.diff', '변경 사항 보기', '최신 git diff를 보여 주세요.', 'diff'),
  QuickReply('default.tests', '테스트 실행', '자동화된 테스트를 모두 실행해 주세요.', 'tests'),
  QuickReply('default.explain', '단계 설명', '변경 내용을 자세히 설명해 주세요.', 'explain'),
  QuickReply('default.next', '다음 할 일', '다음에는 무엇을 하면 좋을까요?', 'next'),
];

const _key = 'mymaus.quickReplies.v1';

/// Decodes the stored list. Missing or corrupt data falls back to the
/// defaults; a deliberately emptied list stays empty.
List<QuickReply> decodeQuickReplies(String? raw) {
  if (raw == null) return defaultQuickReplies;
  try {
    final rows = jsonDecode(raw);
    if (rows is! List) return defaultQuickReplies;
    return objects(rows).map(QuickReply.fromJson).nonNulls.toList();
  } on FormatException {
    return defaultQuickReplies;
  }
}

Future<List<QuickReply>> loadQuickReplies() async =>
    decodeQuickReplies((await SharedPreferences.getInstance()).getString(_key));

Future<void> saveQuickReplies(List<QuickReply> replies) async {
  final stored = await (await SharedPreferences.getInstance()).setString(
    _key,
    jsonEncode(replies.map((r) => r.toJson()).toList()),
  );
  if (!stored) throw StateError('Quick replies could not be stored');
}

/// The editable list. Returns the saved list, or null when nothing changed.
Future<List<QuickReply>?> editQuickReplies(
  BuildContext context,
  List<QuickReply> current,
) => Navigator.of(context).push<List<QuickReply>>(
  MaterialPageRoute(builder: (_) => _QuickReplyEditor(current)),
);

class _QuickReplyEditor extends StatefulWidget {
  const _QuickReplyEditor(this.initial);
  final List<QuickReply> initial;

  @override
  State<_QuickReplyEditor> createState() => _QuickReplyEditorState();
}

class _QuickReplyEditorState extends State<_QuickReplyEditor> {
  late var replies = [...widget.initial];
  bool _saving = false;

  Future<void> _restoreDefaults() async {
    final restore = await confirm(
      context,
      title: tr('기본 빠른 답장으로 되돌릴까요?', 'Restore the default quick replies?'),
      body: tr(
        '편집 중인 목록을 기본 답장으로 되돌려요. 저장을 눌러야 적용돼요.',
        'This restores the default replies in the editor. Tap Save to apply them.',
      ),
      action: tr('기본값으로 복원', 'Restore defaults'),
    );
    if (!mounted || !restore) return;
    setState(() => replies = [...defaultQuickReplies]);
  }

  Future<void> _save() async {
    if (_saving) return;
    final snapshot = List<QuickReply>.of(replies);
    setState(() => _saving = true);
    try {
      await saveQuickReplies(snapshot);
      if (mounted) Navigator.pop(context, snapshot);
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr(
            '빠른 답장을 저장하지 못했어요. 다시 시도해 주세요.',
            "Couldn't save quick replies. Please try again.",
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _move(int from, int to) {
    if (_saving || from == to) return;
    setState(() => replies.insert(to, replies.removeAt(from)));
  }

  Future<void> _edit([int? index]) async {
    final existing = index == null ? null : replies[index];
    var title = existing?.title ?? '';
    var prompt = existing?.prompt ?? '';
    var icon = existing?.icon ?? 'send';
    final saved = await showDialog<QuickReply>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, setInner) => AlertDialog(
          title: Text(
            existing == null
                ? tr('빠른 답장 추가', 'Add quick reply')
                : tr('빠른 답장 수정', 'Edit quick reply'),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  initialValue: existing?.title,
                  autofocus: true,
                  onChanged: (value) => title = value,
                  decoration: InputDecoration(
                    labelText: tr('버튼 이름', 'Button name'),
                  ),
                ),
                TextFormField(
                  initialValue: existing?.prompt,
                  minLines: 1,
                  maxLines: 4,
                  onChanged: (value) => prompt = value,
                  decoration: InputDecoration(
                    labelText: tr('보낼 메시지', 'Message to send'),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 4,
                  children: [
                    for (final entry in quickReplyIcons.entries)
                      IconButton(
                        isSelected: icon == entry.key,
                        onPressed: () => setInner(() => icon = entry.key),
                        icon: Icon(entry.value),
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(tr('취소', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                dialog,
                QuickReply.fromJson({
                  'id': existing?.id ?? requestId(),
                  'title': title,
                  'prompt': prompt,
                  'icon': icon,
                }),
              ),
              child: Text(tr('저장', 'Save')),
            ),
          ],
        ),
      ),
    );
    if (saved == null || !mounted) return;
    setState(() {
      if (index == null) {
        replies = [...replies, saved];
      } else {
        replies = [...replies]..[index] = saved;
      }
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(tr('빠른 답장', 'Quick replies')),
      actions: [
        IconButton(
          tooltip: tr('기본값으로 되돌리기', 'Restore defaults'),
          onPressed: _saving ? null : _restoreDefaults,
          icon: const Icon(Icons.restart_alt),
        ),
        TextButton(
          onPressed: _saving ? null : _save,
          child: Text(tr('저장', 'Save')),
        ),
      ],
    ),
    floatingActionButton: FloatingActionButton(
      tooltip: tr('추가', 'Add'),
      onPressed: _saving ? null : _edit,
      child: const Icon(Icons.add),
    ),
    body: replies.isEmpty
        ? Center(
            child: Text(
              tr(
                '아직 빠른 답장이 없어요. + 버튼을 눌러 추가하세요.',
                'No quick replies yet. Tap + to add one.',
              ),
            ),
          )
        : ReorderableListView.builder(
            itemCount: replies.length,
            onReorder: (from, to) => _move(from, to > from ? to - 1 : to),
            itemBuilder: (context, index) {
              final reply = replies[index];
              return ListTile(
                key: ValueKey(reply.id),
                leading: Icon(quickReplyIcons[reply.icon]),
                title: Text(reply.title),
                subtitle: Text(
                  reply.prompt,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: _saving ? null : () => _edit(index),
                trailing: PopupMenuButton<String>(
                  tooltip: tr(
                    '${reply.title} 옵션',
                    'Options for ${reply.title}',
                  ),
                  enabled: !_saving,
                  onSelected: (action) {
                    switch (action) {
                      case 'up':
                        _move(index, index - 1);
                      case 'down':
                        _move(index, index + 1);
                      case 'remove':
                        setState(() => replies.removeAt(index));
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'up',
                      enabled: index > 0,
                      child: Text(tr('위로 이동', 'Move up')),
                    ),
                    PopupMenuItem(
                      value: 'down',
                      enabled: index < replies.length - 1,
                      child: Text(tr('아래로 이동', 'Move down')),
                    ),
                    PopupMenuItem(
                      value: 'remove',
                      child: Text(tr('삭제', 'Delete')),
                    ),
                  ],
                ),
              );
            },
          ),
  );
}
