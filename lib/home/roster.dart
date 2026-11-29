import 'dart:async';

import 'package:flutter/foundation.dart';

import '../app_language.dart';
import '../chat/cards_approval.dart'
    show CardLayout, appliedLine, autoApplied, cardLayout;
import '../chat/cards_requests.dart'
    show secretOpen, signInPayload, signInPending, signInSite;
import '../chat/transcript.dart' show namedTaskTitle;
import '../protocol.dart';
import '../workspace.dart';

/// Roster data the shared [Workspace] does not keep: the last line of every
/// conversation, the sidebar section order, and message search.
class HomeFeed extends ChangeNotifier {
  HomeFeed(this.store) {
    store.addListener(_watch);
    _frames = store.frames.listen(_frame, onError: (Object _) {});
    _watch();
  }

  final Workspace store;
  late final StreamSubscription<Json> _frames;
  MausApi? _api;
  bool _online = false;
  bool _disposed = false;

  /// Newest displayable message per thread id.
  Map<String, Json> last = {};
  List<String> sections = [];

  void _watch() {
    final api = store.api;
    final online = store.connected;
    final changed = !identical(api, _api);
    final cameOnline = online && !_online;
    _api = api;
    _online = online;
    if (changed) {
      last = {};
      sections = [];
      _notify();
    }
    if (api != null && (changed && online || cameOnline)) {
      unawaited(refresh().catchError((Object _) {}));
    }
  }

  Future<void> refresh() async {
    final api = store.api;
    if (api == null) return;
    final before = last;
    final result = await api.call('GET', '/api/bots', query: {'messages': '3'});
    if (!identical(api, store.api) || _disposed) return;
    final next = <String, Json>{};
    for (final row in [
      ...objects(result['bots']),
      ...objects(result['groups']),
    ]) {
      final thread = field(row, 'threadId');
      final shown = objects(row['messages']).where(displayable).lastOrNull;
      if (thread != null &&
          shown != null &&
          identical(before[thread], last[thread])) {
        next[thread] = shown;
      }
    }
    last = {...last, ...next};
    sections = [
      for (final name in (result['sections'] as List? ?? const []))
        if (name is String && name.trim().isNotEmpty) name,
    ];
    _notify();
  }

  void _frame(Json frame) {
    switch (frame['kind']) {
      case 'message' || 'message.patch':
        final thread = field(frame, 'threadId');
        final message = object(frame['message']);
        if (thread == null || message == null) return;
        final previous = last[thread];
        if (previous != null && previous['id'] == message['id']) {
          last = {
            ...last,
            thread: {...previous, ...message},
          };
        } else if (displayable(message)) {
          last = {...last, thread: message};
        } else {
          return;
        }
        _notify();
      case 'sections':
        sections = [
          for (final name in (frame['sections'] as List? ?? const []))
            if (name is String) name,
        ];
        _notify();
    }
  }

  Future<List<Json>> search(String query) async {
    final api = store.api;
    if (api == null) return [];
    final result = await api.call(
      'GET',
      '/api/search',
      query: {'q': query, 'limit': '20'},
    );
    return objects(result['hits']).where(displayable).toList();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(_watch);
    unawaited(_frames.cancel());
    super.dispose();
  }
}

/// Messages worth a roster line: words, cards and pictures, never tool noise
/// or the turn receipt (`digest`) that follows each reply.
bool displayable(Json message) => !const [
  'activity',
  'screen',
  'compaction',
  'digest',
].contains(message['kind']);

enum PendingRequest { approval, question, signIn, protectedInput }

PendingRequest? pendingRequest(Json? message) {
  if (signInPayload(message) case final signIn?) {
    return signInPending(signIn) ? PendingRequest.signIn : null;
  }
  if (message?['kind'] == 'secret') {
    final secret = object(message?['secret']);
    return secret != null && secretOpen(secret)
        ? PendingRequest.protectedInput
        : null;
  }
  final card = object(message?['card']);
  if (message?['kind'] != 'options' ||
      card == null ||
      card['answered'] != null ||
      card['dismissed'] == true ||
      card['expired'] == true) {
    return null;
  }
  return cardLayout(card) == CardLayout.standard
      ? PendingRequest.question
      : PendingRequest.approval;
}

