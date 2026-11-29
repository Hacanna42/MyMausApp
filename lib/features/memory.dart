import 'dart:async';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'memory_rules.dart';
import 'profile_ui.dart';

/// What the whole team remembers: people, places, decisions and terms every
/// bot may use, plus bots' suggestions waiting to be remembered or skipped.
class TeamMemoryPage extends StatefulWidget {
  const TeamMemoryPage({super.key, required this.store, this.api});
  final Workspace store;

  /// Replaces the store's client in tests.
  final MausApi? api;

  @override
  State<TeamMemoryPage> createState() => _TeamMemoryPageState();
}

class _TeamMemoryPageState extends State<TeamMemoryPage> {
  String section = '';
  List<MemoryEntry>? entries;
  String? error;
  bool forbidden = false;
  bool loading = true;
  final _busy = <(MausApi?, String, String)>{};
  late MausApi? _api;
  int _loadId = 0;
  StreamSubscription<Json>? _frames;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _api = widget.api ?? widget.store.api;
    widget.store.addListener(_connectionChanged);
    unawaited(_load());
    _frames = widget.store.frames.listen((frame) {
      final kind = '${frame['kind'] ?? frame['type'] ?? ''}'.toLowerCase();
      if (!kind.contains('memory')) return;
      _debounce?.cancel();
      _debounce = Timer(const Duration(seconds: 1), () => unawaited(_load()));
    });
  }

  @override
  void dispose() {
    widget.store.removeListener(_connectionChanged);
    _debounce?.cancel();
    unawaited(_frames?.cancel());
    super.dispose();
  }

  bool _isBusy(String key) => _busy.contains((_api, section, key));

  void _connectionChanged() {
    final api = widget.api ?? widget.store.api;
    if (identical(_api, api)) return;
    _debounce?.cancel();
    setState(() {
      _api = api;
      section = '';
      entries = null;
      loading = true;
    });
    unawaited(_load());
  }

  bool _matches(MausApi? api, String selected) =>
      mounted && identical(_api, api) && section == selected;

  Future<void> _load() async {
    final id = ++_loadId;
    final api = _api;
    final asked = section;
    try {
      final result = await (api ?? (throw const ApiError(401))).call(
        'GET',
        '/api/team-memory',
        query: {'section': asked},
      );
      if (id != _loadId || !_matches(api, asked)) return;
      setState(() {
        entries = parseMemory(result);
        error = null;
        forbidden = false;
        loading = false;
      });
    } catch (failure) {
      if (id != _loadId || !_matches(api, asked)) return;
      setState(() {
        entries = null;
        loading = false;
        forbidden = isForbidden(failure);
        error = featureFailure(
          failure,
          forbidden: tr(
            '이 연결에서는 팀 메모리를 볼 권한이 없어요. 컴퓨터의 OpenMausBot에서 이 휴대폰의 권한을 확인해 주세요.',
            'This connection can\'t view team memory. Check this phone\'s permissions in OpenMausBot on the computer.',
          ),
          missing: tr(
            '이 컴퓨터의 OpenMausBot 버전은 팀 메모리를 지원하지 않아요. 컴퓨터 앱을 업데이트해 주세요.',
            'This computer\'s OpenMausBot version doesn\'t support team memory. Update the app on the computer.',
          ),
        );
      });
    }
  }

  /// Reloads the current list after each change so overlapping replies cannot
  /// replace a newer list with the snapshot from an earlier edit.
  Future<bool> _change(
    String key,
    String method,
    String path,
    String failed, {
    Json? body,
    String? revision,
  }) async {
    final api = _api;
    final selected = section;
    final action = (api, selected, key);
    if (_busy.contains(action)) return false;
    setState(() => _busy.add(action));
    try {
      await (api ?? (throw const ApiError(401))).call(
        method,
        path,
        body: method == 'PATCH' && revision != null
            ? {...?body, 'expectedRevision': revision}
            : body,
        query: {
          'section': selected,
          if (method == 'DELETE' && revision != null) 'revision': revision,
        },
      );
      if (_matches(api, selected)) await _load();
      return true;
    } catch (failure) {
      if (mounted && _matches(api, selected)) {
        final changed =
            failure is ApiError && const {409, 428}.contains(failure.status);
        notice(
          context,
          changed && method != 'POST'
              ? tr(
                  '팀 메모리가 바뀌었어요. 다시 연 뒤 변경해 주세요.',
                  'Team memory changed. Open it again, then make your change.',
                )
              : '$failed ${featureFailure(failure, forbidden: tr('이 연결에서는 팀 메모리를 바꿀 권한이 없어요.', 'This connection can\'t change team memory.'), missing: tr('이 항목을 찾을 수 없어요. 이미 지워졌을 수 있어요.', 'Can\'t find this item. It may already be deleted.'))}',
        );
        if (changed ||
            isForbidden(failure) ||
            (failure is ApiError && failure.status == 404)) {
          await _load();
        }
      }
      return false;
    } finally {
      if (mounted) setState(() => _busy.remove(action));
    }
  }

  String _entryPath(MemoryEntry entry) =>
      '/api/team-memory/${routeId(entry.id)}';

  Future<void> _remember(MemoryEntry entry) => _change(
    entry.id,
    'PATCH',
    _entryPath(entry),
    tr('기억하지 못했어요.', 'Couldn\'t remember it.'),
    body: {'accept': true},
    revision: entry.revision,
  );

  Future<void> _skip(MemoryEntry entry) => _change(
    entry.id,
    'DELETE',
    _entryPath(entry),
    tr('건너뛰지 못했어요.', 'Couldn\'t skip it.'),
    revision: entry.revision,
  );

  Future<bool> _remove(MemoryEntry entry) async {
    final api = _api;
    final selected = section;
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('이 항목을 지울까요?', 'Delete this item?')),
        content: Text(
          tr(
            '‘${entry.name}’ 항목을 지우면 모든 봇이 더 이상 기억하지 않아요.',
            'If you delete ‘${entry.name}’, no bot will remember it anymore.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(tr('취소', 'Cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xffb3261e),
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(tr('지우기', 'Delete')),
          ),
        ],
      ),
    );
    if (sure != true || !_matches(api, selected)) return false;
    return _change(
      entry.id,
      'DELETE',
      _entryPath(entry),
      tr('지우지 못했어요.', 'Couldn\'t delete it.'),
      revision: entry.revision,
    );
  }

  Future<void> _edit(MemoryEntry? entry) async {
    final api = _api;
    final selected = section;
    final result = await showModalBottomSheet<_Draft>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _EntrySheet(entry: entry),
    );
    if (result == null || !_matches(api, selected)) return;
    if (result.remove && entry != null) {
      await _remove(entry);
    } else if (entry == null) {
      await _change(
        'new',
        'POST',
        '/api/team-memory',
        tr('추가하지 못했어요.', 'Couldn\'t add it.'),
        body: {
          'kind': result.kind,
          'name': result.name.trim(),
          'detail': result.detail.trim(),
        },
      );
    } else if (result.detail.trim() != entry.detail) {
      await _change(
        entry.id,
        'PATCH',
        _entryPath(entry),
        tr('저장하지 못했어요.', 'Couldn\'t save it.'),
        body: {'detail': result.detail.trim()},
        revision: entry.revision,
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final sections = memorySections(widget.store.bots.values);
      final list = entries;
      return Scaffold(
        appBar: AppBar(title: Text(tr('팀 메모리', 'Team memory'))),
        floatingActionButton: list == null || forbidden
            ? null
            : FloatingActionButton.extended(
                onPressed: _isBusy('new') ? null : () => _edit(null),
                icon: const Icon(Icons.add),
                label: Text(tr('추가', 'Add')),
              ),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(18, 6, 18, 96),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                      child: Text(
                        tr(
                          '여기 적힌 사람, 장소, 결정, 용어는 이 팀의 모든 봇이 함께 기억해요.',
                          'Every bot on this team remembers the people, places, decisions, and terms here.',
                        ),
                        style: quiet,
                      ),
                    ),
                    if (sections.length > 1)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            for (final item in sections)
                              ChoiceChip(
                                label: Text(sectionLabel(item)),
                                selected: item == section,
                                onSelected: (_) {
                                  if (item == section) return;
                                  setState(() {
                                    section = item;
                                    entries = null;
                                    loading = true;
                                  });
                                  unawaited(_load());
                                },
                              ),
                          ],
                        ),
                      ),
                    if (list == null)
                      StateMessage(
                        icon: forbidden
                            ? Icons.lock_outline
                            : Icons.cloud_off_outlined,
                        text:
                            error ??
                            tr('팀 메모리를 불러오지 못했어요.', "Team memory didn't load."),
                        action: forbidden ? null : tr('다시 시도', 'Retry'),
                        onAction: forbidden ? null : _load,
                      )
                    else
                      ..._entries(list),
                  ],
                ),
              ),
      );
    },
  );

  List<Widget> _entries(List<MemoryEntry> list) {
    if (list.isEmpty) {
      return [
        StateMessage(
          icon: Icons.lightbulb_outline,
          text: tr(
            '아직 팀이 함께 기억하는 내용이 없어요. 추가 버튼으로 사람이나 용어를 적어 보세요.',
            'Your team doesn\'t remember anything yet. Tap Add to note a person or a term.',
          ),
        ),
      ];
    }
    final (:pending, :groups) = groupMemory(list);
    return [
      if (pending.isNotEmpty)
        FormSection(
          title: tr('확인을 기다리는 제안', 'Suggestions to review'),
          footer: tr(
            '봇이 기억해 두자고 제안한 내용이에요. 기억하면 모든 봇이 써요.',
            'Things bots suggest remembering. Once you remember one, every bot uses it.',
          ),
          children: [
            for (final entry in pending)
              _ProposalTile(
                entry: entry,
                busy: _isBusy(entry.id),
                onRemember: () => _remember(entry),
                onSkip: () => _skip(entry),
              ),
          ],
        ),
      for (final (kind, group) in groups)
        FormSection(
          title: kindLabel(kind),
          children: [
            for (final entry in group)
              ListTile(
                leading: Icon(kindIcon(kind), color: moss),
                title: Text(entry.name),
                subtitle: Text(
                  [
                    if (entry.detail.isNotEmpty) entry.detail,
                    if (entry.aliases.isNotEmpty)
                      tr(
                        '다른 이름: ${entry.aliases.join(', ')}',
                        'Also called: ${entry.aliases.join(', ')}',
                      ),
                    ?entry.sourceLine,
                  ].join('\n'),
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: _isBusy(entry.id)
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.chevron_right),
                onTap: _isBusy(entry.id) ? null : () => _edit(entry),
              ),
          ],
        ),
    ];
  }
}

