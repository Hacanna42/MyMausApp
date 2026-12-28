import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app_language.dart';
import '../chat/cards_kit.dart' show openLink;
import '../features/apps.dart';
import '../features/memory.dart';
import '../features/notification_history.dart';
import '../features/pause_bots.dart';
import '../features/plan_usage.dart';
import '../features/routines.dart';
import '../home/home_kit.dart';
import '../home/home_widget.dart';
import '../notifications.dart';
import '../protocol.dart';
import '../section_tabs.dart';
import '../ui_common.dart';
import '../voice/dictation.dart';
import '../voice/live_settings.dart';
import '../voice/read_aloud.dart';
import '../workspace.dart';
import 'app_settings.dart';
import 'app_updates.dart';
import 'developer_diagnostics_page.dart';
import 'link_diagnostics_page.dart';
import 'pairing_diagnostics_page.dart';
import 'skin_picker.dart';

const fallbackVersion = '1.5.1';

/// Who made MyMausApp; the About row opens it.
const authorPage = 'https://github.com/hacanna42';

enum _SettingsSection {
  display,
  notifications,
  connection;

  String get label => switch (this) {
    _SettingsSection.display => tr('화면·음성', 'Display & voice'),
    _SettingsSection.notifications => tr('알림', 'Notifications'),
    _SettingsSection.connection => tr('연결·관리', 'Connect & manage'),
  };
}

