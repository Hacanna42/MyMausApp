import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../app_language.dart';
import '../chat/transcript.dart' show numberOf;
import '../chat/widget_card.dart';
import '../features/computer_page.dart';
import '../features/profile_ui.dart' show StateMessage;
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'home_widget_sync.dart' show homeWidgetChannel;

const _inset = 14.0;

Conversation _chatOf(Workspace store, Json item) => Conversation(
  field(item, 'botId') ?? '',
  field(item, 'threadId') ?? '',
  field(store.bots[item['botId']], 'name') ?? tr('봇', 'Bot'),
  room: false,
);

/// A widget a bot pinned, as it looks on the home screen: drawn at its own
/// height, then shrunk until all of it fits.
class BotWidgetFace extends StatelessWidget {
  const BotWidgetFace({super.key, required this.store, required this.item});
  final Workspace store;
  final Json item;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => Padding(
      padding: const EdgeInsets.all(_inset),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.topStart,
        child: SizedBox(
          width: bounds.maxWidth - 2 * _inset,
          child: WidgetCard(
            key: ValueKey(item['updatedAt']),
            store: store,
            chat: _chatOf(store, item),
            message: const {},
            payload: {'root': item['root']},
            bare: true,
          ),
        ),
      ),
    ),
  );
}

/// Draws [child] at [size] without showing it anywhere.
Future<Uint8List?> pictureOf(
  Widget child, {
  required Size size,
  required ThemeData theme,
  required double ratio,
}) async {
  final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
  if (view == null) return null;
  final boundary = RenderRepaintBoundary();
  final render = RenderView(
    view: view,
    configuration: ViewConfiguration(
      logicalConstraints: BoxConstraints.tight(size),
      physicalConstraints: BoxConstraints.tight(size * ratio),
      devicePixelRatio: ratio,
    ),
    child: boundary,
  );
  final pipeline = PipelineOwner()..rootNode = render;
  render.prepareInitialFrame();
  final focus = FocusManager();
  final owner = BuildOwner(focusManager: focus);
  final root = RenderObjectToWidgetAdapter<RenderBox>(
    container: boundary,
    child: MediaQuery(
      data: MediaQueryData(size: size, devicePixelRatio: ratio),
      child: Localizations(
        locale: Locale(appLanguage.name),
        delegates: const [
          DefaultMaterialLocalizations.delegate,
          DefaultWidgetsLocalizations.delegate,
        ],
        child: Theme(
          data: theme,
          child: Material(type: MaterialType.transparency, child: child),
        ),
      ),
    ),
  ).attachToRenderTree(owner);
  try {
    owner
      ..buildScope(root)
      ..finalizeTree();
    pipeline
      ..flushLayout()
      ..flushCompositingBits()
      ..flushPaint();
    final image = await boundary.toImage(pixelRatio: ratio);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } finally {
    // An empty tree lets every element let go of the store.
    RenderObjectToWidgetAdapter<RenderBox>(
      container: boundary,
    ).attachToRenderTree(owner, root);
    owner
      ..buildScope(root)
      ..finalizeTree();
    pipeline.rootNode = null;
    render.dispose();
    pipeline.dispose();
    focus.dispose();
  }
}

/// Keeps the pictures of bot widgets on the launcher current while the app is
/// linked. The last picture stays there while it isn't.
class BotWidgetPictures {
  BotWidgetPictures(this.store) {
    store.addListener(_watch);
    _frames = store.frames.listen(_frame, onError: (Object _) {});
  }

  final Workspace store;
  late final StreamSubscription<Json> _frames;
  List<Json> _placed = const [];
  ThemeData? _theme;
  Object? _look;
  MausApi? _api;
  bool _online = false;
  Map<String, Json>? _items;
  final _drawn = <int, Object>{};
  bool _drawing = false, _again = false, _disposed = false;

  String? get _origin => store.current?.origin.toString();

  /// The widgets on the launcher: `{id, origin, widget, width, height}`.
  void place(List<Json> placed) {
    _placed = placed;
    _drawn.removeWhere((id, _) => !placed.any((item) => item['id'] == id));
    _refresh();
  }

  void configure(ThemeData theme, Object look) {
    _theme = theme;
    if (_look == look) return;
    _look = look;
    unawaited(_draw());
  }

  void _watch() {
    final changed = !identical(_api, store.api) || store.connected && !_online;
    _online = store.connected;
    _api = store.api;
    if (!changed) return;
    _items = null;
    _refresh();
  }

  void _refresh() {
    if (_disposed || _placed.isEmpty || !store.connected) return;
    if (_items != null) return unawaited(_draw());
    final api = store.api;
    if (api == null) return;
    unawaited(
      loadBotWidgets(api).then<void>((items) {
        if (_disposed || !identical(api, store.api)) return;
        _items = {for (final item in items) ?field(item, 'id'): item};
        unawaited(_draw());
      }, onError: (Object _) {}),
    );
  }

  void _frame(Json frame) {
    switch (frame['kind']) {
      case 'home-widget':
        final item = object(frame['widget']);
        if (field(item, 'id') case final id?) _items?[id] = item!;
      case 'home-widget.deleted':
        _items?.remove(frame['id']);
      default:
        return;
    }
    unawaited(_draw());
  }

  Future<void> _draw() async {
    if (_drawing) {
      _again = true;
      return;
    }
    _drawing = true;
    try {
      do {
        _again = false;
        for (final place in _placed.toList()) {
          await _drawOne(place);
        }
      } while (_again && !_disposed);
    } finally {
      _drawing = false;
    }
  }

