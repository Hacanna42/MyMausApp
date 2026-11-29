import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// Cards in rows of [CardBoard.columns]. A card that can move is picked up
/// by a long press: let go at once and [CardBoard.onHold] runs (its menu);
/// drag it, or keep holding, and arranging starts. While arranging, the
/// cards that can move wiggle, the held one follows the finger and the
/// others slide aside, the way app icons move on an iPhone home screen.
class CardBoard extends StatefulWidget {
  const CardBoard({
    super.key,
    required this.ids,
    required this.columns,
    required this.radius,
    required this.cardHeight,
    required this.wraps,
    required this.card,
    this.canMove,
    this.arranging = false,
    this.onArrange,
    this.onHold,
    this.onReorder,
    this.bottomInset = 0,
  });

  final List<String> ids;
  final int columns;

  /// The cards' corner radius, for the shadow of a held one.
  final double radius;

  /// A card's height, taller when its row needs [twoLines].
  final double Function(bool twoLines) cardHeight;

  /// Whether card [id] needs a second line on a card [width] wide.
  final bool Function(String id, double width) wraps;
  final Widget Function(String id, bool twoLines) card;

  /// Whether a long press picks card [id] up. Null: none can move.
  final bool Function(String id)? canMove;
  final bool arranging;

  /// A held card was dragged or held still long enough to start arranging.
  final VoidCallback? onArrange;

  /// A held card was let go before arranging started.
  final ValueChanged<String>? onHold;

  /// A card was dropped where it changes the order.
  final ValueChanged<List<String>>? onReorder;

  /// What covers the bottom of the scroll view (a floating bar), so a card
  /// held just above it already scrolls the list.
  final double bottomInset;

  @override
  State<CardBoard> createState() => _CardBoardState();
}

class _Layout {
  const _Layout(this.slots, this.twoLines, this.rowTops, this.height);
  final Map<String, Rect> slots;
  final Map<String, bool> twoLines;
  final List<double> rowTops;
  final double height;
}

/// A long press that picks a card up sooner, for a board already arranging.
class _QuickPress extends LongPressGestureRecognizer {
  _QuickPress() : super(duration: const Duration(milliseconds: 180));
}

