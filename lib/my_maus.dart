import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app_language.dart';
import 'avatar_cache.dart';
import 'chat/message_row.dart' show bubbleColors;
import 'home/home_kit.dart';
import 'home/home_page.dart';
import 'home/home_widget.dart';
import 'home/onboarding.dart';
import 'home/roster.dart';
import 'home/sheets.dart' show showComputerSwitcher, showUpdatesSheet;
import 'home/splash.dart';
import 'notification_answers.dart';
import 'notifications.dart';
import 'protocol.dart';
import 'settings/app_settings.dart';
import 'settings/app_skin.dart';
import 'settings/app_updates.dart';
import 'settings/pairing_diagnostics_page.dart';
import 'share/share_page.dart';
import 'share/share_payload.dart';
import 'ui_common.dart';
import 'workspace.dart';

class MyMaus extends StatefulWidget {
  const MyMaus({super.key, this.settings});

  /// Read before the first frame, so a language picked in settings shows
  /// from the start. Left out, the app reads them itself.
  final AppSettings? settings;

  @override
  State<MyMaus> createState() => _MyMausState();
}

class _MyMausState extends State<MyMaus> with WidgetsBindingObserver {
  late final settings = widget.settings ?? AppSettings();
  late final _updates = AppUpdates(settings);
  final _routes = RouteObserver<PageRoute<dynamic>>();
  static const _language = MethodChannel('mymaus/language');
  LanguageChoice? _languageOnPhone;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    appLanguage = _pickedLanguage;
    settings.addListener(_applyLanguage);
    if (settings.loaded) {
      _tellPhoneLanguage();
      unawaited(_updates.start());
    } else {
      unawaited(settings.load().then((_) => _updates.start()));
    }
  }

  AppLanguage get _pickedLanguage =>
      settings.language.language ??
      phoneLanguage(WidgetsBinding.instance.platformDispatcher.locales);

  void _applyLanguage() {
    _tellPhoneLanguage();
    final language = _pickedLanguage;
    if (language == appLanguage) return;
    setState(() => appLanguage = language);
    // Words are picked when built, so every widget builds again in the new
    // language while open screens and the connection stay as they are.
    void rebuild(Element element) {
      element.markNeedsBuild();
      element.visitChildren(rebuild);
    }

    (context as Element).visitChildren(rebuild);
  }

  /// Android draws the notifications and the home widget itself.
  void _tellPhoneLanguage() {
    if (!settings.loaded || settings.language == _languageOnPhone) return;
    _languageOnPhone = settings.language;
    unawaited(
      _language
          .invokeMethod<bool>('set', settings.language.language?.name)
          .catchError((Object _) => false),
    );
  }

  @override
  void didChangeLocales(List<Locale>? locales) => _applyLanguage();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _updates.lifecycle(state);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    settings.removeListener(_applyLanguage);
    _updates.dispose();
    if (widget.settings == null) settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppSettingsScope(
    settings: settings,
    child: AppUpdatesScope(
      updates: _updates,
      child: ListenableBuilder(
        listenable: settings,
        builder: (context, _) => MaterialApp(
          title: 'MyMausApp',
          debugShowCheckedModeBanner: false,
          locale: appLanguage.locale,
          supportedLocales: [for (final l in AppLanguage.values) l.locale],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: mausTheme(Brightness.light, settings.skin),
          darkTheme: mausTheme(Brightness.dark, settings.skin),
          themeMode: settings.skin.themeMode,
          navigatorObservers: [_routes],
          home: Dashboard(routeObserver: _routes),
        ),
      ),
    ),
  );
}

