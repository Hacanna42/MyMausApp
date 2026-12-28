import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'app_language.dart';
import 'avatar_cache.dart';
import 'chat/draft.dart';
import 'chat/narration.dart' show Narration;
import 'chat/transcript.dart';
import 'chat/transfer.dart';
import 'computer_abilities.dart';
import 'connection/encrypted_session.dart'
    show EncryptedIdentityError, EncryptedPairingRemoved;
import 'connection/pairing_diagnostics.dart';
import 'connection/pairing_store.dart';
import 'offline_chats.dart';
import 'protocol.dart';

class Conversation {
  const Conversation(this.id, this.thread, this.title, {required this.room});
  final String id;
  final String thread;
  final String title;
  final bool room;

  String get collection => room ? 'groups' : 'bots';
  String get path => '/api/$collection/${routeId(id)}';
  String get threadPath => '/api/threads/${routeId(thread)}';
}

enum QueueDelivery { delivered, waiting, imagesWaiting }

enum PairingLinkFailure { revoked, unverified }

typedef _DraftKey = ({
  Uri? origin,
  String? token,
  bool room,
  String ownerId,
  String threadId,
});

class _ChatPreload {
  _ChatPreload(this.result);

  final Future<Json?> result;
  final age = Stopwatch()..start();

  bool get isFresh => age.elapsed < const Duration(seconds: 45);
}

