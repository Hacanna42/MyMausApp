import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_language.dart';
import 'protocol.dart';
import 'settings/app_skin.dart';

const ink = Color(0xff19261f);
const moss = Color(0xff315b49);
const paper = Color(0xfff5f3e9);

Color softSurface(BuildContext context, {double strength = .055}) {
  final scheme = Theme.of(context).colorScheme;
  return Color.alphaBlend(
    scheme.onSurface.withValues(alpha: strength),
    scheme.surface,
  );
}

class SurfacePanel extends StatelessWidget {
  const SurfacePanel({super.key, required this.child, this.color});

  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) => Material(
    color: color ?? Theme.of(context).colorScheme.surface,
    clipBehavior: Clip.antiAlias,
    borderRadius: BorderRadius.circular(22),
    child: child,
  );
}

/// Marks the message a chat was opened at. Its own bubble or card glows for a
/// moment through [SpotlightHalo], so the glow follows the message's shape
/// rather than filling the whole row.
class Spotlight extends InheritedWidget {
  const Spotlight({super.key, required this.lit, required super.child});

  final bool lit;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<Spotlight>()?.lit ?? false;

  @override
  bool updateShouldNotify(Spotlight old) => old.lit != lit;
}

/// A ring just outside [child] that lights up while it is in the [Spotlight].
class SpotlightHalo extends StatelessWidget {
  const SpotlightHalo({super.key, required this.radius, required this.child});

  /// [child]'s own corners; the ring follows them a few pixels out.
  final BorderRadius radius;
  final Widget child;

  static const _reach = 5.0;

  @override
  Widget build(BuildContext context) {
    final lit = Spotlight.of(context);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          left: -_reach,
          top: -_reach,
          right: -_reach,
          bottom: -_reach,
          child: IgnorePointer(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 400),
              curve: Curves.easeInOut,
              decoration: BoxDecoration(
                borderRadius:
                    radius + const BorderRadius.all(Radius.circular(_reach)),
                color: lit
                    ? Theme.of(context).colorScheme.tertiaryContainer
                    : Colors.transparent,
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// Card/row background that sits on the scaffold in either brightness.
Color raised(BuildContext context) {
  final theme = Theme.of(context);
  final colors = theme.extension<SkinColors>();
  if (colors != null) return colors.raised;
  final scheme = theme.colorScheme;
  return scheme.brightness == Brightness.dark
      ? scheme.surfaceContainer
      : Colors.white;
}

/// Heading colour on the current surface.
Color heading(BuildContext context) {
  final theme = Theme.of(context);
  final colors = theme.extension<SkinColors>();
  if (colors != null) return colors.ink;
  final scheme = theme.colorScheme;
  return scheme.brightness == Brightness.dark ? scheme.onSurface : ink;
}

const _botColors = {
  'green': Color(0xff2e8b57),
  'blue': Color(0xff3f78c9),
  'red': Color(0xffc8504f),
  'orange': Color(0xffd97b35),
  'purple': Color(0xff7a5bb8),
  'cyan': Color(0xff1f98b0),
  'pink': Color(0xffc75287),
  'yellow': Color(0xffc49a2e),
  'teal': Color(0xff1d9585),
  'coral': Color(0xffd5664f),
  'silver': Color(0xff8995a8),
};

/// A bot's accent from its wire colour name, [moss] when unknown.
Color botColor(String? name) => _botColors[name] ?? moss;

/// [text] that wraps only at its spaces, like CSS `word-break: keep-all`, so a
/// Korean word such as 봇에게 is never split across lines. A word joiner sits
/// between the letters of each word.
String keepWords(String text) =>
    text.split(' ').map((word) => word.characters.join('⁠')).join(' ');

/// Short Korean timestamp for list rows: time today, 어제, date otherwise.
String stamp(int? epochMs, {DateTime? now}) {
  if (epochMs == null || epochMs <= 0) return '';
  final at = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final today = now ?? DateTime.now();
  final day = DateTime(at.year, at.month, at.day);
  final diff = DateTime(today.year, today.month, today.day).difference(day);
  if (diff.inDays == 0) {
    if (appLanguage == AppLanguage.en) return clockTime(at);
    return '${at.hour.toString().padLeft(2, '0')}:'
        '${at.minute.toString().padLeft(2, '0')}';
  }
  if (diff.inDays == 1) return tr('어제', 'Yesterday');
  if (at.year == today.year) {
    return tr('${at.month}월 ${at.day}일', '${monthName(at.month)} ${at.day}');
  }
  return tr(
    '${at.year}. ${at.month}. ${at.day}.',
    '${monthName(at.month)} ${at.day}, ${at.year}',
  );
}

/// English clock time such as `3:05 PM`.
String clockTime(DateTime at) {
  final hour = at.hour % 12 == 0 ? 12 : at.hour % 12;
  final minute = at.minute.toString().padLeft(2, '0');
  return '$hour:$minute ${at.hour < 12 ? 'AM' : 'PM'}';
}

/// Short English month name, `Jan` to `Dec`, for [month] 1 to 12.
String monthName(int month) => const [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
][(month - 1).clamp(0, 11)];

/// Asks a yes/no question; true only when the person confirms.
Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
  String? cancel,
  bool destructive = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog, false),
          child: Text(cancel ?? tr('취소', 'Cancel')),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: Theme.of(dialog).colorScheme.error,
                  foregroundColor: Theme.of(dialog).colorScheme.onError,
                )
              : null,
          onPressed: () => Navigator.pop(dialog, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return result == true;
}

/// Explains a setting the computer keeps for itself: OpenMausBot lets a
/// paired phone change only how a bot looks, so [what] is changed there.
Future<void> showComputerOnly(
  BuildContext context,
  String what,
) => showDialog<void>(
  context: context,
  builder: (dialog) => AlertDialog(
    icon: const Icon(Icons.desktop_windows_outlined),
    title: Text(tr('컴퓨터에서 바꿀 수 있어요', 'You can change this on your computer')),
    content: Text(
      tr(
        '$what은 OpenMausBot이 휴대폰에서 바꾸지 못하게 막아 둔 설정이에요. '
            '컴퓨터의 OpenMausBot에서 바꾸면 휴대폰에도 바로 보여요.',
        'OpenMausBot keeps $what from being changed on your phone. '
            'Change it in OpenMausBot on your computer and your phone shows it right away.',
      ),
    ),
    actions: [
      FilledButton(
        onPressed: () => Navigator.pop(dialog),
        child: Text(tr('확인', 'OK')),
      ),
    ],
  ),
);

/// Prompts for text; null when cancelled.
Future<String?> askText(
  BuildContext context, {
  required String title,
  String? message,
  String initial = '',
  String? hint,
  String? action,
  int? maxLength = 60,
  int maxLines = 1,
  TextInputType? keyboard,
}) async {
  final result = await showDialog<String>(
    context: context,
    builder: (_) => _TextPrompt(
      title: title,
      message: message,
      initial: initial,
      hint: hint,
      action: action ?? tr('저장', 'Save'),
      maxLength: maxLength,
      maxLines: maxLines,
      keyboard: keyboard,
    ),
  );
  return result?.trim();
}

class _TextPrompt extends StatefulWidget {
  const _TextPrompt({
    required this.title,
    required this.message,
    required this.initial,
    required this.hint,
    required this.action,
    required this.maxLength,
    required this.maxLines,
    required this.keyboard,
  });
  final String title;
  final String? message;
  final String initial;
  final String? hint;
  final String action;
  final int? maxLength;
  final int maxLines;
  final TextInputType? keyboard;

