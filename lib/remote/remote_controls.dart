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

  /// A double tap: zooms in on the viewport point [local], keeping that spot
  /// under the finger, or fits the screen again when already zoomed. In, a
  /// screen pixel is at least [size] phone pixels and the zoom at least 2x.
  void toggleAt(Offset local, {double size = .8}) {
    if (zoomed) return reset();
    if (scale <= 0) return;
    final anchor = (local + view) / scale;
    zoom = math.max(2.0, size / fit).clamp(1, maxZoom);
    view = _clamp(anchor * scale - local);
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

/// A toolbar icon that says what it does: as a tooltip on long press, and as
/// its label to screen readers, without reading it out twice.
class DockIcon extends StatelessWidget {
  const DockIcon({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.selected,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool? selected;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    excludeFromSemantics: true,
    child: IconButton(
      isSelected: selected,
      onPressed: onPressed,
      icon: Icon(icon, semanticLabel: label),
    ),
  );
}

/// The remote view's status as a small pill: a coloured dot and a few words.
class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.status,
    this.active = false,
    this.alert = false,
  });

  final String status;

  /// The person is in control now.
  final bool active;

  /// Something is wrong, such as a lost connection.
  final bool alert;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (fill, dot, ink) = active
        ? (scheme.primaryContainer, scheme.primary, scheme.onPrimaryContainer)
        : alert
        ? (scheme.errorContainer, scheme.error, scheme.onErrorContainer)
        : (
            softSurface(context, strength: .08),
            scheme.outline,
            scheme.onSurfaceVariant,
          );
    return Semantics(
      liveRegion: true,
      label: status,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(9, 4, 11, 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                child: const SizedBox.square(dimension: 8),
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  keepWords(status),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(color: ink),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class RemoteDock extends StatelessWidget {
  const RemoteDock({
    super.key,
    required this.status,
    required this.actions,
    this.primary,
    this.active = false,
    this.alert = false,
  });

  final String status;
  final List<Widget> actions;

  /// The main control, kept beside the status so the dock stays two rows.
  final Widget? primary;
  final bool active;
  final bool alert;

  @override
  Widget build(BuildContext context) {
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
                spacing: 8,
                children: [
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: StatusPill(
                        status: status,
                        active: active,
                        alert: alert,
                      ),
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
