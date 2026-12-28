import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart' show StringCharacters, ThemeData;

import '../app_language.dart';
import '../avatar_cache.dart';
import '../chat/cards_question.dart' show askQuestions;
import '../chat/transcript.dart' show namedTaskTitle, numberOf;
import '../features/bot_appearance.dart' show botMonogramColor, botMonogramIcon;
import '../notification_answers.dart'
    show NotificationDecision, submitWidgetRequest, widgetRequestInput;
import '../protocol.dart';
import '../ui_common.dart' show botColor;
import '../workspace.dart';
import 'bot_widgets.dart';
import 'roster.dart';

const homeWidgetChannel = MethodChannel('mymaus/homeWidget');

Iterable<String> homeWidgetThreads(Json item) {
  final tasks = objects(item['tasks']);
  final hidden = {
    for (final task in tasks)
      if (task['archivedAt'] != null || task['routineRunId'] != null)
        ?field(task, 'threadId'),
  };
  return {
    ?field(item, 'threadId'),
    ?field(item, 'mainThreadId'),
    for (final task in tasks) ?field(task, 'threadId'),
  }.where((id) => id.isNotEmpty && !hidden.contains(id));
}

bool _doingWork(Json item) =>
    item['activity'] == 'working' ||
    item['busy'] == true && item['activity'] != 'waiting-on-you';

int _at(Json? row) => switch (row?['at']) {
  final num at => at.toInt(),
  _ => 0,
};

const _messageLimit = 6;

String? _chatText(Json row) {
  if (!const {'user', 'bot'}.contains(row['role']) ||
      (row['kind'] ?? 'text') != 'text' ||
      row['streaming'] == true) {
    return null;
  }
  // The bubble alignment identifies the speaker.
  return previewLine({...row, 'role': 'bot'});
}

String? _latestThread(Json item, Map<String, Json> last) {
  final tasks = {
    for (final task in objects(item['tasks'])) field(task, 'threadId'): task,
  };
  String? latest;
  var latestAt = -1;
  for (final thread in homeWidgetThreads(item)) {
    final task = tasks[thread];
    final at = math.max(
      _at(last[thread]),
      numberOf(task?['updatedAt'] ?? task?['createdAt']).toInt(),
    );
    if (at > latestAt) {
      latest = thread;
      latestAt = at;
    }
  }
  return latest;
}

String _snippet(String text, [int max = 160]) =>
    text.characters.take(max).toString();

String? _requestText(Json? message) {
  final card = object(message?['card']);
  final question = card == null ? null : askQuestions(card).firstOrNull;
  return question?.question ?? requestLine(message);
}

class _WidgetThread {
  _WidgetThread(this.chat, this.requests);
  final bool chat;
  final bool requests;
  final rows = <String, Json>{};
  bool loaded = false;

  void merge(Json message) {
    final id = field(message, 'id');
    if (id == null) return;
    final row = {...?rows[id], ...message};
    if (requests && pendingRequest(row) != null ||
        chat && _chatText(row) != null) {
      rows[id] = row;
    } else {
      rows.remove(id);
    }
  }

  void trim() {
    final messages = rows.values.where((row) => _chatText(row) != null).toList()
      ..sort((a, b) => _at(b).compareTo(_at(a)));
    for (final row in messages.skip(_messageLimit)) {
      rows.remove(row['id']);
    }
  }
}

class _WidgetAvatar {
  static const retryDelays = [Duration(seconds: 11), Duration(seconds: 30)];

  int attempts = 0;
  bool loading = false;
  String? picture;
  Timer? retry;

  bool get canLoad =>
      picture == null &&
      !loading &&
      retry == null &&
      attempts <= retryDelays.length;
}

