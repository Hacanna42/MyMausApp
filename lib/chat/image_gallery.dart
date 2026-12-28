import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'media.dart';
import 'transcript.dart';
import 'transfer.dart';

/// One picture the full-screen gallery can show.
class GalleryImage {
  const GalleryImage(this.name, this.load, {this.preview});
  final String name;
  final Future<Download> Function() load;

  /// A smaller copy to show until [load] has the original.
  final Future<Download> Function()? preview;
}

/// Several pictures in one message, side by side. The next one peeks in at
/// the edge, and a counter and dots show there are more to swipe to. The
/// tiles narrow for a tall first picture and show each picture whole.
class ImageStrip extends StatefulWidget {
  const ImageStrip({
    super.key,
    required this.store,
    required this.chat,
    required this.messageId,
    required this.items,
  });
  final Workspace store;
  final Conversation chat;
  final String messageId;
  final List<Json> items;

  @override
  State<ImageStrip> createState() => _ImageStripState();
}

class _ImageStripState extends State<ImageStrip> {
  static const gap = 6.0;
  final _scroll = ScrollController();
  double _extent = 1;
  int _index = 0;

  /// Width over height of the first picture, once it has loaded.
  double? _shape;

  int get _count => widget.items.length;

  String _path(Json item) => field(item, 'path')!;
  String _name(Json item) =>
      field(item, 'name') ?? displayName(null, _path(item), 'image');

  Future<Download> _load(Json item, {required bool small}) => fetchAttachment(
    widget.store,
    widget.chat,
    widget.messageId,
    _path(item),
    small: small,
  );

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_track);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _track() {
    final position = _scroll.position;
    final index = position.pixels >= position.maxScrollExtent - 1
        ? _count - 1
        : (position.pixels / _extent).round().clamp(0, _count - 1);
    if (index != _index) setState(() => _index = index);
  }

  void _open(int index) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ImageGalleryPage(
        images: [
          for (final item in widget.items)
            GalleryImage(
              _name(item),
              () => _load(item, small: false),
              preview: () => _load(item, small: true),
            ),
        ],
        initial: index,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final widest = (width * .78).clamp(140.0, 320.0);
        final shape = _shape ?? 1;
        final tile = shape < 1
            ? (photoPreviewHeight * shape).clamp(110.0, widest)
            : widest;
        _extent = tile + gap;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: width,
              height: photoPreviewHeight,
              child: Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: ListView.builder(
                      controller: _scroll,
                      scrollDirection: Axis.horizontal,
                      physics: _SnapPhysics(extent: _extent),
                      itemCount: _count,
                      itemBuilder: (context, index) => Padding(
                        padding: EdgeInsets.only(
                          right: index == _count - 1 ? 0 : gap,
                        ),
                        child: SizedBox(
                          width: tile,
                          child: _StripTile(
                            key: ValueKey(_path(widget.items[index])),
                            load: () => _load(widget.items[index], small: true),
                            onShape: index == 0
                                ? (shape) => setState(() => _shape = shape)
                                : null,
                            label: tr(
                              '사진 ${index + 1}/$_count',
                              'Photo ${index + 1} of $_count',
                            ),
                            onTap: () => _open(index),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: ExcludeSemantics(
                      child: _Counter('${_index + 1} / $_count'),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            ExcludeSemantics(
              child: PageDots(count: _count, index: _index),
            ),
          ],
        );
      },
    ),
  );
}

/// Settles a horizontal list on whole tiles, the last one flush right.
class _SnapPhysics extends ScrollPhysics {
  const _SnapPhysics({required this.extent, super.parent});
  final double extent;

