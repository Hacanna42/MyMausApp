import 'package:flutter/material.dart';

import '../app_language.dart';
import '../home/bot_avatar_image.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'bot_appearance.dart';

/// Shared pieces for the bot profile, overview, team memory and connected
/// apps screens.

List<String> strings(Object? value) =>
    value is List ? value.whereType<String>().toList() : [];

/// The Korean sentence for a failed call. 403 and 404 mean "this connection
/// may not" and "this computer is too old", which each screen words itself.
String featureFailure(
  Object failure, {
  String? forbidden,
  String? missing,
}) => switch (failure) {
  ApiError(status: 403) => forbidden ?? failure.toString(),
  ApiError(status: 404) =>
    missing ??
        tr(
          '이 컴퓨터의 OpenMausBot 버전에서는 아직 쓸 수 없는 기능이에요. 컴퓨터 앱을 업데이트해 주세요.',
          'This computer\'s OpenMausBot version doesn\'t have this yet. Update the app on the computer.',
        ),
  _ => readable(failure),
};

bool isForbidden(Object failure) =>
    failure is ApiError && failure.status == 403;

MausApi requireApi(Workspace store, [MausApi? override]) =>
    override ?? store.api ?? (throw const ApiError(401));

/// Merges a bot record the computer sent back into the shared roster, so every
/// screen sees the change before the live event arrives.
void applyBot(Workspace store, Object? value) {
  final bot = object(value);
  final id = field(bot, 'id');
  if (bot == null || id == null) return;
  store.bots = {
    ...store.bots,
    id: {...?store.bots[id], ...bot},
  };
  store.changed();
}

/// Epoch milliseconds or an ISO-8601 string, in local time.
DateTime? stampOf(Object? value) => switch (value) {
  num() when value > 0 => DateTime.fromMillisecondsSinceEpoch(
    value.toInt(),
  ).toLocal(),
  String() => DateTime.tryParse(value)?.toLocal(),
  _ => null,
};

String clock(DateTime at) {
  if (appLanguage == AppLanguage.en) {
    final hour = at.hour % 12 == 0 ? 12 : at.hour % 12;
    final minute = at.minute.toString().padLeft(2, '0');
    return '$hour:$minute ${at.hour < 12 ? 'AM' : 'PM'}';
  }
  return '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
}

const _monthsEn = [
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
];

/// "오늘", "어제", or the date, relative to [now].
String dayHeading(DateTime at, DateTime now) {
  final days = DateTime.utc(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime.utc(at.year, at.month, at.day)).inDays;
  if (days == 0) return tr('오늘', 'Today');
  if (days == 1) return tr('어제', 'Yesterday');
  if (appLanguage == AppLanguage.en) {
    final date = '${_monthsEn[at.month - 1]} ${at.day}';
    return at.year == now.year ? date : '$date, ${at.year}';
  }
  return at.year == now.year
      ? '${at.month}월 ${at.day}일'
      : '${at.year}년 ${at.month}월 ${at.day}일';
}

String dateAndTime(DateTime at, DateTime now) => appLanguage == AppLanguage.en
    ? '${dayHeading(at, now)}, ${clock(at)}'
    : '${dayHeading(at, now)} ${clock(at)}';

class FormSection extends StatelessWidget {
  const FormSection({
    super.key,
    this.title,
    required this.children,
    this.footer,
    this.trailing,
  });
  final String? title;
  final List<Widget> children;
  final String? footer;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null || trailing != null)
            Padding(
              padding: const EdgeInsets.only(left: 12, bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title ?? '',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  ?trailing,
                ],
              ),
            ),
          SurfacePanel(
            child: ListTileTheme(
              data: ListTileTheme.of(context).copyWith(
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                minLeadingWidth: 22,
                horizontalTitleGap: 12,
                iconColor: scheme.onSurface,
                titleTextStyle: theme.textTheme.bodyLarge,
                subtitleTextStyle: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (index, row) in children.indexed) ...[
                    if (index > 0 &&
                        (row is ListTile && children[index - 1] is ListTile ||
                            row is SwitchListTile &&
                                children[index - 1] is SwitchListTile))
                      Divider(
                        height: 1,
                        indent: row is ListTile && row.leading == null
                            ? 16
                            : 52,
                        endIndent: 16,
                        color: scheme.onSurface.withValues(alpha: .12),
                      ),
                    row,
                  ],
                ],
              ),
            ),
          ),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Text(
                footer!,
                style: quiet.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }
}

