import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_language.dart';
import '../connection/link_path.dart';
import '../features/bot_appearance.dart';
import '../features/bot_profile.dart';
import '../protocol.dart';
import '../settings/app_skin.dart';
import '../settings/settings_page.dart';
import '../settings/link_diagnostics_page.dart';
import '../ui_common.dart';
import '../voice/walkie.dart';
import '../workspace.dart';
import 'actions.dart';
import 'home_kit.dart';
import 'roster.dart';

String get _failed => tr(
  '변경 사항을 저장하지 못했어요. 연결을 확인하고 다시 시도하세요.',
  "Couldn't save the change. Check your connection and try again.",
);

/// English count of bots: `1 bot`, `2 bots`.
String _bots(int count) => count == 1 ? '1 bot' : '$count bots';

Future<T?> _sheet<T>(
  BuildContext context,
  WidgetBuilder builder, {
  AnimationStyle? animation,
}) => showModalBottomSheet<T>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: animation,
  builder: (sheet) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(sheet).height * 0.85,
      ),
      child: builder(sheet),
    ),
  ),
);

Widget _title(BuildContext context, String text, {String? detail}) => Padding(
  padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        text,
        style: TextStyle(
          fontSize: 21,
          fontWeight: FontWeight.w800,
          color: heading(context),
        ),
      ),
      if (detail != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            detail,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
    ],
  ),
);

Future<void> openSettings(BuildContext context, Workspace store) =>
    Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => SettingsPage(store: store)));

Future<void> openBotProfile(
  BuildContext context,
  Workspace store,
  String botId, {
  String? threadId,
  BotProfileTab initialTab = BotProfileTab.settings,
  ValueChanged<String>? onThread,
}) async {
  final api = store.api;
  final thread = await Navigator.of(context).push<String>(
    MaterialPageRoute(
      builder: (_) => BotProfilePage(
        store: store,
        botId: botId,
        threadId: threadId,
        initialTab: initialTab,
      ),
    ),
  );
  if (thread == null || !context.mounted || !identical(api, store.api)) return;
  if (onThread != null) {
    onThread(thread);
  } else if (store.bots[botId] case final bot?) {
    await openConversation(context, store, bot, room: false, thread: thread);
  }
}