  @override
  _SnapPhysics applyTo(ScrollPhysics? ancestor) =>
      _SnapPhysics(extent: extent, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if ((velocity <= 0 && position.pixels <= position.minScrollExtent) ||
        (velocity >= 0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }
    final tolerance = toleranceFor(position);
    var page = position.pixels / extent;
    if (velocity < -tolerance.velocity) {
      page = page.floorToDouble();
    } else if (velocity > tolerance.velocity) {
      page = page.ceilToDouble();
    } else {
      page = page.roundToDouble();
    }
    final target = (page * extent).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((target - position.pixels).abs() < tolerance.distance) return null;
    return ScrollSpringSimulation(
      spring,
      position.pixels,
      target,
      velocity,
      tolerance: tolerance,
    );
  }
}

class _StripTile extends StatefulWidget {
  const _StripTile({
    super.key,
    required this.load,
    required this.label,
    required this.onTap,
    this.onShape,
  });
  final Future<Download> Function() load;
  final String label;
  final VoidCallback onTap;

  /// Hears the picture's width over height once it is known.
  final ValueChanged<double>? onShape;

  @override
  State<_StripTile> createState() => _StripTileState();
}

class _StripTileState extends State<_StripTile> {
  late Future<Download> _image = _fetch();

  Future<Download> _fetch() {
    final image = widget.load();
    if (widget.onShape != null) unawaited(_measure(image));
    return image;
  }

  /// Reads the picture's size from its header without decoding the pixels.
  Future<void> _measure(Future<Download> image) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(
        (await image).bytes,
      );
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final width = descriptor.width, height = descriptor.height;
      descriptor.dispose();
      buffer.dispose();
      if (mounted && width > 0 && height > 0) {
        widget.onShape?.call(width / height);
      }
    } on Object {
      // A picture that cannot be read keeps the square tiles.
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FutureBuilder<Download>(
      future: _image,
      builder: (context, snapshot) {
        final Widget child;
        if (snapshot.hasError) {
          child = InkWell(
            onTap: () => setState(() => _image = _fetch()),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.broken_image_outlined, color: scheme.outline),
                const SizedBox(height: 4),
                Text(
                  tr('다시 시도', 'Retry'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          );
        } else if (snapshot.data case final file?) {
          final pixels = MediaQuery.devicePixelRatioOf(context);
          child = Semantics(
            button: true,
            label: widget.label,
            child: GestureDetector(
              onTap: widget.onTap,
              child: Image.memory(
                file.bytes,
                fit: BoxFit.contain,
                cacheWidth: (400 * pixels).round(),
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => Icon(
                  Icons.image_not_supported_outlined,
                  color: scheme.outline,
                ),
              ),
            ),
          );
        } else {
          child = Center(
            child: SizedBox.square(
              dimension: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: scheme.outline,
              ),
            ),
          );
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ColoredBox(
            color: scheme.surfaceContainerHighest,
            child: SizedBox.expand(child: child),
          ),
        );
      },
    );
  }
}

class _Counter extends StatelessWidget {
  const _Counter(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: .55),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    ),
  );
}

/// Small dots under a swipeable row; the current one stretches.
class PageDots extends StatelessWidget {
  const PageDots({
    super.key,
    required this.count,
    required this.index,
    this.color,
  });
  final int count;
  final int index;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? Theme.of(context).colorScheme.onSurface;
    // Long albums keep the dots to a short window around the current one.
    const window = 7;
    final start = count <= window
        ? 0
        : (index - window ~/ 2).clamp(0, count - window);
    final end = count <= window ? count : start + window;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = start; i < end; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
            margin: const EdgeInsets.symmetric(horizontal: 2.5),
            width: i == index ? 16 : 6,
            height: 6,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: i == index ? .75 : .25),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
      ],
    );
  }
}

/// Full-screen pictures to swipe through, pinch or double-tap to zoom, and
/// save or share one at a time.
class ImageGalleryPage extends StatefulWidget {
  const ImageGalleryPage({super.key, required this.images, this.initial = 0});
  final List<GalleryImage> images;
  final int initial;

  @override
  State<ImageGalleryPage> createState() => _ImageGalleryPageState();
}

class _ImageGalleryPageState extends State<ImageGalleryPage> {
  late final _pages = PageController(initialPage: widget.initial);
  late int _index = widget.initial;
  late final _loads = <int, Future<Download>>{};
  bool _zoomed = false;

