import 'dart:async';
import 'dart:math' show min;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, ScrollDirection;

import '../app_language.dart';
import '../home/roster.dart' show pendingRequest;
import '../notifications.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'cards.dart';
import 'message_row.dart';
import 'narration.dart';
import 'swipe_reply.dart';
import 'transcript.dart';
import 'transcript_scroll.dart';
import 'turn_fold.dart';

/// The readable rows and their positions within a message snapshot.
class _TranscriptLayout {
  _TranscriptLayout(List<Json> messages, String? leaf, bool room, bool busy)
    : index = TranscriptIndex(messages) {
    final branch = index.branch(leaf);
    narration = Narration(branch, busy: busy);
    List<Json>? run;
    for (final message in branch) {
      if (!TranscriptCards.showsMessage(message, room: room) ||
          narration.leavesOut(message)) {
        continue;
      }
      // A finished turn's in-between messages sit behind its first one.
      if (narration.folds.containsKey(message['id'])) {
        run = null;
        rows.add(message);
        continue;
      }
      // Changes that applied on their own in a row share their first row.
      if (message['id'] != null && TranscriptCards.folds(message)) {
        if (run != null) {
          run.add(message);
          continue;
        }
        run = runs[message['id']] = [message];
      } else {
        run = null;
      }
      rows.add(message);
    }
    for (final (index, row) in rows.indexed) {
      positions[row['id']] = rows.length - 1 - index;
      // A fold keeps its place and state when older pages bring the
      // turn's start, and with it a new first message.
      final fold = narration.folds[row['id']];
      if (fold != null) positions[foldKey(fold)] = rows.length - 1 - index;
    }
  }

  static String foldKey(TurnFold fold) => 'turn:${fold.turn}';

  final TranscriptIndex index;
  late final Narration narration;
  final rows = <Json>[];
  final positions = <Object?, int>{};

  /// Folded runs by the id of the row that shows them.
  final runs = <Object?, List<Json>>{};

  /// The latest message a row stands for.
  Json last(Json row) =>
      runs[row['id']]?.last ?? narration.folds[row['id']]?.items.last ?? row;
}

/// Rows already on the phone, shown while a chat's first page loads.
typedef TranscriptPreview = ({List<Json> rows, String? leaf});

/// Renders the loaded transcript. ChatPage owns paging and navigation.
class TranscriptView extends StatefulWidget {
  const TranscriptView({
    super.key,
    required this.store,
    required this.chat,
    required this.controller,
    required this.topInset,
    required this.busy,
    required this.empty,
    required this.historyFailed,
    required this.onPrefetch,
    required this.onRetryHistory,
    required this.focusKey,
    this.bottomInset = 0,
    this.preview,
    this.focusMessage,
    this.highlighted,
    this.onReply,
    this.onEdit,
  });

  final Workspace store;
  final Conversation chat;
  final TranscriptScroll controller;
  final double topInset;

  /// Room under the newest row for what floats over the bottom of the list.
  final double bottomInset;

  /// While the first page loads: what the phone already knows of the chat,
  /// laid out like the page that replaces it so nothing jumps. With no rows
  /// it shows [TranscriptSkeleton]. Null shows the loaded transcript.
  final TranscriptPreview? preview;
  final bool busy;
  final Widget empty;
  final bool historyFailed;
  final VoidCallback onPrefetch;
  final VoidCallback onRetryHistory;
  final GlobalKey focusKey;
  final String? focusMessage;
  final String? highlighted;
  final ValueChanged<Json>? onReply;
  final ValueChanged<Json>? onEdit;

  @override
  State<TranscriptView> createState() => _TranscriptViewState();
}