/// Connection details for the selected computer.
Future<void> showStatusSheet(
  BuildContext context,
  Workspace store, {
  DateTime? Function()? downSince,
}) async {
  final originalApi = store.api;
  Widget status(BuildContext sheet) {
    final connection = store.current;
    final state = linkState(store, downSince: downSince?.call());
    final path = state == LinkState.connected
        ? linkPathLabel(store.api?.activePath)
        : null;
    final connectedAt = store.lastConnectedAt;
    final attempts = store.api?.linkAttempts ?? const <LinkAttempt>[];
    final milliseconds = store.nextRetryAt
        ?.difference(DateTime.now())
        .inMilliseconds;
    final seconds = milliseconds == null
        ? null
        : ((milliseconds + 999) ~/ 1000).clamp(0, 15);
    return ListView(
      shrinkWrap: true,
      children: [
        _title(sheet, tr('연결 상태', 'Connection'), detail: connection?.name),
        ListTile(
          leading: Icon(Icons.circle, size: 12, color: linkColor(sheet, state)),
          title: Text(linkLabel(state)),
          subtitle: Text(switch (state) {
            LinkState.connected => tr(
              '컴퓨터와 실시간으로 연결 중이에요.',
              'Live connection to your computer.',
            ),
            LinkState.connecting => tr(
              '컴퓨터에 연결하는 중이에요. 잠시만 기다려 주세요.',
              'Connecting to your computer. One moment.',
            ),
            LinkState.offline => tr(
              '컴퓨터에 연결할 수 없어요. 컴퓨터가 켜져 있고 같은 네트워크에 있는지 확인하세요.',
              "Can't reach your computer. Check that it's on and on the same network.",
            ),
            LinkState.revoked => tr(
              '이 휴대폰의 페어링이 해제됐어요. 컴퓨터에서 새 코드를 받아 다시 연결하세요.',
              'This phone was unpaired. Get a new code from your computer to reconnect.',
            ),
            LinkState.unverified => tr(
              '이 컴퓨터의 암호화 연결을 확인하지 못했어요. 컴퓨터에서 새 QR을 열어 주세요.',
              "Couldn't verify this computer's encrypted connection. Open a new QR code on the computer.",
            ),
            LinkState.none => tr('연결된 컴퓨터가 없어요.', 'No computer connected.'),
          }),
        ),
        if (seconds != null)
          ListTile(
            leading: const Icon(Icons.timer_outlined),
            title: Text(tr('자동 재연결', 'Auto reconnect')),
            subtitle: Text(
              seconds > 0
                  ? tr(
                      '$seconds초 후 다시 연결해요.',
                      seconds == 1
                          ? 'Reconnecting in 1 second.'
                          : 'Reconnecting in $seconds seconds.',
                    )
                  : tr('컴퓨터에 다시 연결하는 중이에요.', 'Reconnecting to your computer.'),
            ),
          ),
        if (path != null)
          ListTile(
            leading: const Icon(Icons.route_outlined),
            title: Text(tr('연결 경로', 'Connection route')),
            subtitle: Text(path),
          ),
        if (connectedAt != null)
          ListTile(
            leading: const Icon(Icons.schedule_outlined),
            title: Text(tr('마지막 연결 시각', 'Last connected')),
            subtitle: Text(stamp(connectedAt.millisecondsSinceEpoch)),
          ),
        if (attempts.isNotEmpty) ...[
          SectionLabel(
            tr('최근 암호화 연결 시도', 'Recent encrypted connection attempts'),
          ),
          for (final attempt in attempts)
            ListTile(
              leading: const Icon(Icons.route_outlined),
              title: Text(linkPathLabel(attempt.path)!),
              subtitle: Text(
                [
                  switch (attempt.outcome) {
                    LinkAttemptOutcome.connected => tr('연결 성공', 'Connected'),
                    LinkAttemptOutcome.timedOut => tr('응답 시간 초과', 'Timed out'),
                    LinkAttemptOutcome.rejected => tr(
                      '인증 확인 실패',
                      "Couldn't verify identity",
                    ),
                    LinkAttemptOutcome.failed => tr('연결 실패', 'Failed'),
                  },
                  '${attempt.elapsed.inMilliseconds}ms',
                ].join(' · '),
              ),
            ),
        ],
        if (connection != null)
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: Text(tr('주소', 'Address')),
            subtitle: Text(connection.addressLabel),
          ),
        if (store.error case final error? when state != LinkState.connected)
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text(tr('마지막 메시지', 'Last message')),
            subtitle: Text(error),
          ),
        const Divider(),
        if (state.needsPairing)
          ListTile(
            leading: const Icon(Icons.qr_code_scanner),
            title: Text(tr('다시 페어링', 'Re-pair')),
            onTap: () => Navigator.pop(sheet, 'pair'),
          )
        else if (store.nextRetryAt != null)
          ListTile(
            leading: const Icon(Icons.refresh),
            title: Text(tr('다시 연결', 'Reconnect')),
            onTap: () => Navigator.pop(sheet, 'reconnect'),
          ),
        ListTile(
          leading: const Icon(Icons.devices_outlined),
          title: Text(tr('컴퓨터 바꾸기', 'Switch computer')),
          onTap: () => Navigator.pop(sheet, 'switch'),
        ),
        ListTile(
          leading: const Icon(Icons.settings_outlined),
          title: Text(tr('연결 자세히 보기', 'Connection details')),
          onTap: () => Navigator.pop(sheet, 'settings'),
        ),
        if (connection?.encrypted != null)
          ListTile(
            leading: const Icon(Icons.fact_check_outlined),
            title: Text(tr('암호화 연결 진단', 'Check encrypted connection')),
            onTap: () => Navigator.pop(sheet, 'diagnose'),
          ),
        const SizedBox(height: 12),
      ],
    );
  }

  final chosen = await _sheet<String>(
    context,
    (sheet) => StreamBuilder<void>(
      stream: Stream<void>.periodic(const Duration(seconds: 1), (_) {}),
      builder: (_, _) => ListenableBuilder(
        listenable: store,
        builder: (_, _) => status(sheet),
      ),
    ),
  );
  if (!context.mounted || !identical(store.api, originalApi)) return;
  switch (chosen) {
    case 'pair':
      await pairComputer(context, store);
    case 'reconnect':
      store.retryConnection();
    case 'switch':
      await showComputerSwitcher(context, store);
    case 'settings':
      await openSettings(context, store);
    case 'diagnose':
      await Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => LinkDiagnosticsPage(store: store)),
      );
  }
}

/// Switch between saved computers, connect another, or manage them.
Future<void> showComputerSwitcher(BuildContext context, Workspace store) async {
  final connections = store.connections.toList();
  final groups = <(String, String), List<Connection>>{};
  for (final connection in connections) {
    final key = (connection.name, connection.addressLabel);
    groups.putIfAbsent(key, () => []).add(connection);
  }
  final addresses = <Connection, String>{};
  for (final group in groups.values) {
    if (group.length == 1) {
      final connection = group.single;
      addresses[connection] = connection.addressLabel;
      continue;
    }
    final labels = <Connection, String>{
      for (final connection in group)
        connection: connection.encrypted == null
            ? connection.origin.origin
            : (connection.encrypted!.preferred ??
                          connection.encrypted!.direct.firstOrNull)
                      ?.origin ??
                  connection.addressLabel,
    };
    for (final (index, connection) in group.indexed) {
      final label = labels[connection]!;
      addresses[connection] =
          labels.values.where((value) => value == label).length > 1
          ? '$label · ${index + 1}'
          : label;
    }
  }
  final chosen = await _sheet<Object>(
    context,
    (sheet) => ListView(
      shrinkWrap: true,
      children: [
        _title(
          sheet,
          tr('컴퓨터', 'Computers'),
          detail: tr('대화할 컴퓨터를 골라요.', 'Choose a computer to chat with.'),
        ),
        for (final connection in connections)
          ListTile(
            leading: const Icon(Icons.computer_outlined),
            title: Text(connection.name),
            subtitle: Text(addresses[connection]!),
            trailing: identical(connection, store.current)
                ? const Icon(Icons.check)
                : null,
            onTap: () => Navigator.pop(sheet, connection),
          ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.add_link),
          title: Text(tr('다른 컴퓨터 연결', 'Connect another computer')),
          onTap: () => Navigator.pop(sheet, 'pair'),
        ),
        ListTile(
          leading: const Icon(Icons.tune),
          title: Text(tr('컴퓨터 관리', 'Manage computers')),
          onTap: () => Navigator.pop(sheet, 'manage'),
        ),
        const SizedBox(height: 12),
      ],
    ),
  );
  if (!context.mounted || chosen == null) return;
  try {
    if (chosen is Connection) {
      if (!identical(chosen, store.current)) await store.choose(chosen);
    } else if (chosen == 'pair') {
      await pairComputer(context, store);
    } else if (chosen == 'manage') {
      await openSettings(context, store);
    }
  } catch (_) {
    if (context.mounted) {
      notice(
        context,
        tr('연결 설정을 저장할 수 없어요.', "Can't save the connection settings."),
      );
    }
  }
}

