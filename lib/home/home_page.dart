import 'dart:async';
import 'dart:math';
import 'dart:ui' show DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_language.dart';
import '../chat.dart';
import '../chat/threads_sheet.dart';
import '../chat/transcript.dart' show numberOf;
import '../features/routines.dart';
import '../protocol.dart';
import '../settings/app_settings.dart';
import '../settings/app_skin.dart';
import '../ui_common.dart';
import '../voice/walkie.dart';
import '../workspace.dart';
import 'actions.dart';
import 'card_board.dart';
import 'home_kit.dart';
import 'last_chat.dart';
import 'onboarding.dart';
import 'roster.dart';
import 'sheets.dart';

/// The roster: what needs you, pinned bots, bots, sections and groups.
class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.store,
    this.feed,
    this.routeObserver,
  });
  final Workspace store;
  final HomeFeed? feed;
  final RouteObserver<PageRoute<dynamic>>? routeObserver;

  @override
  State<HomePage> createState() => _HomePageState();
}

/// A hinge or a bent fold running top to bottom across the middle of a
/// two-screen phone, opened like a book: the list goes on one side of it and
/// the chat on the other, so neither is cut in two. Null when the screen is
/// one flat surface.
Rect? splitHinge(BuildContext context, double width) {
  final height = MediaQuery.sizeOf(context).height;
  for (final feature in MediaQuery.displayFeaturesOf(context)) {
    final bounds = feature.bounds;
    final separates =
        feature.type == DisplayFeatureType.hinge ||
        (feature.type == DisplayFeatureType.fold &&
            feature.state == DisplayFeatureState.postureHalfOpened);
    if (separates &&
        bounds.height >= height - 1 &&
        bounds.width < width / 4 &&
        bounds.left >= 280 &&
        width - bounds.right >= 280) {
      return bounds;
    }
  }
  return null;
}

class _HomePageState extends State<HomePage> {
  // Low enough that an unfolded foldable shows the list beside the chat.
  static const _splitWidth = 680.0;

  Workspace get store => widget.store;
  late final feed = widget.feed ?? HomeFeed(store);
  final _query = TextEditingController();
  final _searchFocus = FocusNode();
  final _homeFocus = FocusNode();
  Conversation? _detail;
  String? _detailMessageId;
  int _revealWaiting = 0;
  MausApi? _detailApi;
  DateTime? _downSince;
  Timer? _offline;
  Timer? _debounce;
  Timer? _preloadDelay;
  MausApi? _onlineApi;
  MausApi? _preloadingApi;
  MausApi? _searchApi;
  int _searchGeneration = 0;
  List<Json> _hits = [];
  bool _searching = false;
  String _searched = '';

  /// The list has scrolled, so the bar above it draws its edge.
  bool _scrolled = false;

  /// The computer whose last chat a wide screen already tried to reopen.
  Connection? _restoredFor;

  /// Bot cards wiggle and can be dragged into a new order.
  bool _arranging = false;

  /// Orders dropped on the cards, by section, shown until the computer has
  /// them.
  final _orders = <String, List<String>>{};

  @override
  void initState() {
    super.initState();
    _searchApi = store.api;
    store.addListener(_watchLink);
    _watchLink();
  }

  @override
  void dispose() {
    store.removeListener(_watchLink);
    _offline?.cancel();
    _debounce?.cancel();
    _preloadDelay?.cancel();
    _query.dispose();
    _searchFocus.dispose();
    _homeFocus.dispose();
    if (widget.feed == null) feed.dispose();
    super.dispose();
  }

  /// Remembers when the link dropped, so the chip turns offline after 15 s.
  void _watchLink() {
    if (_detail != null && !identical(store.api, _detailApi)) _closeDetail();
    if (!identical(store.api, _searchApi)) {
      _searchApi = store.api;
      _typed(_query.text);
    }
    final online = store.connected ? store.api : null;
    if (!identical(online, _onlineApi)) {
      _onlineApi = online;
      _scheduleChatPreload();
    }
    final down = store.current != null && !store.connected;
    if (!down) {
      _offline?.cancel();
      _downSince = null;
      return;
    }
    if (_downSince != null) return;
    _downSince = DateTime.now();
    _offline = Timer(const Duration(seconds: 15, milliseconds: 100), () {
      if (mounted) setState(() {});
    });
  }