/// Shares a small launcher snapshot from the same connection as the roster.
class HomeWidgetSync {
  HomeWidgetSync(this.store, this.feed) {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    _botWidgets = BotWidgetPictures(store);
    store.addListener(_schedule);
    feed.addListener(_schedule);
    _frames = store.frames.listen(_frame, onError: (Object _) {});
    homeWidgetChannel.setMethodCallHandler((call) async {
      if (call.method == 'subscriptionsChanged') _readSubscriptions();
      if (call.method == 'answerRequest' && call.arguments is Map) {
        return _answerRequest((call.arguments as Map).cast<String, dynamic>());
      }
    });
    _readSubscriptions();
    _schedule();
  }

  final Workspace store;
  final HomeFeed feed;
  final _threads = <String, _WidgetThread>{};
  final _loads = <_WidgetThread>{};
  final _avatars = <String, _WidgetAvatar>{};
  final _resolved = <(String, String)>{};
  StreamSubscription<Json>? _frames;
  BotWidgetPictures? _botWidgets;
  Timer? _update;
  MausApi? _api;
  MausApi? _avatarApi;
  List<Json> _subscriptions = const [];
  Json? _palette;
  String? _language;
  String? _last;
  bool _disposed = false;
  int _subscriptionRead = 0;

  Future<String> _answerRequest(Json target) async {
    final api = store.api;
    bool current() =>
        !_disposed &&
        store.connected &&
        identical(api, store.api) &&
        store.current?.origin.toString() == target['origin'];
    if (api == null || !current()) return NotificationDecision.failed.name;
    final decision = await submitWidgetRequest(api, target, isCurrent: current);
    if (current() && decision != NotificationDecision.failed) {
      if ((field(target, 'thread'), field(target, 'messageId')) case (
        final thread?,
        final message?,
      )) {
        _resolved.add((thread, message));
        _threads[thread]?.rows.remove(message);
        _schedule();
      }
    }
    return decision.name;
  }

  void configureAppearance(Json palette, String language, [ThemeData? theme]) {
    if (theme != null) {
      _botWidgets?.configure(theme, (jsonEncode(palette), language));
    }
    if (mapEquals(_palette, palette) && _language == language) return;
    _palette = palette;
    _language = language;
    _schedule();
  }

  Future<void> _readSubscriptions() async {
    final read = ++_subscriptionRead;
    try {
      final result = await homeWidgetChannel.invokeListMethod<dynamic>(
        'subscriptions',
      );
      if (_disposed || read != _subscriptionRead) return;
      _subscriptions = [
        for (final row in result?.whereType<Map>() ?? const <Map>[])
          row.cast<String, dynamic>(),
      ];
      _botWidgets?.place([
        for (final row in _subscriptions)
          if (row['kind'] == 'bot') row,
      ]);
      _schedule();
    } on PlatformException {
      // The next configuration change or connection update can refresh it.
    } on MissingPluginException {
      // Unit tests can run without the Android launcher.
    }
  }

  void _schedule() {
    if (_disposed || defaultTargetPlatform != TargetPlatform.android) return;
    _update ??= Timer(const Duration(milliseconds: 250), () {
      _update = null;
      if (!store.starting) unawaited(_publish());
    });
  }

  void _frame(Json frame) {
    final kind = frame['kind'];
    if (kind != 'message' && kind != 'message.patch') return;
    if (!store.connected || !identical(_api, store.api)) return;
    final thread = _threads[field(frame, 'threadId')];
    final message = object(frame['message']);
    if (thread == null || message == null) return;
    final id = field(message, 'id');
    if (id == null) return;
    // Keep partial patches that arrive during a history read. The response
    // can otherwise resurrect a card that closed while the read was in flight.
    if (_loads.contains(thread)) {
      (_patches[thread] ??= <String, Json>{})[id] = {
        ...?_patches[thread]?[id],
        ...message,
      };
    }
    thread.merge(message);
    thread.trim();
    _schedule();
  }

  final _patches = <_WidgetThread, Map<String, Json>>{};

