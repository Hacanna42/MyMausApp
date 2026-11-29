import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_language.dart';

const _haptics = MethodChannel('mymaus/haptics');

/// The tick for reaching the reply point. Phones often play the system's
/// heavy impact as a faint click, so the app asks for a firm pulse at 80% of
/// full strength and falls back to that impact where it has none.
Future<void> _replyTick() async {
  try {
    if (await _haptics.invokeMethod<bool>('strongTick') == true) return;
  } on PlatformException {
    // Falls through to the system impact.
  } on MissingPluginException {
    // Falls through to the system impact.
  }
  await HapticFeedback.heavyImpact();
}

/// Slides a message to the left to reply to it. The reply arrow shows on the
/// right, a tick of vibration marks the point where letting go replies, and
/// the message springs back either way.
class SwipeToReply extends StatefulWidget {
  const SwipeToReply({super.key, required this.onReply, required this.child});

  final VoidCallback onReply;
  final Widget child;

  /// How far the message has to travel before letting go replies.
  static const reach = 64.0;

  @override
  State<SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<SwipeToReply>
    with SingleTickerProviderStateMixin {
  late final _back = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  );
  double _dx = 0;
  double _from = 0;
  bool _armed = false;

  @override
  void initState() {
    super.initState();
    _back.addListener(() {
      setState(() => _dx = _from * (1 - Curves.easeOut.transform(_back.value)));
    });
  }

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  void _update(DragUpdateDetails drag) {
    _back.stop();
    // Only a slide to the left replies, so a rightward drag goes nowhere.
    final raw = (_dx + drag.delta.dx).clamp(double.negativeInfinity, 0.0);
    // Past the reply point the message follows the finger more slowly.
    const reach = SwipeToReply.reach;
    final dx = raw.abs() <= reach
        ? raw
        : raw.sign * (reach + (raw.abs() - reach) * .3);
    final armed = dx.abs() >= reach;
    if (armed && !_armed) unawaited(_replyTick());
    setState(() {
      _dx = dx.clamp(-reach * 1.6, 0.0);
      _armed = armed;
    });
  }

  void _end([DragEndDetails? _]) {
    if (_armed) widget.onReply();
    _armed = false;
    _from = _dx;
    _back.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final progress = (_dx.abs() / SwipeToReply.reach).clamp(0.0, 1.0);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: _end,
      onHorizontalDragCancel: _end,
      child: Stack(
        // The row keeps its full width, so a message stays on its own side.
        fit: StackFit.passthrough,
        alignment: Alignment.center,
        children: [
          if (_dx != 0)
            Positioned(
              right: 6,
              child: Opacity(
                opacity: progress,
                child: Transform.scale(
                  scale: .6 + .4 * progress,
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _armed
                          ? scheme.primaryContainer
                          : scheme.surfaceContainerHighest,
                    ),
                    child: Icon(
                      Icons.subdirectory_arrow_right_rounded,
                      size: 20,
                      semanticLabel: tr('답장', 'Reply'),
                      color: _armed
                          ? scheme.onPrimaryContainer
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          Transform.translate(offset: Offset(_dx, 0), child: widget.child),
        ],
      ),
    );
  }
}