/// Choose a bot to talk to without opening the chat first.
Future<void> showWalkiePicker(BuildContext context, Workspace store) async {
  if (!store.connected) {
    notice(
      context,
      tr(
        '눌러 말하기를 쓰려면 먼저 컴퓨터에 연결하세요.',
        'Connect to your computer to use push to talk.',
      ),
    );
    return;
  }
  final api = store.api;
  final bots = [
    for (final bot in store.bots.values)
      if (bot['hidden'] != true &&
          field(bot, 'id') != null &&
          (field(bot, 'threadId') ?? field(bot, 'mainThreadId')) != null)
        bot,
  ];
  final id = await _sheet<String>(
    context,
    (sheet) => ListView(
      shrinkWrap: true,
      children: [
        _title(sheet, tr('말할 봇 선택', 'Choose a bot to talk to')),
        if (bots.isEmpty)
          ListTile(title: Text(tr('말할 수 있는 봇이 없어요.', 'No bots to talk to.'))),
        for (final bot in bots)
          ListTile(
            leading: BotAvatar(store: store, item: bot, size: 36),
            title: Text(field(bot, 'name') ?? tr('봇', 'Bot')),
            onTap: () => Navigator.pop(sheet, field(bot, 'id')),
          ),
      ],
    ),
  );
  if (!context.mounted || id == null) return;
  final bot = store.bots[id];
  final thread = field(bot, 'threadId') ?? field(bot, 'mainThreadId');
  if (!identical(store.api, api) || !store.connected || thread == null) {
    notice(
      context,
      tr('이 봇에 연결할 수 없어요. 다시 선택해 주세요.', "Can't reach this bot. Choose again."),
    );
    return;
  }
  final name = field(bot, 'name') ?? tr('봇', 'Bot');
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => WalkiePage(
        store: store,
        chat: Conversation(id, thread, name, room: false),
        name: name,
        voiceId: field(bot, 'voice'),
        openConversation: true,
      ),
    ),
  );
}

/// Everything that needs you, is working, or has something new.
/// The updates sheet. It follows [updates] while open, and refreshes [feed]
/// once so a reply that slipped past the live stream still shows.
Future<void> showUpdatesSheet(
  BuildContext context,
  Workspace store,
  List<RosterUpdate> Function() updates, {
  required Future<void> Function(RosterRow) open,
  HomeFeed? feed,
}) async {
  if (feed != null) unawaited(feed.refresh().catchError((Object _) {}));
  final opened = updates();
  final chosen = await _sheet<RosterRow>(
    context,
    (sheet) => ListenableBuilder(
      listenable: Listenable.merge([store, ?feed]),
      builder: (sheet, _) => _updatesBody(
        sheet,
        store,
        withHidden(opened, updates(), store.quietWaits),
      ),
    ),
    animation: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: Duration(milliseconds: 240),
            reverseDuration: Duration(milliseconds: 180),
          ),
  );
  if (chosen == null || !context.mounted) return;
  await open(chosen);
}

/// [now], plus rows hidden since the sheet opened: they stay as an undo line
/// in their place until it closes, and nowhere else.
List<RosterUpdate> withHidden(
  List<RosterUpdate> opened,
  List<RosterUpdate> now,
  Set<String> quiet,
) {
  final hidden = {
    for (final update in opened)
      if (update.kind == UpdateKind.needsYou &&
          quiet.contains(update.row.waitKey))
        update.row.thread: update,
  };
  if (hidden.isEmpty) return now;
  final waiting = {
    for (final update in now)
      if (update.kind == UpdateKind.needsYou) update.row.thread: update,
  };
  final out = <RosterUpdate>[];
  final placed = <String?>{};
  for (final update in opened) {
    if (update.kind != UpdateKind.needsYou) continue;
    final thread = update.row.thread;
    if ((hidden[thread] ?? waiting[thread]) case final shown?
        when placed.add(thread)) {
      out.add(shown);
    }
  }
  for (final update in now) {
    final thread = update.row.thread;
    if (!placed.contains(thread) && !hidden.containsKey(thread)) {
      out.add(update);
    }
  }
  return out;
}