  void _typed(String text) {
    final generation = ++_searchGeneration;
    _debounce?.cancel();
    final q = text.trim();
    setState(() {
      if (q.isNotEmpty) _arranging = false;
      _hits = [];
      _searched = '';
      _searching = q.length >= 2;
    });
    if (!_searching) return;
    _debounce = Timer(const Duration(milliseconds: 300), () async {
      var hits = <Json>[];
      try {
        hits = await feed.search(q);
      } catch (_) {}
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _hits = hits;
        _searched = q;
        _searching = false;
      });
    });
  }

  Future<void> _refresh() async {
    try {
      await Future.wait([store.refresh(), feed.refresh()]);
      if (mounted) _scheduleChatPreload();
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr('컴퓨터의 응답을 확인해 주세요.', 'Check that your computer is responding.'),
        );
      }
    }
  }

  /// Tapping a bot opens the thread last opened in the app, or its main one.
  Conversation? _botDestination(Json bot) {
    final mainThread = field(bot, 'mainThreadId');
    return homeConversation(
      bot,
      room: false,
      thread:
          store.openedThread(bot) ??
          (mainThread?.isNotEmpty == true ? mainThread : null),
    );
  }

  void _scheduleChatPreload() {
    _preloadDelay?.cancel();
    final api = _onlineApi;
    if (api == null || _detail != null) return;
    _preloadDelay = Timer(const Duration(milliseconds: 250), () {
      if (!identical(_preloadingApi, api)) unawaited(_preloadHomeChats(api));
    });
  }

  Future<void> _preloadHomeChats(MausApi api) async {
    bool homeIsVisible() =>
        mounted &&
        _detail == null &&
        identical(api, _onlineApi) &&
        ModalRoute.of(context)?.isCurrent != false;
    if (!homeIsVisible()) return;
    _preloadingApi = api;
    try {
      final bots =
          store.bots.values.where((bot) => bot['hidden'] != true).toList()
            ..sort((a, b) {
              int pin(Json bot) => bot['pinned'] == true ? 1 : 0;
              int unread(Json bot) => bot['unread'] == true ? 1 : 0;
              final pinnedFirst = pin(b).compareTo(pin(a));
              if (pinnedFirst != 0) return pinnedFirst;
              final unreadFirst = unread(b).compareTo(unread(a));
              if (unreadFirst != 0) return unreadFirst;
              return numberOf(
                b['updatedAt'],
              ).compareTo(numberOf(a['updatedAt']));
            });
      final chats = bots.map(_botDestination).nonNulls;
      for (final chat in chats.take(Workspace.maxPreloadedChats)) {
        if (!homeIsVisible() || !await store.preloadChat(chat)) break;
      }
    } finally {
      if (identical(_preloadingApi, api)) _preloadingApi = null;
    }
  }

  Future<void> _open(RosterRow row) async {
    if (row.room || row.thread != null) {
      await _pickAndOpen(
        row.item,
        room: row.room,
        thread: row.thread,
        waiting: row.needsYou,
      );
      return;
    }
    final item = store.bots[row.id] ?? row.item;
    final chat = _botDestination(item);
    if (chat != null) {
      _showChat(chat);
    } else {
      await _openBotThreads(row);
    }
  }

  Future<void> _openBotThreads(
    RosterRow row, {
    VoidCallback? onBotMenu,
    VoidCallback? onArrange,
  }) async {
    // Marks the thread a tap on the bot opens, not the computer's current one,
    // under the bot's own name.
    final item = store.bots[row.id] ?? row.item;
    final destination = _botDestination(item);
    final chat =
        (destination == null
            ? null
            : Conversation(
                destination.id,
                destination.thread,
                field(item, 'name') ?? destination.title,
                room: false,
              )) ??
        homeConversation(row.item, room: false) ??
        homeConversation(
          row.item,
          room: false,
          thread:
              field(row.item, 'threadId') ?? field(row.item, 'mainThreadId'),
        );
    if (chat == null) return;
    await showThreads(
      context,
      store,
      chat,
      (thread) {
        final item = store.bots[row.id] ?? row.item;
        if (homeConversation(item, room: false, thread: thread)
            case final choice?) {
          _showChat(choice);
        }
      },
      fromHome: true,
      onBotMenu: onBotMenu,
      onArrange: onArrange,
    );
  }

  Future<void> _pickAndOpen(
    Json item, {
    required bool room,
    String? thread,
    bool waiting = false,
  }) async {
    final api = store.api;
    final chat = await pickConversation(
      context,
      item,
      room: room,
      thread: thread,
    );
    if (!mounted || chat == null || !identical(store.api, api)) return;
    _showChat(chat, waiting: waiting);
  }

  /// [waiting] says the person picked the chat because it waits on them; a
  /// chat already open then scrolls to what it waits for.
  void _showChat(Conversation chat, {String? messageId, bool waiting = false}) {
    _homeFocus.requestFocus();
    final current = _detail == null ? null : store.active ?? _detail;
    if (messageId == null &&
        current?.thread == chat.thread &&
        current?.id == chat.id &&
        current?.room == chat.room) {
      if (waiting) setState(() => _revealWaiting++);
      return;
    }
    _preloadDelay?.cancel();
    setState(() {
      _detail = chat;
      _detailMessageId = messageId;
      _detailApi = store.api;
    });
    if (store.current?.origin case final origin?) {
      unawaited(LastChat.write(origin, chat));
    }
  }

  void _closeDetail() {
    setState(() {
      _detail = null;
      _detailMessageId = null;
      _detailApi = null;
    });
    if (store.current?.origin case final origin?) {
      unawaited(LastChat.write(origin, null));
    }
    _scheduleChatPreload();
  }

  /// Side by side with the list, an empty chat pane reopens the chat that was
  /// open when the app last closed, once per connection.
  Future<void> _restoreLastChat() async {
    final connection = store.current;
    if (connection == null ||
        identical(_restoredFor, connection) ||
        (store.bots.isEmpty && store.rooms.isEmpty)) {
      return;
    }
    _restoredFor = connection;
    final saved = await LastChat.read(connection.origin);
    if (saved == null ||
        !mounted ||
        _detail != null ||
        !identical(store.current, connection)) {
      return;
    }
    final item = saved.room ? store.rooms[saved.id] : store.bots[saved.id];
    if (item == null || item['hidden'] == true) return;
    final known = {
      ?field(item, 'threadId'),
      ?field(item, 'mainThreadId'),
      for (final task in objects(item['tasks']))
        if (task['archivedAt'] == null) ?field(task, 'threadId'),
    };
    if (!known.contains(saved.thread)) return;
    if (homeConversation(item, room: saved.room, thread: saved.thread)
        case final chat?) {
      _showChat(chat);
    }
  }

  void _stepChat(Roster roster, int delta) {
    final targets = <(bool, String, String), Conversation>{};
    for (final section in roster.sections(
      feed.sections,
      query: _query.text.trim(),
    )) {
      for (final row in section.rows) {
        final chat = row.room || row.thread != null
            ? homeConversation(row.item, room: row.room, thread: row.thread)
            : _botDestination(row.item);
        if (chat != null) targets[(row.room, row.id, chat.thread)] = chat;
      }
    }
    final chats = targets.values.toList();
    if (chats.isEmpty) return;
    final selected = store.active ?? _detail;
    final index = chats.indexWhere(
      (chat) =>
          chat.thread == selected?.thread &&
          chat.id == selected?.id &&
          chat.room == selected?.room,
    );
    final next = index == -1
        ? (delta > 0 ? 0 : chats.length - 1)
        : (index + delta) % chats.length;
    _showChat(chats[next]);
  }

  void _openHit(Json hit) {
    final thread = field(hit, 'threadId');
    final group = field(hit, 'groupId');
    final id = group ?? field(hit, 'botId');
    if (thread == null || id == null) return;
    _showChat(
      Conversation(
        id,
        thread,
        field(hit, 'task') ?? field(hit, 'name') ?? tr('대화', 'Chat'),
        room: group != null,
      ),
      messageId: field(hit, 'messageId'),
    );
  }

  Future<void> _push(Widget page) =>
      Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => page));

  Future<void> _newBot() async {
    final bot = await showNewBot(context, store);
    final id = field(bot, 'id');
    if (id == null || !mounted) return;
    await openBotProfile(context, store, id);
  }

  Future<void> _newGroup() async {
    final group = await showNewGroup(context, store);
    if (group == null || !mounted) return;
    await _pickAndOpen(group, room: true);
  }

  Future<void> _newSection(List<String> existing, {String? section}) async {
    await showNewSection(context, store, existing, section: section);
  }

  Future<void> _renameSection(String current, List<String> existing) async {
    await showRenameSection(context, store, current, existing);
  }

  Future<void> _create(List<String> sections) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.smart_toy_outlined),
              title: Text(tr('새 봇', 'New bot')),
              subtitle: Text(
                tr('새 봇을 만들고 설정을 열어요.', 'Create a bot and open its settings.'),
              ),
              onTap: () => Navigator.pop(sheet, 'bot'),
            ),
            ListTile(
              leading: const Icon(Icons.groups_outlined),
              title: Text(tr('새 그룹', 'New group')),
              subtitle: Text(
                tr(
                  '여러 봇이 함께 이야기하는 방을 만들어요.',
                  'Create a room where several bots talk together.',
                ),
              ),
              onTap: () => Navigator.pop(sheet, 'group'),
            ),
            ListTile(
              leading: const Icon(Icons.create_new_folder_outlined),
              title: Text(tr('새 섹션', 'New section')),
              subtitle: Text(
                tr(
                  '봇을 섹션으로 묶어 홈에 표시해요.',
                  'Use sections to group bots on the home screen.',
                ),
              ),
              onTap: () => Navigator.pop(sheet, 'section'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'bot':
        await _newBot();
      case 'group':
        await _newGroup();
      case 'section':
        await _newSection(sections);
    }
  }

  Roster _roster() => Roster(
    store.bots,
    store.rooms,
    feed.last,
    requests: feed.openRequests,
    queued: store.queued,
    quiet: store.quietWaits,
  );

  /// Arranging shows only on cards, unfiltered, while the computer is there
  /// to keep the order.
  bool get _arrangingNow =>
      _arranging &&
      _query.text.trim().isEmpty &&
      store.connected &&
      (AppSettings.maybeOf(context)?.homeView ?? HomeView.list) !=
          HomeView.list;

  void _startArranging() {
    _searchFocus.unfocus();
    setState(() => _arranging = true);
  }

  void _stopArranging() => setState(() => _arranging = false);

  Future<void> _saveOrder(String section, List<String> ids) async {
    setState(() => _orders[section] = ids);
    try {
      await HomeActions(store).reorder(ids);
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr(
            '순서를 저장하지 못했어요. 연결을 확인하고 다시 시도해 주세요.',
            "Couldn't save the order. Check the connection and try again.",
          ),
        );
      }
    } finally {
      if (mounted && identical(_orders[section], ids)) {
        setState(() => _orders.remove(section));
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, feed]),
    builder: (context, _) {
      final state = linkState(store, downSince: _downSince);
      final roster = _roster();
      return LayoutBuilder(
        builder: (context, constraints) {
          final hinge = splitHinge(context, constraints.maxWidth);
          final wide = hinge != null || constraints.maxWidth >= _splitWidth;
          final unavailable = state.needsPairing;
          final detail = unavailable ? null : _detail;
          final showHome = wide || detail == null;
          if (wide && !unavailable && detail == null && store.connected) {
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => unawaited(_restoreLastChat()),
            );
          }
          final arranging = _arrangingNow;
          return PopScope(
            canPop: detail == null && !arranging,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) return;
              if (detail != null) {
                _closeDetail();
              } else if (arranging) {
                _stopArranging();
              }
            },
            child: CallbackShortcuts(
              bindings: {
                if (showHome && !unavailable)
                  const SingleActivator(LogicalKeyboardKey.keyK, control: true):
                      _searchFocus.requestFocus,
                if (wide && !unavailable) ...{
                  const SingleActivator(
                    LogicalKeyboardKey.pageDown,
                    control: true,
                  ): () =>
                      _stepChat(roster, 1),
                  const SingleActivator(
                    LogicalKeyboardKey.pageUp,
                    control: true,
                  ): () =>
                      _stepChat(roster, -1),
                },
              },
              child: Focus(
                focusNode: _homeFocus,
                autofocus: true,
                child: Material(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: Row(
                    children: [
                      // Side by side, the list never reaches the screen's right
                      // edge and the chat never reaches its left one, so neither
                      // keeps the other edge's inset (a landscape notch, say).
                      if (wide && !unavailable)
                        SizedBox(
                          width:
                              hinge?.left ??
                              (constraints.maxWidth * .36).clamp(320.0, 420.0),
                          child: MediaQuery.removePadding(
                            context: context,
                            removeRight: true,
                            child: _buildHome(state, roster),
                          ),
                        )
                      else if (showHome)
                        Expanded(child: _buildHome(state, roster)),
                      if (wide && !unavailable)
                        hinge == null
                            ? const VerticalDivider(width: 1)
                            : SizedBox(width: hinge.width),
                      if ((wide && !unavailable) || detail != null)
                        Expanded(
                          key: const ValueKey('chat-pane'),
                          child: MediaQuery.removePadding(
                            context: context,
                            removeLeft: wide && !unavailable,
                            child: detail == null
                                ? _EmptyChatPane(
                                    store: store,
                                    updates: roster.updates,
                                    onOpen: _open,
                                  )
                                : ChatPage(
                                    key: ObjectKey(detail),
                                    store: store,
                                    chat: detail,
                                    focusMessageId: _detailMessageId,
                                    revealWaiting: _revealWaiting,
                                    leading: wide
                                        ? CloseButton(onPressed: _closeDetail)
                                        : BackButton(onPressed: _closeDetail),
                                    routeObserver: widget.routeObserver,
                                    homeFeed: feed,
                                    openUpdate: _open,
                                  ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );
    },
  );

  Widget _buildHome(LinkState state, Roster roster) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textScaler = MediaQuery.textScalerOf(context);
    final names = roster.sectionNames(feed.sections);
    final updates = roster.updates;
    final connection = store.current;
    final computerName = connection?.name ?? tr('컴퓨터 선택', 'Choose a computer');
    void openConnection() =>
        showStatusSheet(context, store, downSince: () => _downSince);

    return Scaffold(
      extendBody: true,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        excludeHeaderSemantics: true,
        toolbarHeight: (textScaler.scale(16) * 1.25 + 12).clamp(
          kToolbarHeight,
          double.infinity,
        ),
        titleSpacing: 12,
        foregroundColor: scheme.primary,
        // Cards scrolled under the bar meet a hairline, not a cut.
        shape: _scrolled
            ? Border(
                bottom: BorderSide(
                  color:
                      theme.extension<SkinColors>()?.hairline ??
                      scheme.outlineVariant,
                ),
              )
            : null,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Semantics(
                container: true,
                button: true,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: openConnection,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(8, 4, 4, 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 8,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(5),
                            child: Image.asset(
                              'assets/branding/mymaus-icon.png',
                              width: 22,
                              height: 22,
                              excludeFromSemantics: true,
                            ),
                          ),
                          Flexible(
                            child: Text(
                              computerName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: heading(context),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            LinkIndicator(state: state, onTap: openConnection),
          ],
        ),
        actions: [
          if (_arrangingNow)
            TextButton(onPressed: _stopArranging, child: Text(tr('완료', 'Done')))
          else ...[
            IconButton(
              tooltip: tr('루틴', 'Routines'),
              onPressed: () => _push(RoutinesPage(store: store)),
              icon: const Icon(Icons.event_repeat_outlined),
            ),
            IconButton(
              tooltip: tr('설정', 'Settings'),
              onPressed: () => openSettings(context, store),
              icon: const Icon(Icons.settings_outlined),
            ),
          ],
          const SizedBox(width: 4),
        ],
      ),
      bottomNavigationBar: state.needsPairing
          ? null
          : _HomeActions(
              store: store,
              updates: updates,
              onUpdates: () => showUpdatesSheet(
                context,
                store,
                () => _roster().updates,
                open: _open,
                feed: feed,
              ),
              onWalkie: () => showWalkiePicker(context, store),
              onCreate: () => _create(names),
            ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: state.needsPairing
                ? RevokedView(
                    name: connection?.name ?? tr('컴퓨터', 'Computer'),
                    unverified: state == LinkState.unverified,
                    onPair: () => pairComputer(context, store),
                    onOther: () => showComputerSwitcher(context, store),
                  )
                : RefreshIndicator(
                    onRefresh: _refresh,
                    child: _list(context, state, roster, names),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _list(
    BuildContext context,
    LinkState state,
    Roster roster,
    List<String> names,
  ) {
    final query = _query.text.trim();
    final sections = roster.sections(feed.sections, query: query);
    final settings = AppSettings.maybeOf(context);
    final density = settings?.density ?? ListDensity.standard;
    final view = query.isEmpty
        ? settings?.homeView ?? HomeView.list
        : HomeView.list;
    final empty = roster.bots.isEmpty && roster.rooms.isEmpty;
    final selected = _detail == null ? null : store.active ?? _detail;
    final arranging = _arrangingNow;
    final small = view == HomeView.smallCards;
    void botMenu(RosterSection section, RosterRow row) => showRowActions(
      context,
      store,
      row,
      bucket: section.bots && query.isEmpty
          ? [
              for (final r in section.rows)
                if (!r.room) r.id,
            ]
          : const [],
      bucketTitle: section.title,
      sections: names,
    );
    // A bot card's threads, with its menu and, in a bot section, arranging.
    void cardMenu(RosterSection section, RosterRow row) =>
        !row.room && row.thread == null
        ? unawaited(
            _openBotThreads(
              row,
              onBotMenu: () => botMenu(section, row),
              onArrange: section.bots && store.connected
                  ? _startArranging
                  : null,
            ),
          )
        : botMenu(section, row);
    bool movable(RosterSection section, RosterRow row) =>
        section.bots && !row.room && row.thread == null && store.connected;
    Widget tile(
      RosterSection section,
      RosterRow row, {
      bool card = false,
      bool twoLines = false,
    }) {
      final isSelected =
          selected?.id == row.id &&
          selected?.room == row.room &&
          (row.thread == null || selected?.thread == row.thread);
      if (card) {
        return _RosterCard(
          store: store,
          row: row,
          small: small,
          twoLines: twoLines,
          selected: isSelected,
          // While arranging, a tap on a card does nothing, as on an iPhone.
          onTap: arranging ? () {} : () => _open(row),
          onLongPress: () => cardMenu(section, row),
          heldByBoard: movable(section, row),
        );
      }
      return RosterTile(
        store: store,
        row: row,
        selected: isSelected,
        density: density,
        onTap: () => _open(row),
        onLongPress: () => botMenu(section, row),
      );
    }

    // Room for the floating bar (its 56 pt buttons, their margins and the
    // home indicator), so the last row can scroll clear of it.
    final barHeight = 12 + 56 + max(10.0, MediaQuery.paddingOf(context).bottom);
    Widget board(RosterSection section) {
      final rows = {for (final row in section.rows) row.id: row};
      var ids = [for (final row in section.rows) row.id];
      if (_orders[section.key] case final dropped?) {
        ids = [
          for (final id in dropped)
            if (rows.containsKey(id)) id,
          for (final id in ids)
            if (!dropped.contains(id)) id,
        ];
      }
      return CardBoard(
        key: ValueKey('board-${section.key}'),
        ids: ids,
        columns: view.columns,
        radius: _RosterCard.radius(small: small),
        cardHeight: (twoLines) =>
            _RosterCard.height(context, small: small, twoLines: twoLines),
        wraps: (id, width) =>
            view == HomeView.cards &&
            _RosterCard.titleWraps(context, rows[id]!, width),
        card: (id, twoLines) =>
            tile(section, rows[id]!, card: true, twoLines: twoLines),
        canMove: (id) => movable(section, rows[id]!),
        arranging: arranging,
        onArrange: _startArranging,
        onHold: (id) => cardMenu(section, rows[id]!),
        onReorder: (ids) => unawaited(_saveOrder(section.key, ids)),
        bottomInset: barHeight.toDouble(),
      );
    }

    final list = ListView(
      key: const PageStorageKey('home-roster-list'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.only(bottom: barHeight + 16),
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            6,
            16,
            view == HomeView.list ? 1 : 8,
          ),
          // While arranging, the search field fades and stays put so the cards
          // under a finger don't move.
          child: IgnorePointer(
            ignoring: arranging,
            child: AnimatedOpacity(
              opacity: arranging ? 0.4 : 1,
              duration: const Duration(milliseconds: 150),
              child: TextField(
                controller: _query,
                focusNode: _searchFocus,
                onChanged: _typed,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: tr(
                    '봇, 그룹, 메시지 검색',
                    'Search bots, groups, messages',
                  ),
                  prefixIcon: const Icon(Icons.search),
                  filled: true,
                  fillColor: Theme.of(context).extension<SkinColors>()?.inset,
                  border: const OutlineInputBorder(
                    borderRadius: BorderRadius.all(Radius.circular(20)),
                    borderSide: BorderSide.none,
                  ),
                  enabledBorder: const OutlineInputBorder(
                    borderRadius: BorderRadius.all(Radius.circular(20)),
                    borderSide: BorderSide.none,
                  ),
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: tr('검색 지우기', 'Clear search'),
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            _query.clear();
                            _typed('');
                          },
                        ),
                ),
              ),
            ),
          ),
        ),
        if (empty && query.isEmpty)
          _EmptyRoster(
            connected: store.connected,
            unavailable:
                state == LinkState.offline || store.connectionWarning != null,
            onNewBot: _newBot,
            onRetry: store.nextRetryAt == null ? null : store.retryConnection,
          ),
        if (!empty && query.isEmpty && !store.connected && store.hasOfflineCopy)
          ListTile(
            dense: true,
            leading: const Icon(Icons.cloud_off_outlined),
            title: Text(
              tr(
                '마지막으로 저장한 대화가 보여요.',
                "Showing the last saved copy of your chats.",
              ),
            ),
          ),
        if (!empty && sections.isEmpty && query.isNotEmpty && _hits.isEmpty)
          Padding(
            padding: const EdgeInsets.all(28),
            child: Text(
              _searching
                  ? tr('찾는 중…', 'Searching…')
                  : tr('‘$query’와 맞는 결과가 없어요.', 'No results for ‘$query’.'),
              textAlign: TextAlign.center,
            ),
          ),
        for (final section in sections)
          if (view == HomeView.list || section.key != 'needs') ...[
            if (view == HomeView.list || section.key != 'bots')
              SectionLabel(
                section.title,
                trailing: switch (section.key) {
                  'groups' => IconButton(
                    tooltip: tr('새 그룹', 'New group'),
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.add, size: 20),
                    onPressed: _newGroup,
                  ),
                  'needs' => Text(
                    '${section.rows.length}',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: waitingTone(Theme.of(context).colorScheme),
                    ),
                  ),
                  _ when section.key.startsWith('section:') && query.isEmpty =>
                    PopupMenuButton<bool>(
                      tooltip: tr(
                        '${section.title} 섹션 옵션',
                        'Options for ${section.title}',
                      ),
                      icon: const Icon(Icons.more_horiz, size: 20),
                      enabled: store.connected,
                      onSelected: (rename) => rename
                          ? _renameSection(section.title, names)
                          : _newSection(names, section: section.title),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: false,
                          child: Text(tr('봇 추가', 'Add bots')),
                        ),
                        PopupMenuItem(
                          value: true,
                          child: Text(tr('섹션 이름 변경', 'Rename section')),
                        ),
                      ],
                    ),
                  _ => null,
                },
              ),
            if (view == HomeView.list)
              for (final row in section.rows) tile(section, row)
            else
              board(section),
          ],
        if (query.length >= 2 && (_hits.isNotEmpty || _searching)) ...[
          SectionLabel(
            tr('메시지', 'Messages'),
            trailing: _searching
                ? const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : null,
          ),
          for (final hit in _hits)
            _HitTile(hit: hit, query: _searched, onTap: () => _openHit(hit)),
        ],
      ],
    );
    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 &&
            notification.metrics.axis == Axis.vertical) {
          final scrolled = notification.metrics.pixels > 2;
          if (scrolled != _scrolled) setState(() => _scrolled = scrolled);
        }
        return false;
      },
      child: _RosterMotion(
        view: view,
        onChange: query.isEmpty && settings != null
            ? (next) {
                _arranging = false;
                unawaited(settings.setHomeView(next));
              }
            : null,
        // While arranging, a tap beside the cards ends it.
        child: GestureDetector(
          onTap: arranging ? _stopArranging : null,
          child: list,
        ),
      ),
    );
  }
}

