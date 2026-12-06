import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import 'local_vm_control.dart';
import 'remote_controls.dart';
import 'rfb.dart';

class LocalVmControlPage extends StatefulWidget {
  const LocalVmControlPage({super.key, required this.control});
  final LocalVmControl control;

  @override
  State<LocalVmControlPage> createState() => _LocalVmControlPageState();
}

class _LocalVmControlPageState extends State<LocalVmControlPage>
    with WidgetsBindingObserver {
  static const _seed = TextEditingValue(
    text: ' ',
    selection: TextSelection.collapsed(offset: 1),
  );
  final _input = TextEditingController.fromValue(_seed);
  final _keyboard = FocusNode();
  final _modifiers = <int>{};
  static const _modifierKeys = {
    'Ctrl': 0xffe3,
    'Alt': 0xffe9,
    'Shift': 0xffe1,
    'Super': 0xffeb,
  };
  Timer? _opening;
  bool _ended = false;
  bool _typing = false;
  int? _pointer;
  final _zoom = RemoteZoom();
  // Touches on the screen, so a second finger turns a tap into a pinch.
  final _touches = <int, Offset>{};
  // A finger's press waits briefly in case a second finger follows.
  Timer? _hold;
  Offset? _pressAt;
  bool _pinching = false;
  Offset _pinchLeft = Offset.zero;
  double _pinchSpan = 0;
  double _wheel = 0;
  // The desktop spot last touched, which is usually where typing goes.
  Offset? _lastTap;
  (double, Offset)? _beforeTyping;
  bool _follow = false;
  RfbClient? _viewer;
  ui.Image? _image;
  String get _place => widget.control.surface.label;
  late String _status = tr('$_place에 연결하고 있어요…', 'Connecting to the $_place…');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _input.addListener(_type);
    _opening = Timer(const Duration(seconds: 50), () {
      _end(
        tr(
          '$_place 화면이 응답하지 않아 연결을 닫았어요.',
          "The $_place screen didn't respond, so MyMausApp closed the connection.",
        ),
      );
    });
    unawaited(_connect());
  }

  Future<void> _connect() async {
    try {
      final result = await widget.control.connect();
      if (_ended) return;
      _viewer = result.viewer;
      await for (final frame in result.viewer.frames(result.password)) {
        if (_ended) break;
        final image = await _render(frame);
        if (_ended) {
          image.dispose();
          break;
        }
        _opening?.cancel();
        final previous = _image;
        setState(() => _image = image);
        previous?.dispose();
      }
      if (!_ended) {
        _end(tr('$_place 연결이 끝났어요.', 'The $_place connection ended.'));
      }
    } catch (error) {
      if (!_ended) {
        _end(switch (error) {
          ApiError(status: 401) => tr(
            '기기 연결이 만료됐어요. 다시 페어링해 주세요.',
            'This connection has expired. Pair this phone again.',
          ),
          ApiError(status: 403) => tr(
            '이 휴대폰에 컴퓨터 제어를 허용해 주세요.',
            'Allow this phone to control the computer.',
          ),
          ApiError(status: 409) => tr(
            '이 대화에서는 컴퓨터를 조작할 수 없어요.',
            "You can't control the computer from this chat.",
          ),
          _ => tr('$_place에 연결할 수 없어요.', "Can't connect to the $_place."),
        });
      }
    }
  }

  Future<ui.Image> _render(DesktopFrame frame) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(frame.pixels);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: frame.width,
      height: frame.height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    try {
      final codec = await descriptor.instantiateCodec();
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _end(
        tr(
          '앱이 백그라운드로 전환되어 화면 제어를 종료했어요.',
          'Screen control ended because the app went to the background.',
        ),
      );
    }
  }

  void _end(String status) {
    if (_ended) return;
    _ended = true;
    _opening?.cancel();
    unawaited(widget.control.close());
    _keyboard.unfocus();
    final image = _image;
    setState(() {
      _status = status;
      _image = null;
      _typing = false;
      _modifiers.clear();
    });
    image?.dispose();
  }

  @override
  void dispose() {
    _ended = true;
    _opening?.cancel();
    _hold?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(widget.control.close());
    _keyboard.dispose();
    _input.dispose();
    _image?.dispose();
    super.dispose();
  }

  void _type() {
    final value = _input.value;
    if (_ended || value.text == _seed.text || !value.composing.isCollapsed) {
      return;
    }
    _input.value = _seed;
    if (value.text.isEmpty) {
      _press(0xff08);
      return;
    }
    final text = value.text.startsWith(' ')
        ? value.text.substring(1)
        : value.text;
    for (final rune in text.replaceAll('\r\n', '\n').runes) {
      _press(switch (rune) {
        0x0a || 0x0d => 0xff0d,
        0x09 => 0xff09,
        <= 0xff => rune,
        _ => 0x01000000 | rune,
      });
    }
  }

  void _press(int code) {
    final viewer = _viewer;
    if (_ended || viewer == null) return;
    viewer.pressKey(code, modifiers: _modifiers.toList(growable: false));
    if (_modifiers.isNotEmpty) setState(_modifiers.clear);
  }

  Widget _keyboardShortcuts() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Row(
      spacing: 6,
      children: [
        for (final entry in _modifierKeys.entries)
          FilterChip(
            label: Text(entry.key),
            showCheckmark: false,
            selected: _modifiers.contains(entry.value),
            onSelected: (selected) {
              setState(() {
                if (selected) {
                  _modifiers.add(entry.value);
                } else {
                  _modifiers.remove(entry.value);
                }
              });
              _keyboard.requestFocus();
            },
          ),
        TextButton(onPressed: () => _press(0xff1b), child: const Text('Esc')),
        TextButton(onPressed: () => _press(0xff09), child: const Text('Tab')),
        for (final (label, icon, code) in [
          (tr('왼쪽', 'Left'), Icons.arrow_back, 0xff51),
          (tr('위', 'Up'), Icons.arrow_upward, 0xff52),
          (tr('오른쪽', 'Right'), Icons.arrow_forward, 0xff53),
          (tr('아래', 'Down'), Icons.arrow_downward, 0xff54),
        ])
          IconButton(
            tooltip: label,
            onPressed: () => _press(code),
            icon: Icon(icon),
          ),
      ],
    ),
  );

  void _point(Offset local, int buttons) {
    if (_ended || _image == null) return;
    final at = _zoom.toScreen(local, clamp: true);
    if (at == null) return;
    _viewer?.pointer(at.dx.floor(), at.dy.floor(), buttons);
  }

  int _buttons(PointerEvent event) => event.kind == PointerDeviceKind.touch
      ? 1
      : ((event.buttons & kPrimaryButton) != 0 ? 1 : 0) |
            ((event.buttons & kSecondaryButton) != 0 ? 4 : 0) |
            ((event.buttons & kTertiaryButton) != 0 ? 2 : 0);

  void _flushPress() {
    _hold?.cancel();
    _hold = null;
    final at = _pressAt;
    _pressAt = null;
    if (at != null) _point(at, 1);
  }

  void _down(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.touch) {
      if (_pointer != null) return;
      _pointer = event.pointer;
      _point(event.localPosition, _buttons(event));
      return;
    }
    _touches[event.pointer] = event.localPosition;
    if (_touches.length == 1) {
      _pointer = event.pointer;
      _pressAt = event.localPosition;
      _hold = Timer(const Duration(milliseconds: 120), _flushPress);
    } else if (_touches.length == 2) {
      // A second finger means zoom or scroll, not a mouse drag.
      if (_pressAt != null) {
        _hold?.cancel();
        _hold = null;
        _pressAt = null;
      } else if (_pointer case final first?) {
        _point(_touches[first] ?? event.localPosition, 0);
      }
      _pointer = null;
      _pinching = true;
      _follow = false;
      _wheel = 0;
      _pinchLeft = Offset.zero;
      _pinchSpan = _span();
      _zoom.pinchStart(_focal());
    }
  }

  Offset _focal() {
    final points = _touches.values.take(2).toList();
    return (points.first + points.last) / 2;
  }

  double _span() {
    final points = _touches.values.take(2).toList();
    return (points.first - points.last).distance;
  }

  void _move(PointerMoveEvent event) {
    if (event.kind != PointerDeviceKind.touch) {
      if (_pointer == event.pointer) {
        _point(event.localPosition, _buttons(event));
      }
      return;
    }
    if (!_touches.containsKey(event.pointer)) return;
    _touches[event.pointer] = event.localPosition;
    if (_pinching) {
      if (_touches.length < 2) return;
      final focal = _focal();
      final factor = _pinchSpan > 0 ? _span() / _pinchSpan : 1.0;
      final left = _zoom.pinch(factor, focal);
      // Where the picture cannot move further, two fingers scroll instead.
      _wheel += left.dy - _pinchLeft.dy;
      _pinchLeft = left;
      setState(() {});
      if (_wheel.abs() >= 30) {
        _point(focal, _wheel > 0 ? 16 : 8);
        _point(focal, 0);
        _wheel = 0;
      }
      return;
    }
    if (_pointer != event.pointer) return;
    if (_pressAt case final from?) {
      if ((event.localPosition - from).distance < 8) return;
      _flushPress();
    }
    _point(event.localPosition, 1);
  }

  void _up(PointerEvent event) {
    if (event.kind != PointerDeviceKind.touch) {
      _releasePointer(event);
      return;
    }
    _touches.remove(event.pointer);
    if (_pinching) {
      if (_touches.isEmpty) _pinching = false;
      return;
    }
    if (_pointer != event.pointer) return;
    if (event is PointerUpEvent) {
      _flushPress();
      _lastTap = _zoom.toScreen(event.localPosition) ?? _lastTap;
    } else {
      _hold?.cancel();
      _hold = null;
      if (_pressAt != null) {
        _pressAt = null;
        _pointer = null;
        return;
      }
    }
    _releasePointer(event);
  }

  Widget _desktop(ui.Image image, bool keyboard) => LayoutBuilder(
    builder: (context, bounds) {
      _zoom.layout(
        bounds.biggest,
        Size(image.width.toDouble(), image.height.toDouble()),
        freeze: keyboard,
      );
      if (_follow && _lastTap != null) _zoom.show(_lastTap!);
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: _up,
        onPointerCancel: _up,
        onPointerSignal: (event) {
          if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) {
            return;
          }
          _point(event.localPosition, event.scrollDelta.dy < 0 ? 8 : 16);
          _point(event.localPosition, 0);
        },
        child: Stack(
          children: [
            Positioned.fromRect(
              rect: _zoom.rect,
              child: Semantics(
                image: true,
                label: tr('실시간 $_place 화면', 'Live screen of the $_place'),
                child: RawImage(image: image, fit: BoxFit.fill),
              ),
            ),
            if (_zoom.zoomed)
              ZoomReset(
                zoom: _zoom.zoom,
                onReset: () => setState(() {
                  _zoom.reset();
                  _follow = false;
                }),
              ),
          ],
        ),
      );
    },
  );

  void _releasePointer(PointerEvent event) {
    if (_pointer != event.pointer) return;
    _pointer = null;
    _point(event.localPosition, 0);
  }

  void _setTyping(bool typing) => setState(() {
    _typing = typing;
    if (typing) {
      _beforeTyping = (_zoom.zoom, _zoom.view);
      if (_lastTap != null) {
        _zoom.zoomTo(.8);
        _follow = true;
      }
    } else {
      _keyboard.unfocus();
      _modifiers.clear();
      if (_follow && _beforeTyping != null) {
        _zoom.zoom = _beforeTyping!.$1;
        _zoom.view = _beforeTyping!.$2;
      }
      _beforeTyping = null;
      _follow = false;
    }
  });

  @override
  Widget build(BuildContext context) {
    // The keyboard covers part of the picture instead of shrinking it.
    final keyboard = _typing || MediaQuery.viewInsetsOf(context).bottom > 0;
    return Scaffold(
      backgroundColor: softSurface(context, strength: .035),
      appBar: AppBar(
        centerTitle: true,
        backgroundColor: softSurface(context, strength: .035),
        title: Text(tr('$_place 제어', 'Control the $_place')),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: RemoteViewport(
                child: switch (_image) {
                  final image? => _desktop(image, keyboard),
                  null => Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(_status, textAlign: TextAlign.center),
                    ),
                  ),
                },
              ),
            ),
            if (_typing && _image != null) ...[
              _keyboardShortcuts(),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
                child: TextField(
                  controller: _input,
                  focusNode: _keyboard,
                  autofocus: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: tr('$_place에 입력', 'Type into the $_place'),
                    suffixIcon: IconButton(
                      tooltip: tr('키보드 닫기', 'Hide keyboard'),
                      onPressed: () => _setTyping(false),
                      icon: const Icon(Icons.keyboard_hide_outlined),
                    ),
                  ),
                  onEditingComplete: () => _press(0xff0d),
                ),
              ),
            ] else
              RemoteDock(
                status: _ended
                    ? tr('조작이 끝났어요', 'Control ended')
                    : _image == null
                    ? tr('연결 중', 'Connecting')
                    : tr('내가 화면을 조작 중이에요', "You're controlling the screen"),
                active: _image != null && !_ended,
                primary: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_image != null && !_ended)
                      IconButton(
                        tooltip: tr('키보드', 'Keyboard'),
                        onPressed: () => _setTyping(true),
                        icon: const Icon(Icons.keyboard_outlined),
                      ),
                    if (!_ended)
                      FilledButton.tonalIcon(
                        onPressed: () =>
                            _end(tr('화면 제어를 종료했어요.', 'Screen control ended.')),
                        icon: const Icon(Icons.stop_rounded),
                        label: Text(
                          _image == null
                              ? tr('연결 취소', 'Cancel')
                              : tr('제어권 반납', 'Hand back control'),
                        ),
                      )
                    else
                      TextButton(
                        onPressed: () => Navigator.maybePop(context),
                        child: Text(tr('닫기', 'Close')),
                      ),
                  ],
                ),
                actions: const [],
              ),
          ],
        ),
      ),
    );
  }
}