Widget _updatesBody(
  BuildContext sheet,
  Workspace store,
  List<RosterUpdate> updates,
) {
  final theme = Theme.of(sheet);
  final scheme = theme.colorScheme;
  final colors = theme.extension<SkinColors>();
  final groups = {
    for (final kind in UpdateKind.values)
      kind: updates.where((u) => u.kind == kind).toList(),
  };
  void close() => Navigator.pop(sheet);
  return SafeArea(
    top: false,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr('업데이트', 'Updates'),
                      style: theme.textTheme.titleLarge,
                    ),
                    if (updates.isNotEmpty)
                      Text(
                        tr(
                          '${updates.length}개 대화',
                          updates.length == 1
                              ? '1 chat'
                              : '${updates.length} chats',
                        ),
                        style: theme.textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
              Semantics(
                container: true,
                button: true,
                label: tr('업데이트 창 닫기', 'Close updates'),
                onTap: close,
                excludeSemantics: true,
                child: IconButton(
                  tooltip: tr('닫기', 'Close'),
                  onPressed: close,
                  icon: const Icon(Icons.close),
                ),
              ),
            ],
          ),
        ),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              if (updates.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                  child: Column(
                    spacing: 8,
                    children: [
                      const Icon(Icons.done_all, size: 32),
                      Text(
                        tr('나를 기다리는 게 없어요', "Nothing's waiting on you"),
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                        ),
                      ),
                      Text(
                        tr(
                          '응답을 기다리는 대화와 진행 중인 작업, 새 답장을 여기서 볼 수 있어요.',
                          'See chats that need a response, work in progress, and new replies here.',
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              for (final MapEntry(key: kind, value: rows) in groups.entries)
                if (rows.isNotEmpty)
                  _updateSection(
                    sheet,
                    store,
                    kind,
                    rows,
                    colors?.panel ?? scheme.surfaceContainerLow,
                  ),
            ],
          ),
        ),
      ],
    ),
  );
}

Widget _updateSection(
  BuildContext context,
  Workspace store,
  UpdateKind kind,
  List<RosterUpdate> rows,
  Color panel,
) {
  final scheme = Theme.of(context).colorScheme;
  final (title, icon, color) = switch (kind) {
    UpdateKind.needsYou => (
      tr('나를 기다려요', 'Your turn'),
      Icons.notifications_active_outlined,
      waitingTone(scheme),
    ),
    UpdateKind.working => (
      tr('작업 중', 'Working'),
      Icons.autorenew,
      scheme.primary,
    ),
    UpdateKind.toReview => (
      tr('확인할 내용', 'To check'),
      Icons.mark_chat_unread_outlined,
      scheme.onSurfaceVariant,
    ),
  };
  bool hidden(RosterUpdate update) =>
      kind == UpdateKind.needsYou &&
      store.quietWaits.contains(update.row.waitKey);
  void hide(RosterUpdate update, {required bool quiet}) {
    if (quiet) unawaited(HapticFeedback.mediumImpact());
    store.setQuietWaits([update.row.waitKey], quiet: quiet);
  }

  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Material(
      color: panel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(16)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 5),
            child: Semantics(
              container: true,
              header: true,
              child: Row(
                spacing: 8,
                children: [
                  Icon(icon, size: 18, color: color),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        color: color,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '${rows.where((u) => !hidden(u)).length}',
                    style: TextStyle(color: color),
                  ),
                ],
              ),
            ),
          ),
          for (final update in rows)
            if (hidden(update))
              ListTile(
                dense: true,
                leading: const Icon(Icons.notifications_off_outlined),
                title: Text(
                  tr(
                    '${update.row.name} 알림을 숨겼어요',
                    'Hid the alert for ${update.row.name}',
                  ),
                ),
                subtitle: Text(
                  tr(
                    '이 대화에 새 소식이 오면 목록에 다시 나타나요.',
                    'This chat returns to the list when it has an update.',
                  ),
                ),
                trailing: TextButton(
                  onPressed: () => hide(update, quiet: false),
                  child: Text(tr('되돌리기', 'Undo')),
                ),
              )
            else
              ListTile(
                onLongPress: kind == UpdateKind.needsYou
                    ? () => hide(update, quiet: true)
                    : null,
                leading: BotAvatar(
                  store: store,
                  item: update.row.item,
                  room: update.row.room,
                  size: 38,
                ),
                title: Text(
                  update.row.detail == null
                      ? update.row.name
                      : '${update.row.name} · ${update.row.detail}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  update.summary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(context, update.row),
              ),
        ],
      ),
    ),
  );
}

enum _RowAction {
  pin,
  unpin,
  read,
  unread,
  up,
  down,
  reorder,
  section,
  profile,
  activity,
}