class _TranscriptViewState extends State<TranscriptView>
    with WidgetsBindingObserver {
  static const _historyLookAhead = 480.0;
  static const _anchorKey = ValueKey('transcript-anchor');
  static const _tailKey = ValueKey('transcript-live-tail');

  (List<Json>, String?, bool, bool)? _source;
  late _TranscriptLayout _layout;
  (Workspace, Conversation, List<Json>)? _cardSource;
  late TranscriptCards _cards;

  /// The newest row when the chat opened: the list grows downwards from it.
  Object? _anchor;
  (bool, String, String, bool)? _anchorScope;

  (bool, String, String, Object?)? _liveScope;
  Object _liveRun = Object();
  String? _liveTurn;
  bool _liveOpen = false;

  final _questionRows = <String, GlobalKey>{};
  final _readQuestions = <String>{};
  (String, String)? _readScope;
  _TranscriptLayout? _readLatest;
  bool _readScheduled = false;
  StreamSubscription<Json>? _noticeFrames;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_scheduleRead);
    _listenForNotices();
  }

  @override
  void didUpdateWidget(TranscriptView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_scheduleRead);
      widget.controller.addListener(_scheduleRead);
    }
    if (oldWidget.store != widget.store) {
      unawaited(_noticeFrames?.cancel());
      _listenForNotices();
    }
  }

  void _listenForNotices() {
    _noticeFrames = widget.store.frames.listen((frame) {
      final notice = object(frame['notification']);
      if (frame['kind'] == 'notify' &&
          notice?['threadId'] == widget.chat.thread) {
        // A reply notification can arrive just after its message was drawn.
        _readLatest = null;
        _scheduleRead();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _readLatest = null;
      _scheduleRead();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_scheduleRead);
    unawaited(_noticeFrames?.cancel());
    super.dispose();
  }

  void _scheduleRead() {
    if (_readScheduled || !mounted) return;
    _readScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _readScheduled = false;
      if (mounted) _dismissVisibleNotices();
    });
    binding.ensureVisualUpdate();
  }

  void _dismissVisibleNotices() {
    final store = widget.store;
    final origin = store.current?.origin.toString();
    if (origin == null ||
        widget.preview != null ||
        store.showingSavedChat ||
        store.viewingSearch ||
        !identical(store.active, widget.chat) ||
        ModalRoute.of(context)?.isCurrent == false ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        !widget.controller.hasClients) {
      return;
    }
    final scope = (origin, widget.chat.thread);
    if (_readScope != scope) {
      _readScope = scope;
      _readLatest = null;
      _readQuestions.clear();
    }
    final latest = _layout.rows.isNotEmpty && widget.controller.fromLatest <= 1;
    final readChat = latest && _readLatest != _layout;
    _readLatest = latest ? _layout : null;

    final questions = <String>{};
    for (final entry in _questionRows.entries) {
      if (_readQuestions.contains(entry.key)) continue;
      final row = entry.value.currentContext?.findRenderObject();
      if (row is! RenderBox || !row.hasSize || !row.attached) continue;
      final viewport = RenderAbstractViewport.maybeOf(row);
      if (viewport == null) continue;
      final area = viewport.paintBounds;
      final readable = Rect.fromLTRB(
        area.left,
        area.top + widget.topInset,
        area.right,
        area.bottom - widget.bottomInset,
      );
      final bounds = MatrixUtils.transformRect(
        row.getTransformTo(viewport),
        row.paintBounds,
      );
      final shown = bounds.intersect(readable);
      if (shown.width > 0 &&
          shown.height >= min(24, bounds.height) &&
          shown.height > 0) {
        questions.add(entry.key);
      }
    }
    if (!readChat && questions.isEmpty) return;
    _readQuestions.addAll(questions);
    unawaited(
      LiveNotifications.dismissRead(
        origin,
        widget.chat.thread,
        chat: readChat,
        questions: questions,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final chat = widget.chat;
    final preview = widget.preview;
    final source = preview == null
        ? (store.transcript, store.visibleLeaf, chat.room, widget.busy)
        : (preview.rows, preview.leaf, chat.room, widget.busy);
    if (source != _source) {
      _source = source;
      _layout = _TranscriptLayout(source.$1, source.$2, source.$3, source.$4);
    }
    final layout = _layout;
    final rows = layout.rows;
    _questionRows.removeWhere((id, _) => !layout.positions.containsKey(id));
    if (ModalRoute.isCurrentOf(context) != false) _scheduleRead();
    if (preview != null && rows.isEmpty) {
      return TranscriptSkeleton(
        topInset: widget.topInset,
        bottomInset: widget.bottomInset,
      );
    }
    final streaming = store.streaming[chat.thread] ?? '';
    final working = layout.narration.working;
    if (preview == null && !store.viewingSearch) {
      final liveScope = (
        chat.room,
        chat.id,
        chat.thread,
        layout.narration.latestUserId,
      );
      if (_liveScope != liveScope ||
          (_liveTurn != null && working != null && _liveTurn != working.turn)) {
        _liveScope = liveScope;
        _liveRun = Object();
        _liveTurn = null;
        _liveOpen = false;
      }
      _liveTurn ??= working?.turn;
    }
    final waitingForReply =
        widget.busy && pendingRequest(rows.lastOrNull) == null;
    final live =
        !store.viewingSearch && (waitingForReply || streaming.isNotEmpty);
    final tail = live ? 1 : 0;
    final reasoning = waitingForReply ? store.reasoning[chat.thread] : null;
    final hasOlder = preview == null && store.transcriptHasOlder;
    if (rows.isEmpty && !live && !hasOlder) return widget.empty;
    final cardSource = (store, chat, store.messages);
    if (cardSource != _cardSource) {
      _cardSource = cardSource;
      _cards = TranscriptCards(store, chat);
    }
    final cards = _cards;
    final gap = rowGap(context);
    // Rows that arrive after the anchored one, and the live tail, grow the
    // list downwards from it, so a list scrolled back holds still.
    final scope = (chat.room, chat.id, chat.thread, store.viewingSearch);
    if (scope != _anchorScope || !layout.positions.containsKey(_anchor)) {
      _anchorScope = scope;
      _anchor = rows.lastOrNull?['id'];
    }
    final anchor = switch (layout.positions[_anchor]) {
      final distance? => rows.length - 1 - distance,
      null => -1,
    };
    final newer = rows.length - 1 - anchor;
    widget.controller.rowsBelowAnchor = newer > 0;
    int? rowOf(Key key) {
      final distance = key is ValueKey ? layout.positions[key.value] : null;
      return distance == null ? null : rows.length - 1 - distance;
    }

    final list = NotificationListener<Notification>(
      onNotification: (notification) {
        if (notification is ScrollMetricsNotification &&
            notification.depth == 0) {
          _scheduleRead();
        }
        if (notification is UserScrollNotification &&
            notification.depth == 0 &&
            widget.historyFailed &&
            notification.direction == ScrollDirection.reverse &&
            notification.metrics.extentAfter <= _historyLookAhead) {
          widget.onRetryHistory();
        }
        return false;
      },
      child: CustomScrollView(
        controller: widget.controller,
        reverse: true,
        center: _anchorKey,
        cacheExtent: _historyLookAhead,
        physics: hasOlder ? const AlwaysScrollableScrollPhysics() : null,
        slivers: [
          SliverToBoxAdapter(child: SizedBox(height: 10 + widget.bottomInset)),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  if (index == newer) {
                    return Padding(
                      key: _tailKey,
                      padding: EdgeInsets.only(bottom: gap),
                      child: waitingForReply
                          ? _workingTail(layout, working, reasoning, streaming)
                          : LiveTail(streaming: streaming),
                    );
                  }
                  return _row(context, layout, cards, anchor + 1 + index, gap);
                },
                childCount: newer + tail,
                // Preserve state in cards when rows arrive or leave.
                findChildIndexCallback: (key) {
                  if (key == _tailKey) return live ? newer : null;
                  final row = rowOf(key);
                  return row != null && row > anchor ? row - anchor - 1 : null;
                },
              ),
            ),
          ),
          SliverPadding(
            key: _anchorKey,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final position = anchor - index;
                  if (position < 0) {
                    widget.onPrefetch();
                    return widget.historyFailed
                        ? Center(
                            child: Text(
                              tr(
                                '이전 메시지를 불러올 수 없어요.',
                                "Can't load earlier messages.",
                              ),
                            ),
                          )
                        : const SizedBox(height: 1);
                  }
                  return _row(context, layout, cards, position, gap);
                },
                childCount: anchor + 1 + (hasOlder ? 1 : 0),
                findChildIndexCallback: (key) {
                  final row = rowOf(key);
                  return row != null && row <= anchor ? anchor - row : null;
                },
              ),
            ),
          ),
          SliverToBoxAdapter(child: SizedBox(height: widget.topInset + 10)),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) => TranscriptWidth(
        width: constraints.maxWidth,
        // A preview only holds the place of the page about to load, so its
        // cards and menus wait for the real rows.
        child: IgnorePointer(ignoring: preview != null, child: list),
      ),
    );
  }

  Widget _row(
    BuildContext context,
    _TranscriptLayout layout,
    TranscriptCards cards,
    int position,
    double gap,
  ) {
    final rows = layout.rows;
    final message = rows[position];
    final previous = position > 0 ? layout.last(rows[position - 1]) : null;
    final next = rows.elementAtOrNull(position + 1);
    final run = layout.runs[message['id']];
    final folds = layout.narration.folds;
    final turn = folds[message['id']];
    final showTime = showsTime(previous, message);
    final joinsPrevious =
        turn == null &&
        previous != null &&
        !folds.containsKey(rows[position - 1]['id']) &&
        !showTime &&
        _sameSender(previous, message);
    final joinsNext =
        turn == null &&
        next != null &&
        !folds.containsKey(next['id']) &&
        !showsTime(layout.last(message), next) &&
        _sameSender(message, next);
    final reply = widget.onReply;
    final focus = widget.focusMessage;
    final focused =
        focus != null &&
        (message['id'] == focus ||
            (run?.any((m) => m['id'] == focus) ?? false) ||
            (turn?.items.any((m) => m['id'] == focus) ?? false));
    final card = turn != null
        ? _turn(layout, turn, open: focused)
        : run == null
        ? cards.build(message)
        : cards.fold(run, open: focused && run.length > 1);
    final row = card == null
        ? MessageRow(
            store: widget.store,
            chat: widget.chat,
            message: message,
            index: layout.index,
            showTime: showTime,
            showName: widget.chat.room && !joinsPrevious,
            joinsPrevious: joinsPrevious,
            joinsNext: joinsNext,
            onReply: widget.onReply,
            onEdit: widget.onEdit,
          )
        // Cards keep the full width of a phone and stop at the bubbles'
        // width on a wider pane, on the bots' side.
        : _cardWidth(card);
    final child = card == null && reply != null && message['id'] != null
        ? SwipeToReply(onReply: () => reply(message), child: row)
        : row;
    final id = field(message, 'id');
    final question =
        id != null && object(message['card'])?['requestType'] == 'question';
    return Padding(
      key: focused
          ? widget.focusKey
          : ValueKey(
              turn != null ? _TranscriptLayout.foldKey(turn) : message['id'],
            ),
      padding: EdgeInsets.only(bottom: joinsNext ? 2 : gap),
      child: Spotlight(
        lit: focused && widget.highlighted != null,
        child: question
            ? KeyedSubtree(
                key: _questionRows.putIfAbsent(id, GlobalKey.new),
                child: child,
              )
            : child,
      ),
    );
  }

  Widget _cardWidth(Widget child) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: maxRowWidth),
      child: SizedBox(width: double.infinity, child: child),
    ),
  );

  Widget _workingTail(
    _TranscriptLayout layout,
    TurnFold? turn,
    String? reasoning,
    String streaming,
  ) {
    final items = turn?.items ?? const <Json>[];
    final liveText = [
      if (reasoning != null && reasoning.trim().isNotEmpty) reasoning,
      if (streaming.trim().isNotEmpty) streaming,
    ];
    if (items.isEmpty && liveText.isEmpty) return const LiveTail(streaming: '');

    final status =
        statusLine(streaming) ??
        (reasoning != null && reasoning.trim().isNotEmpty
            ? tr('생각 중이에요…', 'Thinking…')
            : layout.narration.latest ?? tr('작업 중이에요…', 'Working…'));
    final more =
        turn != null &&
        !turn.whole &&
        widget.preview == null &&
        widget.store.transcriptHasOlder;
    return _cardWidth(
      TurnFoldCard(
        key: ObjectKey(_liveRun),
        label: status,
        itemCount: items.length + liveText.length,
        working: true,
        open: _liveOpen,
        onExpansionChanged: (open) => _liveOpen = open,
        onLoadStart: more
            ? () => widget.store.olderUntilTurnStart(widget.chat, turn.turn)
            : null,
        itemBuilder: (context, index) => index < items.length
            ? _turnMessage(layout, items, index)
            : LiveTail(streaming: liveText[index - items.length]),
      ),
    );
  }

  /// A finished turn's in-between messages behind one "Worked for" line,
  /// opening to a small chat of all of them.
  Widget _turn(_TranscriptLayout layout, TurnFold turn, {required bool open}) {
    final store = widget.store;
    final chat = widget.chat;
    final more =
        !turn.whole && widget.preview == null && store.transcriptHasOlder;
    final wasLive = _liveTurn == turn.turn && !store.viewingSearch;
    return TurnFoldCard(
      key: ValueKey('turn:${chat.thread}:${turn.turn}'),
      label: workedLabel(turn.elapsed),
      itemCount: turn.items.length,
      open: open || (wasLive && _liveOpen),
      onExpansionChanged: wasLive ? (open) => _liveOpen = open : null,
      onLoadStart: more
          ? () => store.olderUntilTurnStart(chat, turn.turn)
          : null,
      itemBuilder: (context, index) => _turnMessage(layout, turn.items, index),
    );
  }

  Widget _turnMessage(_TranscriptLayout layout, List<Json> items, int index) {
    final item = items[index];
    final previous = index > 0 ? items[index - 1] : null;
    final next = items.elementAtOrNull(index + 1);
    final time = previous != null && showsTime(previous, item);
    return MessageRow(
      store: widget.store,
      chat: widget.chat,
      message: item,
      index: layout.index,
      showTime: time,
      showName: false,
      joinsPrevious: previous != null && !time,
      joinsNext: next != null && !showsTime(item, next),
    );
  }
}

