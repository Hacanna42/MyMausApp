import 'package:flutter/material.dart';

import '../app_language.dart';

// Skin colours adapted from OpenMausBot desktop src/styles.css (Apache-2.0),
// shifted slightly in hue and lightness and renamed for MyMausApp.
// https://github.com/milind-soni/OpenMausBot/blob/cb72ca1c52348db5e3a502c8c08ef11cff7b0a17/src/styles.css
enum AppSkin {
  system(null, null),
  daylight(
    Brightness.light,
    SkinColors(
      app: Color(0xfffafafa),
      panel: Color(0xfff3f3f3),
      inset: Color(0xffe7e7e7),
      card: Color(0xffededed),
      raised: Color(0xffe0e0e0),
      composer: Color(0xffffffff),
      hairline: Color(0x3d1e1e1e),
      ink: Color(0xff1e1e1e),
      inkSecondary: Color(0xad1e1e1e),
      accent: Color(0xff1763cf),
      accentText: Color(0xff105dc7),
      accentInk: Color(0xffffffff),
      danger: Color(0xffc92c2d),
      dangerInk: Color(0xffffffff),
    ),
  ),
  midnight(
    Brightness.dark,
    SkinColors(
      app: Color(0xff141414),
      panel: Color(0xff101010),
      inset: Color(0xff1d1d1d),
      card: Color(0xff212121),
      raised: Color(0xff222222),
      composer: Color(0xff212121),
      hairline: Color(0xff3a3a3a),
      ink: Color(0xfff3f3f3),
      inkSecondary: Color(0xa8f3f3f3),
      accent: Color(0xff1675f8),
      accentText: Color(0xff82b8fc),
      accentInk: Color(0xffffffff),
      danger: Color(0xfffb5a60),
      dangerInk: Color(0xffffffff),
    ),
  ),
  atelier(
    Brightness.light,
    SkinColors(
      app: Color(0xfff5f2eb),
      panel: Color(0xfff9f6f0),
      inset: Color(0xfff5f2eb),
      card: Color(0xffffffff),
      raised: Color(0xffffffff),
      composer: Color(0xffffffff),
      hairline: Color(0xffc7bfa9),
      ink: Color(0xff1c1c1a),
      inkSecondary: Color(0xff6b6659),
      accent: Color(0xff9d6728),
      accentText: Color(0xff935d22),
      accentInk: Color(0xffffffff),
      danger: Color(0xffa04435),
      dangerInk: Color(0xffffffff),
    ),
  ),
  dusk(
    Brightness.dark,
    SkinColors(
      app: Color(0xff141216),
      panel: Color(0xff1b181e),
      inset: Color(0xff0f0d11),
      card: Color(0xff241f27),
      raised: Color(0xff2c2630),
      composer: Color(0xff2c2630),
      hairline: Color(0xff413847),
      ink: Color(0xfff2edf4),
      inkSecondary: Color(0xffbaafbd),
      accent: Color(0xff785782),
      accentText: Color(0xffc79cd1),
      accentInk: Color(0xffffffff),
      danger: Color(0xffd87576),
      dangerInk: Color(0xff200d0f),
    ),
  ),
  foundry(
    Brightness.dark,
    SkinColors(
      app: Color(0xff12100d),
      panel: Color(0xff191612),
      inset: Color(0xff0d0c0a),
      card: Color(0xff1e1b14),
      raised: Color(0xff262119),
      composer: Color(0xff262119),
      hairline: Color(0xff3d362a),
      ink: Color(0xfff4f0e4),
      inkSecondary: Color(0xffafa797),
      accent: Color(0xffd5a342),
      accentText: Color(0xffdcad50),
      accentInk: Color(0xff1c160c),
      danger: Color(0xffdd7361),
      dangerInk: Color(0xff1c0e0b),
    ),
  ),
  graphite(
    Brightness.dark,
    SkinColors(
      app: Color(0xff131416),
      panel: Color(0xff1a1c1f),
      inset: Color(0xff0f1012),
      card: Color(0xff24272c),
      raised: Color(0xff2c2f34),
      composer: Color(0xff2c2f34),
      hairline: Color(0xff3b3f48),
      ink: Color(0xfff0f2f5),
      inkSecondary: Color(0xffb3b7c2),
      accent: Color(0xff5170a0),
      accentText: Color(0xff91afdd),
      accentInk: Color(0xffffffff),
      danger: Color(0xffda6e6e),
      dangerInk: Color(0xff1e0b0d),
    ),
  ),
  lagoon(
    Brightness.light,
    SkinColors(
      app: Color(0xffdfecec),
      panel: Color(0xffeaf2f1),
      inset: Color(0xffd5e8e6),
      card: Color(0xffffffff),
      raised: Color(0xffffffff),
      composer: Color(0xffffffff),
      hairline: Color(0xffaebfbe),
      ink: Color(0xff142020),
      inkSecondary: Color(0xff4d5c5c),
      accent: Color(0xff137071),
      accentText: Color(0xff0f5d5d),
      accentInk: Color(0xffffffff),
      danger: Color(0xffa54232),
      dangerInk: Color(0xffffffff),
    ),
  ),
  linen(
    Brightness.light,
    SkinColors(
      app: Color(0xffeaedf1),
      panel: Color(0xfff3f4f6),
      inset: Color(0xffe4e7ec),
      card: Color(0xffffffff),
      raised: Color(0xffffffff),
      composer: Color(0xffffffff),
      hairline: Color(0xffb4bac5),
      ink: Color(0xff1d2129),
      inkSecondary: Color(0xff59606c),
      accent: Color(0xff375a88),
      accentText: Color(0xff2e517e),
      accentInk: Color(0xffffffff),
      danger: Color(0xffa54043),
      dangerInk: Color(0xffffffff),
    ),
  ),
  meadow(
    Brightness.light,
    SkinColors(
      app: Color(0xffffffff),
      panel: Color(0xfff4f6f4),
      inset: Color(0xffe5eae6),
      card: Color(0xffeff3f0),
      raised: Color(0xffe5eae6),
      composer: Color(0xffffffff),
      hairline: Color(0xffc9d3cd),
      ink: Color(0xff0f1a14),
      inkSecondary: Color(0xff3e4a43),
      accent: Color(0xff1c784e),
      accentText: Color(0xff196944),
      accentInk: Color(0xffffffff),
      danger: Color(0xffbc2f34),
      dangerInk: Color(0xffffffff),
    ),
  );