/// The long-press menu of a roster row. [bucket] is the reorderable list of
/// bot ids the row sits in, or empty when it cannot move.
Future<void> showRowActions(
  BuildContext context,
  Workspace store,
  RosterRow row, {
  List<String> bucket = const [],
  String? bucketTitle,
  List<String> sections = const [],
}) async {
  final index = bucket.indexOf(row.id);
  final movable = !row.room && index >= 0 && bucket.length > 1;
  final action = await _sheet<_RowAction>(context, (sheet) {
    Widget tile(_RowAction value, IconData icon, String text) => ListTile(
      leading: Icon(icon),
      title: Text(text),
      onTap: () => Navigator.pop(sheet, value),
    );
    return ListView(
      shrinkWrap: true,
      children: [
        _title(sheet, row.name, detail: row.detail),
        if (!row.room)
          row.pinned
              ? tile(_RowAction.unpin, Icons.push_pin, tr('고정 해제', 'Unpin'))
              : tile(_RowAction.pin, Icons.push_pin_outlined, tr('고정', 'Pin')),
        row.unread
            ? tile(
                _RowAction.read,
                Icons.mark_chat_read_outlined,
                tr('읽음으로 표시', 'Mark as read'),
              )
            : tile(
                _RowAction.unread,
                Icons.mark_chat_unread_outlined,
                tr('읽지 않음으로 표시', 'Mark as unread'),
              ),
        if (movable && index > 0)
          tile(_RowAction.up, Icons.arrow_upward, tr('위로 이동', 'Move up')),
        if (movable && index < bucket.length - 1)
          tile(
            _RowAction.down,
            Icons.arrow_downward,
            tr('아래로 이동', 'Move down'),
          ),
        if (movable)
          tile(_RowAction.reorder, Icons.reorder, tr('순서 바꾸기', 'Reorder')),
        if (row.thread == null)
          tile(
            _RowAction.section,
            Icons.create_new_folder_outlined,
            tr('섹션에 추가', 'Add to section'),
          ),
        if (!row.room) ...[
          const Divider(),
          tile(_RowAction.profile, Icons.tune, tr('봇 설정', 'Bot settings')),
          tile(_RowAction.activity, Icons.history, tr('활동', 'Activity')),
        ],
        const SizedBox(height: 12),
      ],
    );
  });
  if (action == null || !context.mounted) return;
  final actions = HomeActions(store);
  final nav = Navigator.of(context);
  try {
    switch (action) {
      case _RowAction.pin || _RowAction.unpin:
        await actions.setPinned(row.id, action == _RowAction.pin);
      case _RowAction.read:
        await actions.markRead(row);
      case _RowAction.unread:
        await actions.markUnread(row);
      case _RowAction.up || _RowAction.down:
        await actions.reorder(
          moved(bucket, row.id, action == _RowAction.up ? -1 : 1),
        );
      case _RowAction.reorder:
        await nav.push<void>(
          MaterialPageRoute(
            builder: (_) => ReorderPage(
              store: store,
              ids: bucket,
              title: bucketTitle ?? tr('봇', 'Bots'),
            ),
          ),
        );
      case _RowAction.section:
        if (!context.mounted) return;
        final name = await pickSection(context, sections, current: row.section);
        if (name == null) return;
        if (row.room) {
          await actions.setRoomSection(row.id, name.isEmpty ? null : name);
        } else {
          await actions.addToSection(name, [row.id]);
        }
      case _RowAction.profile:
        await openBotProfile(context, store, row.id);
      case _RowAction.activity:
        await openBotProfile(
          context,
          store,
          row.id,
          initialTab: BotProfileTab.activity,
        );
    }
  } on ApiError catch (failure) {
    if (context.mounted) {
      notice(
        context,
        failure.status == 403
            ? tr('이 변경은 컴퓨터에서 해 주세요.', 'Make this change on your computer.')
            : _failed,
      );
    }
  } catch (_) {
    if (context.mounted) notice(context, _failed);
  }
}

/// Picks an existing section or names a new one. Returns '' to leave the
/// section, null when cancelled.
Future<String?> pickSection(
  BuildContext context,
  List<String> sections, {
  String? current,
}) async {
  final chosen = await _sheet<String>(
    context,
    (sheet) => ListView(
      shrinkWrap: true,
      children: [
        _title(
          sheet,
          tr('섹션에 추가', 'Add to section'),
          detail: tr(
            '같은 섹션의 봇은 홈에서 함께 보여요.',
            'Bots in the same section show together on home.',
          ),
        ),
        for (final name in sections)
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: Text(name),
            trailing: name == current ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(sheet, name),
          ),
        ListTile(
          leading: const Icon(Icons.create_new_folder_outlined),
          title: Text(tr('새 섹션', 'New section')),
          onTap: () => Navigator.pop(sheet, '\u0000new'),
        ),
        if (current != null)
          ListTile(
            leading: const Icon(Icons.folder_off_outlined),
            title: Text(tr('섹션에서 빼기', 'Remove from section')),
            onTap: () => Navigator.pop(sheet, ''),
          ),
        const SizedBox(height: 12),
      ],
    ),
  );
  if (chosen != '\u0000new' || !context.mounted) return chosen;
  final name = await askText(
    context,
    title: tr('새 섹션', 'New section'),
    message: tr('섹션 이름을 정해 주세요.', 'Name the section.'),
    hint: tr('예: 마케팅', 'e.g. Marketing'),
    action: tr('만들기', 'Create'),
  );
  return name == null || name.isEmpty ? null : name;
}

Future<String?> showRenameSection(
  BuildContext context,
  Workspace store,
  String current,
  List<String> existing,
) => _sheet<String>(
  context,
  (_) =>
      _RenameSectionSheet(store: store, current: current, existing: existing),
);

class _RenameSectionSheet extends StatefulWidget {
  const _RenameSectionSheet({
    required this.store,
    required this.current,
    required this.existing,
  });

  final Workspace store;
  final String current;
  final List<String> existing;

  @override
  State<_RenameSectionSheet> createState() => _RenameSectionSheetState();
}

