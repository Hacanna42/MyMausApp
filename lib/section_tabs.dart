import 'package:flutter/material.dart';

import 'ui_common.dart';

/// A compact selector for related sections, with labels sized for touch and
/// horizontal scrolling when larger text needs extra space.
class SectionTabs extends StatefulWidget {
  const SectionTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  State<SectionTabs> createState() => _SectionTabsState();
}

class _SectionTabsState extends State<SectionTabs> {
  final _activeTab = GlobalKey();

  @override
  void initState() {
    super.initState();
    _revealSelected();
  }

  @override
  void didUpdateWidget(covariant SectionTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) _revealSelected();
  }

  void _revealSelected() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    final active = _activeTab.currentContext;
    if (active == null ||
        Scrollable.maybeOf(active, axis: Axis.horizontal) == null) {
      return;
    }
    Scrollable.ensureVisible(active, alignment: .5);
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = theme.textTheme.labelLarge?.copyWith(fontSize: 13);
    final labels = widget.labels;
    return LayoutBuilder(
      builder: (context, bounds) {
        final painter = TextPainter(
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        );
        final widest = labels.fold<double>(0, (width, label) {
          painter.text = TextSpan(
            text: label,
            style: style?.copyWith(fontWeight: FontWeight.w700),
          );
          painter.layout();
          return painter.width > width ? painter.width : width;
        });
        painter.dispose();
        final scroll = bounds.maxWidth < labels.length * (widest + 22) + 8;
        final tabs = Row(
          mainAxisSize: scroll ? MainAxisSize.min : MainAxisSize.max,
          children: [
            for (var index = 0; index < labels.length; index++)
              if (scroll)
                _tab(index, scheme, style)
              else
                Expanded(child: _tab(index, scheme, style)),
          ],
        );
        return DecoratedBox(
          decoration: BoxDecoration(
            color: softSurface(context, strength: .065),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: scroll
                ? SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: tabs,
                  )
                : tabs,
          ),
        );
      },
    );
  }

  Widget _tab(int index, ColorScheme scheme, TextStyle? style) {
    final active = index == widget.selected;
    final radius = BorderRadius.circular(12);
    return Semantics(
      key: active ? _activeTab : null,
      button: true,
      selected: active,
      child: Material(
        color: active ? scheme.primaryContainer : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: () => widget.onSelected(index),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            alignment: Alignment.center,
            child: Text(
              widget.labels[index],
              maxLines: 1,
              style: style?.copyWith(
                color: active
                    ? scheme.onPrimaryContainer
                    : scheme.onSurfaceVariant,
                fontWeight: active ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
