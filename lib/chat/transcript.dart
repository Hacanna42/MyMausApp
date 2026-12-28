import '../app_language.dart';
import '../protocol.dart';

/// Pure transcript rules shared by the chat screen and its tests. Nothing in
/// here touches the network or Flutter widgets.

/// The visible branch: walk from [leaf] up through `parentId`. An unknown or
/// missing leaf shows every message, as the OpenMausBot clients do.
List<Json> activeBranch(List<Json> all, String? leaf) {
  if (leaf == null) return all;
  return _activeBranch(all, leaf, _indexById(all));
}

Map<String, Json> _indexById(List<Json> all) => {
  for (final row in all) ?field(row, 'id'): row,
};

List<Json> _activeBranch(List<Json> all, String leaf, Map<String, Json> byId) {
  var current = byId[leaf];
  if (current == null) return all;
  final visible = <Json>[];
  final seen = <String>{};
  while (current != null && seen.add(field(current, 'id')!)) {
    visible.add(current);
    current = byId[field(current, 'parentId')];
  }
  return visible.reversed.toList();
}

bool _userText(Json row) =>
    row['role'] == 'user' && (row['kind'] ?? 'text') == 'text';

/// Edited versions of one user message: user text siblings under the same
/// parent, oldest first.
List<Json> versionsOf(List<Json> all, Json message) {
  if (!_userText(message)) return const [];
  return all
      .where((row) => _userText(row) && row['parentId'] == message['parentId'])
      .toList()
    ..sort(_compareVersions);
}

int _compareVersions(Json a, Json b) {
  final time = numberOf(a['at']).compareTo(numberOf(b['at']));
  return time != 0
      ? time
      : (field(a, 'id') ?? '').compareTo(field(b, 'id') ?? '');
}

/// Lookups shared by all rows rendered from the same message snapshot.
class TranscriptIndex {
  TranscriptIndex(this._all);

  final List<Json> _all;
  late final _byId = _indexById(_all);
  late final _byParent = _indexVersions();

  List<Json> branch(String? leaf) =>
      leaf == null ? _all : _activeBranch(_all, leaf, _byId);

  Json? message(String? id) => id == null ? null : _byId[id];

  List<Json> versions(Json message) => _userText(message)
      ? _byParent[message['parentId']] ?? const []
      : const [];

  Map<Object?, List<Json>> _indexVersions() {
    final groups = <Object?, List<Json>>{};
    for (final row in _all) {
      if (_userText(row)) (groups[row['parentId']] ??= []).add(row);
    }
    for (final versions in groups.values) {
      versions.sort(_compareVersions);
    }
    return groups;
  }
}

num numberOf(Object? value) => value is num ? value : 0;

// MARK: attachment tags

final _tag = RegExp(
  r'^<attached-(image|file)[\t ]+path="([^"\r\n]*)"(?:[\t ]+name="([^"\r\n]*)")?[\t ]*/>[\t ]*$',
);
final _fence = RegExp(r'^ {0,3}(`{3,}|~{3,})');