/// Owns the workspace, the pairing deep link and shares from other apps, and
/// picks the first screen: welcome, unpaired, or the home roster.
class Dashboard extends StatefulWidget {
  const Dashboard({super.key, this.routeObserver});
  final RouteObserver<PageRoute<dynamic>>? routeObserver;

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  final store = Workspace();
  late final HomeFeed _feed;
  late final HomeWidgetSync _homeWidget;
  late final WorkStatusSync _workStatus;
  late final StreamSubscription<Uri> _links;
  late final StreamSubscription<SharedPayload> _shares;
  late final StreamSubscription<Json> _notices;
  final _liveQuestionCards = <(String, String), Json>{};
  Connection? _noticeConnection;
  Json? _notificationTarget;
  bool _reportedWidgetOffline = false;
  bool _openingNotification = false;
  bool _keptConnected = false;
  var _sharing = Future<void>.value();

  /// The star splash covers cold start until the roster can be shown, for at
  /// least one bounce and never longer than [_splashCap].
  static const _splashMin = Duration(milliseconds: 900);
  static const _splashCap = Duration(milliseconds: 2600);
  final _splashTimers = <Timer>[];
  bool _splashMinPassed = false;
  bool _splashCapPassed = false;
  bool _splashDone = false;
  bool _splashGone = false;