class _RenameSectionSheetState extends State<_RenameSectionSheet> {
  late final MausApi? _api;
  late final _name = TextEditingController(text: widget.current);
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _api = widget.store.api;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (_saving || name.isEmpty || name == widget.current) return;
    if (name.length > 60 || widget.existing.contains(name)) {
      setState(
        () => _error = name.length > 60
            ? tr(
                '이름을 60자 이내로 줄여 주세요.',
                'Keep the name to 60 characters or fewer.',
              )
            : tr('이미 사용 중인 섹션 이름이에요.', 'That section name is already in use.'),
      );
      return;
    }
    if (_api == null || !identical(_api, widget.store.api)) {
      setState(
        () => _error = tr(
          '연결된 컴퓨터가 바뀌었어요. 섹션 이름 변경 화면을 다시 열어 주세요.',
          'You switched computers. Open Rename section again.',
        ),
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await HomeActions(widget.store).renameSection(widget.current, name);
      if (mounted) Navigator.pop(context, name);
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = switch (failure) {
          ApiError(status: 403) => tr(
            '이 연결로는 섹션 이름을 바꿀 수 없어요.',
            "This connection can't rename sections.",
          ),
          ApiError(status: 409) => tr(
            '이미 있는 이름이거나 컴퓨터에서 섹션 상태가 바뀌었어요.',
            'That name is taken, or the section changed on your computer.',
          ),
          _ => tr(
            '섹션 이름을 바꾸지 못했어요. ${readable(failure)}',
            "Couldn't rename the section. ${readable(failure)}",
          ),
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) => ListView(
    shrinkWrap: true,
    padding: const EdgeInsets.fromLTRB(22, 0, 22, 24),
    children: [
      Text(
        tr('섹션 이름 변경', 'Rename section'),
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _name,
        autofocus: true,
        readOnly: _saving,
        maxLength: 60,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          labelText: tr('섹션 이름', 'Section name'),
          errorText: _error,
        ),
        onChanged: (_) => setState(() => _error = null),
        onSubmitted: (_) => _save(),
      ),
      const SizedBox(height: 12),
      FilledButton(
        onPressed:
            _saving ||
                _name.text.trim().isEmpty ||
                _name.text.trim() == widget.current
            ? null
            : _save,
        child: Text(_saving ? tr('저장 중…', 'Saving…') : tr('저장', 'Save')),
      ),
    ],
  );
}

/// Drag to reorder one bucket of bots, then save it in one request.
class ReorderPage extends StatefulWidget {
  const ReorderPage({
    super.key,
    required this.store,
    required this.ids,
    this.title,
  });
  final Workspace store;
  final List<String> ids;
  final String? title;

  @override
  State<ReorderPage> createState() => _ReorderPageState();
}

class _ReorderPageState extends State<ReorderPage> {
  late final ids = [...widget.ids];
  bool saving = false;

