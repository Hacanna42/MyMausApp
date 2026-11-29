import 'dart:async';
import 'dart:convert';
import 'dart:io' show IOException;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../chat/cards_kit.dart';
import '../ui_common.dart';
import 'remote_controls.dart';

/// How many full browser views each bot has open on this phone. The computer
/// lets two views watch one bot's browser at a time, so the cards' previews
/// of a bot rest while its full view is open.
final openBrowserViews = ValueNotifier<Map<String, int>>(const {});

bool browserViewOpen(String botId) => (openBrowserViews.value[botId] ?? 0) > 0;

void _countBrowserView(String botId, int by) {
  final counts = {...openBrowserViews.value};
  final count = (counts[botId] ?? 0) + by;
  if (count > 0) {
    counts[botId] = count;
  } else {
    counts.remove(botId);
  }
  openBrowserViews.value = counts;
}

// The last view of each bot's browser this phone closed. The computer may
// count it for a moment longer, so the next view opened takes its place.
final _closedViews = <String, String>{};

/// Remembers [viewerId] as the view of [botId]'s browser just closed.
void browserViewClosed(String botId, String? viewerId) {
  if (viewerId != null) _closedViews[botId] = viewerId;
}

/// The view of [botId]'s browser just closed, for the next one to replace.
String? takeClosedBrowserView(String botId) => _closedViews.remove(botId);

/// What the person reads once a browser stream is refused for good.
String browserFailureText(Object failure) => switch (failure) {
  ApiError(status: 403) => tr(
    '컴퓨터에서 이 휴대폰의 브라우저 접근을 허용해 주세요.',
    'On your computer, allow this phone to use the browser.',
  ),
  ApiError(status: 429) => tr(
    '이 브라우저가 이미 다른 곳에서 열려 있어요. 컴퓨터의 브라우저 패널을 닫은 뒤 다시 연결해 주세요.',
    'This browser is already open somewhere else. Close the browser panel on your computer, then reconnect.',
  ),
  ApiError(:final status) => tr(
    '브라우저 연결이 멈췄어요. (HTTP $status)',
    'The browser connection stopped. (HTTP $status)',
  ),
  _ => tr('봇 브라우저에 연결할 수 없어요.', "Can't connect to the bot's browser."),
};

/// Stops a live view's events, then its connection: closing the connection
/// first would fail the stream after nobody is listening for it.
void endLiveStream(StreamSubscription<EventFrame>? events, MausApi? api) {
  if (events == null) {
    api?.close();
    return;
  }
  unawaited(
    events
        .cancel()
        .then((_) {}, onError: (Object _) {})
        .whenComplete(() => api?.close()),
  );
}

/// The bot's built-in browser, live: frames stream in over SSE, taps, scrolls
/// and typing go back as browser actions once the person takes control.
/// A request the person finishes from inside the view, such as a sign-in
/// card's Done. The view offers it while [pending] holds and closes once
/// [done] has answered it.
class PlaceFinish {
  const PlaceFinish({
    required this.label,
    required this.pending,
    required this.done,
    this.changes,
  });

  final String label;

  /// Whether the request still waits on the person, read on each build.
  final bool Function() pending;

  /// Answers the request; a failure is shown and the view stays open.
  final Future<void> Function() done;

  /// Fires when [pending] may have changed.
  final Listenable? changes;
}

class BrowserViewPage extends StatefulWidget {
  const BrowserViewPage({
    super.key,
    required this.api,
    required this.botId,
    required this.threadId,
    this.title,
    this.finish,
  });

  final MausApi api;
  final String botId;
  final String threadId;
  final String? title;

  /// Set only when opened from a request that this view can finish.
  final PlaceFinish? finish;

  @override
  State<BrowserViewPage> createState() => _BrowserViewPageState();
}