  Future<void> _load(MausApi api, String id, _WidgetThread thread) async {
    _loads.add(thread);
    try {
      String? before;
      final history = _WidgetThread(thread.chat, thread.requests);
      // Read older pages when tool activity occupies the latest page.
      for (var page = 0; page < 5; page++) {
        final result = await api.call(
          'GET',
          '/api/threads/${routeId(id)}/messages',
          query: {'limit': '60', 'before': ?before},
        );
        if (_disposed || !identical(_threads[id], thread)) return;
        final rows = objects(result['messages']);
        for (final row in rows) {
          history.merge(row);
        }
        final cursor = field(rows.firstOrNull, 'id');
        if (result['hasMore'] != true ||
            cursor == null ||
            before == cursor ||
            (!thread.chat ||
                    history.rows.values
                            .where((row) => _chatText(row) != null)
                            .length >=
                        _messageLimit) &&
                (!thread.requests ||
                    history.rows.values.any(
                      (row) => pendingRequest(row) != null,
                    ))) {
          break;
        }
        before = cursor;
      }
      for (final row in _patches[thread]?.values ?? const <Json>[]) {
        history.merge(row);
      }
      thread.rows
        ..clear()
        ..addAll(history.rows);
      thread.trim();
    } on Exception {
      // Live messages still populate a thread when its history is unavailable.
    } finally {
      _patches.remove(thread);
      _loads.remove(thread);
      thread.loaded = true;
      _schedule();
    }
  }