  Future<void> _done() async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await HomeActions(widget.store).reorder(ids);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (!mounted) return;
      setState(() => saving = false);
      notice(context, _failed);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        tr(
          '순서 바꾸기 · ${widget.title ?? '봇'}',
          'Reorder · ${widget.title ?? 'Bots'}',
        ),
      ),
      actions: [
        TextButton(
          onPressed: saving ? null : _done,
          child: Text(saving ? tr('저장 중…', 'Saving…') : tr('완료', 'Done')),
        ),
      ],
    ),
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Text(
            tr(
              '손잡이를 길게 눌러 끌면 순서를 바꿀 수 있어요. 다른 기기에도 같은 순서로 보여요.',
              'Hold and drag a handle to reorder. Your devices share the same order.',
            ),
          ),
        ),
        Expanded(
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            itemCount: ids.length,
            onReorder: (from, to) => setState(() {
              final id = ids.removeAt(from);
              ids.insert(to > from ? to - 1 : to, id);
            }),
            itemBuilder: (context, i) {
              final bot = widget.store.bots[ids[i]] ?? {'id': ids[i]};
              return ListTile(
                key: ValueKey(ids[i]),
                leading: BotAvatar(store: widget.store, item: bot, size: 36),
                title: Text(field(bot, 'name') ?? tr('봇', 'Bot')),
                trailing: ReorderableDragStartListener(
                  index: i,
                  child: Semantics(
                    label: tr('순서 바꾸기 손잡이', 'Reorder handle'),
                    child: const Padding(
                      padding: EdgeInsets.all(8),
                      child: Icon(Icons.drag_handle),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    ),
  );
}

/// New bot: a name and a short label, then its profile opens.
class NewBotSheet extends StatefulWidget {
  const NewBotSheet({super.key, required this.store});
  final Workspace store;

  @override
  State<NewBotSheet> createState() => _NewBotSheetState();
}

class _NewBotSheetState extends State<NewBotSheet> {
  final name = TextEditingController();
  final label = TextEditingController();
  Json? appearance;
  bool creating = false;
  String? error;

  @override
  void dispose() {
    name.dispose();
    label.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (creating) return;
    setState(() {
      creating = true;
      error = null;
    });
    try {
      final bot = await HomeActions(widget.store).createBot(
        name: name.text.trim(),
        title: label.text.trim(),
        appearance: appearance,
      );
      if (mounted) Navigator.pop(context, bot);
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        creating = false;
        error = failure is ApiError && failure.status == 403
            ? tr(
                '현재 연결로는 봇을 만들 수 없어요. 컴퓨터의 OpenMausBot에서 만들어 주세요.',
                "This connection can't create bots. Use OpenMausBot on your computer.",
              )
            : tr(
                '봇을 만들지 못했어요. ${readable(failure)}',
                "Couldn't create the bot. ${readable(failure)}",
              );
      });
    }
  }

  Future<void> _appearance() async {
    final chosen = await pickBotAppearance(context, {
      'name': name.text.trim(),
      ...?appearance,
    }, creating: true);
    if (chosen != null && mounted) setState(() => appearance = chosen);
  }

  @override
  Widget build(BuildContext context) => ListView(
    shrinkWrap: true,
    padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
    children: [
      Text(
        tr('새 봇', 'New bot'),
        style: TextStyle(
          fontSize: 21,
          fontWeight: FontWeight.w800,
          color: heading(context),
        ),
      ),
      const SizedBox(height: 16),
      TextField(
        controller: name,
        autofocus: true,
        maxLength: 60,
        textInputAction: TextInputAction.next,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: tr('이름', 'Name'),
          hintText: tr('예: 리서치 도우미', 'e.g. Research helper'),
          helperText: tr(
            '비워 두면 컴퓨터가 이름을 정해요.',
            'Leave it empty to let your computer name it.',
          ),
        ),
      ),
      const SizedBox(height: 8),
      TextField(
        controller: label,
        maxLength: 80,
        decoration: InputDecoration(
          labelText: tr('하는 일', "What it's for"),
          hintText: tr('예: 자료를 찾아 정리해요', 'e.g. Finds and sorts research'),
        ),
        onSubmitted: (_) => _create(),
      ),
      const SizedBox(height: 6),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: BotMonogram(
          bot: {'name': name.text.trim(), ...?appearance},
          size: 44,
        ),
        title: Text(tr('봇 외형', 'Bot look')),
        subtitle: Text(
          appearance == null
              ? tr('기본 설정', 'Default')
              : tr('선택한 모양과 색', 'Your chosen shape and color'),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: creating ? null : _appearance,
      ),
      Text(
        tr(
          '모델과 권한은 컴퓨터의 새 봇 기본값을 따라요.',
          "Model and permissions follow your computer's defaults for new bots.",
        ),
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
      if (error case final message?)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(
            message,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: creating ? null : _create,
        child: Text(creating ? tr('만드는 중…', 'Creating…') : tr('만들기', 'Create')),
      ),
    ],
  );
}

/// New group: a name and who is in it.
class NewGroupSheet extends StatefulWidget {
  const NewGroupSheet({super.key, required this.store});
  final Workspace store;

  @override
  State<NewGroupSheet> createState() => _NewGroupSheetState();
}

class _NewGroupSheetState extends State<NewGroupSheet> {
  final name = TextEditingController();
  final picked = <String>{};
  bool creating = false;
  String? error;

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (creating || picked.isEmpty) return;
    setState(() {
      creating = true;
      error = null;
    });
    try {
      final group = await HomeActions(
        widget.store,
      ).createGroup(name.text, picked.toList());
      if (mounted) Navigator.pop(context, group);
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        creating = false;
        error = tr(
          '그룹을 만들지 못했어요. ${readable(failure)}',
          "Couldn't create the group. ${readable(failure)}",
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bots = widget.store.bots.values
        .where((bot) => bot['hidden'] != true && field(bot, 'id') != null)
        .toList();
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            tr('새 그룹', 'New group'),
            style: TextStyle(
              fontSize: 21,
              fontWeight: FontWeight.w800,
              color: heading(context),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: TextField(
            controller: name,
            maxLength: 60,
            decoration: InputDecoration(
              labelText: tr('그룹 이름', 'Group name'),
              hintText: tr('예: 출시 준비', 'e.g. Launch prep'),
            ),
          ),
        ),
        SectionLabel(tr('누구와 함께할까요?', 'Who should join?')),
        if (bots.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(tr('그룹에 넣을 봇이 없어요.', 'No bots to add to a group.')),
          ),
        for (final bot in bots)
          CheckboxListTile(
            value: picked.contains(bot['id']),
            onChanged: (on) => setState(
              () => on == true
                  ? picked.add(bot['id'] as String)
                  : picked.remove(bot['id']),
            ),
            secondary: BotAvatar(store: widget.store, item: bot, size: 36),
            title: Text(field(bot, 'name') ?? tr('봇', 'Bot')),
            subtitle: field(bot, 'title')?.isNotEmpty == true
                ? Text(field(bot, 'title')!, maxLines: 1)
                : null,
          ),
        if (error case final message?)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 0),
            child: Text(
              message,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: FilledButton(
            onPressed: creating || picked.isEmpty ? null : _create,
            child: Text(
              creating
                  ? tr('만드는 중…', 'Creating…')
                  : picked.isEmpty
                  ? tr('봇을 골라 주세요', 'Choose bots')
                  : tr(
                      '${picked.length}명과 그룹 만들기',
                      'Create group with ${_bots(picked.length)}',
                    ),
            ),
          ),
        ),
      ],
    );
  }
}

/// New section: name it, then choose the bots it holds.
class NewSectionSheet extends StatefulWidget {
  const NewSectionSheet({
    super.key,
    required this.store,
    this.existing = const [],
    this.section,
  });
  final Workspace store;
  final List<String> existing;
  final String? section;

  @override
  State<NewSectionSheet> createState() => _NewSectionSheetState();
}

