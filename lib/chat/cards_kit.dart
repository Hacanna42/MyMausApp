import 'dart:math' show min;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';

/// Tones shared by every transcript card.
const cardAmber = Color(0xffa8620a);
const cardRed = Color(0xffb3261e);

/// [field] trimmed, or null when blank.
String? words(Json? source, String key) {
  final value = field(source, key)?.trim();
  return value == null || value.isEmpty ? null : value;
}

bool flag(Json? source, String key) => source?[key] == true;

int? count(Json? source, String key) => switch (source?[key]) {
  final num value => value.toInt(),
  _ => null,
};

List<String> strings(Object? value) =>
    value is List ? value.whereType<String>().toList() : const [];

/// An https link a card may open, or null for anything else.
Uri? safeLink(String? text) {
  final uri = Uri.tryParse(text?.trim() ?? '');
  if (uri == null || uri.scheme.toLowerCase() != 'https' || uri.host.isEmpty) {
    return null;
  }
  return uri;
}

/// Opens [uri] in the browser; shows a notice when nothing can.
Future<void> openLink(BuildContext context, Uri uri) async {
  final opened = await launchUrl(
    uri,
    mode: LaunchMode.externalApplication,
  ).catchError((Object _) => false);
  if (!opened && context.mounted) {
    notice(context, tr('링크를 열 수 없어요.', "Can't open the link."));
  }
}

/// The rounded frame every card sits in: an icon, a small label, then body.
class CardFrame extends StatelessWidget {
  const CardFrame({
    super.key,
    required this.icon,
    required this.label,
    required this.children,
    this.tone = moss,
    this.trailing,
    this.request = false,
  });

  final IconData icon;
  final String label;
  final Color tone;
  final Widget? trailing;
  final bool request;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = scheme.brightness == Brightness.dark
        ? Color.alphaBlend(tone.withValues(alpha: .35), scheme.onSurface)
        : tone;
    final frame = Padding(
      padding: EdgeInsets.symmetric(vertical: request ? 2 : 6),
      child: SpotlightHalo(
        radius: BorderRadius.circular(22),
        child: SurfacePanel(
          color: softSurface(context, strength: request ? .055 : .075),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(5, 8, 5, 5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(7, 0, 9, 8),
                  child: Row(
                    spacing: 9,
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: Color.alphaBlend(
                            accent.withValues(alpha: .12),
                            scheme.surface,
                          ),
                          borderRadius: BorderRadius.circular(
                            request ? 14 : 12,
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Icon(icon, size: 18, color: accent),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          label,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: scheme.onSurface,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      ?trailing,
                    ],
                  ),
                ),
                Material(
                  color: scheme.surface,
                  borderRadius: BorderRadius.circular(17),
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: children,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!request) return frame;
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: min(constraints.maxWidth * .925, 560),
          child: frame,
        ),
      ),
    );
  }
}

/// Bold card headline.
class CardTitle extends StatelessWidget {
  const CardTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(context).textTheme.titleMedium?.copyWith(
      color: heading(context),
      fontWeight: FontWeight.w600,
    ),
  );
}

/// One icon + text line: outcomes, notes and state lines.
class CardNote extends StatelessWidget {
  const CardNote(
    this.text, {
    super.key,
    this.icon,
    this.color,
    this.centered = false,
  });
  final String text;
  final IconData? icon;
  final Color? color;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    if (centered) {
      return Padding(
        padding: const EdgeInsets.only(top: 9),
        child: Column(
          spacing: 4,
          children: [
            if (icon != null) Icon(icon, size: 16, color: tint),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(color: tint, fontSize: 14),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: tint),
            const SizedBox(width: 6),
          ],
          Expanded(
            child: Text(text, style: TextStyle(color: tint, fontSize: 14)),
          ),
        ],
      ),
    );
  }
}

