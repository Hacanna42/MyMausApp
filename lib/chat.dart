import 'dart:async';
import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_language.dart';
import 'chat/bot_exchanges.dart';
import 'chat/cards_receipts.dart' show openCardThread;
import 'chat/composer.dart';
import 'chat/media.dart';
import 'chat/room_sheet.dart';
import 'chat/threads_sheet.dart';
import 'chat/transcript.dart';
import 'chat/transcript_scroll.dart';
import 'chat/transcript_view.dart';
import 'features/bot_profile.dart' show BotProfileTab;
import 'home/home_kit.dart' show BotAvatar;
import 'home/roster.dart';
import 'home/sheets.dart' show openBotProfile, showUpdatesSheet;
import 'protocol.dart';
import 'remote/browser_view.dart';
import 'remote/computer_view.dart';
import 'remote/local_vm_control.dart' show DesktopSurface;
import 'ui_common.dart';
import 'voice/live_call.dart';
import 'voice/walkie.dart';
import 'voice/read_aloud.dart';
import 'workspace.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.store,
    required this.chat,
    this.focusMessageId,
    this.revealWaiting = 0,
    this.leading,
    this.routeObserver,
    this.homeFeed,
    this.openUpdate,
  });
  final Workspace store;
  final Conversation chat;

  /// A search hit to scroll to and briefly highlight once the thread opens.
  final String? focusMessageId;

  /// Raised each time the person picks this chat because it waits on them,
  /// so a chat already on screen scrolls to what it waits for.
  final int revealWaiting;
  final Widget? leading;
  final RouteObserver<PageRoute<dynamic>>? routeObserver;
  final HomeFeed? homeFeed;
  final Future<void> Function(RosterRow)? openUpdate;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

typedef _HistoryPage = (Conversation, bool, String);

class _ChatPageState extends State<ChatPage> with RouteAware {
  late Conversation chat = widget.chat;
  final scroll = TranscriptScroll();
  bool loading = true;
  _HistoryPage? _paging;
  _HistoryPage? _failedPage;
  bool exporting = false;
  bool farFromLatest = false;
  String? error;
  late String? focusing = widget.focusMessageId;
  String? highlighted;
  final focusKey = GlobalKey();
  Timer? _fade;

  /// The room the list keeps under its newest row for the floating chip.
  double _endInset = 0;
  PageRoute<dynamic>? _observedRoute;
  late final _ownsHomeFeed = widget.homeFeed == null;
  late final _homeFeed = widget.homeFeed ?? HomeFeed(store);