const quiet = TextStyle(fontSize: 13, height: 1.35);

/// One plain line inside a [FormSection].
class NoteLine extends StatelessWidget {
  const NoteLine(this.text, {super.key, this.icon});
  final String text;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (icon != null) ...[
          Icon(
            icon,
            size: 19,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
        ],
        Expanded(child: Text(text, style: const TextStyle(height: 1.4))),
      ],
    ),
  );
}

/// The whole-screen answer when there is nothing to list: empty, failed,
/// forbidden or offline.
class StateMessage extends StatelessWidget {
  const StateMessage({
    super.key,
    required this.icon,
    required this.text,
    this.action,
    this.onAction,
  });
  final IconData icon;
  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 40, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: 14),
        Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 15, height: 1.45),
        ),
        if (action != null && onAction != null) ...[
          const SizedBox(height: 16),
          OutlinedButton(onPressed: onAction, child: Text(action!)),
        ],
      ],
    ),
  );
}

/// A bot's picture: its uploaded image in the chosen crop, otherwise a
/// coloured initial. Images are fetched with the pairing token.
class BotAvatar extends StatelessWidget {
  const BotAvatar({
    super.key,
    required this.store,
    required this.bot,
    this.size = 44,
  });
  final Workspace store;
  final Json bot;
  final double size;

  @override
  Widget build(BuildContext context) {
    final name = field(bot, 'name') ?? '';
    final fallback = hasBotAppearance(bot)
        ? BotMonogram(bot: bot, size: size)
        : CircleAvatar(
            radius: size / 2,
            backgroundColor: botTint(field(bot, 'color')),
            foregroundColor: ink,
            child: Text(
              name.characters.firstOrNull ?? '·',
              style: TextStyle(
                fontSize: size * 0.42,
                fontWeight: FontWeight.w700,
              ),
            ),
          );
    final url = field(bot, 'avatarUrl');
    final crop = field(bot, 'avatarCrop') ?? 'mascot';
    if (url == null || url.isEmpty || crop == 'mascot') return fallback;
    final radius = switch (crop) {
      'circle' => size / 2,
      'rounded' => size * 0.22,
      _ => 0.0,
    };
    return BotAvatarImage(
      store: store,
      path: url,
      size: size,
      borderRadius: BorderRadius.circular(radius),
      fallback: fallback,
    );
  }
}

Color botTint(String? color) => switch (color) {
  'blue' => const Color(0xffd8e6f5),
  'red' => const Color(0xfff6d9d5),
  'orange' => const Color(0xfff8e2c8),
  'purple' => const Color(0xffe6dcf3),
  'cyan' => const Color(0xffd3eeee),
  'pink' => const Color(0xfff6dbe7),
  _ => const Color(0xffe7edd5),
};

/// Shown when the computer changed a field while it was being edited here.
class ChangedOnComputerBanner extends StatelessWidget {
  const ChangedOnComputerBanner({super.key, required this.onReload, this.text});
  final VoidCallback onReload;
  final String? text;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.tertiaryContainer,
      borderRadius: BorderRadius.circular(14),
    ),
    padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text ??
                tr(
                  '컴퓨터에서 이 내용이 바뀌었어요. 저장하면 컴퓨터의 내용을 덮어써요.',
                  'This changed on the computer. Saving replaces the computer\'s version.',
                ),
            style: TextStyle(
              color: Theme.of(context).colorScheme.onTertiaryContainer,
            ),
          ),
        ),
        TextButton(
          onPressed: onReload,
          child: Text(tr('새 내용 보기', 'Show latest')),
        ),
      ],
    ),
  );
}
