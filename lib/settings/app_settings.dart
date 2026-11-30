import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_language.dart';
import 'app_skin.dart';

enum ListDensity { compact, standard, comfortable }

enum ChatFontSize {
  small(.9),
  standard(1),
  large(1.15),
  extraLarge(1.3);

  const ChatFontSize(this.factor);
  final double factor;

  String get label => switch (this) {
    ChatFontSize.small => tr('작게', 'Small'),
    ChatFontSize.standard => tr('기본', 'Standard'),
    ChatFontSize.large => tr('크게', 'Large'),
    ChatFontSize.extraLarge => tr('아주 크게', 'Extra large'),
  };
}

enum HomeView {
  list(1),
  smallCards(3),
  cards(2);

  const HomeView(this.columns);
  final int columns;

  String get label => switch (this) {
    HomeView.list => tr('목록', 'List'),
    HomeView.smallCards => tr('작은 카드', 'Compact cards'),
    HomeView.cards => tr('큰 카드', 'Large cards'),
  };
}

/// Device-local preferences (appearance, list density, notification toggles),
/// persisted with shared_preferences and applied app-wide.
///
/// Screens read it with `AppSettings.of(context)` (rebuilds on change) or
/// `AppSettings.maybeOf(context)` where a scope may be absent (tests).
class AppSettings extends ChangeNotifier {
  AppSettings();

  static const _prefix = 'mymaus.settings.';
  SharedPreferences? _prefs;
  bool loaded = false;

  AppSkin skin = AppSkin.system;
  ListDensity density = ListDensity.standard;
  ChatFontSize chatFontSize = ChatFontSize.standard;
  HomeView homeView = HomeView.cards;
  LanguageChoice language = LanguageChoice.phone;

  /// Paint the person's own chat bubbles in the accent colour.
  bool colorMyMessages = true;

  bool notifyBlocking = true;
  bool notifyMessages = true;
  bool notifyRoutines = true;
  bool notifyProgress = false;
  bool keepConnected = false;

  /// Download and install new GitHub releases of the app on its own.
  bool autoUpdate = true;

  /// The welcome screen was seen (or a computer was paired).
  bool welcomed = false;

  static AppSkin _legacySkin(String? palette, String? theme) =>
      switch ((palette, theme)) {
        ('forest', 'dark') => AppSkin.midnight,
        ('forest', _) => AppSkin.meadow,
        ('ocean', 'dark') => AppSkin.graphite,
        ('ocean', _) => AppSkin.lagoon,
        ('plum', 'light') => AppSkin.linen,
        ('plum', _) => AppSkin.dusk,
        ('clay', 'dark') => AppSkin.foundry,
        ('clay', _) => AppSkin.atelier,
        ('slate', 'dark') => AppSkin.graphite,
        ('slate', _) => AppSkin.linen,
        (_, 'dark') => AppSkin.midnight,
        (_, 'light') => AppSkin.daylight,
        _ => AppSkin.system,
      };

  /// Storage never answers in plain widget tests; defaults apply then.
  static Future<SharedPreferences> _open() =>
      SharedPreferences.getInstance().timeout(const Duration(seconds: 2));

  Future<void> load() async {
    try {
      final prefs = _prefs = await _open();
      T pick<T extends Enum>(List<T> values, String key, T fallback) {
        final name = prefs.getString('$_prefix$key');
        return values.where((v) => v.name == name).firstOrNull ?? fallback;
      }

      bool flag(String key, bool fallback) =>
          prefs.getBool('$_prefix$key') ?? fallback;
      skin = pick(
        AppSkin.values,
        'skin',
        _legacySkin(
          prefs.getString('${_prefix}palette'),
          prefs.getString('${_prefix}theme'),
        ),
      );
      density = pick(ListDensity.values, 'density', density);
      chatFontSize = pick(ChatFontSize.values, 'chatFontSize', chatFontSize);
      homeView = pick(HomeView.values, 'homeView', homeView);
      language = pick(LanguageChoice.values, 'language', language);
      colorMyMessages = flag('colorMyMessages', colorMyMessages);
      notifyBlocking = flag('notifyBlocking', notifyBlocking);
      notifyMessages = flag('notifyMessages', notifyMessages);
      notifyRoutines = flag('notifyRoutines', notifyRoutines);
      notifyProgress = flag('notifyProgress', notifyProgress);
      keepConnected = flag('keepConnected', keepConnected);
      autoUpdate = flag('autoUpdate', autoUpdate);
      welcomed = flag('welcomed', welcomed);
    } catch (_) {
      // Without storage the defaults apply for this run.
    }
    loaded = true;
    notifyListeners();
  }

  Future<void> _store(String key, Object value) {
    notifyListeners();
    return _write(key, value);
  }

  Future<void> _write(String key, Object value) async {
    try {
      final prefs = _prefs ??= await _open();
      if (value is bool) {
        await prefs.setBool('$_prefix$key', value);
      } else {
        await prefs.setString('$_prefix$key', '$value');
      }
    } catch (_) {
      // Kept in memory for this run.
    }
  }

  Future<void> setSkin(AppSkin value) {
    skin = value;
    return _store('skin', value.name);
  }

  Future<void> setDensity(ListDensity value) {
    density = value;
    return _store('density', value.name);
  }

  Future<void> setChatFontSize(ChatFontSize value) {
    chatFontSize = value;
    return _store('chatFontSize', value.name);
  }

  Future<void> setHomeView(HomeView value) {
    homeView = value;
    return _store('homeView', value.name);
  }

  Future<void> setLanguage(LanguageChoice value) {
    language = value;
    return _store('language', value.name);
  }

  Future<void> setColorMyMessages(bool value) {
    colorMyMessages = value;
    return _store('colorMyMessages', value);
  }

  Future<void> setNotify({bool? blocking, bool? messages, bool? routines}) {
    if (blocking == null && messages == null && routines == null) {
      return Future.value();
    }
    notifyBlocking = blocking ?? notifyBlocking;
    notifyMessages = messages ?? notifyMessages;
    notifyRoutines = routines ?? notifyRoutines;
    notifyListeners();
    return Future.wait([
      if (blocking != null) _write('notifyBlocking', blocking),
      if (messages != null) _write('notifyMessages', messages),
      if (routines != null) _write('notifyRoutines', routines),
    ]);
  }

  Future<void> setKeepConnected(bool value) {
    keepConnected = value;
    return _store('keepConnected', value);
  }

  Future<void> setNotifyProgress(bool value) {
    notifyProgress = value;
    return _store('notifyProgress', value);
  }

  Future<void> setAutoUpdate(bool value) {
    autoUpdate = value;
    return _store('autoUpdate', value);
  }

  Future<void> setWelcomed(bool value) {
    welcomed = value;
    return _store('welcomed', value);
  }

  static AppSettings of(BuildContext context) =>
      maybeOf(context) ?? (throw FlutterError('No AppSettingsScope found.'));

  static AppSettings? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppSettingsScope>()?.notifier;
}

/// Puts [AppSettings] above the navigator so every route can read it.
class AppSettingsScope extends InheritedNotifier<AppSettings> {
  const AppSettingsScope({
    super.key,
    required AppSettings settings,
    required super.child,
  }) : super(notifier: settings);
}
