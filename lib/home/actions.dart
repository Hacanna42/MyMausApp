import '../app_language.dart';
import '../protocol.dart';
import '../workspace.dart';
import 'roster.dart';

/// Roster changes a paired phone may make, applied to the shared fleet as
/// soon as the computer accepts them (the live frame follows anyway).
class HomeActions {
  const HomeActions(this.store);
  final Workspace store;

  MausApi get _api => store.api ?? (throw const ApiError(401));

  String _bot(String id) => '/api/bots/${routeId(id)}';
  String _room(String id) => '/api/groups/${routeId(id)}';

  void _putBot(Json? bot) {
    final id = field(bot, 'id');
    if (id == null) return;
    store.bots = {
      ...store.bots,
      id: {...?store.bots[id], ...bot!},
    };
    store.changed();
  }

  void _putRoom(Json? room) {
    final id = field(room, 'id');
    if (id == null) return;
    store.rooms = {
      ...store.rooms,
      id: {...?store.rooms[id], ...room!},
    };
    store.changed();
  }

  Future<void> setPinned(String botId, bool pinned) async {
    final result = await _api.call(
      'PATCH',
      _bot(botId),
      body: {'pinned': pinned},
    );
    _putBot(object(result['bot']) ?? {'id': botId, 'pinned': pinned});
  }

  Future<void> markRead(RosterRow row) async {
    final threads = [
      for (final task in objects(row.item['tasks']))
        if (task['unread'] == true) ?field(task, 'threadId'),
    ];
    if (row.thread != null) {
      threads
        ..clear()
        ..add(row.thread!);
    } else if (threads.isEmpty) {
      threads.add(field(row.item, 'threadId') ?? '');
    }
    final base = row.room ? _room(row.id) : _bot(row.id);
    for (final thread in threads.where((t) => t.isNotEmpty)) {
      await _api.call('POST', '$base/read', body: {'threadId': thread});
    }
    final tasks = [
      for (final task in objects(row.item['tasks']))
        threads.contains(task['threadId']) ? {...task, 'unread': false} : task,
    ];
    final patch = {
      'id': row.id,
      'unread': false,
      if (row.item['tasks'] != null) 'tasks': tasks,
    };
    row.room ? _putRoom(patch) : _putBot(patch);
  }

  Future<void> markUnread(RosterRow row) async {
    final result = await _api.call(
      'PATCH',
      row.room ? _room(row.id) : _bot(row.id),
      body: {'unread': true},
    );
    final fallback = {'id': row.id, 'unread': true};
    row.room
        ? _putRoom(object(result['group']) ?? fallback)
        : _putBot(object(result['bot']) ?? fallback);
  }

  /// Sends one bucket's new order (`PUT /api/bots/order`).
  Future<void> reorder(List<String> botIds) async {
    if (botIds.isEmpty) return;
    final result = await _api.call(
      'PUT',
      '/api/bots/order',
      body: {'botIds': botIds},
    );
    final shown = (result['botIds'] as List?)?.whereType<String>().toList();
    store.bots = reorderStable(store.bots, shown ?? botIds);
    store.changed();
  }

  /// Files bots under one sidebar section, creating it when new.
  Future<void> addToSection(String name, List<String> botIds) async {
    final api = _api;
    final result = await api.call(
      'POST',
      '/api/sidebar-sections',
      body: {'name': name, 'botIds': botIds},
    );
    if (!identical(api, store.api)) return;
    final bots = objects(result['bots']);
    if (bots.isEmpty) {
      for (final id in botIds) {
        _putBot({'id': id, 'section': name});
      }
    }
    for (final bot in bots) {
      _putBot(bot);
    }
  }

  Future<void> setRoomSection(String roomId, String? name) async {
    final result = await _api.call(
      'PATCH',
      _room(roomId),
      body: {'section': name ?? ''},
    );
    _putRoom(object(result['group']) ?? {'id': roomId, 'section': name});
  }

  Future<void> renameSection(String from, String to) async {
    final api = _api;
    await api.call(
      'PATCH',
      '/api/sidebar-sections',
      query: {'section': from},
      body: {'name': to},
    );
    if (identical(api, store.api)) {
      await store.refresh().catchError((Object _) {});
    }
  }

  Future<Json> createBot({
    String? name,
    String? title,
    Json? appearance,
  }) async {
    final result = await _api.call(
      'POST',
      '/api/bots',
      body: {
        if (name != null && name.isNotEmpty) 'name': name,
        if (title != null && title.isNotEmpty) 'title': title,
        'settings': ?appearance,
      },
    );
    final bot = object(result['bot']);
    if (bot == null || field(bot, 'id') == null) {
      throw FormatException(
        tr(
          '컴퓨터가 새 봇 정보를 보내지 않았어요.',
          "Your computer didn't send the new bot's details.",
        ),
      );
    }
    _putBot({...bot}..remove('messages'));
    return bot;
  }

  Future<Json> createGroup(String? name, List<String> memberIds) async {
    final result = await _api.call(
      'POST',
      '/api/groups',
      body: {
        'memberIds': memberIds,
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      },
    );
    final group = object(result['group']);
    if (group == null || field(group, 'id') == null) {
      throw FormatException(
        tr(
          '컴퓨터가 새 그룹 정보를 보내지 않았어요.',
          "Your computer didn't send the new group's details.",
        ),
      );
    }
    _putRoom({...group}..remove('messages'));
    return group;
  }
}