  Future<void> _drawOne(Json place) async {
    final items = _items, theme = _theme, id = place['id'];
    if (_disposed ||
        items == null ||
        theme == null ||
        id is! int ||
        place['origin'] != _origin) {
      return;
    }
    final item = items[field(place, 'widget')];
    final size = Size(
      numberOf(place['width']).toDouble().clamp(120, 800),
      numberOf(place['height']).toDouble().clamp(60, 800),
    );
    final state = (item?['updatedAt'], item == null, size, _look);
    if (_drawn[id] == state) return;
    try {
      final picture = item == null
          ? null
          : await pictureOf(
              BotWidgetFace(store: store, item: item),
              size: size,
              theme: theme,
              ratio: 2.5,
            );
      if (_disposed || item != null && picture == null) return;
      await homeWidgetChannel.invokeMethod<void>('botWidget', {
        'id': id,
        'picture': picture,
        if (item != null) ...{
          'title': field(item, 'title') ?? '',
          'target': {
            'origin': _origin,
            'bot': field(item, 'botId'),
            'thread': field(item, 'threadId'),
          },
        },
      });
      _drawn[id] = state;
    } on PlatformException {
      // The next change draws it again.
    } on MissingPluginException {
      // The launcher bridge is not part of the Flutter test runner.
    }
  }

  void dispose() {
    _disposed = true;
    store.removeListener(_watch);
    unawaited(_frames.cancel());
  }
}

Future<List<Json>> loadBotWidgets(MausApi api) async => objects(
  (await api.call('GET', '/api/home-widgets'))['widgets'],
).where((item) => object(item['root']) != null).toList();

/// The widgets the bots made, ready to go on the home screen. With [id] the
/// chosen one fills that widget, already on the launcher.
class BotWidgetsPage extends StatelessWidget {
  const BotWidgetsPage({super.key, required this.store, this.id});
  final Workspace store;
  final int? id;

  Future<void> _use(BuildContext context, Json item) async {
    final config = {
      'kind': 'bot',
      'id': ?id,
      'origin': store.current?.origin.toString(),
      'bot': field(item, 'botId'),
      'widget': field(item, 'id'),
      'title': field(item, 'title') ?? '',
    };
    final failed = tr('위젯을 추가하지 못했어요.', "Couldn't add the widget.");
    try {
      if (id != null) {
        await homeWidgetChannel.invokeMethod<void>('configure', config);
        if (context.mounted) Navigator.pop(context);
        return;
      }
      final shown = await homeWidgetChannel.invokeMethod<bool>('pin', config);
      if (shown != true && context.mounted) {
        notice(
          context,
          tr(
            '홈 화면을 길게 눌러 위젯 목록에서 ‘봇이 만든 위젯’을 추가해 주세요.',
            'Touch and hold the home screen and add "Made by your bots" from the widget picker.',
          ),
        );
      }
    } on PlatformException {
      if (context.mounted) notice(context, failed);
    } on MissingPluginException {
      if (context.mounted) notice(context, failed);
    }
  }

  Future<void> _remove(
    BuildContext context,
    ComputerPageState<List<Json>> page,
    Json item,
  ) async {
    final sure = await confirm(
      context,
      title: tr('이 위젯을 삭제할까요?', 'Delete this widget?'),
      body: tr(
        '컴퓨터와 다른 휴대폰에서도 사라져요. 다시 쓰려면 봇에게 새로 만들어 달라고 해야 해요.',
        'It goes away on the computer and other phones too. To use it again, ask the bot to make a new one.',
      ),
      action: tr('삭제', 'Delete'),
      destructive: true,
    );
    if (!sure) return;
    await page.change((api) async {
      await api.call(
        'DELETE',
        '/api/home-widgets/${routeId(field(item, 'id')!)}',
      );
      return [
        for (final row in page.value ?? const <Json>[])
          if (row['id'] != item['id']) row,
      ];
    });
  }

  @override
  Widget build(BuildContext context) => ComputerPage<List<Json>>(
    store: store,
    title: tr('봇이 만든 위젯', 'Made by your bots'),
    load: loadBotWidgets,
    builder: (context, items, page) => [
      if (items.isEmpty)
        StateMessage(
          icon: Icons.widgets_outlined,
          text: tr(
            '아직 봇이 만든 위젯이 없어요. 봇에게 “오늘 일정을 홈 화면 위젯으로 만들어 줘”처럼 부탁해 보세요.',
            'No widgets yet. Ask a bot something like "make a home screen widget with today\'s schedule".',
          ),
        ),
      for (final item in items) _tile(context, page, item),
    ],
  );

  Widget _tile(
    BuildContext context,
    ComputerPageState<List<Json>> page,
    Json item,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final small = item['size'] == 'small';
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (field(item, 'title') case final title?)
                      Text(
                        title,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    Text(
                      _chatOf(store, item).title,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: tr('위젯 삭제', 'Delete widget'),
                onPressed: page.working
                    ? null
                    : () => _remove(context, page, item),
                icon: const Icon(Icons.delete_outline),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Container(
              width: small ? 180 : double.infinity,
              height: item['size'] == 'large' ? 340 : 170,
              decoration: BoxDecoration(
                color: scheme.surface,
                border: Border.all(color: scheme.outlineVariant),
                borderRadius: BorderRadius.circular(24),
              ),
              clipBehavior: Clip.antiAlias,
              child: IgnorePointer(
                child: BotWidgetFace(store: store, item: item),
              ),
            ),
          ),
          const SizedBox(height: 8),
          FilledButton.tonal(
            onPressed: page.working ? null : () => _use(context, item),
            child: Text(
              id == null
                  ? tr('홈 화면에 추가', 'Add to home')
                  : tr('이 위젯 쓰기', 'Use this one'),
            ),
          ),
        ],
      ),
    );
  }
}