class Workspace extends ChangeNotifier {
  Workspace({FlutterSecureStorage? storage, this.cacheChats = true})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(resetOnError: false),
          );

  static const maxPreloadedChats = 6;

  final FlutterSecureStorage _storage;
  final bool cacheChats;
  final avatars = AvatarCache();
  late final _offline = OfflineChats(_storage);
  late final _pairings = PairingStore(_storage);
  final _savedThreads = <String, Json>{};
  // Per bot, the thread last opened on this phone.
  final _openedThreads = <String, String>{};
  // Waiting chats the person hid on this phone, each by the state it was in,
  // so anything new in that chat brings it back.
  final _quietWaits = <String>{};
  final _chatPreloads = <String, _ChatPreload>{};
  final _drafts = <_DraftKey, ChatDraft>{};
  Timer? _snapshotTimer;
  bool hasOfflineCopy = false;
  bool showingSavedChat = false;
  final _connections = <Connection>[];
  late final List<Connection> connections = UnmodifiableListView(_connections);
  final _unreadablePairings = <Object?>[];
  // When each saved computer was last used on this phone, by [computerId].
  final _usedAt = <String, int>{};
  // When this phone started keeping those times. Computers saved before then
  // have none and count as unused from here.
  int? _usageSince;
  PairingLoadIssue? pairingIssue;
  Connection? current;
  MausApi? _api;
  MausApi? _eventApi;
  bool starting = true;
  bool _readingPairings = false;
  bool connected = false;
  DateTime? _lastConnectedAt;
  DateTime? get lastConnectedAt => _lastConnectedAt;
  DateTime? _nextRetryAt;
  DateTime? get nextRetryAt => _nextRetryAt;
  Timer? _retryTimer;
  Completer<void>? _retryWait;
  String? error;
  PairingLinkFailure? pairingLinkFailure;

  /// How long a dropped link may recover on its own, as after the app comes
  /// back from the background, before the app warns about it.
  static const linkGrace = Duration(seconds: 6);
  Timer? _linkGrace;
  bool _linkGraceOver = false;

  /// [error] once it is worth showing: right away when the pairing itself
  /// failed, otherwise only after the link stayed down for [linkGrace].
  String? get connectionWarning {
    if (connected) return null;
    if (pairingLinkFailure != null || error == const ApiError(401).toString()) {
      return error;
    }
    return _linkGraceOver ? error : null;
  }

  String? _cursor;
  bool _disposed = false;
  Map<String, Json> bots = {};
  Map<String, Json> rooms = {};
  Conversation? active;
  List<Json> messages = [];
  bool hasOlder = false;
  bool _historyLoaded = false;

  /// The newest message of the visible branch in the active thread; null
  /// shows every message.
  String? activeLeaf;
  List<Json>? _searchMessages;
  bool _searchHasOlder = false;
  String? _searchLeaf;
  bool get viewingSearch => _searchMessages != null;
  List<Json> get transcript => _searchMessages ?? messages;
  bool get transcriptHasOlder => viewingSearch ? _searchHasOlder : hasOlder;
  String? get visibleLeaf => viewingSearch ? _searchLeaf : activeLeaf;

  /// Live reply and reasoning text per thread, from runtime frames.
  final streaming = <String, String>{};
  final reasoning = <String, String>{};

  /// Sends the harness is holding off-transcript, per thread: `{queueId, text}`.
  Map<String, List<Json>> queued = {};
  final _drained = <String>{};

  /// Engines on the computer (GET /api/instances), loaded on demand.
  List<Json>? instances;

  /// What this phone may change on the computer.
  ComputerAbilities abilities = ComputerAbilities.none;
  final _frames = StreamController<Json>.broadcast();

  /// Every live event from the computer, for feature screens that keep their
  /// own state (routines, memory, activity).
  Stream<Json> get frames => _frames.stream;

  /// The signed-in client for the selected computer, or null when unpaired.
  MausApi? get api => _api;

  Future<PairingStoreCheck> checkSavedPairings() => _pairings.diagnose();

  Future<void> init() async {
    if (_disposed || current != null || _readingPairings) return;
    _readingPairings = true;
    starting = true;
    error = null;
    _changed();
    try {
      final saved = await _pairings.load();
      if (_disposed) return;
      pairingIssue = saved.issue;
      if (pairingIssue == PairingLoadIssue.locked ||
          pairingIssue == PairingLoadIssue.unreadable) {
        return;
      }
      _connections
        ..clear()
        ..addAll(saved.connections);
      _unreadablePairings
        ..clear()
        ..addAll(saved.unreadable);
      _usedAt
        ..clear()
        ..addAll(saved.usedAt);
      _usageSince = saved.since;
      if (_usageSince == null &&
          _connections.any((c) => !_usedAt.containsKey(computerId(c)))) {
        _usageSince = DateTime.now().millisecondsSinceEpoch;
      }
      if (saved.selected case final connection?) await _activate(connection);
      if (saved.duplicates.isNotEmpty) {
        // A computer saved twice keeps one row. The folded rows' cached
        // chats go too, unless the kept row signs in the same way.
        for (final duplicate in saved.duplicates) {
          if (!_connections.any(
            (c) => c.origin == duplicate.origin && c.token == duplicate.token,
          )) {
            await _discardCache(duplicate);
          }
        }
        // Writing back now would drop a selection kept for an unreadable row.
        if (current != null || saved.selectedId == null) await _save();
      }
    } catch (_) {
      error = tr(
        '저장된 연결을 읽을 수 없어요. 컴퓨터를 다시 연결해 주세요.',
        "Can't read your saved connections. Connect your computer again.",
      );
    } finally {
      _readingPairings = false;
      starting = false;
      _changed();
    }
  }

  Future<void> _save() => _pairings.save(
    current,
    _connections,
    _unreadablePairings,
    usedAt: _usedAt,
    since: _usageSince,
  );

  /// When [connection]'s computer was last used on this phone, or null for
  /// one saved before the app kept track.
  DateTime? lastUsed(Connection connection) =>
      switch (_usedAt[computerId(connection)]) {
        final at? => DateTime.fromMillisecondsSinceEpoch(at),
        null => null,
      };

  /// Saved computers other than the current one that haven't been used for
  /// [unused]. One saved before the app kept track counts from when it began.
  List<Connection> staleConnections({
    Duration unused = const Duration(days: 30),
  }) {
    final cutoff = DateTime.now().subtract(unused).millisecondsSinceEpoch;
    return [
      for (final connection in _connections)
        if (!identical(connection, current) &&
            (_usedAt[computerId(connection)] ?? _usageSince ?? cutoff + 1) <=
                cutoff)
          connection,
    ];
  }

  bool _markUsed(Connection? connection) {
    if (connection == null) return false;
    final id = computerId(connection);
    if (!_connections.any((c) => computerId(c) == id)) return false;
    _usedAt[id] = DateTime.now().millisecondsSinceEpoch;
    return true;
  }

  // A live link counts as use too. Stored at most hourly, so a link that
  // keeps dropping doesn't keep rewriting secure storage.
  void _markConnected(Connection? connection) {
    if (connection == null) return;
    final at = _usedAt[computerId(connection)];
    final now = DateTime.now().millisecondsSinceEpoch;
    if (at != null && now - at < const Duration(hours: 1).inMilliseconds) {
      return;
    }
    if (_markUsed(connection)) unawaited(_save().catchError((Object _) {}));
  }

  Future<void> pair(PairInvite invite) async {
    if (pairingIssue == PairingLoadIssue.locked ||
        pairingIssue == PairingLoadIssue.unreadable) {
      throw FormatException(
        tr(
          '저장된 연결을 읽지 못했어요. 이 연결을 저장하려면 먼저 저장된 연결을 불러와야 해요.',
          "Couldn't read your saved connections. Load them first to save a new pairing.",
        ),
      );
    }
    final connection = await MausApi.pair(invite);
    if (_disposed) return;
    // Pairing a saved computer again updates its row where it stands.
    final previous = [
      for (final c in _connections)
        if (c.origin == connection.origin) c,
    ];
    final place = previous.isEmpty ? -1 : _connections.indexOf(previous.first);
    _connections.removeWhere((c) => c.origin == connection.origin);
    _unreadablePairings.removeWhere(
      (value) => field(object(value), 'origin') == connection.origin.toString(),
    );
    if (place < 0) {
      _connections.add(connection);
    } else {
      _connections.insert(place, connection);
    }
    await _activate(connection);
    _markUsed(connection);
    for (final old in previous) {
      if (old.token != connection.token) await _discardCache(old);
    }
    await _save();
  }

  Future<void> choose(Connection connection) async {
    await _activate(connection);
    _markUsed(connection);
    await _save();
  }

  Future<void> replaceSavedConnection(Connection old, Connection next) async {
    final index = _connections.indexOf(old);
    if (index < 0) return;
    _connections[index] = next;
    // A new address for the same computer keeps when it was last used.
    final (oldId, nextId) = (computerId(old), computerId(next));
    if (_usedAt[oldId] case final at? when oldId != nextId) {
      _usedAt
        ..remove(oldId)
        ..putIfAbsent(nextId, () => at);
    }
    if (identical(old, current)) {
      final sameTransport =
          old.origin == next.origin &&
          old.token == next.token &&
          old.secretKey == next.secretKey &&
          old.deviceId == next.deviceId &&
          identical(old.encrypted, next.encrypted);
      if (sameTransport) {
        current = next;
      } else {
        await _activate(next);
      }
    } else if (current == null) {
      await _activate(_connections.firstOrNull);
    }
    _changed();
    if (old.origin != next.origin || old.token != next.token) {
      await _discardCache(old);
    }
    await _save();
  }

  /// Forgets a saved computer. With [keepCache] its cached chats stay until
  /// [discardRemovedCache], so an undo can bring the computer back whole.
  Future<void> removeSavedConnection(
    Connection connection, {
    bool keepCache = false,
  }) async {
    final removed = _connections.remove(connection);
    if (identical(connection, current) || current == null && removed) {
      await _activate(_connections.firstOrNull);
    } else if (!removed) {
      return;
    }
    _forgetUse(connection);
    _changed();
    if (!keepCache) await _discardCache(connection);
    await _save();
  }

  /// Forgets every computer in [stale] with one write, as [staleConnections]
  /// suggests. The current computer is never among them.
  Future<void> removeSavedConnections(Iterable<Connection> stale) async {
    final removed = [
      for (final connection in stale.toList())
        if (!identical(connection, current) && _connections.remove(connection))
          connection,
    ];
    if (removed.isEmpty) return;
    removed.forEach(_forgetUse);
    _changed();
    for (final connection in removed) {
      await discardRemovedCache(connection);
    }
    await _save();
  }

  /// Puts back a computer just removed, at [index] in the list, with when it
  /// was last used. Nothing changes if the computer was saved again meanwhile.
  Future<void> restoreSavedConnection(
    Connection connection, {
    required int index,
    DateTime? usedAt,
  }) async {
    final id = computerId(connection);
    if (_connections.any((c) => computerId(c) == id)) return;
    _connections.insert(index.clamp(0, _connections.length), connection);
    if (usedAt != null) _usedAt[id] = usedAt.millisecondsSinceEpoch;
    _changed();
    await _save();
  }

  /// Drops the cached chats of a computer removed with `keepCache`, unless it
  /// was saved again with the same sign-in.
  Future<void> discardRemovedCache(Connection connection) async {
    if (_connections.any(
      (c) => c.origin == connection.origin && c.token == connection.token,
    )) {
      return;
    }
    await _discardCache(connection);
  }

  void _forgetUse(Connection connection) {
    final id = computerId(connection);
    if (!_connections.any((c) => computerId(c) == id)) _usedAt.remove(id);
  }

  Future<void> _discardCache(Connection connection) async {
    _drafts.removeWhere(
      (key, _) =>
          key.origin == connection.origin && key.token == connection.token,
    );
    avatars.discard(connection, persist: cacheChats);
    if (cacheChats) await _offline.remove(connection);
  }

  Future<void> _activate(Connection? connection) async {
    if (_snapshotTimer?.isActive == true) _writeSnapshot();
    _snapshotTimer?.cancel();
    _api?.close();
    _eventApi?.close();
    _eventApi = null;
    _clearRetry();
    // The computer being left was in use until now.
    if (current case final previous?
        when connection == null ||
            computerId(previous) != computerId(connection)) {
      _markUsed(previous);
    }
    current = connection;
    pairingIssue = null;
    pairingLinkFailure = null;
    active = null;
    _cursor = null;
    bots = {};
    rooms = {};
    messages = [];
    _savedThreads.clear();
    _openedThreads.clear();
    _quietWaits.clear();
    _chatPreloads.clear();
    hasOfflineCopy = false;
    showingSavedChat = false;
    hasOlder = false;
    _historyLoaded = false;
    activeLeaf = null;
    _searchMessages = null;
    streaming.clear();
    reasoning.clear();
    queued = {};
    instances = null;
    abilities = ComputerAbilities.none;
    connected = false;
    _lastConnectedAt = null;
    error = null;
    final api = connection == null ? null : MausApi.forConnection(connection);
    _api = api;
    _changed();
    if (connection == null || api == null) return;
    final saved = cacheChats ? await _offline.read(connection) : null;
    if (!_isCurrent(api)) return;
    if (saved != null) {
      bots = _byId(saved['bots']);
      rooms = _byId(saved['rooms']);
      _savedThreads.addAll({
        for (final entry in (object(saved['threads']) ?? {}).entries)
          entry.key: ?object(entry.value),
      });
      _openedThreads.addAll({
        for (final entry in (object(saved['openedThreads']) ?? {}).entries)
          if (entry.value case final String thread) entry.key: thread,
      });
      _quietWaits.addAll([
        for (final key in saved['quiet'] is List ? saved['quiet'] as List : [])
          if (key is String) key,
      ]);
      hasOfflineCopy = true;
      _changed();
    }
    unawaited(_listen(api));
  }

  void _rememberChat() {
    final chat = active;
    if (!cacheChats || chat == null) return;
    final rows = <Json>[];
    var bytes = 0;
    for (final row in messages.reversed.take(40)) {
      if (const {
            'secret',
            'sign-in',
            'signin',
            'signIn',
          }.contains(row['kind']) ||
          row['signIn'] != null) {
        continue;
      }
      final size = utf8.encode(jsonEncode(row)).length;
      if (size > 32 * 1024) continue;
      bytes += size;
      if (bytes > 44 * 1024) break;
      rows.add(row);
    }
    _savedThreads
      ..remove(chat.thread)
      ..[chat.thread] = {'rows': rows.reversed.toList(), 'leaf': activeLeaf};
    if (_savedThreads.length > 8) {
      _savedThreads.remove(_savedThreads.keys.first);
    }
    _scheduleSnapshot();
  }

  void _scheduleSnapshot() {
    if (!cacheChats) return;
    _snapshotTimer?.cancel();
    _snapshotTimer = Timer(const Duration(milliseconds: 500), _writeSnapshot);
  }

  void _writeSnapshot() {
    final connection = current;
    if (connection == null || !cacheChats) return;
    _offline.write(connection, {
      'bots': bots.values.toList(),
      'rooms': rooms.values.toList(),
      'threads': Map.of(_savedThreads),
      'openedThreads': Map.of(_openedThreads),
      'quiet': _quietWaits.toList(),
    });
    hasOfflineCopy = true;
  }

  bool _isCurrent(MausApi api) => identical(_api, api) && !_disposed;

  void _clearRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _nextRetryAt = null;
    _retryWait?.complete();
    _retryWait = null;
  }

  Future<void> _scheduleRetry(Duration delay) {
    final waiting = _retryWait = Completer<void>();
    _nextRetryAt = DateTime.now().add(delay);
    _retryTimer = Timer(delay, () {
      _clearRetry();
      _changed();
    });
    _changed();
    return waiting.future;
  }

  void retryConnection() {
    if (_retryWait == null) return;
    _clearRetry();
    _changed();
  }

  /// The app is back in the foreground. A link that dropped while it was away
  /// gets a fresh [linkGrace] to come back before the app warns about it.
  void resumed() {
    if (connected) return;
    _linkGrace?.cancel();
    _linkGrace = null;
    _linkGraceOver = false;
    if (_retryWait != null) {
      retryConnection();
    } else {
      _changed();
    }
  }

  Future<void> _listen(MausApi api) async {
    var delay = 1;
    while (_isCurrent(api)) {
      final stream = api.fork();
      _eventApi = stream;
      try {
        await for (final event in stream.events(_cursor)) {
          if (!_isCurrent(api)) return;
          final kind = event.data['kind'];
          if (kind == 'hello') {
            final needsRefresh =
                _cursor == null || event.data['resumed'] != true;
            if (needsRefresh) {
              await _refresh(api);
            }
            if (!_isCurrent(api)) return;
            // A chat opened from its saved copy needs a fresh thread even
            // when the event stream resumes from a valid cursor.
            if (needsRefresh || showingSavedChat) {
              if (active case final chat?) await _latest(api, chat);
            }
            if (!_isCurrent(api)) return;
            if (needsRefresh) {
              // A snapshot cannot reconstruct deltas from an expired replay.
              streaming.clear();
              reasoning.clear();
              _cursor = field(event.data, 'cursor') ?? event.id;
            }
            // On resume, hello's cursor is the end of the replay buffer.
            // Advance only as each replayed frame is actually applied below.
            if (!connected) {
              _lastConnectedAt = DateTime.now();
              _markConnected(current);
              unawaited(_loadAbilities(api));
            }
            connected = true;
            error = null;
            pairingLinkFailure = null;
            delay = 1;
          } else {
            if (!connected) {
              throw FormatException(
                tr('실시간 연결을 다시 여는 중이에요.', 'Reopening the live connection.'),
              );
            }
            if ((kind, current) case (
              'companion.endpoints',
              final connection?,
            )) {
              try {
                if (api.updateEncryptedRoutes(event.data, connection)
                    case final next?) {
                  final index = connections.indexOf(connection);
                  if (index != -1) _connections[index] = next;
                  current = next;
                  await _save();
                  if (!_isCurrent(api)) return;
                }
              } on FormatException catch (failure) {
                throw EncryptedIdentityError(failure.message);
              }
            }
            _apply(event.data);
            _frames.add(event.data);
            _cursor = event.id ?? _cursor;
          }
          _changed();
        }
        if (_isCurrent(api)) {
          connected = false;
          _chatPreloads.clear();
          error = tr('컴퓨터에 다시 연결하는 중이에요.', 'Reconnecting to your computer.');
          _changed();
        }
      } catch (failure) {
        if (!_isCurrent(api)) return;
        connected = false;
        _chatPreloads.clear();
        pairingLinkFailure = switch (failure) {
          EncryptedPairingRemoved() ||
          ApiError(status: 401) => PairingLinkFailure.revoked,
          EncryptedIdentityError() => PairingLinkFailure.unverified,
          _ => null,
        };
        error = switch (failure) {
          FormatException(:final message) => message,
          ApiError(status: 401) => failure.toString(),
          _ => tr('컴퓨터에 다시 연결하는 중이에요.', 'Reconnecting to your computer.'),
        };
        _changed();
        if (pairingLinkFailure == PairingLinkFailure.revoked) {
          api.close();
          _snapshotTimer?.cancel();
          if (current case final connection?) {
            unawaited(_discardCache(connection));
          }
          bots = {};
          rooms = {};
          messages = [];
          _savedThreads.clear();
          hasOfflineCopy = showingSavedChat = false;
          _changed();
          return;
        }
        if (pairingLinkFailure == PairingLinkFailure.unverified) {
          api.close();
          return;
        }
      } finally {
        stream.close();
        if (identical(_eventApi, stream)) _eventApi = null;
      }
      if (!_isCurrent(api)) return;
      await _scheduleRetry(Duration(seconds: delay));
      delay = (delay * 2).clamp(1, 15);
    }
  }

  /// The computer may have been updated since, so every new link asks again.
  Future<void> _loadAbilities(MausApi api) async {
    ComputerAbilities found;
    try {
      final result = await api.call('GET', '/api/companion/endpoints');
      found = ComputerAbilities.read(object(result['capabilities']));
    } on ApiError catch (failure) {
      if (failure.status != 404) return;
      found = ComputerAbilities.server;
    } catch (_) {
      return;
    }
    if (!_isCurrent(api)) return;
    abilities = found;
    _changed();
  }

  Future<void> refresh() async {
    final api = _api;
    if (api != null) await _refresh(api);
  }

  Future<void> _refresh(MausApi api) async {
    final result = await api.call('GET', '/api/bots', query: rosterQuery(0));
    if (!_isCurrent(api)) return;
    _chatPreloads.clear();
    bots = _byId(result['bots']);
    rooms = _byId(result['groups']);
    _scheduleSnapshot();
    if (object(result['botQueuedMessages']) case final queues?) {
      _replaceBotQueues(queues);
    }
    _leafFromBot();
    _changed();
  }

  Map<String, Json> _byId(Object? rows) => {
    for (final row in objects(rows)) ?field(row, 'id'): row,
  };

  @visibleForTesting
  void applyFrame(Json frame) => _apply(frame);

  void _apply(Json frame) {
    final kind = frame['kind'];
    switch (kind) {
      case 'companion.endpoints':
        if (object(frame['capabilities']) case final listed?) {
          abilities = ComputerAbilities.read(listed);
        }
      case 'bot':
        final bot = object(frame['bot']);
        _replace(bots, frame['tasksPartial'] == true ? _wholeBot(bot) : bot);
        // Live bot frames leave the leaf out; the one kept from the bot list
        // is older than the messages since, so only a frame that names its
        // leaf may move it.
        if (bot?.containsKey('activeLeafId') ?? false) {
          _chatPreloads.remove(field(bot, 'threadId'));
          _leafFromBot();
        }
        if (active case final chat? when !chat.room && !busy(chat)) {
          _clearStream(chat.thread);
        }
      case 'thread.deleted':
        final gone = frame['threadIds'];
        if (bots[frame['botId']] case final bot? when gone is List) {
          bots[bot['id']] = {
            ...bot,
            'tasks': [
              for (final task in objects(bot['tasks']))
                if (!gone.contains(task['threadId'])) task,
            ],
          };
        }
      case 'group':
        _replace(rooms, object(frame['group']));
      case 'group.deleted':
        rooms.remove(frame['groupId']);
      case 'bots.order':
        final ids = frame['botIds'] ?? frame['ids'];
        if (ids is List) {
          bots = {
            for (final id in ids.whereType<String>()) id: ?bots[id],
            ...bots,
          };
        }
      case 'message' || 'message.patch':
        final row = object(frame['message']);
        final thread = field(frame, 'threadId');
        if (row == null || thread == null) return;
        _chatPreloads.remove(thread);
        if (row['role'] == 'bot' && (row['kind'] ?? 'text') == 'text') {
          _clearStream(thread);
        }
        _retireQueued(thread, row);
        if (thread != active?.thread) return;
        if (frame['kind'] == 'message' &&
            activeLeaf != null &&
            row['parentId'] == activeLeaf) {
          activeLeaf = field(row, 'id');
        }
        _putMessage(row);
        if (!showingSavedChat) _rememberChat();
      case 'bot.queued':
        if (object(frame['queues']) case final queues?) {
          _replaceBotQueues(queues);
        }
      case 'runtime':
        final event = object(frame['event']);
        final thread = field(event, 'threadId');
        if (thread == null) return;
        switch (field(event, 'type')) {
          case 'content.delta':
            final delta = field(event, 'delta') ?? '';
            if (delta.isEmpty) return;
            final target = switch (field(event, 'streamKind')) {
              'assistant_text' => streaming,
              'reasoning_text' => reasoning,
              _ => null,
            };
            target?[thread] = (target[thread] ?? '') + delta;
          case 'turn.completed' || 'turn.failed' || 'turn.aborted':
            _clearStream(thread);
        }
      case 'thread':
        final thread = field(frame, 'threadId');
        _chatPreloads.remove(thread);
        if (thread != null) _clearStream(thread);
        if (thread == active?.thread && frame.containsKey('activeLeafId')) {
          activeLeaf = field(frame, 'activeLeafId');
        }
        if (frame['threadId'] == active?.thread &&
            _api != null &&
            active != null) {
          final api = _api!;
          final chat = active!;
          unawaited(_latest(api, chat).catchError((Object _) {}));
        }
    }
    if (kind == 'bot' ||
        kind == 'thread.deleted' ||
        kind == 'group' ||
        kind == 'group.deleted' ||
        kind == 'bots.order') {
      _scheduleSnapshot();
    }
  }

  /// A frame that carries only a bot's changed threads, made whole: each one
  /// replaces its known copy, the others stay, and new ones come first.
  Json? _wholeBot(Json? bot) {
    final known = bots[field(bot, 'id')];
    if (bot == null || known?['tasks'] is! List) return bot;
    final changed = {
      for (final task in objects(bot['tasks'])) task['threadId']: task,
    };
    final kept = [
      for (final task in objects(known!['tasks']))
        changed.remove(task['threadId']) ?? task,
    ];
    return {
      ...bot,
      'tasks': [...changed.values, ...kept],
    };
  }

  void _replace(Map<String, Json> rows, Json? value) {
    if (value == null) return;
    if (field(value, 'id') case final id?) rows[id] = {...?rows[id], ...value};
  }

  void _clearStream(String thread) {
    streaming.remove(thread);
    reasoning.remove(thread);
  }

  /// The bot frame carries the leaf for its current thread.
  void _leafFromBot() {
    final chat = active;
    if (chat == null || chat.room) return;
    final bot = bots[chat.id];
    if (bot?['threadId'] == chat.thread && bot!.containsKey('activeLeafId')) {
      activeLeaf = field(bot, 'activeLeafId');
    }
  }

  Set<String> get _roomThreads => {
    for (final room in rooms.values) ...[
      ?field(room, 'threadId'),
      for (final task in objects(room['tasks'])) ?field(task, 'threadId'),
    ],
  };

  /// `bot.queued` is a wholesale snapshot of every bot thread's queue; room
  /// threads keep the rows their own send receipts added.
  void _replaceBotQueues(Json queues) {
    final roomThreads = _roomThreads;
    final next = <String, List<Json>>{
      for (final entry in queues.entries)
        if (objects(entry.value) case final rows when rows.isNotEmpty)
          entry.key: rows,
    };
    for (final entry in queued.entries) {
      if (roomThreads.contains(entry.key)) next[entry.key] = entry.value;
    }
    queued = next;
  }

  void _rememberQueued(String thread, String queueId, String text) {
    if (_drained.remove(queueId)) return;
    final rows = queued[thread] ?? const [];
    if (rows.any((row) => row['queueId'] == queueId)) return;
    queued = {
      ...queued,
      thread: [
        ...rows,
        {'queueId': queueId, 'text': text},
      ],
    };
  }

  /// A landed message that names its queueId retires the held row.
  void _retireQueued(String thread, Json row) {
    final queueId = field(row, 'queueId');
    if (queueId == null) return;
    final rows = queued[thread];
    if (rows == null || !rows.any((item) => item['queueId'] == queueId)) {
      _drained.add(queueId);
      if (_drained.length > 64) _drained.remove(_drained.first);
      return;
    }
    _forgetQueued(thread, queueId);
  }

  void _forgetQueued(String thread, String queueId) {
    final rest = [...?queued[thread]]
      ..removeWhere((row) => row['queueId'] == queueId);
    queued = {...queued, thread: rest}..removeWhere((_, rows) => rows.isEmpty);
  }

  void _putMessage(Json row) {
    final id = field(row, 'id');
    if (id == null) return;
    final index = messages.indexWhere((item) => item['id'] == id);
    if (index < 0) {
      messages = [...messages, row];
    } else {
      messages = [...messages]..[index] = {...messages[index], ...row};
    }
  }

  bool busy(Conversation chat) {
    final entry = entryFor(chat);
    final task = taskFor(chat);
    final current = entry?['threadId'] == chat.thread;
    if (chat.room) {
      return task?['working'] == true ||
          task?['busy'] == true ||
          roomSpeaker(chat) != null ||
          (current && (entry?['working'] == true || entry?['busy'] == true));
    }
    // The bot's own flag may stand for another of its threads, so it only
    // counts when an older computer doesn't say for each thread.
    if (task?['busy'] case final bool own) return own;
    return current && entry?['busy'] == true;
  }

  String? roomSpeaker(Conversation chat) {
    if (!chat.room) return null;
    final room = rooms[chat.id];
    final queue = objects(room?['queue']).where(
      (entry) =>
          entry['threadId'] == chat.thread && entry['state'] == 'running',
    );
    return field(taskFor(chat), 'busyBotId') ??
        field(queue.firstOrNull, 'botId') ??
        (room?['threadId'] == chat.thread ? field(room, 'busyBotId') : null);
  }

  bool hasSavedChat(String thread) => _savedThreads.containsKey(thread);

  /// The copy of [thread] kept on this phone, which [open] shows first.
  ({List<Json> rows, String? leaf})? savedChat(String thread) {
    final saved = _savedThreads[thread];
    if (saved == null) return null;
    return (rows: objects(saved['rows']), leaf: field(saved, 'leaf'));
  }

  /// The thread of [bot] last opened on this phone, while it is still open,
  /// so tapping the bot opens it again, after a restart too.
  String? openedThread(Json bot) {
    final thread = _openedThreads[field(bot, 'id')];
    final open = objects(
      bot['tasks'],
    ).any((task) => task['threadId'] == thread && !taskArchived(task));
    return open ? thread : null;
  }

  /// Remembers [chat] as the thread its bot opens next time.
  void rememberThread(Conversation chat) {
    if (chat.room || _openedThreads[chat.id] == chat.thread) return;
    _openedThreads[chat.id] = chat.thread;
    // Written at once, so closing the app right away keeps it.
    _snapshotTimer?.cancel();
    _writeSnapshot();
  }

  /// Waiting chats hidden from 나를 기다려요, by [RosterRow.waitKey].
  Set<String> get quietWaits => Set.unmodifiable(_quietWaits);

  void setQuietWaits(Iterable<String> keys, {required bool quiet}) {
    quiet ? _quietWaits.addAll(keys) : _quietWaits.removeAll(keys);
    while (_quietWaits.length > 200) {
      _quietWaits.remove(_quietWaits.first);
    }
    _changed();
    _scheduleSnapshot();
  }

  /// Fetches the same first page as [open], without opening or marking it read.
  Future<bool> preloadChat(Conversation chat) async {
    final api = _api;
    if (api == null || !connected) return false;
    if (active?.thread == chat.thread) return true;
    final existing = _chatPreloads[chat.thread];
    if (existing != null && existing.isFresh) {
      return await existing.result != null;
    }
    _chatPreloads.remove(chat.thread);
    _chatPreloads.removeWhere((_, entry) => !entry.isFresh);
    if (_chatPreloads.length >= maxPreloadedChats) {
      _chatPreloads.remove(_chatPreloads.keys.first);
    }
    final preload = _ChatPreload(
      _requestLatest(api, chat)
          .timeout(const Duration(seconds: 4))
          .then<Json?>(
            (page) => page,
            onError: (Object _, StackTrace _) => null,
          ),
    );
    _chatPreloads[chat.thread] = preload;
    final result = await preload.result;
    if (result == null && identical(_chatPreloads[chat.thread], preload)) {
      _chatPreloads.remove(chat.thread);
    }
    return result != null;
  }

  Future<void> open(Conversation chat) async {
    final saved = _savedThreads[chat.thread];
    active = chat;
    _searchMessages = null;
    messages = objects(saved?['rows']);
    hasOlder = false;
    _historyLoaded = false;
    showingSavedChat = saved != null;
    activeLeaf = field(saved, 'leaf');
    if (saved == null) _leafFromBot();
    _changed();
    if (!connected && saved != null) return;
    final api = _requiredApi;
    await _latest(api, chat, usePreload: connected);
    if (!_isCurrent(api) || !identical(active, chat)) return;
    try {
      await api.call(
        'POST',
        '${chat.path}/read',
        body: {'threadId': chat.thread},
      );
    } on ApiError catch (failure) {
      if (failure.status != 403 && failure.status != 404) rethrow;
    }
  }

  void leave(Conversation chat) {
    if (!identical(active, chat)) return;
    active = null;
    messages = [];
    hasOlder = false;
    _historyLoaded = false;
    activeLeaf = null;
    _searchMessages = null;
    showingSavedChat = false;
  }

  Future<Json> _requestLatest(MausApi api, Conversation chat) =>
      api.call('GET', '${chat.threadPath}/messages', query: {'limit': '40'});

  Future<void> _latest(
    MausApi api,
    Conversation chat, {
    bool usePreload = false,
  }) async {
    final currentRows = messages;
    Json? prepared;
    final preload = usePreload ? _chatPreloads[chat.thread] : null;
    if (preload != null && preload.isFresh) {
      prepared = await preload.result;
      if (!_isCurrent(api) || !identical(active, chat)) return;
      if (!identical(_chatPreloads[chat.thread], preload)) prepared = null;
    }
    final result = prepared ?? await _requestLatest(api, chat);
    if (!_isCurrent(api) || !identical(active, chat)) return;
    final rows = objects(result['messages']);
    final first = field(rows.firstOrNull, 'id');
    final overlap = _historyLoaded && first != null
        ? messages.indexWhere((row) => field(row, 'id') == first)
        : -1;
    // A live refresh only replaces the latest server page. Keep the history
    // already fetched above it when the two windows still overlap.
    final next = _byId([if (overlap >= 0) ...messages.take(overlap), ...rows]);
    if (!identical(currentRows, messages)) {
      final before = _byId(currentRows);
      for (final row in messages) {
        final id = field(row, 'id');
        if (id != null && !identical(row, before[id])) next[id] = row;
      }
    }
    messages = next.values.toList();
    showingSavedChat = false;
    if (overlap < 0) {
      _historyLoaded = false;
      hasOlder = result['hasMore'] == true;
    }
    if (result.containsKey('activeLeafId')) {
      activeLeaf = field(result, 'activeLeafId');
    }
    for (final row in rows) {
      _retireQueued(chat.thread, row);
    }
    _rememberChat();
    _changed();
  }

  Future<void> reload(Conversation chat) => _latest(_requiredApi, chat);

  Future<void> older(Conversation chat, {int limit = 40}) async {
    final preview = _searchMessages;
    final before = field(transcript.firstOrNull, 'id');
    if (before == null || !transcriptHasOlder) return;
    final api = _requiredApi;
    final result = await api.call(
      'GET',
      '${chat.threadPath}/messages',
      query: {'limit': '$limit', 'before': before},
    );
    if (!_isCurrent(api) ||
        !identical(active, chat) ||
        !identical(preview, _searchMessages) ||
        field(transcript.firstOrNull, 'id') != before) {
      return;
    }
    final current = _byId(transcript);
    final newRows = _byId(result['messages'])
      ..removeWhere((id, _) => current.containsKey(id));
    final combined = [...newRows.values, ...current.values];
    final more = newRows.isNotEmpty && result['hasMore'] == true;
    if (preview == null) {
      messages = combined;
      hasOlder = more;
      _historyLoaded = _historyLoaded || newRows.isNotEmpty;
    } else {
      _searchMessages = combined;
      _searchHasOlder = more;
    }
    _changed();
  }

  /// Loads earlier pages until the transcript reaches back to where [turn]
  /// began, so a folded turn can show all it said. Tool steps fill pages
  /// fast, so it asks for large ones, and stops after a few.
  Future<void> olderUntilTurnStart(
    Conversation chat,
    String turn, {
    int pages = 5,
  }) async {
    for (var page = 0; page < pages; page++) {
      if (!transcriptHasOlder || Narration.reachesStart(transcript, turn)) {
        return;
      }
      final before = field(transcript.firstOrNull, 'id');
      await older(chat, limit: 200);
      if (field(transcript.firstOrNull, 'id') == before) return;
    }
  }

  /// Opens the page around a search hit without selecting a branch on the computer.
  Future<bool> focus(Conversation chat, String messageId) async {
    final api = _requiredApi;
    final result = await api.call(
      'GET',
      '${chat.threadPath}/messages',
      query: {'limit': '50', 'around': messageId},
    );
    if (!_isCurrent(api) || !identical(active, chat)) return false;
    final rows = objects(result['messages']);
    if (!rows.any((row) => row['id'] == messageId)) return false;
    final liveIds = _byId(messages).keys.toSet();
    final merged = _byId([...rows, ...messages]).values.toList()
      ..sort((a, b) => numberOf(a['at']).compareTo(numberOf(b['at'])));
    if (rows.any((row) => liveIds.contains(row['id'])) &&
        activeBranch(merged, activeLeaf).any((row) => row['id'] == messageId)) {
      if (merged.first['id'] == rows.first['id']) {
        hasOlder = result['hasMore'] == true;
      }
      messages = merged;
      _searchMessages = null;
    } else {
      _searchMessages = rows;
      _searchHasOlder = result['hasMore'] == true;
      _searchLeaf = chat.room || !rows.any((row) => row.containsKey('parentId'))
          ? null
          : rows.reversed
                .map((row) => field(row, 'id'))
                .nonNulls
                .firstWhere(
                  (id) => activeBranch(
                    rows,
                    id,
                  ).any((row) => row['id'] == messageId),
                  orElse: () => messageId,
                );
    }
    _changed();
    return true;
  }

  void endSearch() {
    if (!viewingSearch) return;
    _searchMessages = null;
    _changed();
  }

  /// Sends [text]; a busy bot may steer it into the running turn or hold it,
  /// which the receipt reports. [replyToId] quotes an earlier message.
  Future<({bool queued, String? queueId, bool steered})> send(
    Conversation chat,
    String text,
    String sendId, {
    String? replyToId,
  }) async {
    final api = _apiFor(chat);
    // The computer stores a repeated sendId once, so a send may keep trying
    // while a dropped link comes back.
    final deadline = DateTime.now().add(sendGrace);
    await _awaitLink(deadline);
    Json result;
    for (;;) {
      try {
        result = await api.call(
          'POST',
          '${chat.path}/messages',
          body: {
            'threadId': chat.thread,
            'text': text,
            'sendId': sendId,
            'replyToId': ?replyToId,
          },
        );
        break;
      } catch (failure) {
        final transient = switch (failure) {
          ApiError(:final status) => status >= 502 && status <= 504,
          FormatException() => false,
          _ => true,
        };
        if (!transient ||
            !_isCurrent(api) ||
            !DateTime.now().isBefore(deadline)) {
          rethrow;
        }
        if (connected) {
          await Future<void>.delayed(const Duration(seconds: 1));
        } else {
          await _awaitLink(deadline);
        }
      }
    }
    final receipt = readReceipt(result);
    if (!_isCurrent(api) || !identical(active, chat)) return receipt;
    if (receipt.queued) _rememberQueued(chat.thread, receipt.queueId!, text);
    if (object(result['message']) case final row?) {
      _putMessage(row);
    } else if (!connected) {
      await _latest(api, chat);
    }
    _changed();
    return receipt;
  }

  /// Takes back a held send. False when the harness had already sent it.
  Future<bool> cancelQueued(Conversation chat, String queueId) async {
    final api = _apiFor(chat);
    var cancelled = true;
    try {
      await _raw(
        'DELETE',
        '${chat.path}/queue/${routeId(queueId)}',
        json: {'threadId': chat.thread},
      );
    } on TransferError catch (failure) {
      if (failure.status != 404) rethrow;
      if (failure.message?.toLowerCase().contains('no such queued message') !=
          true) {
        throw FormatException(
          tr(
            '대기 중인 메시지를 취소하려면 컴퓨터의 OpenMausBot을 업데이트하세요.',
            "Update OpenMausBot on your computer to cancel queued messages.",
          ),
        );
      }
      cancelled = false;
    }
    if (_isCurrent(api)) {
      _forgetQueued(chat.thread, queueId);
      _changed();
    }
    return cancelled;
  }

  /// The server moves the bot queue, or the next batch in a room.
  Future<QueueDelivery> steerQueued(Conversation chat, String queueId) async {
    final api = _apiFor(chat);
    final result = await api.call(
      'POST',
      '${chat.path}/queue/${routeId(queueId)}/steer',
      body: {'threadId': chat.thread},
    );
    if (result['threadId'] != chat.thread) throw const ApiError(409);
    if (result['queued'] == true) {
      return result['blockedBy'] == 'images'
          ? QueueDelivery.imagesWaiting
          : QueueDelivery.waiting;
    }
    if (result['steered'] != true) throw const ApiError(409);
    if (_isCurrent(api)) {
      final rows = objects(result['messages']);
      final ids = result['queueIds'];
      for (final id in ids is List ? ids.whereType<String>() : <String>[]) {
        _forgetQueued(chat.thread, id);
      }
      for (final row in rows) {
        _retireQueued(chat.thread, row);
        if (!identical(active, chat)) continue;
        if (activeLeaf != null && row['parentId'] == activeLeaf) {
          activeLeaf = field(row, 'id');
        }
        _putMessage(row);
      }
      if (identical(active, chat) && !showingSavedChat) _rememberChat();
      _changed();
    }
    return QueueDelivery.delivered;
  }

  /// Edits a user message; the computer forks the thread from it.
  Future<void> edit(Conversation chat, String messageId, String text) async {
    final api = _apiFor(chat);
    final result = await api.call(
      'POST',
      '${chat.path}/messages/${routeId(messageId)}/edit',
      body: {'threadId': chat.thread, 'text': text, 'sendId': requestId()},
    );
    if (!_isCurrent(api) || !identical(active, chat)) return;
    if (object(result['message']) case final row?) {
      _putMessage(row);
      final id = field(row, 'id');
      if (activeLeaf == null ||
          !activeBranch(messages, activeLeaf).any((m) => m['id'] == id)) {
        activeLeaf = id;
      }
    }
    _changed();
  }

  /// Shows the branch through [messageId] (a different edit version).
  Future<void> showBranch(Conversation chat, String messageId) async {
    final api = _apiFor(chat);
    final result = await api.call(
      'POST',
      '/api/bots/${routeId(chat.id)}/active-branch',
      body: {'messageId': messageId, 'threadId': chat.thread},
    );
    if (!_isCurrent(api) || !identical(active, chat)) return;
    final leaf = field(result, 'activeLeafId');
    activeLeaf = leaf;
    _searchMessages = null;
    if (leaf != null && !messages.any((row) => row['id'] == leaf)) {
      await _latest(api, chat);
      return;
    }
    _changed();
  }

  /// Toggles the user's [emoji] reaction on a message.
  Future<void> react(Conversation chat, String messageId, String emoji) async {
    final api = _apiFor(chat);
    final result = await api.call(
      'POST',
      '${chat.threadPath}/messages/${routeId(messageId)}/reactions',
      body: {'emoji': emoji},
    );
    if (!_isCurrent(api) || !identical(active, chat)) return;
    if (object(result['message']) case final row?) {
      _putMessage(row);
      _changed();
    }
  }

  // MARK: threads (tasks)

  Json? entryFor(Conversation chat) => (chat.room ? rooms : bots)[chat.id];

  List<Json> tasksFor(Conversation chat) => objects(entryFor(chat)?['tasks']);

  Json? taskFor(Conversation chat) =>
      tasksFor(chat).where((t) => t['threadId'] == chat.thread).firstOrNull;

  _DraftKey _draftKey(Conversation chat, String thread) => (
    origin: current?.origin,
    token: current?.token,
    room: chat.room,
    ownerId: chat.id,
    threadId: thread,
  );

  ChatDraft draftFor(Conversation chat) =>
      _drafts.putIfAbsent(_draftKey(chat, chat.thread), ChatDraft.new);

  /// The conversation for another thread of the same bot or room.
  Conversation threadOf(Conversation chat, String thread) {
    final entry = entryFor(chat);
    return Conversation(
      chat.id,
      thread,
      field(entry, 'name') ?? chat.title,
      room: chat.room,
    );
  }

  void _adopt(Conversation chat, Json result) {
    if (object(result[chat.room ? 'group' : 'bot']) case final row?) {
      _replace(chat.room ? rooms : bots, row);
      _changed();
    }
  }

  /// Starts a new thread and returns its id.
  Future<String?> createTask(Conversation chat, {String? title}) async {
    final result = await _requiredApi.call(
      'POST',
      '${chat.path}/tasks',
      body: {if (title != null && title.trim().isNotEmpty) 'title': title},
    );
    _adopt(chat, result);
    return field(object(result[chat.room ? 'group' : 'bot']), 'threadId');
  }

  Future<void> switchTask(Conversation chat, String thread) async {
    _adopt(
      chat,
      await _requiredApi.call('POST', '${chat.path}/tasks/${routeId(thread)}'),
    );
  }

  /// PATCHes one thread: `{title}`, `{pinned}`, `{snoozedUntil}` or
  /// `{archivedAt}`. Rooms only take title and pin, and get the title echoed
  /// so an older server never blanks it.
  Future<void> updateTask(Conversation chat, String thread, Json patch) async {
    final task = tasksFor(
      chat,
    ).where((t) => t['threadId'] == thread).firstOrNull;
    _adopt(
      chat,
      await _requiredApi.call(
        'PATCH',
        '${chat.path}/tasks/${routeId(thread)}',
        body: {
          if (chat.room && !patch.containsKey('title'))
            'title': field(task, 'title') ?? '',
          ...patch,
        },
      ),
    );
    await refresh();
  }

  /// Makes [thread] the bot's main thread.
  Future<void> setMainThread(Conversation chat, String thread) async {
    final api = _requiredApi;
    final result = await api.call(
      'PATCH',
      chat.path,
      body: {'mainThreadChoice': thread},
    );
    if (_isCurrent(api)) _adopt(chat, result);
  }

  Future<void> deleteTask(Conversation chat, String thread) async {
    final api = _requiredApi;
    final draftKey = _draftKey(chat, thread);
    final result = await api.call(
      'DELETE',
      '${chat.path}/tasks/${routeId(thread)}',
    );
    _drafts.remove(draftKey);
    if (!_isCurrent(api)) return;
    _chatPreloads.remove(thread);
    _adopt(chat, result);
  }

  // MARK: model

  Future<List<Json>> loadInstances() async {
    final api = _requiredApi;
    final result = await api.call('GET', '/api/instances');
    final loaded = objects(result['instances']);
    if (_isCurrent(api)) {
      instances = loaded;
      _changed();
    }
    return loaded;
  }

  /// The model this thread runs on: its own selection, else the bot's.
  Json? modelFor(Conversation chat) =>
      object(taskFor(chat)?['modelSelection']) ??
      object(entryFor(chat)?['modelSelection']);

  /// Whether the engine behind [chat] can take a message mid-turn.
  bool steers(Conversation chat) {
    final instance = field(modelFor(chat), 'instanceId');
    return objects(instances).any(
      (row) =>
          row['instanceId'] == instance &&
          object(row['capabilities'])?['queueing'] == true,
    );
  }

  Future<void> setModel(Conversation chat, Json selection) async {
    final api = _apiFor(chat);
    if (busy(chat)) {
      throw FormatException(
        tr('모델을 바꾸려면 먼저 봇을 멈춰 주세요.', 'Stop the bot first to change its model.'),
      );
    }
    final hasThread = tasksFor(chat).any((t) => t['threadId'] == chat.thread);
    final result = await api.call(
      'PATCH',
      hasThread
          ? '${chat.path}/tasks/${routeId(chat.thread)}'
          : '${chat.path}/model',
      body: hasThread
          ? {'modelSelection': selection, 'requireAvailableModel': true}
          : selection,
    );
    if (_isCurrent(api)) _adopt(chat, result);
  }

  // MARK: files

  Future<({int status, Uint8List bytes, String? disposition, String? mime})>
  _raw(
    String method,
    String path, {
    Map<String, String>? query,
    Json? json,
    Uint8List? bytes,
    String? mime,
    int limit = 26 * 1024 * 1024,
  }) async {
    final response = await rawRequest(
      _requiredApi,
      method,
      path,
      query: query,
      body: json == null ? bytes : utf8.encode(jsonEncode(json)),
      contentType: json == null ? mime : 'application/json',
      limit: limit,
    );
    if (response.status < 200 || response.status >= 300) {
      throw TransferError(response.status, serverMessage(response.bytes));
    }
    return (
      status: response.status,
      bytes: response.bytes,
      disposition: response.headers.value('content-disposition'),
      mime: response.headers.contentType?.mimeType,
    );
  }

  /// Uploads a composer attachment and returns the desktop path for its tag.
  /// Images go to /api/attachments, documents to /api/files. Reusing
  /// [uploadId] makes a retry idempotent.
  Future<String> uploadAttachment({
    required String kind,
    required String name,
    required String mime,
    required Uint8List bytes,
    required String uploadId,
  }) async {
    final image = kind == 'image';
    final result = await _raw(
      'POST',
      image ? '/api/attachments' : '/api/files',
      query: {if (!image) 'name': name, 'uploadId': uploadId},
      bytes: bytes,
      mime: mime,
    );
    final path = field(jsonOf(result.bytes), 'path');
    if (path == null || path.isEmpty) {
      throw FormatException(
        tr('업로드 결과를 읽지 못했어요.', "Couldn't read the upload result."),
      );
    }
    return path;
  }

  /// The longest side of a picture shown in the chat itself.
  static const previewSide = 768;

  /// Downloads a file or image one message mentions (25 MB at most). [small]
  /// asks for a picture at [previewSide]; an older computer sends it whole.
  Future<Download> download(
    Conversation chat,
    String messageId,
    String path, {
    bool small = false,
  }) async {
    final result = await _raw(
      'POST',
      '${chat.threadPath}/messages/${routeId(messageId)}/file',
      json: {'path': path, if (small) 'side': previewSide},
      limit: maxFileBytes,
    );
    return Download(
      result.bytes,
      dispositionName(result.disposition, displayName(null, path, 'file')),
      result.mime ?? 'application/octet-stream',
    );
  }

  /// Writes a file one message mentions into [folder] without holding it in
  /// memory, up to the computer's own download limit.
  Future<FileDownload> downloadFile(
    Conversation chat,
    String messageId,
    String path,
    Directory folder, {
    void Function(double? share)? progress,
  }) async {
    final target = File('${folder.path}/download');
    try {
      final result = await downloadToFile(
        _requiredApi,
        '${chat.threadPath}/messages/${routeId(messageId)}/file',
        json: {'path': path},
        target: target,
        limit: maxDownloadBytes,
        progress: progress,
      );
      final name = dispositionName(
        result.headers.value('content-disposition'),
        displayName(null, path, 'file'),
      );
      // Share targets read the file's own name, so it carries the real one.
      final safe = name.replaceAll(RegExp(r'[/\\\x00]'), '_');
      return FileDownload(
        await target.rename('${folder.path}/${safe.isEmpty ? 'file' : safe}'),
        name,
        result.headers.contentType?.mimeType ?? 'application/octet-stream',
        result.bytes,
      );
    } catch (_) {
      if (await target.exists()) await target.delete();
      rethrow;
    }
  }

  /// The picture of a screen message whose pixels are not inline.
  Future<Uint8List> messageImage(
    Conversation chat,
    String messageId, {
    bool small = false,
  }) async => (await _raw(
    'GET',
    '${chat.threadPath}/messages/${routeId(messageId)}/image',
    query: small ? {'side': '$previewSide'} : null,
    limit: maxImageBytes * 2,
  )).bytes;

  /// The transcript as `markdown` or `json`.
  Future<Download> export(Conversation chat, String format) async {
    final result = await _raw(
      'GET',
      '${chat.threadPath}/export',
      query: {'format': format},
      limit: 64 * 1024 * 1024,
    );
    final fallback = format == 'json' ? 'transcript.json' : 'transcript.md';
    return Download(
      result.bytes,
      dispositionName(result.disposition, fallback),
      result.mime ?? (format == 'json' ? 'application/json' : 'text/markdown'),
    );
  }

  Future<void> respond(
    Conversation chat,
    String id,
    String behavior, {
    String? answer,
    Json? more,
  }) async {
    final api = _apiFor(chat);
    final result = await api.call(
      'POST',
      '${chat.threadPath}/respond',
      body: {
        'requestId': id,
        'behavior': behavior,
        'message': ?answer,
        ...?more,
      },
    );
    if (result['outcome'] == 'unavailable') {
      throw const ApiError(409);
    }
    if (_isCurrent(api) && identical(active, chat)) await _latest(api, chat);
  }

  Future<void> stop(Conversation chat) async {
    await _apiFor(
      chat,
    ).call('POST', '${chat.path}/interrupt', body: {'threadId': chat.thread});
  }

  Future<Json> upload(String mime, Uint8List bytes) =>
      _requiredApi.uploadImage(mime, bytes);
  Future<Uint8List> readImage(String name) => _requiredApi.readImage(name);

  MausApi get _requiredApi => _api ?? (throw const ApiError(401));

  MausApi _apiFor(Conversation chat) {
    if (!identical(active, chat)) throw const ApiError(409);
    return _requiredApi;
  }

  void _changed() {
    if (_disposed) return;
    _trackLinkGrace();
    notifyListeners();
  }

  void _trackLinkGrace() {
    if (connected || current == null) {
      _linkGrace?.cancel();
      _linkGrace = null;
      _linkGraceOver = false;
      return;
    }
    _linkGrace ??= Timer(linkGrace, () {
      _linkGraceOver = true;
      _changed();
    });
  }

  /// How long a send waits for a dropped link before it gives up.
  static const sendGrace = Duration(seconds: 10);

  /// Waits until the link is up again or [deadline] passes, retrying it now.
  Future<void> _awaitLink(DateTime deadline) async {
    final left = deadline.difference(DateTime.now());
    if (connected || current == null || left <= Duration.zero) return;
    retryConnection();
    final linked = Completer<void>();
    void check() {
      if (connected && !linked.isCompleted) linked.complete();
    }

    addListener(check);
    final timer = Timer(left, () {
      if (!linked.isCompleted) linked.complete();
    });
    try {
      await linked.future;
    } finally {
      timer.cancel();
      if (!_disposed) removeListener(check);
    }
  }

  /// Lets feature extensions publish changes they made to shared state.
  void changed() => _changed();

  @override
  void dispose() {
    _disposed = true;
    _clearRetry();
    _linkGrace?.cancel();
    if (_snapshotTimer?.isActive == true) _writeSnapshot();
    _snapshotTimer?.cancel();
    _chatPreloads.clear();
    _api?.close();
    _eventApi?.close();
    unawaited(_frames.close());
    super.dispose();
  }
}
