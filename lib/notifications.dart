import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_language.dart';
import 'chat/transcript.dart' show splitAttachments;
import 'home/roster.dart';
import 'notification_answers.dart';
import 'protocol.dart';
import 'settings/app_settings.dart';
import 'workspace.dart';

class LiveNotifications {
  static const _channel = MethodChannel('mymaus/notifications');

  static Future<bool> keepConnected(bool value) async {
    try {
      return await _channel.invokeMethod<bool>('keepConnected', value) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> enabled({bool request = false}) async {
    try {
      return await _channel.invokeMethod<bool>(
            request ? 'request' : 'enabled',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> openSettings() async {
    try {
      return await _channel.invokeMethod<bool>('openSettings') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static void listen(
    void Function(Json target)? onTap, {
    Future<NotificationDecision> Function(Json target)? onAnswer,
    Future<NotificationDecision> Function(Json target)? onWatchInstruction,
    Future<NotificationDecision> Function(Json target)? onDecision,
  }) {
    _channel.setMethodCallHandler(
      onTap == null
          ? null
          : (call) async {
              final payload = call.arguments;
              if (payload is! Map) return false;
              final target = Map<String, dynamic>.from(payload);
              if (call.method == 'answer') {
                final outcome = await onAnswer?.call(target);
                return outcome?.name ?? NotificationDecision.failed.name;
              }
              if (call.method == 'watchInstruction') {
                final outcome = await onWatchInstruction?.call(target);
                return outcome?.name ?? NotificationDecision.failed.name;
              }
              if (call.method == 'decide') {
                final outcome = await onDecision?.call(target);
                return outcome?.name ?? NotificationDecision.failed.name;
              }
              if (call.method == 'open') onTap(target);
              return null;
            },
    );
  }

  static Future<Json?> takeInitialTarget() async {
    try {
      return await _channel.invokeMapMethod<String, dynamic>('takeInitial');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> syncWork(List<Json> notices) async {
    try {
      await _channel.invokeMethod<void>('syncWork', notices);
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> showWorkSamples(List<String> statuses) async {
    if (!kDebugMode) return false;
    try {
      return await _channel.invokeMethod<bool>('workSamples', statuses) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> show(
    Json event,
    Connection connection,
    AppSettings settings, {
    MausApi? requestApi,
    List<Json> liveQuestions = const [],
    Future<Uint8List?> Function(String botId)? avatar,
    String? Function(String groupId)? roomName,
  }) async {
    final notification = object(event['notification']);
    if (notification == null) return;
    final id = field(notification, 'id');
    final thread = field(notification, 'threadId');
    final bot = field(notification, 'botId');
    final group = field(notification, 'groupId');
    if (id == null || thread == null || (bot == null && group == null)) return;
    final at = notification['at'];
    if (notification['read'] == true ||
        (at is num && DateTime.now().millisecondsSinceEpoch - at > 60000)) {
      return;
    }

    final kind = field(notification, 'kind');
    final routine =
        notification['routine'] == true ||
        kind == 'routine-failed' ||
        kind == 'routine-deferred';
    final request = const {
      'approval',
      'question',
      'sign-in',
      'secret',
    }.contains(kind);
    final headline = switch (kind) {
      'approval' when settings.notifyBlocking => tr(
        '승인이 필요해요',
        'Waiting for your OK',
      ),
      'question' when settings.notifyBlocking => tr(
        '질문에 답해 주세요',
        'Answer a question',
      ),
      'sign-in' when settings.notifyBlocking => tr(
        '로그인이 필요해요',
        'Wants you to sign in',
      ),
      'secret' when settings.notifyBlocking => tr(
        '입력이 필요해요',
        'Needs your input',
      ),
      'done' when routine =>
        settings.notifyRoutines ? tr('루틴이 완료됐어요', 'Routine finished') : null,
      'routine-failed' when settings.notifyRoutines => tr(
        '루틴이 실패했어요',
        'Routine failed',
      ),
      'routine-deferred' when settings.notifyRoutines => tr(
        '루틴이 연기됐어요',
        'Routine postponed',
      ),
      'done' when settings.notifyMessages => tr('새 답장이 도착했어요', 'New reply'),
      'mention' when settings.notifyMessages => tr(
        '대화에서 나를 언급했어요',
        'You were mentioned in a chat',
      ),
      'turn-failed' when settings.notifyMessages => tr(
        '작업이 끝나지 않았어요',
        "The task didn't finish",
      ),
      _ => null,
    };
    if (headline == null) return;
    final requestFuture =
        requestApi != null && (kind == 'approval' || kind == 'question')
        ? notificationRequest(
            requestApi,
            notification,
            liveQuestions: liveQuestions,
          )
        : null;
    // The bot's name leads, with its room when it speaks in one; a plain
    // reply needs no other words, and other events say what happened under
    // it. A request says what it needs and, when the bot gave one, why.
    final speaker = _notificationLine(field(notification, 'botName'), 70);
    final room = group == null || roomName == null
        ? null
        : _notificationLine(roomName(group), 40);
    final name = speaker == null || room == null ? speaker : '$speaker · $room';
    final detail = _notificationLine(
      _withoutTags(field(notification, 'body')),
      240,
    );
    final preview = request ? null : detail;
    final plainReply = kind == 'done' && !routine;
    final body = kind == 'approval'
        ? detail ?? headline
        : !request
        ? preview
        : name == null
        ? detail
        : detail == null
        ? headline
        : '$headline · $detail';
    final subtitle = name == null || plainReply || request ? null : headline;
    final picture = bot == null || group != null || avatar == null
        ? null
        : await avatar(
            bot,
          ).timeout(const Duration(seconds: 3)).catchError((Object _) => null);
    final inlineRequest = await requestFuture;
    try {
      await _channel.invokeMethod<void>('show', {
        'id': id,
        'title': name ?? headline,
        'channel': request
            ? 'request'
            : routine
            ? 'routine'
            : 'chat',
        'sender': ?subtitle,
        'body': ?body,
        'avatar': ?picture,
        'origin': connection.origin.toString(),
        'thread': thread,
        'bot': ?bot,
        'group': ?group,
        if (kind == 'question' && inlineRequest != null) 'reply': inlineRequest,
        if (kind == 'question' && inlineRequest == null) 'questionReview': true,
        if (kind == 'approval' && inlineRequest != null)
          'approval': inlineRequest,
        if (kind == 'approval' && inlineRequest == null) 'review': true,
      });
    } on MissingPluginException {
      // Only Android provides OS notifications.
    } on PlatformException {
      // The app can keep receiving messages with notifications disabled.
    }
  }
}

/// Message text with attachment tags turned into a word like "사진 3장", so a
/// notification never shows raw markup. The computer may cut the text inside
/// a tag, so a trailing piece of one counts too.
String? _withoutTags(String? text) {
  if (text == null || !text.contains('<attached-')) return text;
  final split = splitAttachments(text);
  final cut = RegExp(r'<attached-(\w+)[^>]*(?:>|$)');
  final kinds = [
    for (final item in split.attachments) item['kind'],
    for (final match in cut.allMatches(split.text)) match[1],
  ];
  final images = kinds.where((kind) => kind == 'image').length;
  final files = kinds.length - images;
  final words = [
    if (images > 0)
      images == 1 ? tr('사진', 'Photo') : tr('사진 $images장', '$images photos'),
    if (files > 0)
      files == 1 ? tr('파일', 'File') : tr('파일 $files개', '$files files'),
  ];
  final rest = split.text.replaceAll(cut, ' ').trim();
  final summary = words.isEmpty ? '' : '[${words.join(', ')}]';
  return [rest, summary].where((part) => part.isNotEmpty).join(' ');
}

String? _notificationLine(String? text, int limit) {
  final line = text?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
  if (line.isEmpty) return null;
  final runes = line.runes.take(limit + 1).toList();
  return runes.length <= limit
      ? line
      : '${String.fromCharCodes(runes.take(limit))}…';
}

typedef _WorkNotice = ({
  String origin,
  String id,
  bool room,
  String title,
  String status,
});

/// Mirrors the roster's active conversations in Android's notification shade.
class WorkStatusSync {
  WorkStatusSync(this.store, this.feed) {
    store.addListener(_schedule);
    feed.addListener(_schedule);
    _schedule();
  }

  final Workspace store;
  final HomeFeed feed;
  bool _enabled = false;
  bool _waiting = false;
  Timer? _timer;
  Map<String, _WorkNotice>? _sent;

  void configure({required bool enabled, required bool waiting}) {
    if (_enabled == enabled && _waiting == waiting) return;
    _enabled = enabled;
    _waiting = waiting;
    _schedule();
  }

  void _schedule() {
    _timer ??= Timer(const Duration(milliseconds: 200), () {
      _timer = null;
      if (!store.starting) unawaited(_publish());
    });
  }

  Future<void> _publish() async {
    final origin = store.current?.origin.toString();
    final next = <String, _WorkNotice>{};
    if (_enabled && store.connected && origin != null) {
      for (final update in Roster(
        store.bots,
        store.rooms,
        feed.last,
        requests: feed.openRequests,
        quiet: store.quietWaits,
      ).updates) {
        final row = update.row;
        final thread = row.thread;
        if (thread == null || row.id.isEmpty) continue;
        final status = switch (update.kind) {
          UpdateKind.working => tr('작업 중이에요', 'Working'),
          UpdateKind.needsYou when _waiting => _waitingFor(row),
          _ => null,
        };
        if (status == null) continue;
        next[thread] = (
          origin: origin,
          id: row.id,
          room: row.room,
          title: row.detail == null ? row.name : '${row.name} · ${row.detail}',
          status: status,
        );
      }
    }
    if (mapEquals(_sent, next)) return;
    _sent = next;
    final applied = await LiveNotifications.syncWork([
      for (final MapEntry(key: thread, value: notice) in next.entries)
        {
          'thread': thread,
          'origin': notice.origin,
          if (notice.room) 'group': notice.id else 'bot': notice.id,
          'title': notice.title,
          'status': notice.status,
        },
    ]);
    if (!applied && identical(_sent, next)) _sent = null;
  }

  String _waitingFor(RosterRow row) {
    final need = requestAsk(row.request, message: row.requestMessage);
    // A room's row names the room, so the status names the asking bot.
    final asker = row.room
        ? field(object(row.requestMessage?['from']), 'name')
        : null;
    return asker == null ? need : '$asker · $need';
  }

  void dispose() {
    _timer?.cancel();
    store.removeListener(_schedule);
    feed.removeListener(_schedule);
    if (_sent?.isNotEmpty == true) unawaited(LiveNotifications.syncWork([]));
  }
}