  const AppSkin(this.brightness, this.colors);

  final Brightness? brightness;
  final SkinColors? colors;

  /// The skin's name in the app's language. Saved settings keep [name], so a
  /// skin can be renamed here without changing anyone's choice.
  String get label => switch (this) {
    system => tr('시스템 따라가기', 'Match system'),
    daylight => tr('아침', 'Daybreak'),
    midnight => tr('밤', 'Nightfall'),
    atelier => tr('작업실', 'Studio'),
    dusk => tr('황혼', 'Twilight'),
    foundry => tr('불씨', 'Ember'),
    graphite => tr('먹빛', 'Charcoal'),
    lagoon => tr('물결', 'Tide'),
    linen => tr('목화', 'Cotton'),
    meadow => tr('숲', 'Grove'),
  };

  AppSkin resolve(Brightness systemBrightness) => this == system
      ? (systemBrightness == Brightness.dark ? midnight : daylight)
      : this;

  ThemeMode get themeMode => switch (brightness) {
    Brightness.light => ThemeMode.light,
    Brightness.dark => ThemeMode.dark,
    null => ThemeMode.system,
  };
}

@immutable
class SkinColors extends ThemeExtension<SkinColors> {
  const SkinColors({
    required this.app,
    required this.panel,
    required this.inset,
    required this.card,
    required this.raised,
    required this.composer,
    required this.hairline,
    required this.ink,
    required this.inkSecondary,
    required this.accent,
    required this.accentText,
    required this.accentInk,
    required this.danger,
    required this.dangerInk,
  });

  final Color app;
  final Color panel;
  final Color inset;
  final Color card;
  final Color raised;
  final Color composer;
  final Color hairline;
  final Color ink;
  final Color inkSecondary;
  final Color accent;
  final Color accentText;
  final Color accentInk;
  final Color danger;
  final Color dangerInk;

  @override
  SkinColors copyWith({
    Color? app,
    Color? panel,
    Color? inset,
    Color? card,
    Color? raised,
    Color? composer,
    Color? hairline,
    Color? ink,
    Color? inkSecondary,
    Color? accent,
    Color? accentText,
    Color? accentInk,
    Color? danger,
    Color? dangerInk,
  }) => SkinColors(
    app: app ?? this.app,
    panel: panel ?? this.panel,
    inset: inset ?? this.inset,
    card: card ?? this.card,
    raised: raised ?? this.raised,
    composer: composer ?? this.composer,
    hairline: hairline ?? this.hairline,
    ink: ink ?? this.ink,
    inkSecondary: inkSecondary ?? this.inkSecondary,
    accent: accent ?? this.accent,
    accentText: accentText ?? this.accentText,
    accentInk: accentInk ?? this.accentInk,
    danger: danger ?? this.danger,
    dangerInk: dangerInk ?? this.dangerInk,
  );