/// The chat pane before a chat is picked: what waits on the person, so the
/// wide screen's right half is not just a blank.
class _EmptyChatPane extends StatelessWidget {
  const _EmptyChatPane({
    required this.store,
    required this.updates,
    required this.onOpen,
  });

  final Workspace store;
  final List<RosterUpdate> updates;
  final Future<void> Function(RosterRow) onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final waiting = [
      for (final update in updates)
        if (update.kind == UpdateKind.needsYou) update,
    ];
    final working = updates.where((u) => u.kind == UpdateKind.working).length;
    final review = updates.where((u) => u.kind == UpdateKind.toReview).length;
    final others = [
      if (working > 0) tr('작업 중 $working', '$working working'),
      if (review > 0) tr('확인할 내용 $review', '$review to check'),
    ];
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                waiting.isEmpty
                    ? Icons.forum_outlined
                    : Icons.notifications_active_outlined,
                size: 36,
                color: waiting.isEmpty
                    ? scheme.onSurfaceVariant
                    : waitingTone(scheme),
              ),
              const SizedBox(height: 12),
              Text(
                waiting.isEmpty
                    ? tr('대화를 선택해 주세요', 'Choose a chat')
                    : tr('지금 나를 기다려요', 'Waiting on you now'),
                style: theme.textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              if (waiting.isEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  [
                    tr(
                      '왼쪽 목록에서 고른 대화가 여기에 열려요.',
                      'A chat you pick from the list opens here.',
                    ),
                    if (others.isNotEmpty) others.join(' · '),
                  ].join('\n'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              if (waiting.isNotEmpty) ...[
                const SizedBox(height: 16),
                Material(
                  color:
                      theme.extension<SkinColors>()?.panel ??
                      scheme.surfaceContainerLow,
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.all(Radius.circular(16)),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (final update in waiting.take(5))
                        ListTile(
                          leading: BotAvatar(
                            store: store,
                            item: update.row.item,
                            room: update.row.room,
                            size: 36,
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
                          onTap: () => onOpen(update.row),
                        ),
                    ],
                  ),
                ),
                if (waiting.length > 5)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      tr(
                        '외 ${waiting.length - 5}개',
                        '${waiting.length - 5} more',
                      ),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                // Other kinds sit below the list so its rows read as the
                // whole of what waits on the person.
                if (others.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      tr(
                        '그 밖에 ${others.join(' · ')}',
                        'Also ${others.join(' · ')}',
                      ),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _RosterMotion extends StatefulWidget {
  const _RosterMotion({
    required this.view,
    required this.onChange,
    required this.child,
  });

  final HomeView view;
  final ValueChanged<HomeView>? onChange;
  final Widget child;

  @override
  State<_RosterMotion> createState() => _RosterMotionState();
}

class _RosterMotionState extends State<_RosterMotion>
    with SingleTickerProviderStateMixin {
  static const _step = .20;
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    value: 1,
  );
  double _initialScale = 1;
  double _baseline = 1;
  HomeView? _gestureView;

  @override
  void didUpdateWidget(_RosterMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.view == oldWidget.view) return;
    _initialScale = widget.view.index > oldWidget.view.index ? .94 : 1.06;
    if (widget.onChange == null ||
        oldWidget.onChange == null ||
        MediaQuery.disableAnimationsOf(context)) {
      _motion.value = 1;
    } else {
      unawaited(_motion.forward(from: 0));
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  void _start(ScaleStartDetails _) {
    _baseline = 1;
    _gestureView = widget.view;
  }

  void _scale(ScaleUpdateDetails details) {
    if (details.pointerCount < 2 || _gestureView == null) return;
    final ratio = details.scale / _baseline;
    if ((ratio - 1).abs() < _step) return;
    final index = (_gestureView!.index + (ratio > 1 ? 1 : -1)).clamp(
      0,
      HomeView.values.length - 1,
    );
    final next = HomeView.values[index];
    if (next == _gestureView) return;
    _baseline = details.scale;
    _gestureView = next;
    widget.onChange?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final canChange = widget.onChange != null;
    return GestureDetector(
      onScaleStart: canChange ? _start : null,
      onScaleUpdate: canChange ? _scale : null,
      child: ClipRect(
        child: AnimatedBuilder(
          animation: _motion,
          child: widget.child,
          builder: (context, child) {
            final progress = Curves.easeOutCubic.transform(_motion.value);
            return Opacity(
              opacity: progress,
              child: Transform.scale(
                scale: _initialScale + (1 - _initialScale) * progress,
                child: child,
              ),
            );
          },
        ),
      ),
    );
  }
}

class _RosterCard extends StatelessWidget {
  const _RosterCard({
    required this.store,
    required this.row,
    required this.small,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
    this.twoLines = false,
    this.heldByBoard = false,
  });

  final Workspace store;
  final RosterRow row;
  final bool small;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  /// Room for a description on two lines (large cards).
  final bool twoLines;

  /// The board picks this card up on a long press, so only screen readers
  /// get [onLongPress].
  final bool heldByBoard;

  static TextStyle? _titleStyle(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium;

  static double radius({required bool small}) => small ? 16 : 22;

  static double height(
    BuildContext context, {
    required bool small,
    required bool twoLines,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    final extraTextHeight =
        (scaler.scale(18) - 18).clamp(0.0, double.infinity) * 3;
    final titleStyle = _titleStyle(context);
    final secondLine = !small && twoLines
        ? scaler.scale(titleStyle?.fontSize ?? 14) *
              (titleStyle?.height ?? 1.43)
        : 0.0;
    return (small ? 120 : 166) + extraTextHeight + secondLine;
  }

  /// Whether [row]'s description overflows one line on a card [width] wide.
  static bool titleWraps(BuildContext context, RosterRow row, double width) {
    final title = field(row.item, 'title')?.trim() ?? '';
    if (title.isEmpty) return false;
    final painter = TextPainter(
      text: TextSpan(text: title, style: _titleStyle(context)),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout(maxWidth: max(0, width - 16));
    final wraps = painter.didExceedMaxLines;
    painter.dispose();
    return wraps;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skin = theme.extension<SkinColors>();
    final brightness = theme.brightness;
    final base = skin?.composer ?? scheme.surface;
    final color = field(row.item, 'color');
    final tint = color == null ? scheme.outline : botColor(color);
    final status = row.needsYou
        ? tr('나를 기다려요', 'Your turn')
        : row.working
        ? tr('작업 중', 'Working')
        : row.unread
        ? tr('읽지 않음', 'Unread')
        : tr('준비됨', 'Ready');
    final title = field(row.item, 'title')?.trim() ?? '';
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius(small: small)),
      side: selected
          ? BorderSide(color: scheme.primary, width: 2)
          : BorderSide.none,
    );
    final titleStyle = _titleStyle(context);
    return Semantics(
      container: true,
      button: true,
      selected: selected ? true : null,
      label: [row.name, if (title.isNotEmpty) title, status].join(', '),
      hint: !row.room && row.thread == null
          ? tr('길게 눌러 스레드 선택', 'Long press to choose a thread')
          : null,
      excludeSemantics: true,
      onTap: onTap,
      onLongPress: onLongPress,
      child: Material(
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: BoxDecoration(
            color: base,
            gradient: RadialGradient(
              center: const Alignment(0, -.52),
              radius: .85,
              colors: [
                Color.alphaBlend(
                  tint.withValues(
                    alpha: brightness == Brightness.light ? .25 : .4,
                  ),
                  base,
                ),
                base,
              ],
            ),
          ),
          child: InkWell(
            onTap: onTap,
            onLongPress: heldByBoard ? null : onLongPress,
            child: SizedBox(
              height: height(context, small: small, twoLines: twoLines),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  8,
                  small ? 10 : 16,
                  8,
                  small ? 10 : 16,
                ),
                // The state follows the name, so a bot without a
                // description has no gap above it.
                child: Column(
                  children: [
                    BotAvatar(
                      store: store,
                      item: row.item,
                      room: row.room,
                      size: small ? 38 : 56,
                    ),
                    SizedBox(height: small ? 6 : 8),
                    Text(
                      row.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: heading(context),
                        fontSize: small ? 13 : 16,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (!small && title.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          title,
                          maxLines: twoLines ? 2 : 1,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: titleStyle?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    // Gives way first when large text fills the card.
                    Flexible(child: SizedBox(height: small ? 4 : 8)),
                    Text(
                      status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: small ? 11 : 12,
                        color: row.needsYou
                            ? waitingTone(scheme)
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One roster line: avatar, name, last line, state and time.
class RosterTile extends StatelessWidget {
  const RosterTile({
    super.key,
    required this.store,
    required this.row,
    required this.onTap,
    this.onLongPress,
    this.density = ListDensity.standard,
    this.selected = false,
  });
  final Workspace store;
  final RosterRow row;
  final ListDensity density;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final compact = density == ListDensity.compact;
    final comfortable = density == ListDensity.comfortable;
    final line = row.working && !row.needsYou
        ? tr('작업 중…', 'Working…')
        : row.line;
    final strong = row.unread || row.needsYou;
    final title = row.detail == null ? row.name : '${row.name} · ${row.detail}';
    final status = <String>[
      if (row.needsYou) tr('나를 기다려요', 'Your turn'),
      if (row.working) tr('작업 중', 'Working'),
      if (row.unread) tr('읽지 않음', 'Unread'),
    ];
    return Semantics(
      button: true,
      selected: selected ? true : null,
      label: [title, ...status, ?line].join(', '),
      excludeSemantics: true,
      child: Ink(
        color: selected ? scheme.primaryContainer.withValues(alpha: .5) : null,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 16,
              vertical: compact
                  ? 6
                  : comfortable
                  ? 13
                  : 9,
            ),
            child: Row(
              children: [
                BotAvatar(
                  store: store,
                  item: row.item,
                  room: row.room,
                  size: compact
                      ? 34
                      : comfortable
                      ? 50
                      : 44,
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (row.pinned && row.thread == null)
                            Padding(
                              padding: const EdgeInsets.only(right: 4),
                              child: Icon(
                                Icons.push_pin,
                                size: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: strong
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                color: heading(context),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (row.at != null)
                            Text(
                              stamp(row.at),
                              style: TextStyle(
                                fontSize: 12,
                                color: row.unread
                                    ? moss
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                      if (!compact && line != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  line,
                                  maxLines: comfortable ? 2 : 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    height: 1.3,
                                    color: row.needsYou
                                        ? waitingTone(scheme)
                                        : strong
                                        ? scheme.onSurface
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              _Status(row: row),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                if (compact || line == null) ...[
                  const SizedBox(width: 8),
                  _Status(row: row),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Status extends StatelessWidget {
  const _Status({required this.row});
  final RosterRow row;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (row.needsYou) {
      return Icon(
        Icons.notifications_active_outlined,
        size: 18,
        color: waitingTone(scheme),
      );
    }
    if (row.working) {
      return const SizedBox.square(
        dimension: 14,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (row.unread) return const Icon(Icons.circle, size: 10, color: moss);
    return const SizedBox(width: 10);
  }
}

class _HitTile extends StatelessWidget {
  const _HitTile({required this.hit, required this.query, required this.onTap});
  final Json hit;
  final String query;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final snippet = field(hit, 'snippet') ?? '';
    final start = (hit['matchStart'] as num?)?.toInt() ?? -1;
    final length = (hit['matchLength'] as num?)?.toInt() ?? 0;
    final valid = start >= 0 && length > 0 && start + length <= snippet.length;
    final name = field(hit, 'name') ?? tr('대화', 'Chat');
    final task = field(hit, 'task');
    return ListTile(
      onTap: onTap,
      leading: Icon(
        field(hit, 'groupId') != null
            ? Icons.groups_outlined
            : Icons.chat_bubble_outline,
      ),
      title: Text(
        task == null || task.isEmpty || task == name ? name : '$name · $task',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text.rich(
        valid
            ? TextSpan(
                children: [
                  TextSpan(text: snippet.substring(0, start)),
                  TextSpan(
                    text: snippet.substring(start, start + length),
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: scheme.primary,
                    ),
                  ),
                  TextSpan(text: snippet.substring(start + length)),
                ],
              )
            : TextSpan(text: snippet),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Text(
        stamp((hit['at'] as num?)?.toInt()),
        style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
      ),
    );
  }
}

class _HomeActions extends StatelessWidget {
  const _HomeActions({
    required this.store,
    required this.updates,
    required this.onUpdates,
    required this.onWalkie,
    required this.onCreate,
  });

  final Workspace store;
  final List<RosterUpdate> updates;
  final VoidCallback onUpdates;
  final VoidCallback onWalkie;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skin = theme.extension<SkinColors>();
    final background = theme.scaffoldBackgroundColor;
    final surface = skin?.composer ?? scheme.surface;
    final outline = BorderSide(color: skin?.hairline ?? scheme.outlineVariant);
    int count(UpdateKind kind) => updates.where((u) => u.kind == kind).length;
    final needs = count(UpdateKind.needsYou);
    final working = count(UpdateKind.working);
    final review = count(UpdateKind.toReview);
    final parts = [
      if (needs > 0) tr('내 차례 $needs', '$needs for you'),
      if (working > 0) tr('작업 중 $working', '$working working'),
      if (review > 0) tr('확인 $review', '$review to check'),
    ];
    final first = updates.firstOrNull?.row;
    final otherCount =
        updates
            .map((update) => (update.row.room, update.row.id))
            .toSet()
            .length -
        1;
    const size = Size.square(56);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [background.withValues(alpha: 0), background, background],
          stops: const [0, .54, 1],
        ),
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(16, 12, 16, 10),
        child: Row(
          spacing: 12,
          children: [
            Expanded(
              child: Material(
                color: surface,
                shape: StadiumBorder(side: outline),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onUpdates,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 56),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Row(
                        spacing: 8,
                        children: [
                          if (first != null)
                            BotAvatar(
                              store: store,
                              item: first.item,
                              room: first.room,
                              size: 30,
                            )
                          else
                            Icon(
                              Icons.done_all,
                              size: 20,
                              color: scheme.onSurfaceVariant,
                            ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _CountsLine(
                                  parts: parts.isEmpty
                                      ? [tr('모두 조용해요', 'Nothing new')]
                                      : parts,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: needs > 0
                                        ? waitingTone(scheme)
                                        : scheme.onSurface,
                                  ),
                                ),
                                if (first != null)
                                  Text(
                                    otherCount > 0
                                        ? tr(
                                            '${first.name} 외 $otherCount개',
                                            '${first.name} and $otherCount more',
                                          )
                                        : first.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            IconButton.outlined(
              tooltip: WalkieCopy.button,
              onPressed: onWalkie,
              icon: const Icon(Icons.graphic_eq_rounded, size: 22),
              style: IconButton.styleFrom(
                fixedSize: size,
                backgroundColor: surface,
                foregroundColor: scheme.onSurface,
                side: outline,
              ),
            ),
            IconButton.filled(
              tooltip: tr('새로 만들기', 'Create'),
              onPressed: onCreate,
              icon: const Icon(Icons.add),
              style: IconButton.styleFrom(fixedSize: size),
            ),
          ],
        ),
      ),
    );
  }
}

/// The counts on one line. On a narrow pane the last counts are dropped
/// instead of cutting one in half.
class _CountsLine extends StatelessWidget {
  const _CountsLine({required this.parts, this.style});

  final List<String> parts;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final direction = Directionality.of(context);
        final scaler = MediaQuery.textScalerOf(context);
        bool fits(String text) {
          final painter = TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: direction,
            textScaler: scaler,
            maxLines: 1,
          )..layout();
          final width = painter.width;
          painter.dispose();
          return width <= constraints.maxWidth;
        }

        var shown = parts.first;
        for (var n = parts.length; n > 1; n--) {
          final text = parts.take(n).join(' · ');
          if (fits(text)) {
            shown = text;
            break;
          }
        }
        return Text(
          shown,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        );
      },
    );
  }
}

class _EmptyRoster extends StatelessWidget {
  const _EmptyRoster({
    required this.connected,
    required this.unavailable,
    required this.onNewBot,
    required this.onRetry,
  });
  final bool connected;
  final bool unavailable;
  final VoidCallback onNewBot;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(28, 48, 28, 28),
    child: Column(
      children: [
        Icon(
          connected
              ? Icons.smart_toy_outlined
              : unavailable
              ? Icons.cloud_off_outlined
              : Icons.cloud_sync_outlined,
          size: 44,
          color: moss,
        ),
        const SizedBox(height: 14),
        Text(
          connected
              ? tr('아직 봇이 없어요', 'No bots yet')
              : unavailable
              ? tr('컴퓨터에 연결할 수 없어요', "Your computer isn't reachable")
              : tr('컴퓨터에서 목록을 불러오고 있어요', 'Loading the list from your computer'),
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 6),
        Text(
          connected
              ? tr('새 봇을 만들어 대화를 시작해 보세요.', 'Create a bot to start chatting.')
              : unavailable
              ? tr(
                  '컴퓨터가 켜져 있고 OpenMausBot이 실행 중인지 확인하세요.',
                  'Check that your computer is on and OpenMausBot is running.',
                )
              : tr(
                  '연결되면 비서 목록이 열려요.',
                  'Your assistants appear once connected.',
                ),
          textAlign: TextAlign.center,
        ),
        if (connected) ...[
          const SizedBox(height: 18),
          FilledButton.icon(
            onPressed: onNewBot,
            icon: const Icon(Icons.add),
            label: Text(tr('새 봇', 'New bot')),
          ),
        ] else if (unavailable) ...[
          const SizedBox(height: 18),
          OutlinedButton(
            onPressed: onRetry,
            child: Text(
              onRetry == null
                  ? tr('다시 연결하는 중…', 'Reconnecting…')
                  : tr('다시 연결', 'Reconnect'),
            ),
          ),
        ],
      ],
    ),
  );
}