  Future<void> _loadAvatar(
    Connection connection,
    MausApi api,
    String url,
    _WidgetAvatar avatar,
  ) async {
    avatar.loading = true;
    final attempt = avatar.attempts++;
    bool current() =>
        !_disposed &&
        identical(store.api, api) &&
        identical(_avatars[url], avatar);
    try {
      final bytes = await store.avatars.read(
        AvatarCache.key(connection, url),
        () => api.readImage(url),
        persist: store.cacheChats,
      );
      if (bytes == null || !current()) return;
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 80,
        targetHeight: 80,
        allowUpscaling: false,
      );
      try {
        final image = (await codec.getNextFrame()).image;
        try {
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          if (data != null && current()) {
            avatar.picture = base64Encode(data.buffer.asUint8List());
            _schedule();
          }
        } finally {
          image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } on Exception {
      // The launcher uses the agent's initial when an image is unavailable.
    } finally {
      avatar.loading = false;
      if (current() &&
          avatar.picture == null &&
          attempt < _WidgetAvatar.retryDelays.length) {
        // Allow the shared avatar cache's failure cooldown to expire first.
        avatar.retry = Timer(_WidgetAvatar.retryDelays[attempt], () {
          avatar.retry = null;
          _schedule();
        });
      }
    }
  }

  Future<void> _publish() async {
    final connection = store.current;
    final origin = connection?.origin.toString();
    final api = store.connected ? store.api : null;
    if (!identical(_avatarApi, store.api)) {
      _pruneAvatars((_, _) => true);
      _avatarApi = store.api;
    } else if (api == null && _api != null) {
      _pruneAvatars((_, avatar) => avatar.picture == null);
    }
    if (!store.connected || !identical(_api, api)) {
      _threads.clear();
      _resolved.clear();
      _api = api;
    }
    final state = switch ((origin, store.connected)) {
      (null, _) => 'unpaired',
      (_, false) => 'offline',
      (_, true) => 'online',
    };
    final snapshot = <String, Object?>{
      'state': state,
      'language': _language ?? appLanguage.name,
      'palette': ?_palette,
    };
    if (state == 'online' && origin != null) {
      snapshot['origin'] = origin;
      final roster = Roster(
        store.bots,
        store.rooms,
        feed.last,
        requests: feed.openRequests,
        quiet: store.quietWaits,
      );
      final rows = roster.conversations
          .where((row) => homeWidgetThreads(row.item).contains(row.thread))
          .toList();
      final attention = rows.where((row) => row.needsYou).toList();
      final showsRoster = _subscriptions.any(
        (item) => item['kind'] == 'roster',
      );
      final showsRequests = _subscriptions.any(
        (item) => item['kind'] == 'request',
      );
      final bots = {
        for (final config in _subscriptions)
          if (config['kind'] == 'messages' && config['origin'] == origin)
            ?field(config, 'bot'),
      };
      final latestByBot = <String, String?>{
        for (final bot in bots)
          if (store.bots[bot] case final item? when item['hidden'] != true)
            bot: _latestThread(item, feed.last),
      };
      final chatThreads = latestByBot.values.nonNulls.toSet();
      final requestThreads = {
        if (showsRequests || showsRoster)
          for (final row in attention) row.thread!,
      };
      final desired = {...chatThreads, ...requestThreads};
      _threads.removeWhere((id, _) => !desired.contains(id));
      for (final id in desired) {
        final chat = chatThreads.contains(id);
        final requests = requestThreads.contains(id);
        final previous = _threads[id];
        if (previous?.chat != chat || previous?.requests != requests) {
          final thread = _threads[id] = _WidgetThread(chat, requests);
          for (final row in previous?.rows.values ?? const <Json>[]) {
            thread.merge(row);
          }
        }
        for (final row in [feed.last[id], feed.openRequests[id]].nonNulls) {
          _threads[id]!.merge(row);
        }
        _threads[id]!.trim();
      }
      if (api != null) {
        final available = 4 - _loads.length;
        for (final entry
            in _threads.entries
                .where(
                  (entry) =>
                      !entry.value.loaded && !_loads.contains(entry.value),
                )
                .take(available)) {
          unawaited(_load(api, entry.key, entry.value));
        }
      }

      Json target(
        String id,
        String? thread, {
        bool room = false,
        Json? message,
      }) => {
        'origin': origin,
        'thread': ?thread,
        (room ? 'group' : 'bot'): id,
        'messageId': ?field(message, 'id'),
      };
      final wantedAvatars = <String>{};
      Json person(Json item, String name) {
        final url = field(item, 'avatarUrl');
        String? picture;
        if (url != null &&
            url.isNotEmpty &&
            item['avatarCrop'] != 'mascot' &&
            api != null &&
            connection != null) {
          wantedAvatars.add(url);
          final avatar = _avatars.putIfAbsent(url, _WidgetAvatar.new);
          if (avatar.canLoad) {
            unawaited(_loadAvatar(connection, api, url, avatar));
          }
          picture = avatar.picture;
        }
        return {
          'name': _snippet(name, 60),
          'initial': name.characters.firstOrNull?.toUpperCase() ?? '·',
          'avatarTint': botMonogramColor(item).toARGB32(),
          if (botMonogramIcon(item) case final icon?) ...{
            'avatarIcon': icon.codePoint,
            'avatarShape': field(item, 'mascotBody'),
          },
          'avatar': ?picture,
          if (field(item, 'color') case final color?)
            'tint': botColor(color).toARGB32(),
        };
      }

      final pending = [
        for (final row in attention)
          for (final message
              in _threads[row.thread]?.rows.values ?? const <Json>[])
            if (pendingRequest(message) != null &&
                !_resolved.contains((row.thread, message['id'])))
              (row: row, message: message),
      ]..sort((a, b) => _at(b.message).compareTo(_at(a.message)));

      if (showsRoster) {
        String? defaultThread(Json item) {
          final visible = homeWidgetThreads(item);
          return [
            store.openedThread(item),
            field(item, 'mainThreadId'),
            ...visible,
          ].whereType<String>().where(visible.contains).firstOrNull;
        }

        final waitingByBot = <String, ({RosterRow row, Json message})>{};
        for (final request in pending) {
          if (!request.row.room) {
            waitingByBot.putIfAbsent(request.row.id, () => request);
          }
        }

        Json rosterEntry(RosterRow row) {
          final item = row.item;
          final runningTask = objects(item['tasks'])
              .where((task) => task['archivedAt'] == null && _doingWork(task))
              .firstOrNull;
          final running =
              runningTask != null ||
              item['activity'] == 'working' ||
              !row.needsYou && _doingWork(item);
          final runningThread = field(runningTask, 'threadId');
          final request = running ? null : waitingByBot[row.id];
          final status = running
              ? 'working'
              : row.needsYou
              ? 'waiting'
              : row.unread
              ? 'unread'
              : 'ready';
          return {
            ...person(item, row.name),
            'status': status,
            'target': target(
              row.id,
              request?.row.thread ??
                  (homeWidgetThreads(item).contains(runningThread)
                      ? runningThread
                      : defaultThread(item)),
              message: request?.message,
            ),
          };
        }

        snapshot['roster'] = [
          for (final section in roster.sections(feed.sections))
            if (section.bots)
              for (final row in section.rows)
                if (!row.room) rosterEntry(row),
        ];
      }

      if (showsRequests) {
        snapshot['requestsLoading'] = requestThreads.any(
          (id) => _threads[id]?.loaded == false,
        );
        if (pending.firstOrNull case final latest?) {
          final message = latest.message;
          final request = pendingRequest(message)!;
          final text =
              _requestText(message) ?? requestAsk(request, message: message);
          final detail = field(object(message['card']), 'subtitle')?.trim();
          snapshot['request'] = {
            ...person(latest.row.item, latest.row.name),
            'kind': request.name,
            'text': _snippet(text),
            if (widgetRequestInput(message) case final input?)
              'input': jsonEncode(input),
            if (detail != null && detail.isNotEmpty && detail != text)
              'detail': _snippet(detail),
            'target': target(
              latest.row.id,
              latest.row.thread,
              room: latest.row.room,
              message: message,
            ),
          };
        }
      }

      snapshot['chats'] = {
        for (final bot in bots)
          if (!latestByBot.containsKey(bot)) bot: {'unavailable': true},
        for (final MapEntry(key: bot, value: thread) in latestByBot.entries)
          bot: {
            ...person(
              store.bots[bot]!,
              field(store.bots[bot], 'name') ?? tr('비서', 'Agent'),
            ),
            'title': ?namedTaskTitle(
              objects(
                store.bots[bot]!['tasks'],
              ).where((task) => field(task, 'threadId') == thread).firstOrNull,
            ),
            'loading': _threads[thread]?.loaded == false,
            'messages': _chatMessages(_threads[thread]),
            'target': target(bot, thread),
          },
      };
      _pruneAvatars((url, _) => !wantedAvatars.contains(url));
    }
    final next = jsonEncode(snapshot);
    if (_last == next) return;
    _last = next;
    try {
      await homeWidgetChannel.invokeMethod<void>('publish', {'snapshot': next});
    } on PlatformException {
      if (_last == next) _last = null;
    } on MissingPluginException {
      // The launcher bridge is not part of the Flutter test runner.
    }
  }

  void _pruneAvatars(bool Function(String, _WidgetAvatar) remove) {
    _avatars.removeWhere((url, avatar) {
      if (!remove(url, avatar)) return false;
      avatar.retry?.cancel();
      return true;
    });
  }

  List<Json> _chatMessages(_WidgetThread? thread) {
    final messages = [
      for (final message in thread?.rows.values ?? const <Json>[])
        if (_chatText(message) case final text?) (row: message, text: text),
    ]..sort((a, b) => _at(a.row).compareTo(_at(b.row)));
    return [
      for (final message in messages)
        {'text': _snippet(message.text), 'mine': message.row['role'] == 'user'},
    ];
  }

  void dispose() {
    _disposed = true;
    store.removeListener(_schedule);
    feed.removeListener(_schedule);
    _update?.cancel();
    _pruneAvatars((_, _) => true);
    unawaited(_frames?.cancel());
    _botWidgets?.dispose();
    if (_frames != null) homeWidgetChannel.setMethodCallHandler(null);
  }
}
