import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import 'browser_view.dart';
import 'computer_view.dart';
import 'local_vm_control.dart';

/// Where a card shows the bot working: its own browser or a desktop.
enum PreviewPlace { browser, localVm, remote }

/// The bot's browser or desktop shown live inside a message. Tapping it opens
/// the full view; the preview only watches, so the bot's page keeps its own
/// size. Until a picture arrives it says whether one is on its way.
class PlacePreview extends StatefulWidget {
  const PlacePreview({
    super.key,
    required this.api,
    required this.botId,
    required this.threadId,
    required this.place,
    required this.label,
    required this.onOpen,
    this.enabled = true,
    this.paused = false,
  });

  final MausApi api;
  final String botId;
  final String threadId;
  final PreviewPlace place;

  /// What opening it does, read out by screen readers.
  final String label;
  final bool enabled;

  /// Rests while the full view is open from somewhere else on the card.
  final bool paused;

  /// Opens the full view; the preview pauses until it closes.
  final Future<void> Function() onOpen;

  /// How often a desktop still is retaken while the preview is shown.
  static const desktopEvery = Duration(seconds: 4);

  @override
  State<PlacePreview> createState() => _PlacePreviewState();
}

class _PlacePreviewState extends State<PlacePreview>
    with WidgetsBindingObserver {
  Uint8List? _frame;
  bool _failed = false;
  bool _away = false;
  bool _opening = false;
  int _attempt = 0;
  _BrowserFeed? _feed;
  Timer? _timer;

  bool get _watching =>
      widget.enabled &&
      !widget.paused &&
      !_away &&
      !_opening &&
      !(widget.place == PreviewPlace.browser && browserViewOpen(widget.botId));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    openBrowserViews.addListener(_fullViewsChanged);
    _frame = _lastSeen();
    _start();
  }

  /// The browser as last seen here, shown until the live picture reconnects.
  Uint8List? _lastSeen() => widget.place == PreviewPlace.browser
      ? _BrowserFeed.lastFrame(widget.botId, widget.threadId)
      : null;

  @override
  void didUpdateWidget(PlacePreview old) {
    super.didUpdateWidget(old);
    if (old.api != widget.api ||
        old.botId != widget.botId ||
        old.threadId != widget.threadId ||
        old.place != widget.place ||
        old.enabled != widget.enabled ||
        old.paused != widget.paused) {
      _stop();
      if (old.botId != widget.botId ||
          old.threadId != widget.threadId ||
          old.place != widget.place) {
        _frame = _lastSeen();
      }
      _start();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final away =
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden;
    if (away == _away) return;
    _away = away;
    away ? _stop() : _start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    openBrowserViews.removeListener(_fullViewsChanged);
    _stop();
    super.dispose();
  }

  // Runs while a full view opens or closes, so it only starts or stops.
  void _fullViewsChanged() {
    if (widget.place != PreviewPlace.browser) return;
    if (!_watching) {
      _stop();
    } else if (_feed == null) {
      _start();
    }
  }

  void _start() {
    if (!_watching) return;
    final attempt = ++_attempt;
    if (widget.place == PreviewPlace.browser) {
      _feed = _BrowserFeed.join(
        widget.api,
        widget.botId,
        widget.threadId,
        _feedChanged,
      );
    } else {
      unawaited(_snap(attempt));
    }
  }

  void _stop() {
    _attempt++;
    _timer?.cancel();
    _timer = null;
    final feed = _feed;
    _feed = null;
    if (feed != null) {
      // The last picture stays up until the next one arrives.
      _frame = feed.frame ?? _frame;
      feed.leave(_feedChanged);
    }
  }

  void _feedChanged() {
    final feed = _feed;
    if (!mounted || feed == null) return;
    setState(() => _failed = feed.failed && (feed.frame ?? _frame) == null);
  }

  Future<void> _snap(int attempt) async {
    try {
      final bytes = await captureDesktop(
        widget.api,
        widget.botId,
        widget.threadId,
        widget.place == PreviewPlace.remote
            ? DesktopSurface.remote
            : DesktopSurface.localVm,
      );
      if (!mounted || attempt != _attempt) return;
      setState(() {
        _frame = bytes;
        _failed = false;
      });
    } catch (_) {
      if (!mounted || attempt != _attempt) return;
      setState(() => _failed = _frame == null);
    }
    if (!mounted || attempt != _attempt) return;
    _timer = Timer(PlacePreview.desktopEvery, () {
      if (mounted && attempt == _attempt) unawaited(_snap(attempt));
    });
  }

  Future<void> _open() async {
    if (_opening) return;
    // The full view watches on its own, so this one rests meanwhile.
    _stop();
    setState(() => _opening = true);
    try {
      await widget.onOpen();
    } finally {
      if (mounted) {
        setState(() => _opening = false);
        _start();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final frame = _feed?.frame ?? _frame;
    final icon = widget.place == PreviewPlace.browser
        ? Icons.language
        : Icons.desktop_windows_outlined;
    final empty = _failed || !widget.enabled;
    final quiet = scheme.onSurfaceVariant;
    return Semantics(
      button: true,
      enabled: widget.enabled,
      label: widget.label,
      excludeSemantics: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: AspectRatio(
          aspectRatio: 16 / 10,
          child: Material(
            color: softSurface(context, strength: .065),
            child: InkWell(
              onTap: widget.enabled ? _open : null,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (frame != null)
                    Image.memory(
                      frame,
                      fit: BoxFit.cover,
                      alignment: Alignment.topCenter,
                      gaplessPlayback: true,
                    )
                  else
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (empty)
                              Icon(
                                icon,
                                size: 28,
                                color: quiet.withValues(alpha: .6),
                              )
                            else
                              SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: quiet.withValues(alpha: .7),
                                ),
                              ),
                            const SizedBox(height: 10),
                            Text(
                              keepWords(
                                empty
                                    ? tr(
                                        '아직 보여 줄 화면이 없어요',
                                        'Nothing to show yet',
                                      )
                                    : tr('화면을 불러오는 중…', 'Loading the screen…'),
                              ),
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(
                                context,
                              ).textTheme.bodySmall?.copyWith(color: quiet),
                            ),
                          ],
                        ),
                      ),
                    ),
                  // A small corner mark says the picture opens bigger.
                  if (widget.enabled)
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: scheme.surface.withValues(alpha: .92),
                          shape: BoxShape.circle,
                          border: Border.all(color: scheme.outlineVariant),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(
                            Icons.open_in_full,
                            size: 16,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One live picture of a bot's browser, shared by every card showing it. The
/// computer lets two views watch one browser at a time, so a chat with several
/// cards for the same bot takes only one of them.
class _BrowserFeed extends ChangeNotifier {
  _BrowserFeed(this._key);

  static final _feeds = <(MausApi, String, String), _BrowserFeed>{};

  // The newest picture of each bot's browser, kept so a card that shows it
  // again starts from it instead of an empty box. Memory only.
  static final _lastFrames = <(String, String), Uint8List>{};

  static Uint8List? lastFrame(String botId, String threadId) =>
      _lastFrames[(botId, threadId)];

  static _BrowserFeed join(
    MausApi api,
    String botId,
    String threadId,
    VoidCallback listener,
  ) {
    final key = (api, botId, threadId);
    final feed = _feeds[key] ??= _BrowserFeed(key).._watch();
    feed._watchers++;
    feed.addListener(listener);
    return feed;
  }

  final (MausApi, String, String) _key;
  int _watchers = 0;
  bool _ended = false;
  int _attempt = 0;
  MausApi? _streamApi;
  StreamSubscription<EventFrame>? _events;
  String? _viewer;
  // The view last given, which the next stream replaces on the computer.
  String? _lastViewer;
  Timer? _retry;
  Uint8List? frame;
  bool failed = false;

  MausApi get _api => _key.$1;
  String get _browser => '/api/bots/${routeId(_key.$2)}/browser';

  void leave(VoidCallback listener) {
    removeListener(listener);
    if (--_watchers > 0) return;
    _feeds.remove(_key);
    _ended = true;
    _halt();
    browserViewClosed(_key.$2, _lastViewer);
    dispose();
  }

  void _halt() {
    _attempt++;
    _retry?.cancel();
    _retry = null;
    endLiveStream(_events, _streamApi);
    _events = null;
    _streamApi = null;
    _viewer = null;
  }

  void _watch() {
    final attempt = ++_attempt;
    final api = _streamApi = _api.fork();
    final resume = _lastViewer ??= takeClosedBrowserView(_key.$2);
    // No size: a view that asks for none leaves the bot's page as it is.
    _events = api
        .stream('$_browser/live', {'threadId': _key.$3, 'resume': ?resume})
        .listen(
          (event) {
            if (!_ended && attempt == _attempt) _onEvent(event);
          },
          onError: (Object _) => _lost(attempt),
          onDone: () => _lost(attempt),
        );
  }

  void _lost(int attempt) {
    if (_ended || attempt != _attempt) return;
    _halt();
    failed = frame == null;
    notifyListeners();
    // A dropped stream is tried again a little later while still shown.
    _retry = Timer(const Duration(seconds: 5), () {
      _retry = null;
      if (!_ended) _watch();
    });
  }

  void _expecting() {
    if (!failed) return;
    failed = false;
    notifyListeners();
  }

  void _onEvent(EventFrame event) {
    final data = event.data;
    switch (event.event) {
      case 'ready':
        _viewer = field(data, 'viewerId');
        _lastViewer = _viewer ?? _lastViewer;
        _expecting();
      case 'waiting':
        // The browser is busy or still starting; its picture is on its way.
        _expecting();
      case 'frame':
        try {
          final bytes = base64Decode(field(data, 'data') ?? '');
          if (bytes.isNotEmpty) {
            frame = bytes;
            _lastFrames[(_key.$2, _key.$3)] = bytes;
            failed = false;
            notifyListeners();
          }
        } on FormatException {
          // A broken frame is skipped but still acknowledged.
        }
        final seq = data['seq'];
        final viewer = _viewer;
        if (seq is int && viewer != null) {
          unawaited(
            _api
                .call(
                  'POST',
                  '$_browser/action',
                  body: {'viewerId': viewer, 'type': 'ack', 'seq': seq},
                )
                .then((_) {}, onError: (Object _) {}),
          );
        }
      case 'error':
        if (frame == null) {
          failed = true;
          notifyListeners();
        }
    }
  }
}