class _NewSectionSheetState extends State<NewSectionSheet> {
  late final TextEditingController name;
  late final MausApi? _api;
  final picked = <String>{};
  late bool naming;
  bool saving = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _api = widget.store.api;
    name = TextEditingController(text: widget.section);
    naming = widget.section == null;
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  bool get _joins => widget.existing.contains(name.text.trim());

  Future<void> _save(List<String> ids) async {
    if (saving || ids.isEmpty) return;
    if (_api == null || !identical(_api, widget.store.api)) {
      setState(
        () => error = tr(
          '연결된 컴퓨터에서 섹션을 다시 열어 주세요.',
          "Reopen the section for the computer you're connected to now.",
        ),
      );
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await HomeActions(widget.store).addToSection(name.text.trim(), ids);
      if (mounted) Navigator.pop(context, name.text.trim());
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        saving = false;
        error = failure is ApiError && failure.status == 403
            ? tr(
                '이 연결로는 섹션을 바꿀 수 없어요.',
                "This connection can't change sections.",
              )
            : tr(
                '섹션을 저장하지 못했어요. ${readable(failure)}',
                "Couldn't save the section. ${readable(failure)}",
              );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bots = widget.store.bots.values
        .where(
          (bot) =>
              bot['hidden'] != true &&
              field(bot, 'id') != null &&
              (widget.section == null ||
                  field(bot, 'section') != widget.section),
        )
        .toList();
    final visible = [for (final bot in bots) field(bot, 'id')!];
    final selected = visible.where(picked.contains).toList();
    final allSelected = visible.isNotEmpty && selected.length == visible.length;
    final title = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Text(
        naming
            ? tr('새 섹션', 'New section')
            : tr(
                '‘${name.text.trim()}’에 넣을 봇',
                'Bots for ‘${name.text.trim()}’',
              ),
        style: TextStyle(
          fontSize: 21,
          fontWeight: FontWeight.w800,
          color: heading(context),
        ),
      ),
    );
    if (naming) {
      return ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          title,
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 16),
            child: Text(
              tr(
                '홈에서 같은 팀의 봇을 한곳에 모아 볼 수 있어요.',
                'Group bots from the same team on the home screen.',
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: TextField(
              controller: name,
              autofocus: true,
              maxLength: 60,
              decoration: InputDecoration(
                labelText: tr('섹션 이름', 'Section name'),
                hintText: tr('예: 디자인', 'e.g. Design'),
                helperText: _joins
                    ? tr(
                        '이미 있는 섹션이에요. 선택한 봇을 이 섹션에 추가해요.',
                        'The section already exists. Selected bots will join it.',
                      )
                    : null,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: FilledButton(
              onPressed: name.text.trim().isEmpty
                  ? null
                  : () => setState(() => naming = false),
              child: Text(tr('계속', 'Continue')),
            ),
          ),
        ],
      );
    }
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        title,
        if (widget.section == null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: saving ? null : () => setState(() => naming = true),
              icon: const Icon(Icons.arrow_back, size: 18),
              label: Text(tr('이름 바꾸기', 'Change name')),
            ),
          ),
        if (visible.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
            child: Text(
              tr('이 섹션에 추가할 수 있는 봇이 없어요.', 'No bots to add to this section.'),
            ),
          ),
        if (visible.isNotEmpty)
          CheckboxListTile(
            value: allSelected,
            title: Text(tr('모든 봇 선택', 'Select all bots')),
            onChanged: saving
                ? null
                : (on) => setState(() {
                    if (on == true) {
                      picked.addAll(visible);
                    } else {
                      picked.removeAll(visible);
                    }
                  }),
          ),
        for (final bot in bots)
          CheckboxListTile(
            value: picked.contains(bot['id']),
            onChanged: saving
                ? null
                : (on) => setState(
                    () => on == true
                        ? picked.add(bot['id'] as String)
                        : picked.remove(bot['id']),
                  ),
            secondary: BotAvatar(store: widget.store, item: bot, size: 36),
            title: Text(field(bot, 'name') ?? tr('봇', 'Bot')),
            subtitle: field(bot, 'section') != null
                ? Text(
                    tr(
                      '지금: ${field(bot, 'section')}',
                      'Now in ${field(bot, 'section')}',
                    ),
                  )
                : null,
          ),
        if (error case final message?)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 0),
            child: Text(
              message,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: FilledButton(
            onPressed: saving || selected.isEmpty
                ? null
                : () => _save(selected),
            child: Text(
              saving
                  ? tr('저장 중…', 'Saving…')
                  : selected.isEmpty
                  ? tr('봇을 골라 주세요', 'Choose bots')
                  : _joins
                  ? tr(
                      '${selected.length}개 봇 더하기',
                      'Add ${_bots(selected.length)}',
                    )
                  : tr(
                      '${selected.length}개 봇으로 섹션 만들기',
                      'Create section with ${_bots(selected.length)}',
                    ),
            ),
          ),
        ),
      ],
    );
  }
}

Future<Json?> showNewBot(BuildContext context, Workspace store) =>
    _sheet<Json>(context, (_) => NewBotSheet(store: store));

Future<Json?> showNewGroup(BuildContext context, Workspace store) =>
    _sheet<Json>(context, (_) => NewGroupSheet(store: store));

Future<String?> showNewSection(
  BuildContext context,
  Workspace store,
  List<String> existing, {
  String? section,
}) => _sheet<String>(
  context,
  (_) => NewSectionSheet(store: store, existing: existing, section: section),
);
