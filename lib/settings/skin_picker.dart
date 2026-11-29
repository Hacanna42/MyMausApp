import 'package:flutter/material.dart';

import '../app_language.dart';
import '../chat/message_row.dart' show bubbleColors;
import '../home/home_kit.dart';
import '../ui_common.dart';
import 'app_settings.dart';
import 'app_skin.dart';

class SkinPickerPage extends StatelessWidget {
  const SkinPickerPage({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.of(context);
    final background = softSurface(context, strength: .042);
    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(
        title: Text(tr('색상 테마', 'Color theme')),
        centerTitle: true,
        backgroundColor: background,
      ),
      // the list runs under the home indicator instead of stopping short of it
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: RadioGroup<AppSkin>(
              groupValue: settings.skin,
              onChanged: (skin) {
                if (skin != null) settings.setSkin(skin);
              },
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  8,
                  16,
                  24 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  const _ChatColorPreview(),
                  const SizedBox(height: 16),
                  const SurfacePanel(child: _SkinOption(AppSkin.system)),
                  SectionLabel(tr('밝은 테마', 'Light themes')),
                  _SkinChoices(Brightness.light),
                  SectionLabel(tr('어두운 테마', 'Dark themes')),
                  _SkinChoices(Brightness.dark),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChatColorPreview extends StatelessWidget {
  const _ChatColorPreview();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 310),
        child: SurfacePanel(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                Text(
                  tr('대화 미리보기', 'Chat preview'),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                for (final (mine, line) in [
                  (true, tr('오늘 일정을 알려 줘.', 'What\'s on my calendar today?')),
                  (false, tr('시간순으로 정리했어요.', 'Here it is, in time order.')),
                ])
                  Align(
                    alignment: mine
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: bubbleColors(context, mine).fill,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 7,
                        ),
                        child: Text(
                          line,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: bubbleColors(context, mine).text,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SkinChoices extends StatelessWidget {
  const _SkinChoices(this.brightness);

  final Brightness brightness;

  @override
  Widget build(BuildContext context) => SurfacePanel(
    child: Column(
      children: [
        for (final (index, skin)
            in AppSkin.values
                .where((skin) => skin.brightness == brightness)
                .indexed) ...[
          if (index > 0) const Divider(height: 1, indent: 88, endIndent: 16),
          _SkinOption(skin),
        ],
      ],
    ),
  );
}

class _SkinOption extends StatelessWidget {
  const _SkinOption(this.skin);
  final AppSkin skin;

  @override
  Widget build(BuildContext context) {
    final colors = skin.colors;
    return RadioListTile<AppSkin>(
      value: skin,
      title: Text(skin.label),
      subtitle: skin == AppSkin.system
          ? Text(
              tr(
                '밝게 ${AppSkin.daylight.label} · 어둡게 ${AppSkin.midnight.label}',
                'Light: ${AppSkin.daylight.label} · Dark: ${AppSkin.midnight.label}',
              ),
            )
          : null,
      controlAffinity: ListTileControlAffinity.trailing,
      secondary: _SkinSwatch(
        colors == null
            ? [AppSkin.daylight.colors!, AppSkin.midnight.colors!]
            : [colors],
      ),
    );
  }
}

class _SkinSwatch extends StatelessWidget {
  const _SkinSwatch(this.palettes);
  final List<SkinColors> palettes;

  @override
  Widget build(BuildContext context) => Container(
    width: 60,
    height: 32,
    foregroundDecoration: BoxDecoration(
      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      borderRadius: BorderRadius.circular(8),
    ),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Row(
        children: [
          for (final colors in palettes)
            Expanded(
              child: ColoredBox(
                color: colors.app,
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.raised,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.accent,
                          borderRadius: BorderRadius.circular(2),
                        ),
                        child: const SizedBox(width: 12, height: 5),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