IconData kindIcon(String kind) => switch (kind) {
  'person' => Icons.person_outline,
  'place' => Icons.place_outlined,
  'decision' => Icons.gavel_outlined,
  _ => Icons.menu_book_outlined,
};

class _ProposalTile extends StatelessWidget {
  const _ProposalTile({
    required this.entry,
    required this.busy,
    required this.onRemember,
    required this.onSkip,
  });
  final MemoryEntry entry;
  final bool busy;
  final VoidCallback onRemember;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(kindIcon(entry.kind), size: 19, color: moss),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                entry.name,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            Text(kindLabel(entry.kind), style: quiet),
          ],
        ),
        if (entry.detail.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 29, top: 4),
            child: Text(entry.detail),
          ),
        if (entry.sourceLine case final source?)
          Padding(
            padding: const EdgeInsets.only(left: 29, top: 2),
            child: Text(source, style: quiet),
          ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: busy ? null : onSkip,
              child: Text(tr('건너뛰기', 'Skip')),
            ),
            const SizedBox(width: 6),
            FilledButton.tonal(
              onPressed: busy ? null : onRemember,
              child: Text(tr('기억하기', 'Remember')),
            ),
          ],
        ),
      ],
    ),
  );
}

typedef _Draft = ({String kind, String name, String detail, bool remove});