class _BrowserViewPageState extends State<BrowserViewPage>
    with WidgetsBindingObserver {
  StreamSubscription<EventFrame>? _events;
  MausApi? _streamApi;
  // A one-space seed lets a Backspace on the hidden field show up as a change.
  static const _seed = ' ';
  final _keys = TextEditingController(text: _seed);
  final _keyFocus = FocusNode();
  Size? _size;
  String? _viewer;
  // The view last given, which the next try replaces on the computer.
  String? _lastViewer;
  Uint8List? _frame;
  Size _page = Size.zero;
  String _url = '';
  bool _controlling = false;
  bool _heldElsewhere = false;
  String? _status = tr('브라우저에 연결하고 있어요', 'Opening the browser');
  bool _opening = true;
  bool _backgrounded = false;
  bool _trackpad = false;
  Future<bool>? _taking;
  Offset? _pointer;
  DateTime? _lastMove;
  final _zoom = RemoteZoom(center: false);
  // The page spot last tapped, which is usually the field being typed into.
  Offset? _lastTap;
  Offset? _doubleTapAt;
  // How the view sat before typing zoomed in, while it still follows the tap.
  (double, Offset)? _beforeTyping;
  bool _follow = false;
  bool _finishing = false;
  double _wheel = 0;
  int _attempt = 0;
  // Tries in a row that ended before a frame came, and the next one.
  int _failures = 0;
  Timer? _retry;

  /// How long to wait before each new try once a stream is refused or drops;
  /// the computer may still count a view this phone has just closed.
  static const _retryAfter = [
    Duration(milliseconds: 500),
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
  ];

  String get _base => '/api/bots/${routeId(widget.botId)}/browser';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _keyFocus.addListener(_keyFocusChanged);
    _countBrowserView(widget.botId, 1);
  }

  void _keyFocusChanged() {
    if (!mounted) return;
    setState(() {
      if (_keyFocus.hasFocus && _beforeTyping == null) {
        _beforeTyping = (_zoom.zoom, _zoom.view);
        if (_lastTap != null && !_trackpad) {
          _zoom.zoomTo(.8);
          _follow = true;
        }
      } else if (!_keyFocus.hasFocus && _beforeTyping != null) {
        if (_follow) {
          _zoom.zoom = _beforeTyping!.$1;
          _zoom.view = _beforeTyping!.$2;
        }
        _beforeTyping = null;
        _follow = false;
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_backgrounded &&
        (state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached)) {
      _backgrounded = true;
      _disconnect();
      _keyFocus.unfocus();
      _status = tr('화면을 다시 열고 있어요', 'Reopening the screen');
    } else if (_backgrounded && state == AppLifecycleState.resumed) {
      _backgrounded = false;
      if (_size case final size?) setState(() => _open(size));
    }
  }

  void _disconnect() {
    _attempt++;
    _retry?.cancel();
    _retry = null;
    if (_controlling || _taking != null) {
      unawaited(_act({'type': 'release'}, quiet: true));
    }
    _taking = null;
    endLiveStream(_events, _streamApi);
    _events = null;
    _streamApi = null;
    _viewer = null;
    _frame = null;
    _url = '';
    _controlling = false;
    _heldElsewhere = false;
    _pointer = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _disconnect();
    browserViewClosed(widget.botId, _lastViewer);
    _countBrowserView(widget.botId, -1);
    _keys.dispose();
    _keyFocus.removeListener(_keyFocusChanged);
    _keyFocus.dispose();
    super.dispose();
  }

  /// Opens the stream; [again] keeps counting the tries that already failed.
  void _open(Size size, {bool again = false}) {
    if (!again) _failures = 0;
    _retry?.cancel();
    _retry = null;
    _size = size;
    endLiveStream(_events, _streamApi);
    final streamApi = _streamApi = widget.api.fork();
    _opening = true;
    _status = tr('브라우저에 연결하고 있어요', 'Opening the browser');
    final attempt = ++_attempt;
    final resume = _lastViewer ??= takeClosedBrowserView(widget.botId);
    _events = streamApi
        .stream('$_base/live', {
          'threadId': widget.threadId,
          'width': '${size.width.round()}',
          'height': '${size.height.round()}',
          'selects': '1',
          // A view this phone just dropped would otherwise take a place.
          'resume': ?resume,
        })
        .listen(
          (event) {
            if (mounted && attempt == _attempt) _onEvent(event);
          },
          onError: (Object failure) {
            if (mounted && attempt == _attempt) {
              _lost(browserFailureText(failure), retry: _transient(failure));
            }
          },
          onDone: () {
            if (mounted && attempt == _attempt) {
              _lost(
                tr('브라우저 연결이 끊겼어요.', 'Lost the connection to the browser.'),
              );
            }
          },
        );
  }

  static bool _transient(Object failure) => switch (failure) {
    ApiError(status: 429 || 502 || 503 || 504) => true,
    TimeoutException() || IOException() => true,
    _ => false,
  };

  /// A refused or dropped stream is tried again a few times before the
  /// person is asked to reconnect.
  void _lost(String status, {bool retry = true}) {
    final size = _size;
    if (!retry ||
        size == null ||
        _backgrounded ||
        _failures >= _retryAfter.length) {
      setState(() => _closed(status));
      return;
    }
    final wait = _retryAfter[_failures++];
    setState(() {
      _disconnect();
      _opening = true;
      _status = tr('브라우저에 연결하고 있어요', 'Opening the browser');
    });
    _retry = Timer(wait, () {
      if (mounted && !_backgrounded) setState(() => _open(size, again: true));
    });
  }

  void _closed(String status) {
    _disconnect();
    _keyFocus.unfocus();
    _opening = false;
    _status = status;
  }

  void _onEvent(EventFrame frame) {
    final data = frame.data;
    switch (frame.event) {
      case 'ready':
        _viewer = field(data, 'viewerId');
        _lastViewer = _viewer ?? _lastViewer;
        setState(
          () => _status = _frame == null
              ? tr('화면을 기다리고 있어요', 'Waiting for the screen')
              : null,
        );
      case 'frame':
        final seq = data['seq'];
        final meta = object(data['metadata']) ?? const {};
        try {
          final bytes = base64Decode(field(data, 'data') ?? '');
          if (bytes.isEmpty) throw const FormatException('Empty browser frame');
          _failures = 0;
          setState(() {
            _frame = bytes;
            _opening = false;
            _status = null;
            _page = Size(
              (meta['deviceWidth'] as num?)?.toDouble() ?? 0,
              (meta['deviceHeight'] as num?)?.toDouble() ?? 0,
            );
          });
        } on FormatException {
          // A broken frame is skipped but still acknowledged.
        }
        if (seq is int) unawaited(_act({'type': 'ack', 'seq': seq}));
      case 'url':
        setState(() => _url = field(data, 'url') ?? '');
      case 'control':
        setState(() {
          _controlling = data['controlling'] == true;
          _heldElsewhere = data['held'] == true && data['owned'] != true;
        });
        if (_heldElsewhere) _keyFocus.unfocus();
      case 'waiting':
        setState(
          () => _status = tr(
            '브라우저가 열리기를 기다리고 있어요',
            'Waiting for the browser to open',
          ),
        );
      case 'error':
        _lost(
          tr('브라우저 화면을 열지 못했어요.', "Couldn't open the browser screen."),
          retry: data['retryable'] == true,
        );
    }
  }

  Future<bool> _act(Json body, {bool quiet = false}) async =>
      await _actionResult(body, quiet: quiet) != null;

  Future<Json?> _actionResult(Json body, {bool quiet = false}) async {
    final viewer = _viewer;
    if (viewer == null) return null;
    try {
      return await widget.api.call(
        'POST',
        '$_base/action',
        body: {'viewerId': viewer, ...body},
      );
    } catch (failure) {
      if (mounted && !quiet && body['type'] != 'ack') {
        notice(context, readable(failure));
      }
      return null;
    }
  }

  Future<bool> _ensureControl() async {
    if (_backgrounded || _viewer == null) return false;
    if (_controlling) return true;
    if (_heldElsewhere) {
      notice(
        context,
        tr(
          '다른 곳에서 브라우저를 조작하고 있어요.',
          'The browser is being controlled from somewhere else.',
        ),
      );
      return false;
    }
    final viewer = _viewer;
    final taking = _taking ??= _takeControl();
    try {
      final granted = await taking;
      return granted && mounted && !_backgrounded && _viewer == viewer;
    } finally {
      if (identical(_taking, taking)) _taking = null;
    }
  }

  Future<bool> _takeControl() async {
    final reply = await _actionResult({'type': 'take'});
    if (reply?['waited'] == true) {
      if (mounted) {
        notice(
          context,
          tr(
            '제어를 시작했어요. 화면을 확인하고 다시 눌러 주세요.',
            "You're in control now. Check the screen, then tap again.",
          ),
        );
      }
      return false;
    }
    return reply != null;
  }

  Offset? _toPage(Offset local) => _page.isEmpty ? null : _zoom.toScreen(local);

  Json _mouse(String type, Offset at, {int clicks = 0, double dy = 0}) => {
    'type': 'input_mouse',
    'eventType': type,
    'x': at.dx,
    'y': at.dy,
    'button': type == 'mousePressed' || type == 'mouseReleased'
        ? 'left'
        : 'none',
    'clickCount': clicks,
    'deltaX': 0,
    'deltaY': dy,
  };

  Future<void> _tap(Offset? at) async {
    if (at == null || !await _ensureControl()) return;
    await _act({
      'type': 'input_batch',
      'events': [
        _mouse('mousePressed', at, clicks: 1),
        _mouse('mouseReleased', at, clicks: 1),
      ],
    });
  }

  Offset get _cursor {
    final stored = _pointer ?? _page.center(Offset.zero);
    return Offset(
      stored.dx.clamp(0, (_page.width - 1).clamp(0, double.infinity)),
      stored.dy.clamp(0, (_page.height - 1).clamp(0, double.infinity)),
    );
  }

  void _touchTrackpad(ScaleUpdateDetails event) {
    final scale = _zoom.scale;
    if (_page.isEmpty || scale <= 0) return;
    final now = DateTime.now();
    final send =
        _lastMove == null || now.difference(_lastMove!).inMilliseconds >= 40;
    if (event.pointerCount > 1) {
      if (send && event.focalPointDelta.dy.abs() > 1 && _controlling) {
        _lastMove = now;
        unawaited(
          _act(
            _mouse(
              'mouseWheel',
              _cursor,
              dy: -event.focalPointDelta.dy / scale,
            ),
            quiet: true,
          ),
        );
      }
      return;
    }
    setState(() => _pointer = _cursor + event.focalPointDelta / scale);
    if (send && _controlling) {
      _lastMove = now;
      unawaited(_act(_mouse('mouseMoved', _cursor), quiet: true));
    }
  }

  Future<void> _navigateHistory(String direction) async {
    if (await _ensureControl()) await _act({'type': direction});
  }

  Future<void> _scroll(Offset local, double dy) async {
    final at = _toPage(local);
    if (at == null || !await _ensureControl()) return;
    await _act(_mouse('mouseWheel', at, dy: dy));
  }

  void _startTouch(ScaleStartDetails event) {
    _follow = false;
    _wheel = 0;
    _zoom.pinchStart(event.localFocalPoint);
  }

  /// Two fingers zoom the picture; one finger pans it, and once the picture
  /// reaches its edge the rest of the drag scrolls the page.
  void _moveTouch(ScaleUpdateDetails event) {
    if (_page.isEmpty) return;
    if (event.pointerCount > 1) {
      setState(() => _zoom.pinch(event.scale, event.localFocalPoint));
      return;
    }
    final left = _zoom.panBy(event.focalPointDelta);
    setState(() {});
    _wheel += left.dy;
    if (_wheel.abs() < 24) return;
    final dy = _wheel * 2 / _zoom.zoom;
    _wheel = 0;
    _scroll(event.localFocalPoint, dy);
  }

  void _fit() => setState(() {
    _zoom.reset();
    _follow = false;
  });

  Future<void> _finish(PlaceFinish finish) async {
    if (_finishing) return;
    setState(() => _finishing = true);
    try {
      await finish.done();
      if (mounted) Navigator.of(context).maybePop();
    } catch (failure) {
      if (mounted) {
        notice(context, readable(failure));
        setState(() => _finishing = false);
      }
    }
  }

  /// The request's own Done, offered while it still waits on the person.
  Widget _finishButton(PlaceFinish finish) => ListenableBuilder(
    listenable: finish.changes ?? Listenable.merge(const []),
    builder: (context, _) {
      if (!finish.pending()) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        child: FilledButton.icon(
          onPressed: _finishing ? null : () => _finish(finish),
          icon: _finishing
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check),
          label: Text(finish.label),
        ),
      );
    },
  );

  void _zoomToggle() {
    final at = _doubleTapAt;
    if (at == null || _page.isEmpty) return;
    setState(() {
      _zoom.toggleAt(at);
      _follow = false;
    });
  }

  Future<void> _key(String key, {String? text, int code = 0}) async {
    if (!await _ensureControl()) return;
    await _act({
      'type': 'input_batch',
      'events': [
        {
          'type': 'input_keyboard',
          'eventType': 'keyDown',
          'key': key,
          'windowsVirtualKeyCode': code,
          'text': ?text,
        },
        {
          'type': 'input_keyboard',
          'eventType': 'keyUp',
          'key': key,
          'windowsVirtualKeyCode': code,
        },
      ],
    });
  }

  Future<void> _typed(String value) async {
    _keys.value = const TextEditingValue(
      text: _seed,
      selection: TextSelection.collapsed(offset: 1),
    );
    if (value.isEmpty) {
      await _key('Backspace', code: 8);
      return;
    }
    final text = value.startsWith(_seed) ? value.substring(1) : value;
    if (text.isEmpty || !await _ensureControl()) return;
    await _act({'type': 'input_keyboard', 'eventType': 'char', 'text': text});
  }

  Future<void> _navigate() async {
    final url = await askText(
      context,
      title: tr('주소 열기', 'Go to address'),
      initial: _url,
      hint: 'https://',
      action: tr('열기', 'Open'),
      keyboard: TextInputType.url,
      maxLength: null,
    );
    final link = url == null ? null : safeLink(url);
    if (!mounted || link == null) return;
    if (!await _ensureControl()) return;
    await _act({'type': 'navigate', 'url': link.toString()});
  }

  @override
  Widget build(BuildContext context) {
    final background = softSurface(context, strength: .035);
    final canControl = _viewer != null && !_heldElsewhere;
    // The keyboard only covers the picture; the page keeps its size, so the
    // spot being typed into does not jump around.
    final typing = _keyFocus.hasFocus && _frame != null;
    final keyboard = typing || MediaQuery.viewInsetsOf(context).bottom > 0;
    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(
        backgroundColor: background,
        centerTitle: true,
        title: Column(
          children: [
            Text(widget.title ?? tr('봇의 브라우저', "Bot's browser")),
            if (_url.isNotEmpty)
              Text(
                Uri.tryParse(_url)?.host ?? _url,
                style: Theme.of(context).textTheme.bodySmall,
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: RemoteViewport(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final size = Size(
                      constraints.maxWidth,
                      constraints.maxHeight,
                    );
                    if (!_backgrounded &&
                        !keyboard &&
                        !size.isEmpty &&
                        (_size == null ||
                            (_size!.width - size.width).abs() > 1 ||
                            (_size!.height - size.height).abs() > 1)) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (!mounted || _backgrounded) return;
                        if (_viewer == null || _size == null) {
                          setState(() => _open(size));
                        } else {
                          _size = size;
                          _act({
                            'type': 'resize',
                            'width': size.width.round(),
                            'height': size.height.round(),
                          });
                        }
                      });
                    }
                    _zoom.layout(size, _page, freeze: keyboard);
                    if (_follow && _lastTap != null) _zoom.show(_lastTap!);
                    final frame = _frame;
                    return Stack(
                      children: [
                        if (frame != null && !_page.isEmpty)
                          Positioned.fromRect(
                            rect: _zoom.rect,
                            child: Image.memory(
                              frame,
                              gaplessPlayback: true,
                              fit: BoxFit.fill,
                            ),
                          )
                        else if (frame != null)
                          Align(
                            alignment: Alignment.topCenter,
                            child: Image.memory(
                              frame,
                              gaplessPlayback: true,
                              fit: BoxFit.fitWidth,
                              width: size.width,
                            ),
                          ),
                        if (frame != null)
                          Positioned.fill(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTapUp: (tap) {
                                if (_trackpad) {
                                  _tap(_cursor);
                                  return;
                                }
                                final at = _toPage(tap.localPosition);
                                if (at != null) _lastTap = at;
                                _tap(at);
                              },
                              // Touch zooms on a double tap; the trackpad
                              // keeps its taps as clicks without a delay.
                              onDoubleTapDown: _trackpad
                                  ? null
                                  : (tap) => _doubleTapAt = tap.localPosition,
                              onDoubleTap: _trackpad ? null : _zoomToggle,
                              onScaleStart: _trackpad ? null : _startTouch,
                              onScaleUpdate: _trackpad
                                  ? _touchTrackpad
                                  : _moveTouch,
                            ),
                          ),
                        if (frame != null && _trackpad && !_page.isEmpty)
                          Positioned.fromRect(
                            rect: _zoom.toLocal(_cursor) & const Size(24, 24),
                            child: const IgnorePointer(
                              child: Icon(
                                Icons.near_me,
                                color: Colors.amber,
                                size: 24,
                              ),
                            ),
                          ),
                        if (frame != null && _zoom.zoomed)
                          ZoomReset(zoom: _zoom.zoom, onReset: _fit),
                        if (_status case final status?)
                          Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_opening && frame == null)
                                  const CircularProgressIndicator(),
                                const SizedBox(height: 16),
                                Text(status, textAlign: TextAlign.center),
                                if (!_opening && frame == null)
                                  TextButton(
                                    onPressed: () =>
                                        setState(() => _open(size)),
                                    child: Text(tr('다시 연결', 'Reconnect')),
                                  ),
                              ],
                            ),
                          ),
                        // Invisible field that carries the phone keyboard.
                        Positioned(
                          left: 0,
                          bottom: 0,
                          width: 1,
                          height: 1,
                          child: Opacity(
                            opacity: 0,
                            child: TextField(
                              controller: _keys,
                              focusNode: _keyFocus,
                              autocorrect: false,
                              enableSuggestions: false,
                              onChanged: _typed,
                              onSubmitted: (_) {
                                _key('Enter', text: '\r', code: 13);
                                _keyFocus.requestFocus();
                              },
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
            if (widget.finish case final finish? when !typing)
              _finishButton(finish),
            if (typing)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: tr('키보드 닫기', 'Hide keyboard'),
                      onPressed: _keyFocus.unfocus,
                      icon: const Icon(Icons.keyboard_hide_outlined),
                    ),
                    for (final (label, key, code) in const [
                      ('Esc', 'Escape', 27),
                      ('Tab', 'Tab', 9),
                      ('←', 'ArrowLeft', 37),
                      ('↑', 'ArrowUp', 38),
                      ('↓', 'ArrowDown', 40),
                      ('→', 'ArrowRight', 39),
                      ('Enter', 'Enter', 13),
                    ])
                      TextButton(
                        onPressed: () => _key(key, code: code),
                        child: Text(label),
                      ),
                  ],
                ),
              )
            else
              RemoteDock(
                status: _heldElsewhere
                    ? tr(
                        '다른 곳에서 브라우저를 조작하고 있어요',
                        'Controlled from somewhere else',
                      )
                    : _controlling
                    ? (_trackpad
                          ? tr('내가 조작 중 · 트랙패드', "You're in control · Trackpad")
                          : tr('내가 조작 중 · 직접 터치', "You're in control · Touch"))
                    : _frame == null
                    ? (_opening
                          ? tr('브라우저 연결 중', 'Opening the browser')
                          : tr('연결이 끊겼어요', 'Disconnected'))
                    : tr('브라우저 화면 보기', 'Watching the browser'),
                active: _controlling,
                alert: _heldElsewhere || (_frame == null && !_opening),
                primary: FilledButton.tonalIcon(
                  onPressed: !canControl
                      ? null
                      : () => _controlling
                            ? _act({'type': 'release'})
                            : _ensureControl(),
                  icon: Icon(
                    _controlling
                        ? Icons.stop_rounded
                        : Icons.touch_app_outlined,
                  ),
                  label: Text(
                    _controlling
                        ? tr('조작 끝내기', 'Stop controlling')
                        : tr('직접 조작하기', 'Take over'),
                  ),
                ),
                actions: [
                  for (final (label, icon, action) in [
                    (tr('이전 페이지', 'Back'), Icons.arrow_back, 'back'),
                    (tr('다음 페이지', 'Forward'), Icons.arrow_forward, 'forward'),
                    (tr('새로고침', 'Reload'), Icons.refresh, 'reload'),
                  ])
                    DockIcon(
                      label: label,
                      icon: icon,
                      onPressed: canControl
                          ? () => _navigateHistory(action)
                          : null,
                    ),
                  DockIcon(
                    label: tr('주소 열기', 'Go to address'),
                    icon: Icons.language_outlined,
                    onPressed: canControl ? _navigate : null,
                  ),
                  DockIcon(
                    label: _keyFocus.hasFocus
                        ? tr('키보드 닫기', 'Hide keyboard')
                        : tr('키보드 열기', 'Show keyboard'),
                    selected: _keyFocus.hasFocus,
                    icon: _keyFocus.hasFocus
                        ? Icons.keyboard_hide_outlined
                        : Icons.keyboard_outlined,
                    onPressed: canControl
                        ? () async {
                            if (_keyFocus.hasFocus) {
                              _keyFocus.unfocus();
                            } else if (await _ensureControl()) {
                              _keyFocus.requestFocus();
                            }
                          }
                        : null,
                  ),
                  DockIcon(
                    label: _trackpad
                        ? tr('직접 터치로 전환', 'Switch to touch')
                        : tr('트랙패드로 전환', 'Switch to trackpad'),
                    selected: _trackpad,
                    onPressed: _frame == null
                        ? null
                        : () => setState(() {
                            _trackpad = !_trackpad;
                            _pointer = null;
                          }),
                    icon: _trackpad
                        ? Icons.touch_app_outlined
                        : Icons.mouse_outlined,
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
