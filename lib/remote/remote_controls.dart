import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../ui_common.dart';

/// Zoom and pan for a remote screen drawn inside the phone viewport. The
/// screen fits [base] at zoom 1; [box] is what is visible now, which shrinks
/// while the phone keyboard is up without shrinking the screen itself.
class RemoteZoom {
  RemoteZoom({this.center = true});

  /// Centres a screen smaller than the viewport; otherwise it sits at the top.
  final bool center;
  static const maxZoom = 4.0;
  double zoom = 1;

  /// The viewport's top-left corner, in drawn pixels from the screen's corner.
  Offset view = Offset.zero;
  Size box = Size.zero;
  Size base = Size.zero;
  Size screen = Size.zero;
  double _pinchFrom = 1;
  Offset _anchor = Offset.zero;

  double get fit {
    if (screen.isEmpty || base.isEmpty) return 0;
    final wide = base.width / screen.width;
    return center ? math.min(wide, base.height / screen.height) : wide;
  }

  double get scale => fit * zoom;
  Size get drawn => screen * scale;
  bool get zoomed => zoom > 1.01;
  Rect get rect => (-view) & drawn;

  void layout(Size box, Size screen, {bool freeze = false}) {
    this.box = box;
    this.screen = screen;
    if (!freeze || base.isEmpty) base = box;
    view = _clamp(view);
  }

  Offset _clamp(Offset at) {
    double axis(double value, double drawn, double box) => drawn <= box
        ? (center ? -(box - drawn) / 2 : 0)
        : value.clamp(0, drawn - box);
    return Offset(
      axis(at.dx, drawn.width, box.width),
      axis(at.dy, drawn.height, box.height),
    );
  }

  /// The screen pixel under a viewport point, or null off the screen unless
  /// [clamp] pins it to the nearest edge.
  Offset? toScreen(Offset local, {bool clamp = false}) {
    if (scale <= 0) return null;
    final at = (local + view) / scale;
    final inside =
        at.dx >= 0 &&
        at.dy >= 0 &&
        at.dx < screen.width &&
        at.dy < screen.height;
    if (inside) return at;
    if (!clamp) return null;
    return Offset(
      at.dx.clamp(0, screen.width - 1),
      at.dy.clamp(0, screen.height - 1),
    );
  }

  Offset toLocal(Offset point) => point * scale - view;

  /// Moves the view with a finger and returns the part the edges stopped.
  Offset panBy(Offset delta) {
    final wanted = view - delta;
    view = _clamp(wanted);
    return wanted - view;
  }

  void pinchStart(Offset focal) {
    _pinchFrom = zoom;
    _anchor = scale <= 0 ? Offset.zero : (focal + view) / scale;
  }

  /// Zooms by [factor] since [pinchStart], keeping the pinched spot under the
  /// fingers, and returns how far the edges held the view back.
  Offset pinch(double factor, Offset focal) {
    zoom = (_pinchFrom * factor).clamp(1, maxZoom);
    final wanted = _anchor * scale - focal;
    view = _clamp(wanted);
    return wanted - view;
  }

  /// Zooms in until a screen pixel is at least [size] phone pixels.
  void zoomTo(double size) {
    if (fit <= 0) return;
    zoom = math.max(zoom, (size / fit).clamp(1, maxZoom));
  }

  /// Brings a screen point into view, a little above the middle.
  void show(Offset point) {
    view = _clamp(point * scale - Offset(box.width / 2, box.height * .4));
  }

  void reset() {
    zoom = 1;
    view = _clamp(Offset.zero);
  }
}

/// Shown while the remote screen is zoomed; a tap fits it back.
class ZoomReset extends StatelessWidget {
  const ZoomReset({super.key, required this.zoom, required this.onReset});

  final double zoom;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) => Positioned(
    top: 8,
    right: 8,
    child: ActionChip(
      avatar: const Icon(Icons.fit_screen_outlined, size: 18),
      label: Text('${(zoom * 100).round()}%'),
      tooltip: tr('화면에 맞추기', 'Fit to screen'),
      visualDensity: VisualDensity.compact,
      onPressed: onReset,
    ),
  );
}

/// Keeps the remote image separate from the phone's controls. Child layout
/// and pointer coordinates both use the same inset viewport.
class RemoteViewport extends StatelessWidget {
  const RemoteViewport({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
    child: SurfacePanel(
      color: softSurface(context, strength: .065),
      child: SizedBox.expand(child: child),
    ),
  );
}

class RemoteDock extends StatelessWidget {
  const RemoteDock({
    super.key,
    required this.status,
    required this.actions,
    this.primary,
    this.active = false,
  });

  final String status;
  final List<Widget> actions;

  /// The main control, kept beside the status so the dock stays two rows.
  final Widget? primary;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: SurfacePanel(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                spacing: 6,
                children: [
                  Icon(
                    active ? Icons.circle : Icons.circle_outlined,
                    size: 10,
                    color: active
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(status, style: theme.textTheme.labelMedium),
                    ),
                  ),
                  ?primary,
                ],
              ),
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 3),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