String escapeAttribute(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String _decode(String value) => value
    .replaceAll('&#9;', '\t')
    .replaceAll('&#10;', '\n')
    .replaceAll('&#13;', '\r')
    .replaceAll('&quot;', '"')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');

/// One transport tag line the harness reads.
String attachmentTag(String kind, String path, String name) {
  final label = name.trim();
  return '<attached-$kind path="${escapeAttribute(path)}"'
      '${label.isEmpty ? '' : ' name="${escapeAttribute(label)}"'} />';
}

/// Message text with its standalone attachment tag lines lifted out. Tags
/// inside fenced code stay text. Each attachment is `{kind, path, name}`.
({String text, List<Json> attachments}) splitAttachments(String source) {
  final visible = <String>[];
  final found = <Json>[];
  String? fence;
  for (final line in source.split('\n')) {
    final marker = _fence.firstMatch(line)?.group(1);
    if (marker != null) {
      if (fence == null) {
        fence = marker;
      } else if (marker[0] == fence[0] && marker.length >= fence.length) {
        fence = null;
      }
    }
    final match = fence == null && marker == null
        ? _tag.firstMatch(line.trimRight())
        : null;
    if (match == null) {
      visible.add(line);
      continue;
    }
    final path = _decode(match.group(2)!);
    if (path.isEmpty) continue;
    found.add({
      'kind': match.group(1),
      'path': path,
      'name': displayName(match.group(3), path, match.group(1)!),
    });
  }
  return (text: visible.join('\n').trim(), attachments: found);
}

String displayName(String? provided, String path, String kind) {
  String? base(String? value) {
    final part = value
        ?.trim()
        .split(RegExp(r'[/\\]'))
        .lastWhere((s) => s.isNotEmpty, orElse: () => '');
    return part == null || part.isEmpty || part == '.' || part == '..'
        ? null
        : part;
  }

  return base(provided == null ? null : _decode(provided)) ??
      base(path) ??
      (kind == 'image' ? tr('이미지', 'Image') : tr('파일', 'File'));
}

/// Every attachment a message shows: wire attachments plus text tags,
/// deduplicated by path.
List<Json> messageAttachments(Json message, {List<Json>? textAttachments}) {
  final seen = <String>{};
  return [
    for (final item in [
      ...objects(message['attachments']),
      ...(textAttachments ??
          splitAttachments(field(message, 'text') ?? '').attachments),
    ])
      if (field(item, 'path') case final path?
          when path.isNotEmpty &&
              const ['image', 'file'].contains(item['kind']) &&
              seen.add(path))
        {...item, 'name': displayName(field(item, 'name'), path, item['kind'])},
  ];
}

// MARK: message actions

/// The text "copy" puts on the clipboard: attachment tags removed. An options
/// card copies its title and subtitle.
String copyableText(Json message) {
  if (object(message['card']) case final card?) {
    return [
      field(card, 'title'),
      field(card, 'subtitle'),
    ].whereType<String>().where((s) => s.trim().isNotEmpty).join('\n').trim();
  }
  return splitAttachments(field(message, 'text') ?? '').text;
}

/// Only plain user text without attachments can be edited in place.
String? editableText(Json message) {
  if (!_userText(message)) return null;
  final text = field(message, 'text') ?? '';
  if (messageAttachments(message).isNotEmpty) return null;
  return text.trim().isEmpty ? null : text;
}

const reactionChoices = ['👍', '❤️', '😂', '🎉', '👀'];

/// Reactions grouped by emoji in first-seen order; `mine` when the user left one.
List<({String emoji, int count, bool mine})> reactionGroups(Json message) {
  final order = <String>[];
  final counts = <String, int>{};
  final mine = <String>{};
  for (final row in objects(message['reactions'])) {
    final emoji = field(row, 'emoji');
    if (emoji == null || emoji.isEmpty) continue;
    if (!counts.containsKey(emoji)) order.add(emoji);
    counts[emoji] = (counts[emoji] ?? 0) + 1;
    if (row['by'] == 'user') mine.add(emoji);
  }
  return [
    for (final emoji in order)
      (emoji: emoji, count: counts[emoji]!, mine: mine.contains(emoji)),
  ];
}

/// A short single-line preview for a reply quote or a queued row.
String preview(String text, [int max = 120]) {
  final flat = splitAttachments(
    text,
  ).text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return flat.length <= max ? flat : '${flat.substring(0, max)}…';
}

/// What a reply quote shows for [message]: its text, or what it attached
/// when it has no words.
String quoteLine(Json? message) {
  final split = splitAttachments(field(message, 'text') ?? '');
  // Markdown marks read as noise in one line, so only their words stay.
  final plain = split.text
      .replaceAll(
        RegExp(r'^\s{0,3}(#{1,6}|>|[-*+]|\d+\.)\s+', multiLine: true),
        '',
      )
      .replaceAll(RegExp(r'\*\*|__|`+|~~'), '')
      .replaceAllMapped(RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!);
  final line = preview(plain);
  if (line.isNotEmpty) return line;
  final images = split.attachments.where((item) => item['kind'] == 'image');
  final files = split.attachments.length - images.length;
  final words = [
    if (images.isNotEmpty)
      images.length == 1
          ? tr('사진', 'Photo')
          : tr('사진 ${images.length}장', '${images.length} photos'),
    if (files > 0)
      files == 1 ? tr('파일', 'File') : tr('파일 $files개', '$files files'),
  ];
  return words.isEmpty ? tr('메시지', 'Message') : words.join(', ');
}

/// Timestamps separate rows more than 30 minutes apart.
bool showsTime(Json? previous, Json current) =>
    previous == null ||
    numberOf(current['at']) - numberOf(previous['at']) > 30 * 60 * 1000;

String clock(Object? at) {
  final time = DateTime.fromMillisecondsSinceEpoch(numberOf(at).toInt());
  final now = DateTime.now();
  final english = appLanguage == AppLanguage.en;
  final hm = english
      ? '${time.hour % 12 == 0 ? 12 : time.hour % 12}:'
            '${time.minute.toString().padLeft(2, '0')} '
            '${time.hour < 12 ? 'AM' : 'PM'}'
      : '${time.hour < 12 ? '오전' : '오후'} ${(time.hour % 12 == 0 ? 12 : time.hour % 12)}:'
            '${time.minute.toString().padLeft(2, '0')}';
  if (time.year == now.year && time.month == now.month && time.day == now.day) {
    return hm;
  }
  return english
      ? '${_monthsEn[time.month - 1]} ${time.day}, $hm'
      : '${time.month}월 ${time.day}일 $hm';
}

const _monthsEn = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String fileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}