  @override
  SkinColors lerp(covariant SkinColors? other, double t) {
    if (other == null) return this;
    return SkinColors(
      app: Color.lerp(app, other.app, t)!,
      panel: Color.lerp(panel, other.panel, t)!,
      inset: Color.lerp(inset, other.inset, t)!,
      card: Color.lerp(card, other.card, t)!,
      raised: Color.lerp(raised, other.raised, t)!,
      composer: Color.lerp(composer, other.composer, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      inkSecondary: Color.lerp(inkSecondary, other.inkSecondary, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentText: Color.lerp(accentText, other.accentText, t)!,
      accentInk: Color.lerp(accentInk, other.accentInk, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      dangerInk: Color.lerp(dangerInk, other.dangerInk, t)!,
    );
  }
}

ThemeData mausTheme(
  Brightness systemBrightness, [
  AppSkin skin = AppSkin.system,
]) {
  final resolved = skin.resolve(systemBrightness);
  final colors = resolved.colors!;
  final brightness = resolved.brightness!;
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: colors.accent,
    brightness: brightness,
    primary: dark ? colors.accentText : colors.accent,
    onPrimary: dark ? colors.app : colors.accentInk,
    surface: colors.app,
    onSurface: colors.ink,
    onSurfaceVariant: colors.inkSecondary,
    surfaceDim: colors.inset,
    surfaceContainerLow: colors.panel,
    surfaceContainer: colors.card,
    surfaceContainerHigh: colors.raised,
    outlineVariant: colors.hairline,
    error: colors.danger,
    onError: dark ? colors.app : colors.dangerInk,
  );
  final theme = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamily: 'IBM Plex Sans',
    fontFamilyFallback: const ['Noto Sans KR'],
    extensions: [colors],
    scaffoldBackgroundColor: colors.app,
    appBarTheme: AppBarTheme(
      backgroundColor: colors.app,
      foregroundColor: colors.ink,
      centerTitle: false,
      scrolledUnderElevation: 0,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: colors.composer,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
  final text = theme.textTheme;
  // The distributed Noto file starts at Thin. Set a weight on the text
  // styles so the Korean fallback uses the same weight as the Latin face.
  TextStyle? readable(
    TextStyle? style, {
    required double size,
    required double height,
    FontWeight weight = FontWeight.w400,
  }) => style?.copyWith(
    fontSize: size,
    height: height,
    fontWeight: weight,
    fontVariations: [FontVariation.weight(weight.value.toDouble())],
    letterSpacing: 0,
  );

  return theme.copyWith(
    textTheme: text.copyWith(
      headlineMedium: readable(
        text.headlineMedium,
        size: 26,
        height: 1.24,
        weight: FontWeight.w600,
      ),
      headlineSmall: readable(
        text.headlineSmall,
        size: 22,
        height: 1.28,
        weight: FontWeight.w600,
      ),
      titleLarge: readable(
        text.titleLarge,
        size: 20,
        height: 1.3,
        weight: FontWeight.w600,
      ),
      titleMedium: readable(
        text.titleMedium,
        size: 16,
        height: 1.35,
        weight: FontWeight.w500,
      ),
      titleSmall: readable(
        text.titleSmall,
        size: 14,
        height: 1.35,
        weight: FontWeight.w600,
      ),
      bodyLarge: readable(text.bodyLarge, size: 16, height: 1.38),
      bodyMedium: readable(text.bodyMedium, size: 15, height: 1.38),
      bodySmall: readable(text.bodySmall, size: 13, height: 1.35),
      labelLarge: readable(
        text.labelLarge,
        size: 14,
        height: 1.25,
        weight: FontWeight.w500,
      ),
      labelMedium: readable(
        text.labelMedium,
        size: 12,
        height: 1.25,
        weight: FontWeight.w500,
      ),
      labelSmall: readable(
        text.labelSmall,
        size: 11,
        height: 1.25,
        weight: FontWeight.w500,
      ),
    ),
  );
}