class _CardBoardState extends State<CardBoard>
    with SingleTickerProviderStateMixin {
  static const _side = 16.0;
  static const _gap = 12.0;
  static const _rowPadding = 6.0;

  /// Holding a lifted card this long without moving starts arranging.
  static const _holdToArrange = Duration(milliseconds: 600);
  static const _edge = 72.0;

  _Layout? _last;
  String? _held;

  /// The card painted over the others: the held one, then the one settling.
  String? _top;
  List<String>? _order;
  Offset _finger = Offset.zero;
  Offset _grab = Offset.zero;
  Offset _start = Offset.zero;
  Offset _global = Offset.zero;
  bool _arranged = false;
  bool _quick = false;
  double _speed = 0;

  /// The last finger down on the board, and the one holding the card.
  int? _pointer;
  int? _holder;
  Timer? _holding;
  late final Ticker _scroller;

  /// The width and columns last laid out: a new grid moves its cards at
  /// once, only a new order slides them.
  (double, int)? _grid;

  @override
  void initState() {
    super.initState();
    _scroller = createTicker(_tickScroll);
  }

  @override
  void didUpdateWidget(CardBoard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final order = _order;
    if (order == null) return;
    final ids = widget.ids.toSet();
    final kept = [
      for (final id in order)
        if (ids.contains(id)) id,
    ];
    _order = [
      ...kept,
      for (final id in widget.ids)
        if (!kept.contains(id)) id,
    ];
    // The held bot is gone: nothing is left to drop.
    if (!ids.contains(_held)) _release();
  }

  @override
  void dispose() {
    _holding?.cancel();
    _scroller.dispose();
    super.dispose();
  }

  void _release() {
    _holding?.cancel();
    _scroller.stop();
    _held = null;
    _holder = null;
    _order = null;
  }

  _Layout _layout(List<String> order, double width, TextDirection direction) {
    final columns = widget.columns;
    final cell = max(0.0, (width - 2 * _side - _gap * (columns - 1)) / columns);
    final slots = <String, Rect>{};
    final twoLines = <String, bool>{};
    final rowTops = <double>[];
    var y = 0.0;
    for (var start = 0; start < order.length; start += columns) {
      final row = order.sublist(start, min(start + columns, order.length));
      // One wrapped description gives the whole row a second line, so the
      // cards beside it stay the same height.
      final wraps = row.any((id) => widget.wraps(id, cell));
      final height = widget.cardHeight(wraps);
      rowTops.add(y);
      for (final (i, id) in row.indexed) {
        final offset = _side + i * (cell + _gap);
        slots[id] = Rect.fromLTWH(
          direction == TextDirection.rtl ? width - offset - cell : offset,
          y + _rowPadding,
          cell,
          height,
        );
        twoLines[id] = wraps;
      }
      y += height + 2 * _rowPadding;
    }
    return _Layout(slots, twoLines, rowTops, y);
  }

  /// Where in [order] a card dropped at [point] goes, or null off the board.
  int? _indexAt(Offset point, _Layout layout, int count, double width) {
    if (point.dy < 0 || point.dy > layout.height || layout.rowTops.isEmpty) {
      return null;
    }
    final row = layout.rowTops.lastIndexWhere((top) => point.dy >= top);
    final cell =
        (width - 2 * _side - _gap * (widget.columns - 1)) / widget.columns;
    final along = Directionality.of(context) == TextDirection.rtl
        ? width - point.dx
        : point.dx;
    final column = ((along - _side + _gap / 2) / (cell + _gap)).floor().clamp(
      0,
      widget.columns - 1,
    );
    return min(row * widget.columns + column, count - 1);
  }

  RenderBox? get _box => context.findRenderObject() as RenderBox?;

  void _lift(String id, LongPressStartDetails details) {
    final box = _box;
    final slot = _last?.slots[id];
    if (box == null || slot == null) return;
    final local = box.globalToLocal(details.globalPosition);
    HapticFeedback.mediumImpact();
    setState(() {
      _held = id;
      _top = id;
      _order = [...widget.ids];
      _finger = local;
      _grab = local - slot.topLeft;
      _start = details.globalPosition;
      _global = details.globalPosition;
      _arranged = widget.arranging;
      _quick = widget.arranging;
      _holder = _pointer;
    });
    _holding?.cancel();
    if (!_arranged) _holding = Timer(_holdToArrange, _arrange);
  }

  void _arrange() {
    _holding?.cancel();
    if (_held == null || _arranged) return;
    _arranged = true;
    HapticFeedback.selectionClick();
    widget.onArrange?.call();
  }

  void _move(LongPressMoveUpdateDetails details) {
    if (_held == null) return;
    _global = details.globalPosition;
    if (!_arranged && (_global - _start).distance > kTouchSlop) _arrange();
    _follow();
    _scrollNearEdges();
  }

  void _follow() {
    final box = _box;
    final layout = _last;
    final order = _order;
    final held = _held;
    if (box == null || layout == null || order == null || held == null) {
      return;
    }
    final local = box.globalToLocal(_global);
    var next = order;
    if (_arranged) {
      final index = _indexAt(local, layout, order.length, box.size.width);
      if (index != null && index != order.indexOf(held)) {
        next = [...order]
          ..remove(held)
          ..insert(index, held);
        HapticFeedback.selectionClick();
      }
    }
    setState(() {
      _finger = local;
      _order = next;
    });
  }

  void _scrollNearEdges() {
    final scrollable = Scrollable.maybeOf(context);
    final view = scrollable?.context.findRenderObject() as RenderBox?;
    if (!_arranged || view == null || !view.hasSize) {
      _speed = 0;
    } else {
      final top = view.localToGlobal(Offset.zero).dy;
      final bottom = top + view.size.height - widget.bottomInset;
      final y = _global.dy;
      _speed = y < top + _edge
          ? -(top + _edge - y).clamp(0.0, _edge) / _edge
          : y > bottom - _edge
          ? (y - bottom + _edge).clamp(0.0, _edge) / _edge
          : 0;
    }
    if (_speed == 0) {
      _scroller.stop();
    } else if (!_scroller.isActive) {
      _scroller.start();
    }
  }

  void _tickScroll(Duration _) {
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null || _held == null) {
      _scroller.stop();
      return;
    }
    final next = (position.pixels + _speed * 14).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels) return;
    position.jumpTo(next);
    // The board moves in the next layout; follow the finger after it.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) _follow();
    });
  }

  /// A rebuild mid-drag can take the recognizer that lifted the card with
  /// it; the finger that held it still drops it when it lifts.
  void _lifted(int pointer, {required bool drop}) {
    if (pointer != _holder) return;
    scheduleMicrotask(() {
      if (mounted && _held != null && _holder == pointer) _end(drop: drop);
    });
  }

  void _end({bool drop = true}) {
    final held = _held;
    final order = _order;
    if (held == null || order == null) return;
    final arranged = _arranged;
    setState(_release);
    if (!drop) return;
    if (!arranged) {
      widget.onHold?.call(held);
    } else if (!listEquals(order, widget.ids)) {
      widget.onReorder?.call(order);
    }
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final quick = _held == null ? widget.arranging : _quick;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final grid = (width, widget.columns);
        final regrid = grid != _grid;
        _grid = grid;
        final order = _order ?? widget.ids;
        final layout = _last = _layout(
          order,
          width,
          Directionality.of(context),
        );
        final painted = [
          for (final id in order)
            if (id != _top) id,
          if (order.contains(_top)) _top!,
        ];
        return Listener(
          onPointerDown: (event) => _pointer = event.pointer,
          onPointerUp: (event) => _lifted(event.pointer, drop: true),
          onPointerCancel: (event) => _lifted(event.pointer, drop: false),
          child: SizedBox(
            height: layout.height,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                for (final id in painted)
                  _positioned(id, layout, still: still || regrid, quick: quick),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _positioned(
    String id,
    _Layout layout, {
    required bool still,
    required bool quick,
  }) {
    final slot = layout.slots[id]!;
    final held = id == _held;
    // A held card may leave the board only by half its height, so the
    // sections after it never cover it.
    final rect = held
        ? Rect.fromLTWH(
            _finger.dx - _grab.dx,
            (_finger.dy - _grab.dy).clamp(
              -slot.height / 2,
              max(-slot.height / 2, layout.height - slot.height / 2),
            ),
            slot.width,
            slot.height,
          )
        : slot;
    Widget card = widget.card(id, layout.twoLines[id]!);
    // A held card keeps its recognizer even if it stops being movable (the
    // link dropping, say) until the finger lifts.
    if (held || widget.canMove?.call(id) == true) {
      card = RawGestureDetector(
        excludeFromSemantics: true,
        gestures: {
          if (quick)
            _QuickPress: GestureRecognizerFactoryWithHandlers<_QuickPress>(
              _QuickPress.new,
              (press) => _handle(press, id),
            )
          else
            LongPressGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  LongPressGestureRecognizer
                >(
                  LongPressGestureRecognizer.new,
                  (press) => _handle(press, id),
                ),
        },
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.radius),
            boxShadow: held
                ? const [
                    BoxShadow(
                      color: Color(0x33000000),
                      blurRadius: 18,
                      offset: Offset(0, 8),
                    ),
                  ]
                : const [],
          ),
          child: AnimatedScale(
            scale: held ? 1.06 : 1,
            duration: still ? Duration.zero : const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            child: _Wiggle(
              active: widget.arranging && !held && !still,
              seed: id.hashCode,
              child: card,
            ),
          ),
        ),
      );
    }
    // Only the place slides; the size follows the grid at once, so a card's
    // content never squeezes into a smaller one on the way.
    return AnimatedPositioned(
      key: ValueKey(id),
      duration: held || still
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      left: rect.left,
      top: rect.top,
      child: SizedBox(width: rect.width, height: rect.height, child: card),
    );
  }

  void _handle(LongPressGestureRecognizer press, String id) {
    press
      ..onLongPressStart = ((details) => _lift(id, details))
      ..onLongPressMoveUpdate = _move
      ..onLongPressEnd = ((_) => _end())
      ..onLongPressCancel = (() => _end(drop: false));
  }
}

/// A card rocking a little to show it can move.
class _Wiggle extends StatefulWidget {
  const _Wiggle({
    required this.active,
    required this.seed,
    required this.child,
  });

  final bool active;
  final int seed;
  final Widget child;

  @override
  State<_Wiggle> createState() => _WiggleState();
}

class _WiggleState extends State<_Wiggle> with SingleTickerProviderStateMixin {
  static const _angle = 1.4 * pi / 180;

  // Each card rocks at its own pace and phase, so they don't move as one.
  late final _rock = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: 125 + widget.seed.abs() % 30),
  );

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(_Wiggle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active != oldWidget.active) _sync();
  }

  void _sync() {
    if (widget.active) {
      _rock
        ..value = (widget.seed.abs() % 100) / 100
        ..repeat(reverse: true);
    } else {
      _rock
        ..stop()
        ..value = .5;
    }
  }

  @override
  void dispose() {
    _rock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _rock,
    child: widget.child,
    builder: (context, child) {
      final swing = Curves.easeInOut.transform(_rock.value) * 2 - 1;
      final direction = widget.seed.isEven ? 1 : -1;
      return Transform.rotate(
        angle: widget.active ? direction * swing * _angle : 0,
        child: child,
      );
    },
  );
}