/// One line of what a conversation last said.
String? previewLine(Json? message) {
  if (message == null) return null;
  final mine = message['role'] == 'user';
  String? body;
  if (object(message['card']) case final card?) {
    body = autoApplied(card) ? appliedLine(card) : field(card, 'title');
  }
  if (signInPayload(message) case final signIn?) {
    body ??=
        field(signIn, 'instruction') ??
        tr('${signInSite(signIn)} 로그인', 'Sign in to ${signInSite(signIn)}');
  }
  body ??= field(message, 'text');
  if (body != null) {
    body = body
        .replaceAll(RegExp(r'[`*_>#~]+'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
  if (body == null || body.isEmpty) {
    final attachments = objects(message['attachments']);
    if (attachments.isEmpty) return null;
    body = attachments.first['kind'] == 'image'
        ? tr('사진', 'Photo')
        : tr('파일', 'File');
  }
  return mine ? tr('나: $body', 'You: $body') : body;
}

int? _number(Object? value) => value is num ? value.toInt() : null;

/// A roster row: a bot, a room, or one thread of either that needs you.
class RosterRow {
  RosterRow({
    required this.item,
    required this.room,
    required this.thread,
    required this.name,
    this.detail,
    this.line,
    this.at,
    this.unread = false,
    this.working = false,
    this.needsYou = false,
    this.request,
    this.queuedCount = 0,
  });

  final Json item;
  final bool room;

  /// The conversation the row opens directly, when it names one thread.
  final String? thread;
  final String name;

  /// A thread title shown beside the name (needs-you rows).
  final String? detail;
  final String? line;
  final int? at;
  final bool unread;
  final bool working;
  final bool needsYou;
  final PendingRequest? request;
  final int queuedCount;

  String get id => field(item, 'id') ?? '';

  /// The waiting state this row shows; a new line in the chat changes it.
  String get waitKey => waitKeyOf(room, id, thread, at, request);

  static String waitKeyOf(
    bool room,
    String id,
    String? thread,
    int? at,
    PendingRequest? request,
  ) =>
      '${room ? 'room' : 'bot'}/$id/${thread ?? ''}/${at ?? 0}/'
      '${request?.name ?? 'reply'}';
  bool get pinned => item['pinned'] == true;
  String? get section => field(item, 'section')?.trim().isEmpty == true
      ? null
      : field(item, 'section')?.trim();

  bool _matchesNormalized(String query) {
    if (query.isEmpty) return true;
    return [
      name,
      detail,
      line,
      field(item, 'title'),
      section,
    ].any((text) => text?.toLowerCase().contains(query) == true);
  }
}

class RosterSection {
  const RosterSection(this.key, this.title, this.rows, {this.bots = false});
  final String key;
  final String title;
  final List<RosterRow> rows;

  /// A bucket of bots in fleet order, which the person may reorder.
  final bool bots;
}

enum UpdateKind { needsYou, working, toReview }

/// Titles the server puts on every approval and question card. Beside the
/// update's own label they say nothing new.
const _fixedCardTitles = {'Approval needed', 'Your bot has a question'};

class RosterUpdate {
  const RosterUpdate(this.kind, this.row);
  final UpdateKind kind;
  final RosterRow row;

  String get summary {
    final label = switch (row.request) {
      PendingRequest.approval => tr('승인 필요', 'Needs approval'),
      PendingRequest.question => tr('질문', 'Question'),
      PendingRequest.signIn => tr('로그인 필요', 'Needs sign-in'),
      PendingRequest.protectedInput => tr('보안 정보 입력 필요', 'Needs private info'),
      null => null,
    };
    final line = row.line;
    return [
      if (kind == UpdateKind.needsYou && label != null) label,
      if (kind == UpdateKind.needsYou &&
          row.request != PendingRequest.protectedInput &&
          !(label != null && _fixedCardTitles.contains(line)))
        line ?? tr('답을 기다리고 있어요', 'Waiting for your answer'),
      if (kind == UpdateKind.working) tr('작업 중…', 'Working…'),
      if (kind == UpdateKind.toReview)
        row.line ?? tr('새 메시지가 있어요', 'New messages'),
      if (kind != UpdateKind.toReview && row.queuedCount > 0)
        tr(
          '대기 메시지 ${row.queuedCount}개',
          row.queuedCount == 1
              ? '1 queued message'
              : '${row.queuedCount} queued messages',
        ),
    ].join(' · ');
  }
}

List<String> _threads(Json item) => {
  ?field(item, 'threadId'),
  for (final task in objects(item['tasks'])) ?field(task, 'threadId'),
}.toList();

/// Builds rows from the shared fleet and the feed's previews.
class Roster {
  Roster(
    Map<String, Json> bots,
    Map<String, Json> rooms,
    this.last, {
    this.queued = const {},
    this.quiet = const {},
  }) : bots = bots.values.where((bot) => bot['hidden'] != true).toList(),
       rooms = rooms.values.toList();

  final List<Json> bots;
  final List<Json> rooms;
  final Map<String, Json> last;
  final Map<String, List<Json>> queued;

  /// Waiting rows the person hid, by [RosterRow.waitKey].
  final Set<String> quiet;
  final _threadsByItem = <(Json, bool), List<RosterRow>>{};

  Json? _newest(Json item) {
    Json? best;
    for (final thread in _threads(item)) {
      final message = last[thread];
      if (message == null) continue;
      if (best == null ||
          (_number(message['at']) ?? 0) > (_number(best['at']) ?? 0)) {
        best = message;
      }
    }
    return best;
  }

  int? _at(Json item, Json? message) {
    final stamps = [
      _number(message?['at']),
      for (final task in objects(item['tasks'])) _number(task['updatedAt']),
      _number(item['updatedAt']),
      if (item['tasks'] == null) _number(item['createdAt']),
    ].nonNulls;
    return stamps.isEmpty ? null : stamps.reduce((a, b) => a > b ? a : b);
  }

  static bool botWorking(Json bot) =>
      bot['busy'] == true ||
      bot['activity'] == 'working' ||
      objects(
        bot['tasks'],
      ).any((task) => task['busy'] == true || task['activity'] == 'working');

  static bool roomWorking(Json room) =>
      room['working'] == true || room['busyBotId'] is String;

  RosterRow row(Json item, {required bool room}) {
    final message = _newest(item);
    return RosterRow(
      item: item,
      room: room,
      thread: null,
      name: field(item, 'name') ?? tr('대화', 'Chat'),
      line: previewLine(message),
      at: _at(item, message),
      unread: item['unread'] == true,
      working: room ? roomWorking(item) : botWorking(item),
      needsYou: _conversationRows(item, room: room).any((row) => row.needsYou),
    );
  }

  List<RosterRow> _conversationRows(Json item, {required bool room}) =>
      _threadsByItem.putIfAbsent((
        item,
        room,
      ), () => _buildConversationRows(item, room: room).toList());

  Iterable<RosterRow> _buildConversationRows(
    Json item, {
    required bool room,
  }) sync* {
    final active = field(item, 'threadId') ?? field(item, 'mainThreadId');
    final tasks = {
      ?active: <String, Object?>{},
      for (final task in objects(item['tasks'])) ?field(task, 'threadId'): task,
    };
    final hasUnreadState = tasks.values.any((task) => task['unread'] is bool);
    final hasWorkState = tasks.values.any(
      (task) => room
          ? task['working'] is bool || task.containsKey('busyBotId')
          : task['activity'] is String || task['busy'] is bool,
    );
    final name = field(item, 'name') ?? tr('대화', 'Chat');
    for (final MapEntry(key: thread, value: task) in tasks.entries) {
      if (task['archivedAt'] != null) continue;
      final message = last[thread];
      final request = pendingRequest(message);
      final waiting =
          task['activity'] ?? (thread == active ? item['activity'] : null);
      final at = _number(message?['at']) ?? _number(task['updatedAt']);
      final needsYou =
          (request != null || waiting == 'waiting-on-you') &&
          !quiet.contains(
            RosterRow.waitKeyOf(
              room,
              field(item, 'id') ?? '',
              thread,
              at,
              request,
            ),
          );
      final title = namedTaskTitle(task);
      yield RosterRow(
        item: item,
        room: room,
        thread: thread,
        name: name,
        detail: title == name ? null : title,
        line: needsYou && request == null
            ? tr('답을 기다리고 있어요', 'Waiting for your answer')
            : previewLine(message),
        at: at,
        unread:
            task['unread'] == true ||
            (!hasUnreadState && thread == active && item['unread'] == true),
        working:
            (room ? roomWorking(task) : botWorking(task)) ||
            (!hasWorkState &&
                thread == active &&
                (room ? roomWorking(item) : botWorking(item))),
        needsYou: needsYou,
        request: request,
        queuedCount: queued[thread]?.length ?? 0,
      );
    }
  }

  late final _rows = [
    for (final bot in bots) ..._conversationRows(bot, room: false),
    for (final room in rooms) ..._conversationRows(room, room: true),
  ];

  late final attention = _rows.where((row) => row.needsYou).toList();

  List<String> sectionNames(List<String> ordered) {
    final names = <String>[...ordered];
    final seen = ordered.toSet();
    for (final item in [...bots, ...rooms]) {
      final name = field(item, 'section')?.trim();
      if (name != null && name.isNotEmpty && seen.add(name)) {
        names.add(name);
      }
    }
    return names;
  }

  List<RosterSection> sections(List<String> ordered, {String query = ''}) {
    final normalized = query.trim().toLowerCase();
    final buckets = <String, List<RosterRow>>{};
    void collect(String key, RosterRow row) {
      if (row._matchesNormalized(normalized)) (buckets[key] ??= []).add(row);
    }

    for (final row in attention) {
      collect('needs', row);
    }
    for (final bot in bots) {
      final botRow = row(bot, room: false);
      final section = botRow.section;
      collect(
        botRow.pinned
            ? 'pinned'
            : section == null
            ? 'bots'
            : 'section:$section',
        botRow,
      );
    }
    for (final room in rooms) {
      final roomRow = row(room, room: true);
      final section = roomRow.section;
      collect(
        room['dm'] == true
            ? 'between'
            : section == null
            ? 'groups'
            : 'section:$section',
        roomRow,
      );
    }

    final out = <RosterSection>[];
    void add(String key, String title, {bool bots = false}) {
      if (buckets[key] case final rows?) {
        out.add(RosterSection(key, title, rows, bots: bots));
      }
    }

    add('needs', tr('나를 기다려요', 'Your turn'));
    add('pinned', tr('고정됨', 'Pinned'), bots: true);
    add('bots', tr('봇', 'Bots'), bots: true);
    for (final name in sectionNames(ordered)) {
      add('section:$name', name, bots: true);
    }
    add('groups', tr('그룹', 'Groups'));
    add('between', tr('봇끼리 대화', 'Bot-to-bot chats'));
    return out;
  }

  /// What the updates sheet lists: needs you, then working, then unread.
  late final updates = _buildUpdates();

  List<RosterUpdate> _buildUpdates() {
    final working = <RosterUpdate>[];
    final unread = <RosterUpdate>[];
    for (final row in _rows) {
      if (row.needsYou) continue;
      if (row.working) {
        working.add(RosterUpdate(UpdateKind.working, row));
      } else if (row.unread) {
        unread.add(RosterUpdate(UpdateKind.toReview, row));
      }
    }
    return [
      for (final row in attention) RosterUpdate(UpdateKind.needsYou, row),
      ...working,
      ...unread,
    ];
  }
}

/// The partial reorder the server applies (`PUT /api/bots/order`): the listed
/// bots take, in the given order, the places they already hold together;
/// every other bot keeps its place.
Map<String, Json> reorderStable(Map<String, Json> bots, List<String> ids) {
  final rank = {for (final (i, id) in ids.indexed) id: i};
  final keys = bots.keys.toList();
  final slots = [
    for (final (i, id) in keys.indexed)
      if (rank.containsKey(id)) i,
  ];
  final moved = [for (final slot in slots) keys[slot]]
    ..sort((a, b) => rank[a]!.compareTo(rank[b]!));
  for (final (i, slot) in slots.indexed) {
    keys[slot] = moved[i];
  }
  return {for (final id in keys) id: bots[id]!};
}

/// [ids] with the one at [from] moved by [delta] places, clamped.
List<String> moved(List<String> ids, String id, int delta) {
  final from = ids.indexOf(id);
  if (from < 0) return ids;
  final to = (from + delta).clamp(0, ids.length - 1);
  return [...ids]
    ..removeAt(from)
    ..insert(to, id);
}