  /// Back from the background, reconnect now rather than after the backoff.
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _feed = HomeFeed(store);
    _lifecycle = AppLifecycleListener(onResume: store.resumed);
    _splashTimers
      ..add(Timer(_splashMin, () => setState(() => _splashMinPassed = true)))
      ..add(Timer(_splashCap, () => setState(() => _splashCapPassed = true)));
    _homeWidget = HomeWidgetSync(store, _feed);
    _workStatus = WorkStatusSync(store, _feed);
    store.addListener(_scheduleNotification);
    store.addListener(_scheduleConnectionService);
    unawaited(store.init());
    LiveNotifications.listen(
      _receiveNotification,
      onAnswer: _answerNotification,
      onWatchInstruction: _sendWatchInstruction,
      onDecision: _decideNotification,
    );
    unawaited(
      LiveNotifications.takeInitialTarget().then((target) {
        if (mounted && target != null) _receiveNotification(target);
      }),
    );
    _notices = store.frames.listen(_onNotificationFrame);
    _links = AppLinks().uriLinkStream.listen((uri) {
      if (uri.scheme == 'openmausbot' && uri.host == 'pair') {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !pairingOpen) {
            Navigator.of(context).popUntil((route) => route.isFirst);
            unawaited(_pair(uri.toString()));
          }
        });
        WidgetsBinding.instance.ensureVisualUpdate();
      }
    }, onError: (Object _) {});
    _shares = sharedPayloads().listen((payload) {
      // One share sheet at a time, in arrival order.
      _sharing = _sharing
          .then((_) => _share(payload))
          .catchError((Object _) {});
    });
  }

  void _onNotificationFrame(Json frame) {
    if (!mounted) return;
    final connection = store.current;
    if (_noticeConnection != connection) {
      _liveQuestionCards.clear();
      _noticeConnection = connection;
    }
    if (connection == null) return;
    if (frame['kind'] == 'message' || frame['kind'] == 'message.patch') {
      final row = object(frame['message']);
      final thread = field(frame, 'threadId');
      final id = field(row, 'id');
      if (thread != null && id != null) {
        final key = (thread, id);
        if (object(row?['card'])?['requestType'] == 'question') {
          _liveQuestionCards[key] = row!;
          if (_liveQuestionCards.length > 40) {
            _liveQuestionCards.remove(_liveQuestionCards.keys.first);
          }
        } else {
          _liveQuestionCards.remove(key);
        }
      }
      return;
    }
    if (frame['kind'] != 'notify') return;
    final settings = AppSettings.maybeOf(context);
    if (settings?.loaded != true) return;
    final notification = object(frame['notification']);
    unawaited(
      LiveNotifications.show(
        frame,
        connection,
        settings!,
        requestApi: store.api,
        liveQuestions: [
          if (notification?['kind'] == 'question')
            for (final entry in _liveQuestionCards.entries)
              if (entry.key.$1 == notification?['threadId']) entry.value,
        ],
        avatar: _noticeAvatar,
        roomName: (group) => field(store.rooms[group], 'name'),
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final settings = AppSettings.maybeOf(context);
    // The launcher needs the selected skin even if the app goes to the
    // background before Flutter's theme transition has finished.
    final theme = mausTheme(
      MediaQuery.platformBrightnessOf(context),
      settings?.skin ?? AppSkin.system,
    );
    final scheme = theme.colorScheme;
    final myBubble = bubbleColors(context, true, palette: scheme);
    if (theme.extension<SkinColors>() case final colors?) {
      _homeWidget.configureAppearance({
        'surface': scheme.surface.toARGB32(),
        'panel': colors.card.toARGB32(),
        'composer': colors.composer.toARGB32(),
        'dark': theme.brightness == Brightness.dark,
        'myBubble': myBubble.fill.toARGB32(),
        'myBubbleInk': myBubble.text.toARGB32(),
        'bubble': bubbleColors(context, false, palette: scheme).fill.toARGB32(),
        'action': scheme.primary.toARGB32(),
        'onAction': scheme.onPrimary.toARGB32(),
        'ink': colors.ink.toARGB32(),
        'muted': colors.inkSecondary.toARGB32(),
        'accent': colors.accentText.toARGB32(),
        'warning': waitingTone(scheme).toARGB32(),
      }, Localizations.localeOf(context).languageCode);
    }
    _workStatus.configure(
      enabled: settings?.loaded == true && settings!.notifyProgress,
      waiting: settings?.notifyBlocking == true,
    );
    _scheduleConnectionService();
  }

  void _scheduleConnectionService() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final desired =
          AppSettings.maybeOf(context)?.keepConnected == true &&
          store.current != null;
      if (desired == _keptConnected) return;
      _keptConnected = desired;
      unawaited(
        LiveNotifications.keepConnected(desired).then((applied) {
          if (!applied && desired && mounted && _keptConnected) {
            _keptConnected = false;
            unawaited(AppSettings.maybeOf(context)?.setKeepConnected(false));
            notice(
              context,
              tr(
                '백그라운드 연결을 켜지 못했어요.',
                "Couldn't turn on the background connection.",
              ),
            );
          }
        }),
      );
    });
  }

  /// The bot's own picture for its notification, when it has one.
  Future<Uint8List?> _noticeAvatar(String botId) async {
    final url = field(store.bots[botId], 'avatarUrl');
    final connection = store.current;
    final api = store.api;
    if (url == null ||
        url.isEmpty ||
        store.bots[botId]?['avatarCrop'] == 'mascot' ||
        connection == null ||
        api == null) {
      return null;
    }
    return store.avatars.read(
      AvatarCache.key(connection, url),
      () => api.readImage(url),
      persist: store.cacheChats,
    );
  }

  void _receiveNotification(Json target) {
    _notificationTarget = target;
    _reportedWidgetOffline = false;
    _scheduleNotification();
  }

  Future<NotificationDecision> _answerNotification(Json target) async {
    final api = store.api;
    if (api == null ||
        store.current?.origin.toString() != field(target, 'origin')) {
      return NotificationDecision.failed;
    }
    return submitNotificationAnswer(
      api,
      target,
      isCurrent: () => mounted && store.connected && identical(store.api, api),
    );
  }

  Future<NotificationDecision> _decideNotification(Json target) async {
    final api = store.api;
    if (api == null ||
        store.current?.origin.toString() != field(target, 'origin')) {
      return NotificationDecision.failed;
    }
    return submitNotificationDecision(
      api,
      target,
      isCurrent: () => mounted && store.connected && identical(store.api, api),
    );
  }

  Future<NotificationDecision> _sendWatchInstruction(Json target) async {
    final api = store.api;
    if (api == null ||
        store.current?.origin.toString() != field(target, 'origin')) {
      return NotificationDecision.failed;
    }
    return submitWatchInstruction(
      api,
      target,
      isCurrent: () => mounted && store.connected && identical(store.api, api),
    );
  }

  void _scheduleNotification() {
    if (_notificationTarget == null || _openingNotification || !mounted) return;
    _openingNotification = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _openingNotification = false;
      if (mounted) _openNotification();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _openNotification() {
    final target = _notificationTarget;
    if (target == null || store.starting || pairingOpen) return;
    if (target['widgetHome'] == '1') {
      _notificationTarget = null;
      Navigator.of(context).popUntil((route) => route.isFirst);
      return;
    }
    if (target['widgetUpdates'] == '1') {
      if (!store.connected &&
          store.current != null &&
          store.error == null &&
          !linkState(store).needsPairing) {
        return;
      }
      _notificationTarget = null;
      Navigator.of(context).popUntil((route) => route.isFirst);
      if (!store.connected) return;
      unawaited(
        showUpdatesSheet(
          context,
          store,
          () => Roster(
            store.bots,
            store.rooms,
            _feed.last,
            requests: _feed.openRequests,
            quiet: store.quietWaits,
          ).updates,
          feed: _feed,
          open: (row) => openConversation(
            context,
            store,
            row.item,
            room: row.room,
            thread: row.thread,
            homeFeed: _feed,
          ),
        ),
      );
      return;
    }
    if (int.tryParse(field(target, 'homeWidgetId') ?? '')
        case final widgetId?) {
      _notificationTarget = null;
      final navigator = Navigator.of(context);
      navigator.popUntil((route) => route.isFirst);
      unawaited(configureHomeWidget(context, store, widgetId));
      return;
    }
    final fromWidget = target['widgetOpen'] == '1';
    final requestedThread = field(target, 'thread');
    final group = field(target, 'group');
    final id = group ?? field(target, 'bot');
    final connection = store.connections
        .where(
          (candidate) => candidate.origin.toString() == field(target, 'origin'),
        )
        .firstOrNull;
    if (id == null ||
        connection == null ||
        (!fromWidget && requestedThread == null)) {
      _notificationTarget = null;
      if (fromWidget) {
        notice(
          context,
          tr(
            '홈 위젯 설정에서 대화를 다시 선택해 주세요.',
            'Choose the chat again in the home widget settings.',
          ),
        );
      }
      return;
    }
    if (connection != store.current) {
      if (fromWidget) Navigator.of(context).popUntil((route) => route.isFirst);
      unawaited(store.choose(connection).catchError((Object _) {}));
      return;
    }
    final item = (group != null ? store.rooms : store.bots)[id];
    final thread =
        requestedThread ??
        (item == null ? null : homeWidgetThreads(item).firstOrNull);
    final visibleInWidget =
        item != null &&
        item['hidden'] != true &&
        (requestedThread == null || homeWidgetThreads(item).contains(thread));
    final needsPairing = linkState(store).needsPairing;
    if (!store.connected &&
        !(fromWidget &&
            visibleInWidget &&
            !needsPairing &&
            thread != null &&
            store.hasSavedChat(thread))) {
      if (fromWidget &&
          (needsPairing || (!_reportedWidgetOffline && store.error != null))) {
        _reportedWidgetOffline = true;
        Navigator.of(context).popUntil((route) => route.isFirst);
        if (needsPairing) {
          _notificationTarget = null;
          notice(
            context,
            tr(
              '컴퓨터를 다시 페어링한 뒤 위젯을 열어 주세요.',
              'Pair your computer again, then open the widget.',
            ),
          );
        } else {
          notice(
            context,
            tr(
              '컴퓨터에 연결되면 위젯의 대화를 열어요.',
              "The widget's chat opens once your computer is connected.",
            ),
          );
        }
      }
      return;
    }
    _notificationTarget = null;
    if (fromWidget && !visibleInWidget) {
      notice(
        context,
        tr(
          '홈 위젯 설정에서 대화를 다시 선택해 주세요.',
          'Choose the chat again in the home widget settings.',
        ),
      );
      return;
    }
    final focus = field(target, 'messageId');
    if (item == null || store.active?.thread == thread && focus == null) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    unawaited(
      openConversation(
        context,
        store,
        item,
        room: group != null,
        thread: thread,
        focusMessageId: focus,
        homeFeed: _feed,
      ),
    );
  }

  Future<void> _share(SharedPayload payload) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => SharePage(store: store, payload: payload),
      ),
    );
  }

  @override
  void dispose() {
    _workStatus.dispose();
    _homeWidget.dispose();
    _feed.dispose();
    unawaited(_links.cancel());
    unawaited(_shares.cancel());
    unawaited(_notices.cancel());
    _lifecycle.dispose();
    for (final timer in _splashTimers) {
      timer.cancel();
    }
    LiveNotifications.listen(null);
    store.removeListener(_scheduleNotification);
    store.removeListener(_scheduleConnectionService);
    store.dispose();
    super.dispose();
  }

  Future<void> _pair([String? link]) async {
    await pairComputer(context, store, link);
    if (mounted && store.connections.isNotEmpty) {
      await AppSettings.maybeOf(context)?.setWelcomed(true);
    }
    _scheduleNotification();
  }

  void _diagnosePairings() => unawaited(
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => PairingDiagnosticsPage(store: store)),
    ),
  );

  /// Whether the first screen has something real to show: the roster (or
  /// its saved copy), an error, or a pairing step.
  bool get _readyToShow =>
      store.pairingIssue != null ||
      store.connections.isEmpty ||
      store.current == null ||
      store.bots.isNotEmpty ||
      store.rooms.isNotEmpty ||
      store.connected ||
      store.error != null;

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.maybeOf(context);
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final started = !store.starting && settings?.loaded != false;
        if (!_splashDone &&
            started &&
            (_splashCapPassed || _splashMinPassed && _readyToShow)) {
          _splashDone = true;
          for (final timer in _splashTimers) {
            timer.cancel();
          }
        }
        // The splash leaves the stack once faded; the screen beneath keeps
        // its place so the home state survives.
        return Stack(
          fit: StackFit.expand,
          children: [
            _screen(context, settings),
            if (!_splashGone)
              IgnorePointer(
                ignoring: _splashDone,
                child: AnimatedOpacity(
                  opacity: _splashDone ? 0 : 1,
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOut,
                  onEnd: () => setState(() => _splashGone = true),
                  child: const StarSplash(),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _screen(BuildContext context, AppSettings? settings) {
    if (store.starting || settings?.loaded == false) {
      return const Scaffold(backgroundColor: splashSky);
    }
    if (store.pairingIssue case final issue?) {
      return Scaffold(
        appBar: AppBar(title: const Text('MyMausApp')),
        body: SafeArea(
          child: PairingRecoveryView(
            issue: issue,
            onConnect: _pair,
            onRetry: () => unawaited(store.init()),
            onDiagnose: _diagnosePairings,
            onOther: store.connections.isEmpty
                ? null
                : () => showComputerSwitcher(context, store),
          ),
        ),
      );
    }
    if (store.connections.isEmpty || store.current == null) {
      if (settings?.welcomed != true && store.connections.isEmpty) {
        return WelcomePage(
          onConnect: _pair,
          onLater: () => settings?.setWelcomed(true),
        );
      }
      return Scaffold(
        appBar: AppBar(title: const Text('MyMausApp')),
        body: SafeArea(
          child: UnpairedView(
            onConnect: _pair,
            error: store.error,
            onDiagnose: _diagnosePairings,
          ),
        ),
      );
    }
    return HomePage(
      store: store,
      feed: _feed,
      routeObserver: widget.routeObserver,
    );
  }
}