  Workspace get store => widget.store;

  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      final far = scroll.fromLatest > 500;
      if (far != farFromLatest) setState(() => farFromLatest = far);
    });
    // Opening a chat notifies the home page through the shared workspace.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_start());
    });
    if (store.instances == null) {
      unawaited(store.loadInstances().catchError((Object _) => <Json>[]));
    }
  }

  @override
  void didUpdateWidget(ChatPage old) {
    super.didUpdateWidget(old);
    if (widget.revealWaiting != old.revealWaiting && !loading) {
      unawaited(_revealWaiting());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final observer = widget.routeObserver;
    final route = ModalRoute.of(context);
    if (observer != null && route is PageRoute && route != _observedRoute) {
      observer.unsubscribe(this);
      observer.subscribe(this, route);
      _observedRoute = route;
    }
  }

  @override
  void didPopNext() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          !identical(store.active, chat)) {
        unawaited(_start());
      }
    });
  }

  Future<void> _start() async {
    setState(() {
      loading = true;
      error = null;
      _failedPage = null;
    });
    final target = chat;
    store.rememberThread(target);
    try {
      await store.open(target);
      if (focusing case final id?
          when identical(target, chat) && !store.showingSavedChat) {
        if (await store.focus(target, id) && mounted) {
          setState(() => loading = false);
          unawaited(_reveal(id));
        }
      } else if (focusing == null && identical(target, chat) && mounted) {
        // A chat that is waiting on the person opens at what it waits for.
        setState(() => loading = false);
        unawaited(_revealWaiting());
      }
    } catch (failure) {
      if (identical(target, chat)) {
        error = tr(
          '대화를 불러오지 못했어요. ${readable(failure)}',
          "Couldn't load this chat. ${readable(failure)}",
        );
      }
    } finally {
      if (mounted && identical(target, chat)) setState(() => loading = false);
    }
  }

  /// Scrolls the reversed list until the focused row is built, then centres
  /// and highlights it for a moment.
  /// The newest card still waiting on the person. Lines the person wrote
  /// after it hide it, unless the computer says the chat still waits on them.
  String? _waitingMessage() {
    final waiting = _waitsOnPerson();
    for (final message in store.transcript.reversed) {
      if (message['role'] == 'user' && !waiting) return null;
      if (pendingRequest(message) != null) return field(message, 'id');
    }
    return null;
  }

  bool _waitsOnPerson() {
    final item = (chat.room ? store.rooms : store.bots)[chat.id];
    if (item == null) return false;
    final task = objects(
      item['tasks'],
    ).where((task) => task['threadId'] == chat.thread).firstOrNull;
    final activity =
        task?['activity'] ??
        (field(item, 'threadId') == chat.thread ? item['activity'] : null);
    return activity == 'waiting-on-you';
  }

  /// The card a chat waits on can sit above more than one page of later
  /// lines, so older pages load until it shows up.
  Future<void> _revealWaiting() async {
    final target = chat;
    var id = _waitingMessage();
    for (var page = 0; id == null && page < _waitingPages; page++) {
      if (!_waitsOnPerson() ||
          !store.transcriptHasOlder ||
          !identical(store.active, target)) {
        return;
      }
      try {
        await store.older(target);
      } catch (_) {
        return;
      }
      if (!mounted || !identical(target, chat)) return;
      id = _waitingMessage();
    }
    if (id == null || !mounted) return;
    setState(() => focusing = id);
    unawaited(_reveal(id, alignment: 0));
  }

  static const _waitingPages = 10;

  Future<void> _reveal(String id, {double alignment = .5}) async {
    for (var step = 0; step < 60 && mounted; step++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      if (focusKey.currentContext case final row? when row.mounted) {
        setState(() => highlighted = id);
        _fade?.cancel();
        _fade = Timer(const Duration(milliseconds: 1800), () {
          if (mounted) setState(() => highlighted = null);
        });
        await Scrollable.ensureVisible(
          row,
          alignment: alignment,
          duration: const Duration(milliseconds: 300),
        );
        // The list is reversed, so alignment 0 sets the row's end on the
        // bottom edge, under the chip that floats there; lift it clear.
        if (alignment == 0 && mounted && scroll.hasClients) {
          final position = scroll.position;
          final clear = max(
            position.minScrollExtent,
            position.pixels - 10 - _endInset,
          );
          if (clear < position.pixels) {
            await scroll.animateTo(
              clear,
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOut,
            );
          }
        }
        return;
      }
      if (!scroll.hasClients) continue;
      final position = scroll.position;
      if (position.pixels >= position.maxScrollExtent) return;
      scroll.jumpTo(
        (position.pixels + position.viewportDimension * .8).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
    }
  }

  @override
  void dispose() {
    widget.routeObserver?.unsubscribe(this);
    _fade?.cancel();
    unawaited(ReadAloud.stop());
    store.leave(chat);
    if (_ownsHomeFeed) _homeFeed.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> _perform(Future<void> Function() action) async {
    try {
      await action();
    } catch (failure) {
      if (mounted) notice(context, readable(failure));
    }
  }

  /// Moves this screen to another thread of the same bot or room.
  void _switch(String thread) {
    if (thread == chat.thread) return;
    _fade?.cancel();
    scroll.jumpToLatest();
    store.leave(chat);
    setState(() {
      chat = store.threadOf(chat, thread);
      focusing = highlighted = null;
    });
    unawaited(ReadAloud.stop());
    unawaited(store.switchTask(chat, thread).catchError((Object _) {}));
    unawaited(_start());
  }

  void _call() => unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => LiveCallPage(
          store: store,
          botId: chat.id,
          threadId: chat.thread,
          name: field(store.bots[chat.id], 'name') ?? chat.title,
        ),
      ),
    ),
  );

  void _walkie() => unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => WalkiePage(
          store: store,
          chat: chat,
          name: field(store.bots[chat.id], 'name') ?? chat.title,
          voiceId: field(store.entryFor(chat), 'voice'),
        ),
      ),
    ),
  );

  void _computerView(DesktopSurface surface) {
    final api = store.api;
    if (api == null) {
      notice(
        context,
        tr(
          '컴퓨터에 연결한 뒤 다시 열어 주세요.',
          'Connect to your computer, then open this again.',
        ),
      );
      return;
    }
    final target = chat;
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => LocalVmViewPage(
            api: api,
            botId: target.id,
            threadId: target.thread,
            surface: surface,
          ),
        ),
      ),
    );
  }

  void _browserView() {
    final api = store.api;
    if (api == null) {
      notice(
        context,
        tr(
          '컴퓨터에 연결한 뒤 다시 열어 주세요.',
          'Connect to your computer, then open this again.',
        ),
      );
      return;
    }
    final target = chat;
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => BrowserViewPage(
            api: api,
            botId: target.id,
            threadId: target.thread,
          ),
        ),
      ),
    );
  }

  Future<void> _openProfile(BotProfileTab tab) {
    final current = chat;
    return openBotProfile(
      context,
      store,
      current.id,
      threadId: current.thread,
      initialTab: tab,
      onThread: (thread) {
        if (mounted && identical(chat, current)) _switch(thread);
      },
    );
  }

  Future<void> _chatTools({required bool computer}) async {
    final target = chat;
    final api = store.api;
    final options = computer
        ? [
            (
              'local',
              Icons.desktop_windows_outlined,
              tr('로컬 VM 화면', 'Local VM screen'),
            ),
            (
              'remote',
              Icons.phonelink,
              tr('원격 컴퓨터 화면', 'Remote computer screen'),
            ),
            (
              'browser',
              Icons.language,
              tr('봇 브라우저 열기', "Open the bot's browser"),
            ),
          ]
        : [
            ('export', Icons.ios_share_outlined, tr('대화 내보내기', 'Export chat')),
            ('refresh', Icons.refresh, tr('새로고침', 'Refresh')),
          ];
    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
              child: Text(
                computer
                    ? tr('컴퓨터·브라우저', 'Computer and browser')
                    : tr('대화 관리', 'Manage chat'),
                style: Theme.of(sheet).textTheme.titleLarge,
              ),
            ),
            for (final (value, icon, label) in options)
              ListTile(
                leading: Icon(icon),
                title: Text(label),
                enabled: value != 'export' || !exporting,
                onTap: () => Navigator.pop(sheet, value),
              ),
          ],
        ),
      ),
    );
    if (!mounted || !identical(chat, target) || !identical(store.api, api)) {
      return;
    }
    switch (choice) {
      case 'local':
        _computerView(DesktopSurface.localVm);
      case 'remote':
        _computerView(DesktopSurface.remote);
      case 'browser':
        _browserView();
      case 'export':
        await _export();
      case 'refresh':
        await _perform(() {
          _failedPage = null;
          return store.reload(target);
        });
    }
  }

  Future<void> _roomInfo() async {
    final room = chat;
    if (await showRoomInfo(context, store, room) == true &&
        mounted &&
        identical(room, chat)) {
      await showThreads(context, store, room, _switch);
    }
  }

  Future<void> _showOtherRequests() {
    final api = store.api;
    return showUpdatesSheet(
      context,
      store,
      _waitingElsewhere,
      feed: _homeFeed,
      open: (row) async {
        final thread = row.thread;
        if (!mounted || !identical(api, store.api) || thread == null) return;
        if (widget.openUpdate case final open?) return open(row);
        await openCardThread(
          context,
          store,
          chat,
          Conversation(row.id, thread, row.name, room: row.room),
          homeFeed: _homeFeed,
        );
      },
    );
  }

  /// Other chats waiting on the person's answer, for the chip over the
  /// newest rows.
  List<RosterUpdate> _waitingElsewhere() {
    if (!store.connected || store.viewingSearch) return const [];
    return Roster(
          store.bots,
          store.rooms,
          _homeFeed.last,
          requests: _homeFeed.openRequests,
          queued: store.queued,
          quiet: store.quietWaits,
        ).updates
        .where(
          (update) =>
              update.kind == UpdateKind.needsYou &&
              update.row.thread != null &&
              update.row.thread != chat.thread,
        )
        .toList();
  }

  /// The chip's height: one line of its label at the person's text size.
  double _chipHeight(BuildContext context) {
    final style = Theme.of(context).textTheme.labelLarge;
    final line =
        MediaQuery.textScalerOf(context).scale(style?.fontSize ?? 14) *
        (style?.height ?? 1.43);
    return max(40.0, line + 16);
  }

  Widget _otherRequests(List<RosterUpdate> updates, double height) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        onPressed: _showOtherRequests,
        // Raised and outlined like the name in the header, so it reads as
        // apart from the bubbles it floats over.
        style: TextButton.styleFrom(
          backgroundColor: scheme.surfaceContainerLow,
          side: BorderSide(color: scheme.outlineVariant),
          elevation: 2,
          shadowColor: scheme.shadow,
          fixedSize: Size.fromHeight(height),
          tapTargetSize: MaterialTapTargetSize.padded,
          visualDensity: VisualDensity.standard,
        ),
        icon: const Icon(Icons.notifications_active_outlined, size: 18),
        label: Text(
          tr(
            '다른 대화 ${updates.length}개가 답을 기다려요',
            updates.length == 1
                ? '1 other chat is waiting for your answer'
                : '${updates.length} other chats are waiting for your answer',
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  Future<void> _export() async {
    if (exporting) return;
    final target = chat;
    final format = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: Text(tr('마크다운으로 공유', 'Share as Markdown')),
              subtitle: Text(
                tr('읽기 좋은 대화 문서(.md)', 'An easy-to-read chat document (.md)'),
              ),
              onTap: () => Navigator.pop(sheet, 'markdown'),
            ),
            ListTile(
              leading: const Icon(Icons.code_outlined),
              title: Text(tr('JSON으로 공유', 'Share as JSON')),
              subtitle: Text(
                tr(
                  '메시지와 시간 정보가 담긴 데이터(.json)',
                  'Data with every message and its time (.json)',
                ),
              ),
              onTap: () => Navigator.pop(sheet, 'json'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || !identical(target, chat) || format == null || exporting) {
      return;
    }
    setState(() => exporting = true);
    try {
      final file = await store.export(target, format);
      if (!mounted || !identical(target, chat)) return;
      try {
        await shareDownload(file);
      } catch (_) {
        if (mounted) {
          notice(
            context,
            tr(
              '대화 파일을 받았어요. 공유 메뉴를 열지 못했어요.',
              "The chat export downloaded. The share menu did not open.",
            ),
          );
        }
      }
    } catch (failure) {
      if (mounted && identical(target, chat)) {
        notice(context, switch (failure) {
          ApiError(status: 401 || 403) => tr(
            '대화를 내보내려면 컴퓨터에서 OpenMausBot을 열어 주세요.',
            'Open OpenMausBot on your computer to export the chat.',
          ),
          ApiError() => tr(
            '대화를 내보내지 못했어요. 다시 시도해 주세요.',
            "Couldn't export the chat. Please try again.",
          ),
          _ => tr(
            '컴퓨터에 연결할 수 없어요. 컴퓨터가 켜져 있고 OpenMausBot이 실행 중인지 확인하세요.',
            "Can't reach your computer. Check that it's on and OpenMausBot is running.",
          ),
        });
      }
    } finally {
      if (mounted) setState(() => exporting = false);
    }
  }

  _HistoryPage? get _historyPage {
    if ((loading && focusing != null) ||
        !store.connected ||
        !identical(store.active, chat)) {
      return null;
    }
    final before = field(store.transcript.firstOrNull, 'id');
    return store.transcriptHasOlder && before != null
        ? (chat, store.viewingSearch, before)
        : null;
  }

  void _prefetchHistory() {
    final page = _historyPage;
    if (page == null || _paging != null || _failedPage == page) return;
    _paging = page;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        if (_historyPage == page) await store.older(page.$1);
      } catch (_) {
        if (mounted && _historyPage == page) _failedPage = page;
      } finally {
        if (mounted) setState(() => _paging = null);
      }
    });
  }

  void _returnToCurrentMessages() {
    _fade?.cancel();
    setState(() {
      focusing = highlighted = null;
      _failedPage = null;
    });
    store.endSearch();
    scroll.jumpToLatest();
  }

  Future<void> _edit(Json message) async {
    final original = editableText(message);
    final target = chat;
    final text = await askText(
      context,
      title: tr('메시지 수정', 'Edit message'),
      action: tr('수정해서 보내기', 'Send edit'),
      initial: original ?? '',
      maxLength: null,
      maxLines: 8,
    );
    if (!mounted ||
        !identical(chat, target) ||
        text == null ||
        text.isEmpty ||
        text == original?.trim()) {
      return;
    }
    await _perform(() => store.edit(target, field(message, 'id')!, text));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final task = store.taskFor(chat);
      final entry = store.entryFor(chat);
      final name = field(entry, 'name') ?? chat.title;
      final main = field(entry, 'mainThreadId');
      final threadName =
          !chat.room && main?.isNotEmpty == true && main != chat.thread
          ? namedTaskTitle(task) ??
                // A finished routine run is not in the list; it opens with
                // the routine's name.
                (task == null && chat.title != name
                    ? chat.title
                    : untitledThread)
          : null;
      final input = store.draftFor(chat);
      final busy = store.busy(chat);
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      final nameStyle = theme.textTheme.labelLarge;
      final threadStyle = theme.textTheme.labelSmall?.copyWith(
        color: scheme.onSurfaceVariant,
      );
      final scaler = MediaQuery.textScalerOf(context);
      final nameHeight =
          scaler.scale(nameStyle?.fontSize ?? 14) * (nameStyle?.height ?? 1.4);
      final threadHeight = threadName == null
          ? 0.0
          : scaler.scale(threadStyle?.fontSize ?? 11) *
                    (threadStyle?.height ?? 1.4) +
                2;
      final toolbarHeight = 76.0 + max(nameHeight, 18.0) + threadHeight;
      final topInset = toolbarHeight + MediaQuery.paddingOf(context).top;
      // While the newest page is on its way the saved copy is only a
      // placeholder, so the note waits for the load to fail or the phone to
      // be offline.
      final saved =
          identical(store.active, chat) && store.showingSavedChat && !loading;
      final warning = saved
          ? tr(
              '마지막으로 동기화한 대화를 보여요.',
              'Showing the last synced copy of this chat.',
            )
          : store.connectionWarning;
      return Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          forceMaterialTransparency: true,
          systemOverlayStyle: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarBrightness: scheme.brightness,
            statusBarIconBrightness: scheme.brightness == Brightness.dark
                ? Brightness.light
                : Brightness.dark,
          ),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          leading:
              widget.leading ??
              (Navigator.canPop(context)
                  ? Center(
                      child: BackButton(
                        style: IconButton.styleFrom(
                          backgroundColor: scheme.surfaceContainerLow,
                        ),
                      ),
                    )
                  : null),
          automaticallyImplyLeading: false,
          centerTitle: true,
          titleSpacing: 0,
          toolbarHeight: toolbarHeight,
          flexibleSpace: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    scheme.surface,
                    scheme.surface.withValues(alpha: .88),
                    scheme.surface.withValues(alpha: .54),
                    scheme.surface.withValues(alpha: 0),
                  ],
                  stops: const [0, .43, .78, 1],
                ),
              ),
              child: const SizedBox.expand(),
            ),
          ),
          title: Semantics(
            button: true,
            hint: chat.room
                ? tr('그룹 정보 열기', 'Open group info')
                : tr('에이전트 프로필 열기', 'Open agent profile'),
            value: busy ? tr('작업 중', 'Working') : null,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: chat.room
                    ? _roomInfo
                    : () => _openProfile(BotProfileTab.threads),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Stack(
                      children: [
                        ExcludeSemantics(
                          child: BotAvatar(
                            store: store,
                            item: entry ?? {'name': name},
                            room: chat.room,
                            size: 54,
                          ),
                        ),
                        if (busy)
                          Positioned(
                            right: 1,
                            bottom: 1,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: scheme.surface,
                                  width: 2,
                                ),
                              ),
                              child: const SizedBox.square(dimension: 11),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3,
                      ),
                      decoration: ShapeDecoration(
                        color: scheme.surfaceContainerLow,
                        shape: StadiumBorder(
                          side: BorderSide(color: scheme.outlineVariant),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  name,
                                  style: nameStyle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (threadName != null) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    threadName,
                                    style: threadStyle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 2),
                          const Icon(Icons.keyboard_arrow_down, size: 14),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            if (busy && store.viewingSearch)
              IconButton(
                onPressed: () => _perform(() => store.stop(chat)),
                icon: const Icon(Icons.stop_rounded),
                tooltip: tr('작업 중지', 'Stop task'),
              ),
            PopupMenuButton<String>(
              tooltip: tr('더 보기', 'More'),
              icon: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerLow,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.more_horiz, size: 20),
              ),
              onSelected: (action) => switch (action) {
                'threads' => showThreads(context, store, chat, _switch),
                'computer' => _chatTools(computer: true),
                'manage' => _chatTools(computer: false),
                _ => null,
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'threads',
                  child: Text(tr('스레드', 'Threads')),
                ),
                if (!chat.room)
                  PopupMenuItem(
                    value: 'computer',
                    child: Text(tr('컴퓨터·브라우저', 'Computer and browser')),
                  ),
                PopupMenuItem(
                  value: 'manage',
                  child: Text(tr('대화 관리', 'Manage chat')),
                ),
              ],
            ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 790),
            child: Column(
              children: [
                if (warning != null) ...[
                  SizedBox(height: topInset),
                  Material(
                    color: Theme.of(context).colorScheme.tertiaryContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(9),
                      child: Column(
                        children: [
                          Text(warning, textAlign: TextAlign.center),
                          if (store.nextRetryAt != null)
                            TextButton(
                              onPressed: store.retryConnection,
                              child: Text(tr('다시 연결', 'Reconnect')),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
                Expanded(
                  child: ListenableBuilder(
                    listenable: _homeFeed,
                    builder: (context, _) {
                      final waiting = _waitingElsewhere();
                      final chip = _chipHeight(context);
                      // The chip floats over the newest rows, so the list
                      // keeps room under them and its end stays above it.
                      final inset = waiting.isEmpty
                          ? 0.0
                          : max(chip, kMinInteractiveDimension) + 4;
                      _endInset = inset;
                      return Stack(
                        children: [
                          _transcript(
                            context,
                            busy,
                            warning == null ? topInset : 0,
                            inset,
                          ),
                          if (_awaitingPage)
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child: LinearProgressIndicator(
                                minHeight: 2,
                                backgroundColor: Colors.transparent,
                                semanticsLabel: tr(
                                  '대화를 불러오고 있어요',
                                  'Loading the chat',
                                ),
                              ),
                            ),
                          if (farFromLatest && !store.viewingSearch)
                            Positioned(
                              right: 14,
                              bottom: 10 + inset,
                              child: FloatingActionButton.small(
                                heroTag: null,
                                tooltip: tr('최신 메시지로', 'Jump to latest'),
                                onPressed: () =>
                                    unawaited(scroll.animateToLatest()),
                                child: const Icon(Icons.keyboard_arrow_down),
                              ),
                            ),
                          if (waiting.isNotEmpty)
                            Positioned(
                              left: 10,
                              right: 10,
                              bottom: 4,
                              child: _otherRequests(waiting, chip),
                            ),
                        ],
                      );
                    },
                  ),
                ),
                if (store.viewingSearch)
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: OutlinedButton.icon(
                        onPressed: _returnToCurrentMessages,
                        icon: const Icon(Icons.keyboard_arrow_down),
                        label: Text(
                          tr('최신 메시지로 돌아가기', 'Back to latest messages'),
                        ),
                      ),
                    ),
                  )
                else ...[
                  BotExchangeStrip(
                    store: store,
                    chat: chat,
                    api: store.connected ? store.api : null,
                    working: busy || task?['waitingForTeammates'] == true,
                  ),
                  Composer(
                    key: ObjectKey(input),
                    store: store,
                    chat: chat,
                    onCall: chat.room ? null : _call,
                    onWalkie: chat.room ? null : _walkie,
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );

  /// Whether the first page is still on its way, maybe behind the rows
  /// the phone already had.
  bool get _awaitingPage =>
      loading &&
      error == null &&
      (!identical(store.active, chat) ||
          store.transcript.isEmpty ||
          store.showingSavedChat);

  /// What the phone already knows of this chat while its first page loads:
  /// the copy kept offline, or else the newest line the home list showed.
  /// With neither the transcript draws placeholder bubbles.
  TranscriptPreview _known() {
    final saved = store.savedChat(chat.thread);
    if (saved != null && saved.rows.isNotEmpty) return saved;
    final last = _homeFeed.last[chat.thread];
    return (rows: [?last], leaf: null);
  }

  Widget _transcript(
    BuildContext context,
    bool busy,
    double topInset,
    double bottomInset,
  ) {
    final searching = store.viewingSearch;
    final opening =
        loading && (!identical(store.active, chat) || store.transcript.isEmpty);
    return TranscriptView(
      store: store,
      chat: chat,
      controller: scroll,
      topInset: topInset,
      bottomInset: bottomInset,
      preview: opening ? _known() : null,
      busy: busy,
      empty: Center(
        child: Padding(
          padding: EdgeInsets.fromLTRB(24, topInset + 24, 24, 24 + bottomInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                error ??
                    tr(
                      '메시지를 보내 대화를 시작해 보세요.',
                      'Send a message to start the chat.',
                    ),
                textAlign: TextAlign.center,
              ),
              if (error != null)
                TextButton(
                  onPressed: _start,
                  child: Text(tr('다시 시도', 'Retry')),
                ),
            ],
          ),
        ),
      ),
      historyFailed: _failedPage != null && _failedPage == _historyPage,
      onPrefetch: _prefetchHistory,
      onRetryHistory: () {
        if (_failedPage == null || _failedPage != _historyPage) return;
        _failedPage = null;
        _prefetchHistory();
      },
      focusKey: focusKey,
      focusMessage: focusing,
      highlighted: highlighted,
      onReply: searching
          ? null
          : (message) {
              final input = store.draftFor(chat);
              if (!input.sending) input.setReply(message);
            },
      onEdit: searching ? null : _edit,
    );
  }
}