/// Stand-in bubbles for a chat with nothing on the phone yet, laid out like
/// the transcript that replaces them.
class TranscriptSkeleton extends StatelessWidget {
  const TranscriptSkeleton({
    super.key,
    required this.topInset,
    this.bottomInset = 0,
  });

  final double topInset;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final theirs = bubbleColors(context, false).fill;
    final mine = Color.alphaBlend(
      bubbleColors(context, true).fill.withValues(alpha: .18),
      theirs,
    );
    final gap = rowGap(context);
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = min(constraints.maxWidth * .87, maxRowWidth);
          Widget bubble(double share, double height, {bool own = false}) =>
              Align(
                alignment: own
                    ? AlignmentDirectional.centerEnd
                    : AlignmentDirectional.centerStart,
                child: Container(
                  width: width * share,
                  height: height,
                  decoration: BoxDecoration(
                    color: own ? mine : theirs,
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
              );
          // Reversed like the transcript, so the newest sits at the bottom
          // and a short screen clips the oldest.
          return ListView(
            reverse: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              12,
              topInset + 10,
              12,
              10 + bottomInset,
            ),
            children: [
              Padding(
                padding: EdgeInsets.only(bottom: gap),
                child: bubble(.76, 64),
              ),
              Padding(
                padding: EdgeInsets.only(bottom: gap),
                child: bubble(.4, 40, own: true),
              ),
              Padding(
                padding: EdgeInsets.only(bottom: gap),
                child: bubble(.62, 40),
              ),
            ],
          );
        },
      ),
    );
  }
}

bool _sameSender(Json a, Json b) {
  if ((a['kind'] ?? 'text') != 'text' ||
      (b['kind'] ?? 'text') != 'text' ||
      object(a['signIn']) != null ||
      object(b['signIn']) != null ||
      a['role'] != b['role']) {
    return false;
  }
  final first = object(a['from']);
  final second = object(b['from']);
  final firstId = field(first, 'botId');
  final secondId = field(second, 'botId');
  return firstId != null || secondId != null
      ? firstId == secondId
      : field(first, 'name') == field(second, 'name');
}
