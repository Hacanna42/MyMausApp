import 'package:flutter/material.dart';

import '../app_language.dart';
import '../ui_common.dart';
import 'cards_kit.dart' show CardChip;
import 'message_row.dart' show TranscriptWidth;

/// A turn behind a status line. Opened, everything the bot
/// said along the way reads as a small chat of its own inside the chat:
/// smaller text, its own frame and scroll, the first step at the top.
class TurnFoldCard extends StatefulWidget {
  const TurnFoldCard({
    super.key,
    required this.label,
    required this.itemCount,
    required this.itemBuilder,
    this.onLoadStart,
    this.onExpansionChanged,
    this.open = false,
    this.working = false,
  });

  final String label;
  final int itemCount;

  /// One of the fold's messages, by its place in the turn.
  final Widget Function(BuildContext context, int index) itemBuilder;

  /// Fetches the part of the turn from before the oldest loaded message.
  /// Null once nothing of the turn is left on the computer.
  final Future<void> Function()? onLoadStart;

  /// Opens the fold, as when the chat jumps to one of its messages.
  final bool open;
  final bool working;
  final ValueChanged<bool>? onExpansionChanged;

  @override
  State<TurnFoldCard> createState() => _TurnFoldCardState();
}

class _TurnFoldCardState extends State<TurnFoldCard> {
  late bool _open = widget.open;
  final _scroll = ScrollController();
  var _loading = false;
  var _failed = false;

  /// Whether opening already asked for the start, so closing and opening
  /// again does not page through the history a second time.
  var _asked = false;

  @override
  void initState() {
    super.initState();
    if (_open) WidgetsBinding.instance.addPostFrameCallback((_) => _ask());
  }

  @override
  void didUpdateWidget(TurnFoldCard old) {
    super.didUpdateWidget(old);
    if (widget.open && !old.open && !_open) {
      _open = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _ask());
    } else if (_open && old.onLoadStart == null && widget.onLoadStart != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ask());
    }
    if (widget.working && _open && _scroll.hasClients) {
      final position = _scroll.position;
      if (position.extentAfter <= 1 && !position.isScrollingNotifier.value) {
        final offset = position.pixels;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              _open &&
              _scroll.hasClients &&
              _scroll.position == position &&
              position.pixels == offset &&
              !position.isScrollingNotifier.value &&
              position.extentAfter > 0) {
            position.jumpTo(position.maxScrollExtent);
          }
        });
      }
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _toggle() {
    setState(() => _open = !_open);
    widget.onExpansionChanged?.call(_open);
    if (_open) _ask();
  }

  void _ask() {
    if (!_asked && mounted) _load();
  }

  Future<void> _load() async {
    final load = widget.onLoadStart;
    if (load == null || _loading) return;
    setState(() {
      _asked = true;
      _loading = true;
      _failed = false;
    });
    try {
      await load();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      CardChip(
        icon: widget.working ? Icons.timelapse : Icons.check,
        label: widget.label,
        open: _open,
        onTap: _toggle,
      ),
      AnimatedSize(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: _open ? _chat(context) : const SizedBox(width: double.infinity),
      ),
    ],
  );

  Widget _chat(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final media = MediaQuery.of(context);
    final frame = softSurface(context, strength: .03);
    final earlier = widget.onLoadStart != null;
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 2),
      child: Container(
        constraints: BoxConstraints(maxHeight: media.size.height * .5),
        decoration: BoxDecoration(
          color: frame,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: scheme.onSurface.withValues(alpha: .1)),
        ),
        clipBehavior: Clip.antiAlias,
        // Bubbles tint the surface they sit on, so inside the frame they
        // stand out from it as they do from the chat.
        child: Theme(
          data: theme.copyWith(colorScheme: scheme.copyWith(surface: frame)),
          child: MediaQuery(
            data: media.copyWith(
              textScaler: TextScaler.linear(
                media.textScaler.scale(14) / 14 * .9,
              ),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) => TranscriptWidth(
                width: constraints.maxWidth - 20,
                child: Scrollbar(
                  controller: _scroll,
                  child: ListView(
                    controller: _scroll,
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
                    children: [
                      if (_loading)
                        const _Note(
                          busy: true,
                          text: (
                            '앞부분을 불러오는 중이에요…',
                            'Loading the earlier steps…',
                          ),
                        )
                      else if (earlier)
                        _Note(
                          text: _failed
                              ? (
                                  '앞부분을 불러오지 못했어요.',
                                  "Couldn't load the earlier steps.",
                                )
                              : null,
                          action: (
                            _failed ? '다시 시도' : '이전 과정 더 보기',
                            _failed ? 'Try again' : 'Show earlier steps',
                          ),
                          onTap: _load,
                        ),
                      for (var index = 0; index < widget.itemCount; index++)
                        Padding(
                          padding: EdgeInsets.only(
                            bottom: index < widget.itemCount - 1 ? 2 : 0,
                          ),
                          child: widget.itemBuilder(context, index),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A quiet line at the top of the inner chat: the earlier steps loading,
/// or a way to load them.
class _Note extends StatelessWidget {
  const _Note({this.text, this.action, this.onTap, this.busy = false});

  final (String, String)? text;
  final (String, String)? action;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final style = TextStyle(fontSize: 12, color: muted);
    final text = this.text;
    final action = this.action;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          if (busy)
            SizedBox.square(
              dimension: 12,
              child: CircularProgressIndicator(strokeWidth: 1.6, color: muted),
            ),
          if (text != null) Text(tr(text.$1, text.$2), style: style),
          if (action != null)
            TextButton.icon(
              onPressed: onTap,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                textStyle: const TextStyle(fontSize: 12),
              ),
              icon: const Icon(Icons.history, size: 16),
              label: Text(tr(action.$1, action.$2)),
            ),
        ],
      ),
    );
  }
}