// MARK: attachments the composer may send

const maxAttachments = 4;
const maxTotalBytes = 50 * 1024 * 1024;
const maxImageBytes = 10 * 1024 * 1024;
const maxFileBytes = 25 * 1024 * 1024;

/// The computer's own cap on a message file download.
const maxDownloadBytes = 500 * 1024 * 1024;

const imageTypes = {
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'gif': 'image/gif',
  'webp': 'image/webp',
};
const documentTypes = {
  'txt': 'text/plain',
  'md': 'text/markdown',
  'markdown': 'text/markdown',
  'csv': 'text/csv',
  'tsv': 'text/tab-separated-values',
  'json': 'application/json',
  'pdf': 'application/pdf',
  'rtf': 'application/rtf',
  'doc': 'application/msword',
  'docx':
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls': 'application/vnd.ms-excel',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt': 'application/vnd.ms-powerpoint',
  'pptx':
      'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'odt': 'application/vnd.oasis.opendocument.text',
  'ods': 'application/vnd.oasis.opendocument.spreadsheet',
  'odp': 'application/vnd.oasis.opendocument.presentation',
};

/// `image`, `file` or null (unsupported) and the mime for a filename.
({String kind, String mime})? classify(String name) {
  final dot = name.lastIndexOf('.');
  final extension = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  if (imageTypes[extension] case final mime?) {
    return (kind: 'image', mime: mime);
  }
  if (documentTypes[extension] case final mime?) {
    return (kind: 'file', mime: mime);
  }
  return null;
}

/// The sentence the composer shows when [items] (`kind`, `name`, `bytes`)
/// break a limit, or null when they can be sent.
String? attachmentProblem(List<({String kind, String name, int bytes})> items) {
  if (items.length > maxAttachments) {
    return tr(
      '첨부는 한 번에 $maxAttachments개까지 보낼 수 있어요.',
      'You can send up to $maxAttachments attachments at once.',
    );
  }
  if (items.fold(0, (sum, item) => sum + item.bytes) > maxTotalBytes) {
    return tr(
      '첨부 파일의 전체 용량은 50MB 이하여야 해요.',
      'All attachments together must stay within 50 MB.',
    );
  }
  for (final item in items) {
    final limit = item.kind == 'image' ? maxImageBytes : maxFileBytes;
    if (item.bytes > limit) {
      return tr(
        '${item.name} 파일이 ${limit ~/ 1024 ~/ 1024}MB보다 커요.',
        '${item.name} is over ${limit ~/ 1024 ~/ 1024} MB.',
      );
    }
  }
  return null;
}

// MARK: mentions

/// The text after an `@` that starts a word, up to the end of the draft.
String? mentionQuery(String draft) {
  final at = draft.lastIndexOf('@');
  if (at < 0) return null;
  if (at > 0 && draft[at - 1].trim().isNotEmpty) return null;
  final query = draft.substring(at + 1);
  if (query.length > 24 || query.contains('\n')) return null;
  return query;
}

List<String> mentionChoices(String draft, List<String> pool) {
  final query = mentionQuery(draft);
  if (query == null) return const [];
  final normalized = query.trim().toLowerCase();
  if (query.endsWith(' ') &&
      pool.any((name) => name.toLowerCase() == normalized)) {
    return const [];
  }
  return pool.where((name) => name.toLowerCase().contains(normalized)).toList();
}

String completeMention(String draft, String name) =>
    '${draft.substring(0, draft.lastIndexOf('@'))}@$name ';

// MARK: threads

String get untitledThread => tr('제목 없는 스레드', 'Untitled thread');

String? namedTaskTitle(Json? task) {
  final title = field(task, 'title')?.trim() ?? '';
  return const {'', 'New task', 'New thread'}.contains(title) ? null : title;
}

String taskTitle(Json task) => namedTaskTitle(task) ?? untitledThread;

bool taskWorking(Json task) =>
    task['busy'] == true ||
    const ['working', 'running'].contains(field(task, 'activity'));

bool taskArchived(Json task) => task['archivedAt'] is num;

bool taskSnoozed(Json task, [DateTime? now]) {
  final until = task['snoozedUntil'];
  if (until is! num) return false;
  return until == 0 || until > (now ?? DateTime.now()).millisecondsSinceEpoch;
}