  @override
  State<_TextPrompt> createState() => _TextPromptState();
}

class _TextPromptState extends State<_TextPrompt> {
  late final controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: widget.maxLines > 1,
    title: Text(widget.title),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.message case final message?) ...[
          Text(message),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: controller,
          autofocus: true,
          maxLength: widget.maxLength,
          minLines: 1,
          maxLines: widget.maxLines,
          keyboardType: widget.keyboard,
          decoration: InputDecoration(hintText: widget.hint),
          onSubmitted: widget.maxLines == 1
              ? (value) => Navigator.pop(context, value)
              : null,
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('취소', 'Cancel')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, controller.text),
        child: Text(widget.action),
      ),
    ],
  );
}

/// A copy icon that turns into a check for a moment, so copying needs no
/// message at the bottom of the screen.
class CopyButton extends StatefulWidget {
  const CopyButton({
    super.key,
    required this.text,
    this.tooltip,
    this.icon = Icons.copy_outlined,
    this.size,
    this.visualDensity,
  });
  final String text;
  final String? tooltip;
  final IconData icon;
  final double? size;
  final VisualDensity? visualDensity;

  @override
  State<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<CopyButton> {
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    unawaited(HapticFeedback.selectionClick());
    if (!mounted) return;
    _reset?.cancel();
    setState(
      () => _reset = Timer(const Duration(milliseconds: 1500), () {
        if (mounted) setState(() => _reset = null);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final copied = _reset != null;
    return IconButton(
      visualDensity: widget.visualDensity,
      tooltip: copied
          ? tr('복사했어요', 'Copied')
          : widget.tooltip ?? tr('복사', 'Copy'),
      onPressed: _copy,
      icon: AnimatedSwitcher(
        duration: const Duration(milliseconds: 150),
        child: Icon(
          copied ? Icons.check_rounded : widget.icon,
          key: ValueKey(copied),
          size: widget.size,
          color: copied ? Theme.of(context).colorScheme.primary : null,
        ),
      ),
    );
  }
}

void notice(BuildContext context, String text) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}

String readable(Object failure) => switch (failure) {
  ApiError() => failure.toString(),
  FormatException() => failure.message,
  _ => tr(
    '컴퓨터에 연결할 수 없어요. 주소와 네트워크를 확인해 주세요.',
    "Can't reach your computer. Check the address and network.",
  ),
};

class ConnectionPanel extends StatelessWidget {
  const ConnectionPanel({
    super.key,
    required this.name,
    required this.online,
    this.error,
  });
  final String name;
  final bool online;
  final String? error;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: ink,
      borderRadius: BorderRadius.circular(22),
    ),
    padding: const EdgeInsets.all(18),
    child: Row(
      children: [
        const Icon(Icons.computer_outlined, color: Color(0xffdfedaa), size: 30),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                style: const TextStyle(
                  fontSize: 21,
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                error ??
                    (online
                        ? tr('연결됨', 'Connected')
                        : tr('연결 중', 'Connecting')),
                style: const TextStyle(color: Color(0xffd5e1ce)),
              ),
            ],
          ),
        ),
        Icon(
          online ? Icons.circle : Icons.circle_outlined,
          size: 10,
          color: const Color(0xffdfedaa),
        ),
      ],
    ),
  );
}