/// Adds an entry (kind, name, detail) or edits one's detail. The name and
/// kind of a saved entry stay as they are, matching the computer.
class _EntrySheet extends StatefulWidget {
  const _EntrySheet({this.entry});
  final MemoryEntry? entry;

  @override
  State<_EntrySheet> createState() => _EntrySheetState();
}

class _EntrySheetState extends State<_EntrySheet> {
  late String kind = widget.entry?.kind ?? 'person';
  late final name = TextEditingController(text: widget.entry?.name ?? '');
  late final detail = TextEditingController(text: widget.entry?.detail ?? '');

  @override
  void dispose() {
    name.dispose();
    detail.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final problem = memoryProblem(name: name.text, detail: detail.text);
    final unchanged = entry != null && detail.text.trim() == entry.detail;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            entry == null ? tr('팀 메모리에 추가', 'Add to team memory') : entry.name,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 12),
          if (entry == null) ...[
            Wrap(
              spacing: 6,
              children: [
                for (final option in memoryKinds)
                  ChoiceChip(
                    avatar: Icon(kindIcon(option), size: 17),
                    label: Text(kindLabel(option)),
                    selected: kind == option,
                    onSelected: (_) => setState(() => kind = option),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: name,
              autofocus: true,
              maxLength: memoryNameLimit,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: tr('이름', 'Name'),
                hintText: tr(
                  '예: 김민지, 판교 사무실, 주간 회의',
                  'e.g. Jane Lee, Downtown office, Weekly meeting',
                ),
              ),
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                [kindLabel(entry.kind), ?entry.sourceLine].join(' · '),
                style: quiet,
              ),
            ),
          TextField(
            controller: detail,
            minLines: 3,
            maxLines: 8,
            maxLength: memoryDetailLimit,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: tr('설명', 'Description'),
              hintText: tr(
                '봇이 알아 두면 좋은 내용을 적어 주세요.',
                'Write what the bots should know.',
              ),
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              if (entry != null)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xffb3261e),
                  ),
                  onPressed: () => Navigator.pop<_Draft>(context, (
                    kind: kind,
                    name: name.text,
                    detail: detail.text,
                    remove: true,
                  )),
                  icon: const Icon(Icons.delete_outline),
                  label: Text(tr('지우기', 'Delete')),
                ),
              const Spacer(),
              FilledButton(
                onPressed: problem != null || unchanged
                    ? null
                    : () => Navigator.pop<_Draft>(context, (
                        kind: kind,
                        name: name.text,
                        detail: detail.text,
                        remove: false,
                      )),
                child: Text(entry == null ? tr('추가', 'Add') : tr('저장', 'Save')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