/// Main first when supplied, then pinned, open, and closed.
/// Archived threads fold to the tail.
/// Each group keeps the most recently updated first.
List<Json> orderTasks(List<Json> tasks, {String? mainThread}) {
  int rank(Json task) => taskArchived(task)
      ? 4
      : mainThread != null && task['threadId'] == mainThread
      ? 0
      : task['pinned'] == true
      ? 1
      : task['closedBy'] != null
      ? 3
      : 2;
  num stamp(Json task) => numberOf(task['updatedAt'] ?? task['createdAt']);
  return [...tasks]..sort((a, b) {
    final byRank = rank(a).compareTo(rank(b));
    return byRank != 0 ? byRank : stamp(b).compareTo(stamp(a));
  });
}

bool canDeleteTask(List<Json> tasks, Json task) =>
    tasks.length > 1 && !taskWorking(task);

typedef SnoozePreset = ({String label, int? until});

/// Snooze choices: until new activity (0), 6 PM today (or tomorrow once past),
/// 9 AM tomorrow, and waking (null) for a thread that is already snoozed.
List<SnoozePreset> snoozePresets(DateTime now, {bool snoozed = false}) {
  var evening = DateTime(now.year, now.month, now.day, 18);
  if (!evening.isAfter(now)) evening = evening.add(const Duration(days: 1));
  final morning = DateTime(now.year, now.month, now.day + 1, 9);
  return [
    (label: tr('새 활동이 있을 때까지', "Until there's new activity"), until: 0),
    (
      label: tr('오후 6시까지', 'Until 6 PM today'),
      until: evening.millisecondsSinceEpoch,
    ),
    (
      label: tr('내일 오전 9시까지', 'Until tomorrow, 9 AM'),
      until: morning.millisecondsSinceEpoch,
    ),
    if (snoozed) (label: tr('다시 알림 받기', 'Notify me again'), until: null),
  ];
}

// MARK: model

Map<String, String> get effortLabels => {
  'none': tr('없음', 'None'),
  'minimal': tr('최소', 'Minimal'),
  'low': tr('낮음', 'Low'),
  'medium': tr('보통', 'Medium'),
  'high': tr('높음', 'High'),
  'xhigh': tr('매우 높음', 'Very high'),
  'max': tr('최대', 'Max'),
  'ultra': tr('울트라', 'Ultra'),
  'persistent': tr('지속', 'Persistent'),
};

String effortLabel(String? effort) =>
    effort == null ? tr('기본', 'Default') : effortLabels[effort] ?? effort;

/// What the composer promises a send will do, short enough for one line.
String composerHint(String name, {required bool busy, required bool steers}) =>
    !busy
    ? tr('$name에게 물어보기', 'Ask $name')
    : steers
    ? tr('진행 중인 작업에 덧붙이기', 'Add to the running task')
    : tr('이번 작업이 끝나면 보내요', 'Sends when this task finishes');

/// The send receipt: queued sends are held off-transcript until they land.
({bool queued, String? queueId, bool steered}) readReceipt(Json result) => (
  queued: result['queued'] == true && field(result, 'queueId') != null,
  queueId: field(result, 'queueId'),
  steered: result['steered'] == true,
);

/// A filename from Content-Disposition, else [fallback].
String dispositionName(String? header, String fallback) {
  String? value;
  for (final part in (header ?? '').split(';').map((s) => s.trim())) {
    final lower = part.toLowerCase();
    if (lower.startsWith('filename*=')) {
      final raw = part.substring(10).replaceAll('"', '');
      final pieces = raw.split("'");
      try {
        value = Uri.decodeComponent(pieces.length == 3 ? pieces[2] : raw);
      } on ArgumentError {
        // Keep looking for the plain filename.
      }
    } else if (lower.startsWith('filename=')) {
      value ??= part.substring(9).replaceAll('"', '');
    }
  }
  final name = (value ?? '').split(RegExp(r'[/\\]')).last.trim();
  return name.isEmpty || name == '.' || name == '..' ? fallback : name;
}

/// Markdown source reduced to readable plain text for "copy".
String plainText(String markdown) => markdown
    .replaceAll(RegExp(r'^ {0,3}(`{3,}|~{3,}).*$', multiLine: true), '')
    .replaceAllMapped(RegExp(r'!?\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!)
    .replaceAll(RegExp(r'^ {0,3}#{1,6}[ \t]+', multiLine: true), '')
    .replaceAll(RegExp(r'^ {0,3}>[ \t]?', multiLine: true), '')
    .replaceAllMapped(RegExp(r'(\*\*|__|~~)(.+?)\1'), (m) => m[2]!)
    .replaceAllMapped(RegExp(r'(?<![\w*])\*(?!\s)(.+?)\*'), (m) => m[1]!)
    .replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m[1]!)
    .replaceAll(RegExp(r'\n{3,}'), '\n\n')
    .trim();
