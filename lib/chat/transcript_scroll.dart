import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/widgets.dart';

/// Scrolls a transcript whose newest row rests on the bottom edge at
/// [ScrollPosition.minScrollExtent].
///
/// Rows that arrive under the anchored row, and the live tail under them,
/// grow the list downwards past that edge, so what the person reads stays
/// where it is while a bot works. A list resting on its newest row follows
/// what arrives; one scrolled back stays put.
class TranscriptScroll extends ScrollController {
  /// Whether anything sits under the anchored row besides the live tail.
  /// Without, a list shorter than the screen has nothing past its newest row.
  bool rowsBelowAnchor = false;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _TranscriptPosition(
    this,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );

  /// How far the list is scrolled back from its newest row.
  double get fromLatest =>
      hasClients ? position.pixels - position.minScrollExtent : 0;

  void jumpToLatest() {
    if (!hasClients) return;
    final position = this.position as _TranscriptPosition;
    position.atLatest = true;
    position.jumpTo(position.minScrollExtent);
  }

  Future<void> animateToLatest() async {
    if (!hasClients) return;
    await animateTo(
      position.minScrollExtent,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
    // Rows that arrived on the way moved the bottom further down.
    if (hasClients && (position as _TranscriptPosition).atLatest) return;
    jumpToLatest();
  }
}

class _TranscriptPosition extends ScrollPositionWithSingleContext {
  _TranscriptPosition(
    this.owner, {
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  final TranscriptScroll owner;
  bool atLatest = true;

  void _track() => atLatest = pixels <= minScrollExtent + 1;

  @override
  void absorb(ScrollPosition other) {
    super.absorb(other);
    if (other is _TranscriptPosition) atLatest = other.atLatest;
  }

  @override
  double setPixels(double newPixels) {
    final overscroll = super.setPixels(newPixels);
    _track();
    return overscroll;
  }

  @override
  void forcePixels(double value) {
    super.forcePixels(value);
    _track();
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    // Lay the list out again with its newest row on the bottom edge.
    if (atLatest &&
        (pixels - minScrollExtent).abs() > precisionErrorTolerance) {
      correctPixels(minScrollExtent);
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }

  @override
  void goBallistic(double velocity) {
    // Above a short chat's newest row lies only empty screen: let go there
    // and the list settles back onto that row.
    final tolerance = physics.toleranceFor(this);
    if (!owner.rowsBelowAnchor &&
        maxScrollExtent <= 0 &&
        pixels > minScrollExtent + tolerance.distance) {
      beginActivity(
        BallisticScrollActivity(
          this,
          ScrollSpringSimulation(
            physics.spring,
            pixels,
            minScrollExtent,
            velocity,
            tolerance: tolerance,
          ),
          context.vsync,
          shouldIgnorePointer,
        ),
      );
      return;
    }
    super.goBallistic(velocity);
  }
}
