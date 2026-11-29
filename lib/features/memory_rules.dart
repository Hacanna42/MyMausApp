import '../app_language.dart';
import '../protocol.dart';
import 'profile_ui.dart';

/// One team memory entry (GET /api/team-memory?section=).
class MemoryEntry {
  const MemoryEntry({
    required this.id,
    required this.kind,
    required this.name,
    required this.detail,
    required this.aliases,
    required this.accepted,
    this.sourceBot,
    this.sourceName,
    this.updatedAt,
    this.revision,
  });
  final String id;
  final String kind;
  final String name;
  final String detail;
  final List<String> aliases;
  final bool accepted;
  final String? sourceBot;
  final String? sourceName;
  final DateTime? updatedAt;
  final String? revision;

  static MemoryEntry? read(Json row) {
    final id = field(row, 'id');
    final name = field(row, 'name')?.trim();
    if (id == null || !memoryIdSafe(id) || name == null || name.isEmpty) {
      return null;
    }
    final source = object(row['source']);
    return MemoryEntry(
      id: id,
      kind: memoryKinds.contains(field(row, 'kind'))
          ? field(row, 'kind')!
          : 'term',
      name: name,
      detail: field(row, 'detail') ?? '',
      aliases: strings(row['aliases']),
      accepted: (field(row, 'status') ?? 'accepted') == 'accepted',
      sourceBot: field(source, 'botId'),
      sourceName: field(source, 'botName'),
      updatedAt: stampOf(row['updatedAt'] ?? source?['at']),
      revision: field(row, 'revision'),
    );
  }

  /// "내가 추가함" for the person, "(봇 이름) 제안" for a bot.
  String? get sourceLine => switch ((sourceBot, sourceName)) {
    (null, null) => null,
    (_, 'you') || (null, _) => tr('내가 추가함', 'Added by you'),
    (_, final bot?) => tr('$bot 제안', 'Suggested by $bot'),
    (_, null) => tr('봇 제안', 'Suggested by a bot'),
  };
}

const memoryKinds = ['person', 'place', 'decision', 'term'];

String kindLabel(String kind) => switch (kind) {
  'person' => tr('사람', 'Person'),
  'place' => tr('장소', 'Place'),
  'decision' => tr('결정', 'Decision'),
  _ => tr('용어', 'Term'),
};

const memoryNameLimit = 120;
const memoryDetailLimit = 2000;

/// Ids go into the path, so anything that could walk out of it is refused.
bool memoryIdSafe(String id) => RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id);

List<MemoryEntry> parseMemory(Json result) =>
    objects(result['entries']).map(MemoryEntry.read).nonNulls.toList();

/// Proposals waiting for the person, then accepted entries by kind in the
/// order 사람, 장소, 결정, 용어, each sorted by name.
({List<MemoryEntry> pending, List<(String, List<MemoryEntry>)> groups})
groupMemory(List<MemoryEntry> entries) {
  int byName(MemoryEntry a, MemoryEntry b) =>
      a.name.toLowerCase().compareTo(b.name.toLowerCase());
  return (
    pending: entries.where((e) => !e.accepted).toList()..sort(byName),
    groups: [
      for (final kind in memoryKinds)
        if (entries.where((e) => e.accepted && e.kind == kind).toList()
            case final list when list.isNotEmpty)
          (kind, list..sort(byName)),
    ],
  );
}

/// The General section ('') first, then the distinct sections bots sit in.
List<String> memorySections(Iterable<Json> bots) => [
  '',
  ...{
    for (final bot in bots) field(bot, 'section')?.trim() ?? '',
  }.where((section) => section.isNotEmpty),
];

String sectionLabel(String section) =>
    section.isEmpty ? tr('전체 팀', 'Whole team') : section;

String? memoryProblem({required String name, required String detail}) {
  if (name.trim().isEmpty) return tr('이름을 적어 주세요.', 'Enter a name.');
  if (name.trim().length > memoryNameLimit) {
    return tr('이름이 너무 길어요.', 'The name is too long.');
  }
  if (detail.trim().length > memoryDetailLimit) {
    return tr('설명이 너무 길어요.', 'The description is too long.');
  }
  return null;
}