  Future<Download> _image(int index) =>
      _loads[index] ??= widget.images[index].load();

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<void> _share() async {
    try {
      await shareDownload(await _image(_index));
    } catch (_) {
      if (mounted) notice(context, tr('공유하지 못했어요.', "Couldn't share."));
    }
  }

  Future<void> _save() async {
    final Download image;
    try {
      image = await _image(_index);
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr('사진을 아직 불러오지 못했어요.', "The photo hasn't loaded yet."),
        );
      }
      return;
    }
    if (mounted) await saveDownload(context, image);
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.images.length;
    final name = widget.images[_index].name;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: count == 1
            ? Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${_index + 1} / $count'),
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
              ),
        actions: [
          IconButton(
            tooltip: tr('저장', 'Save'),
            onPressed: _save,
            icon: const Icon(Icons.download_outlined),
          ),
          IconButton(
            tooltip: tr('공유', 'Share'),
            onPressed: _share,
            icon: const Icon(Icons.share_outlined),
          ),
        ],
      ),
      body: Stack(
        children: [
          PageView.builder(
            controller: _pages,
            physics: _zoomed
                ? const NeverScrollableScrollPhysics()
                : const PageScrollPhysics(),
            itemCount: count,
            onPageChanged: (index) => setState(() {
              _index = index;
              _zoomed = false;
            }),
            itemBuilder: (context, index) => _ZoomableImage(
              key: ValueKey(index),
              image: _image(index),
              preview: widget.images[index].preview,
              label: widget.images[index].name,
              onZoom: (zoomed) {
                if (index == _index && zoomed != _zoomed) {
                  setState(() => _zoomed = zoomed);
                }
              },
            ),
          ),
          if (count > 1)
            Positioned(
              left: 0,
              right: 0,
              bottom: 20 + MediaQuery.paddingOf(context).bottom,
              child: Center(
                child: ExcludeSemantics(
                  child: PageDots(
                    count: count,
                    index: _index,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ZoomableImage extends StatefulWidget {
  const _ZoomableImage({
    super.key,
    required this.image,
    required this.label,
    required this.onZoom,
    this.preview,
  });
  final Future<Download> image;
  final Future<Download> Function()? preview;
  final String label;
  final ValueChanged<bool> onZoom;

  @override
  State<_ZoomableImage> createState() => _ZoomableImageState();
}

class _ZoomableImageState extends State<_ZoomableImage> {
  final _transform = TransformationController();
  Offset _tap = Offset.zero;
  bool _zoomed = false;
  Download? _small;

  @override
  void initState() {
    super.initState();
    unawaited(_showSmall());
    _transform.addListener(() {
      final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
      if (zoomed != _zoomed) {
        _zoomed = zoomed;
        widget.onZoom(zoomed);
      }
    });
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  Future<void> _showSmall() async {
    try {
      final small = await widget.preview?.call();
      if (mounted) setState(() => _small = small);
    } catch (_) {
      // The original is on its way and reports its own failure.
    }
  }

  void _toggleZoom() {
    if (_zoomed) {
      _transform.value = Matrix4.identity();
      return;
    }
    const scale = 2.5;
    _transform.value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(-_tap.dx * (scale - 1), -_tap.dy * (scale - 1), 0);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Download>(
    future: widget.image,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Center(
          child: Text(
            tr('사진을 불러오지 못했어요.', "Couldn't load the photo."),
            style: const TextStyle(color: Colors.white70),
          ),
        );
      }
      final file = snapshot.data ?? _small;
      if (file == null) {
        return const Center(
          child: CircularProgressIndicator(color: Colors.white54),
        );
      }
      return GestureDetector(
        onDoubleTapDown: (details) => _tap = details.localPosition,
        onDoubleTap: _toggleZoom,
        child: InteractiveViewer(
          transformationController: _transform,
          maxScale: 6,
          child: SizedBox.expand(
            child: Image.memory(
              file.bytes,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              semanticLabel: widget.label,
              errorBuilder: (_, _, _) => Center(
                child: Text(
                  tr('사진을 표시할 수 없어요.', "Can't show this photo."),
                  style: const TextStyle(color: Colors.white70),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