/// A small tappable pill for compact receipts (digest, compaction).
class CardChip extends StatelessWidget {
  const CardChip({
    super.key,
    required this.icon,
    required this.label,
    this.onTap,
    this.open,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  /// Set when the chip folds content away below it: the arrow then points
  /// down, and up once [open].
  final bool? open;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Material(
          color: softSurface(context, strength: .07),
          shape: const StadiumBorder(),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 16, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (onTap != null) ...[
                    const SizedBox(width: 2),
                    Icon(
                      switch (open) {
                        null => Icons.chevron_right,
                        false => Icons.expand_more,
                        true => Icons.expand_less,
                      },
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Cards that only record what already happened, folded behind one chip
/// until the person opens it.
class FoldedCards extends StatefulWidget {
  const FoldedCards({
    super.key,
    required this.icon,
    required this.label,
    required this.children,
    this.open = false,
  });

  final IconData icon;
  final String label;
  final List<Widget> children;

  /// Opens the fold, as when the chat jumps to one of its cards.
  final bool open;

  @override
  State<FoldedCards> createState() => _FoldedCardsState();
}

class _FoldedCardsState extends State<FoldedCards> {
  late bool _open = widget.open;

  @override
  void didUpdateWidget(FoldedCards old) {
    super.didUpdateWidget(old);
    if (widget.open && !old.open) _open = true;
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      CardChip(
        icon: widget.icon,
        label: widget.label,
        open: _open,
        onTap: () => setState(() => _open = !_open),
      ),
      AnimatedSize(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: _open
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: widget.children,
              )
            : const SizedBox(width: double.infinity),
      ),
    ],
  );
}

/// A request that is already settled, folded to one line of what happened and
/// a quiet line of where, so it no longer reads as waiting. A tap opens the
/// original card under it.
class SettledCard extends StatefulWidget {
  const SettledCard({
    super.key,
    required this.title,
    required this.positive,
    required this.children,
    this.detail,
    this.note,
  });

  /// The outcome first, then what it was about: "허용했어요 · git push".
  final String title;

  /// Who asked and who answered, such as "Billing API · MyMausApp for Android".
  final String? detail;
  final bool? positive;

  /// A line that stays in sight while folded, such as a held note.
  final Widget? note;
  final List<Widget> children;

  @override
  State<SettledCard> createState() => _SettledCardState();
}

class _SettledCardState extends State<SettledCard> {
  bool? _open;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // A chat opened at this card shows it whole.
    final open = _open ??= Spotlight.of(context);
    final tint = switch (widget.positive) {
      true => scheme.primary,
      _ => scheme.onSurfaceVariant,
    };
    final quiet = TextStyle(fontSize: 13, color: scheme.onSurfaceVariant);
    final frame = SpotlightHalo(
      radius: BorderRadius.circular(18),
      child: Material(
        color: softSurface(context, strength: .055),
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              button: true,
              expanded: open,
              child: InkWell(
                onTap: widget.children.isEmpty
                    ? null
                    : () => setState(() => _open = !open),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                  child: Row(
                    spacing: 10,
                    children: [
                      Icon(
                        switch (widget.positive) {
                          true => Icons.check_circle,
                          false => Icons.cancel_outlined,
                          null => Icons.info_outline,
                        },
                        size: 20,
                        color: tint,
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              widget.title,
                              maxLines: open ? null : 2,
                              overflow: open ? null : TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: heading(context),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (widget.detail case final detail?)
                              Text(
                                detail,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: quiet,
                              ),
                          ],
                        ),
                      ),
                      if (widget.children.isNotEmpty)
                        Icon(
                          open ? Icons.expand_less : Icons.expand_more,
                          size: 20,
                          color: scheme.onSurfaceVariant,
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (widget.note case final note?)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: note,
              ),
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: open
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(5, 0, 5, 5),
                      child: Material(
                        color: scheme.surface,
                        borderRadius: BorderRadius.circular(14),
                        clipBehavior: Clip.antiAlias,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: widget.children,
                          ),
                        ),
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: LayoutBuilder(
        builder: (context, constraints) => Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: min(constraints.maxWidth * .925, 560),
            child: frame,
          ),
        ),
      ),
    );
  }
}

/// A card's one-at-a-time action: buttons disable while [sending], and a
/// failure is shown with [notice]. Returns whether the action finished.
mixin CardAction<T extends StatefulWidget> on State<T> {
  bool sending = false;

  Future<bool> act(Future<void> Function() action) async {
    if (sending) return false;
    setState(() => sending = true);
    try {
      await action();
      return true;
    } catch (failure) {
      if (mounted) notice(context, readable(failure));
      return false;
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }
}