/// Device settings: computers, appearance, chats, voice, notifications, about.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.store});
  final Workspace store;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  _SettingsSection _section = _SettingsSection.display;
  Workspace get store => widget.store;

  /// Whether the phone lets MyMaus notify, shown on the row that turns it on.
  bool? _notificationsOn;

  @override
  void initState() {
    super.initState();
    unawaited(
      LiveNotifications.enabled().then((on) {
        if (mounted) setState(() => _notificationsOn = on);
      }),
    );
  }

  Future<void> _push(BuildContext context, Widget page) =>
      Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => page));

  Future<bool> _requestNotifications(BuildContext context) async {
    final enabled = await LiveNotifications.enabled(request: true);
    if (mounted) setState(() => _notificationsOn = enabled);
    if (enabled || !context.mounted) return enabled;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          tr(
            '휴대폰 설정에서 MyMausApp 알림을 허용해 주세요.',
            'Allow MyMausApp notifications in your phone settings.',
          ),
        ),
        action: SnackBarAction(
          label: tr('설정 열기', 'Open settings'),
          onPressed: () async {
            if (!await LiveNotifications.openSettings() && context.mounted) {
              notice(
                context,
                tr(
                  '휴대폰 설정의 앱 목록에서 MyMausApp을 찾아 알림을 켜 주세요.',
                  'In your phone settings, find MyMausApp in the app list and allow notifications.',
                ),
              );
            }
          },
        ),
      ),
    );
    return false;
  }

  Widget _computerRow(BuildContext context, Connection connection) {
    final inUse = identical(connection, store.current);
    final row = ListTile(
      leading: const Icon(Icons.computer_outlined),
      title: Text(connection.name),
      subtitle: Text(
        inUse
            ? tr(
                '사용 중 · ${linkLabel(linkState(store))}',
                'In use · ${linkLabel(linkState(store))}',
              )
            : [
                computerPlace(connection, store.connections),
                if (store.lastUsed(connection) case final at?)
                  lastUsedLabel(at),
              ].join(' · '),
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _push(
        context,
        ComputerDetailsPage(store: store, connection: connection),
      ),
    );
    // The computer in use stays put; others swipe away with a moment to undo.
    if (inUse) return row;
    final scheme = Theme.of(context).colorScheme;
    return Dismissible(
      key: ObjectKey(connection),
      direction: DismissDirection.endToStart,
      background: ColoredBox(
        color: scheme.error,
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(end: 20),
            child: Icon(Icons.delete_outline_rounded, color: scheme.onError),
          ),
        ),
      ),
      onDismissed: (_) => unawaited(_removeWithUndo(context, connection)),
      child: row,
    );
  }

  Future<void> _removeWithUndo(
    BuildContext context,
    Connection connection,
  ) async {
    final index = store.connections.indexOf(connection);
    final usedAt = store.lastUsed(connection);
    final messenger = ScaffoldMessenger.of(context);
    final removing = store.removeSavedConnection(connection, keepCache: true);
    messenger.hideCurrentSnackBar();
    final closed = messenger
        .showSnackBar(
          SnackBar(
            content: Text(tr('삭제했어요', 'Removed')),
            persist: false,
            action: SnackBarAction(
              label: tr('되돌리기', 'Undo'),
              onPressed: () => unawaited(
                store
                    .restoreSavedConnection(
                      connection,
                      index: index,
                      usedAt: usedAt,
                    )
                    .catchError((Object _) {}),
              ),
            ),
          ),
        )
        .closed;
    try {
      await removing;
    } catch (_) {
      // The row is gone from the list either way; the next save retries.
    }
    if (await closed != SnackBarClosedReason.action) {
      await store.discardRemovedCache(connection);
    }
  }

  Future<void> _cleanUp(BuildContext context) async {
    final stale = store.staleConnections();
    if (stale.isEmpty) return;
    final count = stale.length;
    final ok = await confirm(
      context,
      title: tr(
        '오래된 컴퓨터 $count대를 지울까요?',
        count == 1 ? 'Remove 1 old computer?' : 'Remove $count old computers?',
      ),
      body: tr(
        keepWords('30일 넘게 사용하지 않은 연결이에요. 다시 연결하려면 컴퓨터에서 새 페어링 코드를 받아야 해요.'),
        "These computers haven't been used in over 30 days. Get a new pairing code from a computer to reconnect to it.",
      ),
      action: tr('지우기', 'Remove'),
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    try {
      await store.removeSavedConnections(stale);
      if (context.mounted) {
        notice(
          context,
          tr(
            '컴퓨터 $count대를 지웠어요.',
            count == 1 ? 'Removed 1 computer.' : 'Removed $count computers.',
          ),
        );
      }
    } catch (_) {
      if (context.mounted) {
        notice(context, tr('설정을 저장하지 못했어요.', 'Couldn\'t save the setting.'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.of(context);
    final theme = Theme.of(context);
    final background = softSurface(context, strength: .042);
    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(
        backgroundColor: background,
        title: Text(tr('설정', 'Settings'), style: theme.textTheme.headlineSmall),
      ),
      body: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              // the list runs under the home indicator instead of stopping short of it
              child: SafeArea(
                top: false,
                bottom: false,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: SectionTabs(
                        labels: [
                          for (final section in _SettingsSection.values)
                            section.label,
                        ],
                        selected: _section.index,
                        onSelected: (index) => setState(
                          () => _section = _SettingsSection.values[index],
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        key: ValueKey(_section),
                        padding: EdgeInsets.fromLTRB(
                          16,
                          0,
                          16,
                          36 + MediaQuery.paddingOf(context).bottom,
                        ),
                        children: _sections(context, settings),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  List<Widget> _sections(BuildContext context, AppSettings settings) {
    final appVersion =
        AppUpdates.maybeOf(context)?.installedVersion ?? fallbackVersion;
    final saved = store.connections
        .where((connection) => !identical(connection, store.current))
        .toList();
    return [
      if (_section == _SettingsSection.connection)
        _SettingsGroup(
          tr('컴퓨터', 'Computers'),
          action: store.staleConnections().isEmpty
              ? null
              : TextButton(
                  onPressed: () => _cleanUp(context),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    textStyle: Theme.of(context).textTheme.labelMedium,
                  ),
                  child: Text(tr('정리', 'Clean up')),
                ),
          children: [
            if (store.current case final current?)
              _computerRow(context, current),
            if (saved.isNotEmpty)
              ExpansionTile(
                // stays open while rows are swiped away and brought back
                key: const PageStorageKey('saved-computers'),
                leading: const Icon(Icons.devices_outlined),
                title: Text(tr('저장된 다른 컴퓨터', 'Other saved computers')),
                subtitle: Text(
                  tr(
                    '${saved.length}대',
                    saved.length == 1
                        ? '1 computer'
                        : '${saved.length} computers',
                  ),
                ),
                shape: const Border(),
                collapsedShape: const Border(),
                childrenPadding: const EdgeInsets.only(left: 12),
                children: [
                  for (final connection in saved)
                    _computerRow(context, connection),
                ],
              ),
            ListTile(
              leading: const Icon(Icons.add_link),
              title: Text(tr('다른 컴퓨터 연결', 'Connect another computer')),
              onTap: () => pairComputer(context, store),
            ),
          ],
        ),
      if (_section == _SettingsSection.display) ...[
        _SettingsGroup(
          tr('모양', 'Appearance'),
          children: [
            ListTile(
              leading: const Icon(Icons.palette_outlined),
              title: Text(tr('색상 테마', 'Color theme')),
              trailing: _SettingValue(settings.skin.label),
              onTap: () => _push(context, const SkinPickerPage()),
            ),
            _DisplayChoice(
              icon: Icons.view_module_outlined,
              title: tr('홈 보기', 'Home view'),
              value: settings.homeView,
              choices: {for (final view in HomeView.values) view: view.label},
              onChanged: settings.setHomeView,
            ),
            if (defaultTargetPlatform == TargetPlatform.android)
              ListTile(
                leading: const Icon(Icons.widgets_outlined),
                title: Text(tr('홈 화면 위젯', 'Home screen widgets')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _push(context, HomeWidgetsPage(store: store)),
              ),
            _DisplayChoice(
              icon: Icons.format_line_spacing,
              title: tr('목록·대화 간격', 'List and chat spacing'),
              value: settings.density,
              choices: {
                ListDensity.compact: tr('촘촘하게', 'Compact'),
                ListDensity.standard: tr('기본', 'Standard'),
                ListDensity.comfortable: tr('넉넉하게', 'Comfortable'),
              },
              onChanged: settings.setDensity,
            ),
            SwitchListTile(
              value: settings.colorMyMessages,
              onChanged: settings.setColorMyMessages,
              title: Text(tr('내 메시지에 색 입히기', 'Tint my messages')),
              secondary: const Icon(Icons.chat_bubble_outline_rounded),
              subtitle: Text(
                tr(
                  '내가 보낸 메시지에 강조 색을 적용해요.',
                  'Use the accent color for your messages.',
                ),
              ),
            ),
          ],
        ),
        _SettingsGroup(
          tr('대화', 'Chats'),
          children: [
            _DisplayChoice(
              icon: Icons.format_size_rounded,
              title: tr('대화 글자 크기', 'Chat text size'),
              value: settings.chatFontSize,
              choices: {
                for (final size in ChatFontSize.values) size: size.label,
              },
              onChanged: settings.setChatFontSize,
            ),
          ],
        ),
        _SettingsGroup(
          tr('음성', 'Voice'),
          children: [
            const ReadAloudVoiceTile(),
            const DictationLanguageTile(),
            ListTile(
              title: Text(tr('실시간 통화 설정', 'Call settings')),
              leading: const Icon(Icons.call_outlined),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => LiveSettingsPage(store: store),
                ),
              ),
            ),
          ],
        ),
      ],
      if (_section == _SettingsSection.notifications &&
          store.abilities.has('notices'))
        _SettingsGroup(
          tr('연결된 컴퓨터', 'Connected computer'),
          children: [
            ListTile(
              leading: const Icon(Icons.history),
              title: Text(tr('알림 기록', 'Notification history')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () =>
                  _push(context, NotificationHistoryPage(store: store)),
            ),
          ],
        ),
      if (_section == _SettingsSection.notifications)
        _SettingsNote(
          icon: Icons.info_outline_rounded,
          text: tr(
            keepWords('컴퓨터와 실시간 연결이 유지되는 동안 기기 알림을 받아요.'),
            'You get notifications while the live connection to your computer stays on.',
          ),
        ),
      if (_section == _SettingsSection.notifications)
        _SettingsGroup(
          tr('기기 알림', 'Phone notifications'),
          children: [
            if (defaultTargetPlatform == TargetPlatform.android)
              SwitchListTile(
                title: Text(
                  tr('백그라운드에서도 연결 유지', 'Stay connected in the background'),
                ),
                secondary: const Icon(Icons.sync_rounded),
                subtitle: Text(
                  tr(
                    '최근 앱에서 이 앱을 닫거나 화면을 꺼도 답장과 요청을 받고 위젯을 갱신해요. 연결 상태는 Android 알림창에서 확인할 수 있어요.',
                    "Get replies, requests, and widget updates with the screen off or after closing this app from Recents. Check the connection in Android's notification shade.",
                  ),
                ),
                value: settings.keepConnected,
                onChanged: store.current == null
                    ? null
                    : (value) async {
                        if (value && !await _requestNotifications(context)) {
                          return;
                        }
                        await settings.setKeepConnected(value);
                      },
              ),
            ListTile(
              leading: const Icon(Icons.notifications_outlined),
              title: Text(tr('휴대폰 알림 허용', 'Allow phone notifications')),
              subtitle: switch (_notificationsOn) {
                true => Text(tr('켜져 있어요', 'On')),
                false => Text(tr('꺼져 있어요 · 눌러서 켜기', 'Off · Tap to turn on')),
                null => null,
              },
              trailing: _notificationsOn == true
                  ? Icon(
                      Icons.check_circle_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    )
                  : null,
              onTap: _notificationsOn == true
                  ? null
                  : () => _requestNotifications(context),
            ),
            SwitchListTile(
              value: settings.notifyBlocking,
              onChanged: (on) => settings.setNotify(blocking: on),
              title: Text(tr('나를 기다릴 때', "When it's your turn")),
              secondary: const Icon(Icons.pending_actions_outlined),
              subtitle: Text(
                tr(
                  '승인이나 질문에 답이 필요할 때',
                  'When an approval or a question needs your answer',
                ),
              ),
            ),
            SwitchListTile(
              value: settings.notifyMessages,
              onChanged: (on) => settings.setNotify(messages: on),
              title: Text(tr('새 메시지', 'New messages')),
              secondary: const Icon(Icons.chat_bubble_outline_rounded),
            ),
            SwitchListTile(
              value: settings.notifyRoutines,
              onChanged: (on) => settings.setNotify(routines: on),
              title: Text(tr('루틴 결과', 'Routine results')),
              secondary: const Icon(Icons.event_repeat_outlined),
            ),
            if (defaultTargetPlatform == TargetPlatform.android)
              SwitchListTile(
                value: settings.notifyProgress,
                onChanged: (value) async {
                  if (value && !await _requestNotifications(context)) {
                    return;
                  }
                  await settings.setNotifyProgress(value);
                },
                title: Text(tr('진행 중인 작업 표시', 'Show work in progress')),
                secondary: const Icon(Icons.timelapse_rounded),
                subtitle: Text(
                  tr(
                    '알림창에서 대화별 작업 상태를 볼 수 있어요.',
                    "See each chat's progress in the notification shade.",
                  ),
                ),
              ),
          ],
        ),
      if (_section == _SettingsSection.connection)
        _SettingsGroup(
          tr('작업 공간', 'Workspace'),
          children: [
            ListTile(
              leading: const Icon(Icons.event_repeat_outlined),
              title: Text(tr('루틴', 'Routines')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _push(context, RoutinesPage(store: store)),
            ),
            ListTile(
              leading: const Icon(Icons.menu_book_outlined),
              title: Text(tr('팀 메모리', 'Team memory')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _push(context, TeamMemoryPage(store: store)),
            ),
            ListTile(
              leading: const Icon(Icons.extension_outlined),
              title: Text(tr('연결된 앱', 'Connected apps')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _push(context, ConnectedAppsPage(store: store)),
            ),
            // Newer computers only; an older one has nothing to show here.
            if (store.abilities.has('planUsage'))
              ListTile(
                leading: const Icon(Icons.data_usage),
                title: Text(tr('AI 사용량', 'AI usage')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _push(context, PlanUsagePage(store: store)),
              ),
            if (store.abilities.has('pause'))
              ListTile(
                leading: const Icon(Icons.pause_circle_outline),
                title: Text(tr('봇 일시정지', 'Pause bots')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _push(context, PauseBotsPage(store: store)),
              ),
          ],
        ),
      if (_section == _SettingsSection.display)
        _SettingsGroup(
          tr('언어', 'Language'),
          children: [
            _DisplayChoice(
              icon: Icons.translate,
              title: tr('앱 언어', 'App language'),
              value: settings.language,
              choices: {
                for (final choice in LanguageChoice.values)
                  choice: choice.label,
              },
              onChanged: settings.setLanguage,
            ),
          ],
        ),
      if (_section == _SettingsSection.connection &&
          defaultTargetPlatform == TargetPlatform.android)
        if (AppUpdates.maybeOf(context) case final updates?)
          _SettingsGroup(
            tr('앱 업데이트', 'App updates'),
            children: [
              AutoUpdateTile(updates: updates),
              UpdateStatusTile(updates: updates),
            ],
          ),
      if (_section == _SettingsSection.connection)
        _SettingsGroup(
          tr('정보', 'About'),
          children: [
            ListTile(
              leading: const Icon(Icons.fact_check_outlined),
              title: Text(tr('저장된 연결 진단', 'Check saved connections')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _push(context, PairingDiagnosticsPage(store: store)),
            ),
            ListTile(
              leading: const Icon(Icons.route_outlined),
              title: Text(tr('암호화 연결 진단', 'Check encrypted connection')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _push(context, LinkDiagnosticsPage(store: store)),
            ),
            if (kDebugMode)
              ListTile(
                leading: const Icon(Icons.developer_mode_outlined),
                title: Text(tr('개발 빌드 진단', 'Dev build diagnostics')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _push(context, const DeveloperDiagnosticsPage()),
              ),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('MyMausApp'),
              subtitle: Text(
                tr(
                  '버전 $appVersion · OpenMausBot용 독립 클라이언트\nhacanna42가 만들었어요',
                  'Version $appVersion · An independent client for OpenMausBot\nMade by hacanna42',
                ),
              ),
              onTap: () => openLink(context, Uri.parse(authorPage)),
            ),
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: Text(tr('오픈소스 라이선스', 'Open source licenses')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showLicensePage(
                context: context,
                applicationName: 'MyMausApp',
                applicationVersion: appVersion,
                applicationLegalese: '© 2026 hacanna42',
              ),
            ),
          ],
        ),
    ];
  }
}

class _DisplayChoice<T extends Enum> extends StatelessWidget {
  const _DisplayChoice({
    required this.icon,
    required this.title,
    required this.value,
    required this.choices,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final T value;
  final Map<T, String> choices;
  final ValueChanged<T> onChanged;

  Future<void> _pick(BuildContext context) async {
    final selected = await showModalBottomSheet<T>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 10),
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(title, style: Theme.of(sheet).textTheme.titleLarge),
            ),
            for (final MapEntry(key: option, value: label) in choices.entries)
              ListTile(
                title: Text(label),
                selected: option == value,
                trailing: option == value ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(sheet, option),
              ),
          ],
        ),
      ),
    );
    if (context.mounted && selected != null) onChanged(selected);
  }

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    trailing: _SettingValue(choices[value]!),
    onTap: () => _pick(context),
  );
}

class _SettingValue extends StatelessWidget {
  const _SettingValue(this.value);

  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * .27,
          ),
          child: Text(
            value,
            overflow: TextOverflow.ellipsis,
            maxLines: 1,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 4),
        const Icon(Icons.chevron_right, size: 18),
      ],
    );
  }
}

/// A quiet line of context at the top of a settings tab: an icon and a
/// sentence or two, in the skin's secondary text colour.
class _SettingsNote extends StatelessWidget {
  const _SettingsNote({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: MergeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: theme.textTheme.bodySmall?.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup(this.title, {required this.children, this.action});

  final String title;
  final List<Widget> children;

  /// A small button at the end of the title, for the whole group.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final heading = Semantics(
      header: true,
      child: Text(
        title,
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (action case final action?)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 0, 0),
              child: Row(
                children: [
                  Expanded(child: heading),
                  action,
                ],
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: heading,
            ),
          SurfacePanel(
            child: ListTileTheme(
              data: ListTileTheme.of(context).copyWith(
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                horizontalTitleGap: 12,
                iconColor: scheme.onSurface,
                minLeadingWidth: 22,
                titleTextStyle: theme.textTheme.bodyLarge,
                subtitleTextStyle: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              child: Column(
                children: [
                  for (final (index, row) in children.indexed) ...[
                    if (index > 0)
                      Divider(
                        height: 1,
                        indent: 52,
                        endIndent: 16,
                        color: scheme.onSurface.withValues(alpha: 0.12),
                      ),
                    row,
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One saved computer: name, address, status and removal.
class ComputerDetailsPage extends StatefulWidget {
  const ComputerDetailsPage({
    super.key,
    required this.store,
    required this.connection,
  });
  final Workspace store;
  final Connection connection;

  @override
  State<ComputerDetailsPage> createState() => _ComputerDetailsPageState();
}

class _ComputerDetailsPageState extends State<ComputerDetailsPage> {
  Workspace get store => widget.store;
  late Connection connection = widget.connection;
  bool showAddress = false;

  String get _address => connection.origin.toString();

  String get _masked {
    final host = connection.origin.host;
    final keep = host.length <= 4 ? 1 : 4;
    return '${connection.origin.scheme}://${host.substring(0, keep)}'
        '${'•' * (host.length - keep).clamp(3, 12)}';
  }

  Future<void> _replace(Connection next) async {
    try {
      await store.replaceSavedConnection(connection, next);
      if (mounted) setState(() => connection = next);
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr('연결 설정을 저장할 수 없어요.', 'Couldn\'t save the connection settings.'),
        );
      }
    }
  }

  Future<void> _rename() async {
    final name = await askText(
      context,
      title: tr('이름 바꾸기', 'Rename'),
      message: tr(
        '이 이름은 이 휴대폰에서만 보여요.',
        'This name appears on this phone only.',
      ),
      initial: connection.name,
      hint: tr('예: 작업실 맥북', 'e.g. Studio MacBook'),
    );
    if (name == null || name.isEmpty || name == connection.name) return;
    await _replace(connection.withName(name));
  }

  Future<void> _editAddress() async {
    final text = await askText(
      context,
      title: tr('주소 바꾸기', 'Change address'),
      message: tr(
        '컴퓨터 주소가 바뀌면 여기서 수정하세요. 다시 페어링할 필요는 없어요.',
        "If your computer's address changes, update it here. Your pairing stays in place.",
      ),
      initial: _address,
      hint: tr(
        'https://… 또는 http://192.168.0.2:8810',
        'https://… or http://192.168.0.2:8810',
      ),
      maxLength: 200,
      keyboard: TextInputType.url,
    );
    if (text == null || text.isEmpty || text == _address || !mounted) return;
    final next = Connection.fromJson({
      'origin': text,
      'name': connection.name,
      'token': connection.token,
    });
    if (next == null) {
      notice(
        context,
        tr(
          'HTTPS 주소 또는 같은 네트워크의 컴퓨터 주소를 입력해 주세요.',
          'Enter an HTTPS address, or the address of a computer on the same network.',
        ),
      );
      return;
    }
    await _replace(next);
  }

  Future<void> _use() async {
    try {
      await store.choose(connection);
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr('연결 설정을 저장할 수 없어요.', 'Couldn\'t save the connection settings.'),
        );
      }
    }
  }

  Future<void> _remove() async {
    final ok = await confirm(
      context,
      title: tr('이 컴퓨터를 지울까요?', 'Remove this computer?'),
      body: tr(
        '‘${connection.name}’의 연결 정보가 이 기기에서 지워져요. 다시 쓰려면 컴퓨터에서 새 페어링 코드를 받아야 해요.',
        '‘${connection.name}’ will be removed from this phone. To use it again, get a new pairing code from the computer.',
      ),
      action: tr('지우기', 'Remove'),
      destructive: true,
    );
    if (!ok || !mounted) return;
    final nav = Navigator.of(context);
    try {
      await store.removeSavedConnection(connection);
      nav.pop();
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr('연결 설정을 저장할 수 없어요.', 'Couldn\'t save the connection settings.'),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(connection.name)),
    body: ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final current = identical(connection, store.current);
        final state = current ? linkState(store) : LinkState.none;
        return ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            ListTile(
              leading: const Icon(Icons.badge_outlined),
              title: Text(tr('이름', 'Name')),
              subtitle: Text(connection.name),
              trailing: const Icon(Icons.edit_outlined),
              onTap: _rename,
            ),
            if (connection.encrypted != null)
              ListTile(
                leading: const Icon(Icons.lock_outline),
                title: Text(
                  tr('종단 간 암호화 연결', 'End-to-end encrypted connection'),
                ),
                subtitle: Text(
                  tr(
                    '컴퓨터에서 제공한 경로로 연결해요.',
                    'MyMausApp uses the connection path from your computer.',
                  ),
                ),
              )
            else
              ListTile(
                leading: const Icon(Icons.dns_outlined),
                title: Text(tr('주소', 'Address')),
                subtitle: Text(showAddress ? _address : _masked),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: showAddress
                          ? tr('주소 가리기', 'Hide address')
                          : tr('주소 보기', 'Show address'),
                      icon: Icon(
                        showAddress
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                      ),
                      onPressed: () =>
                          setState(() => showAddress = !showAddress),
                    ),
                    CopyButton(
                      text: _address,
                      tooltip: tr('주소 복사', 'Copy address'),
                    ),
                  ],
                ),
              ),
            ListTile(
              leading: Icon(
                Icons.circle,
                size: 14,
                color: linkColor(context, state),
              ),
              title: Text(tr('상태', 'Status')),
              subtitle: Text(
                current
                    ? [linkLabel(state), ?store.error].join(' · ')
                    : tr('사용하지 않는 중', 'Not in use'),
              ),
            ),
            const Divider(),
            if (state.needsPairing)
              ListTile(
                leading: const Icon(Icons.qr_code_scanner),
                title: Text(tr('다시 페어링', 'Re-pair')),
                onTap: () => pairComputer(context, store),
              ),
            ListTile(
              leading: Icon(current ? Icons.refresh : Icons.login),
              title: Text(
                current
                    ? tr('다시 연결', 'Reconnect')
                    : tr('이 컴퓨터 사용', 'Use this computer'),
              ),
              onTap: _use,
            ),
            if (connection.encrypted == null)
              ListTile(
                leading: const Icon(Icons.edit_location_alt_outlined),
                title: Text(tr('주소 바꾸기', 'Change address')),
                onTap: _editAddress,
              ),
            ListTile(
              leading: Icon(
                Icons.delete_outline,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text(
                tr('이 컴퓨터 지우기', 'Remove this computer'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              onTap: _remove,
            ),
          ],
        );
      },
    ),
  );
}

/// The dictation language, shown with its current choice. The same picker
/// opens from a long press on the composer's mic button.
class DictationLanguageTile extends StatefulWidget {
  const DictationLanguageTile({super.key});

  @override
  State<DictationLanguageTile> createState() => _DictationLanguageTileState();
}

class _DictationLanguageTileState extends State<DictationLanguageTile> {
  String? _value;

  @override
  void initState() {
    super.initState();
    _read();
  }

  void _read() => DictationLanguage.load().then(
    (v) {
      if (mounted) setState(() => _value = v);
    },
    onError: (Object _) {
      if (mounted) setState(() => _value = DictationLanguage.auto);
    },
  );

  @override
  Widget build(BuildContext context) {
    final label = [
      for (final (id, name) in DictationLanguage.options)
        if (id == _value) name,
    ].firstOrNull;
    return ListTile(
      leading: const Icon(Icons.mic_none_outlined),
      title: Text(DictationCopy.languageTitle),
      // the chosen language sits at the right, like the other choice rows
      trailing: _SettingValue(label ?? tr('불러오는 중…', 'Loading…')),
      enabled: _value != null,
      onTap: () async {
        try {
          await DictationLanguage.choose(context);
        } catch (_) {
          if (context.mounted) {
            notice(
              context,
              tr('설정을 저장하지 못했어요.', 'Couldn\'t save the setting.'),
            );
          }
        }
        _read();
      },
    );
  }
}

/// Where a saved computer is reached: its host for a direct pairing, or
/// 릴레이 for an encrypted one that goes through the relay. A port is added
/// only when another saved computer shares the host.
String computerPlace(Connection connection, Iterable<Connection> saved) {
  final route = connection.encrypted;
  final address = route == null
      ? connection.origin
      : route.preferred ??
            (route.relays.isEmpty ? route.direct.firstOrNull : null);
  if (address == null) {
    return route != null && route.relays.isNotEmpty
        ? tr('릴레이', 'Relay')
        : connection.addressLabel;
  }
  final shared = saved.any(
    (other) =>
        !identical(other, connection) &&
        other.encrypted == null &&
        other.origin.host == address.host,
  );
  return shared && address.hasPort
      ? '${address.host}:${address.port}'
      : address.host;
}

/// When a saved computer was last used, counted in calendar days.
String lastUsedLabel(DateTime at, {DateTime? now}) {
  final today = now ?? DateTime.now();
  final days =
      (DateTime.utc(
                today.year,
                today.month,
                today.day,
              ).difference(DateTime.utc(at.year, at.month, at.day)).inHours /
              24)
          .round();
  if (days <= 0) return tr('오늘 사용', 'Used today');
  if (days == 1) return tr('어제 사용', 'Used yesterday');
  if (days < 30) return tr('$days일 전 사용', 'Used $days days ago');
  if (days < 365) {
    final months = days ~/ 30;
    return tr(
      '$months개월 전 사용',
      months == 1 ? 'Used a month ago' : 'Used $months months ago',
    );
  }
  final years = days ~/ 365;
  return tr(
    '$years년 전 사용',
    years == 1 ? 'Used a year ago' : 'Used $years years ago',
  );
}
