import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../app_language.dart';
import '../ui_common.dart';
import 'document_preview.dart';
import 'file_kinds.dart';
import 'image_gallery.dart';
import 'media.dart';
import 'transcript.dart';
import 'transfer.dart';
import 'zip_entries.dart';

/// The save and share buttons every file viewer carries.
List<Widget> _fileActions({
  required VoidCallback save,
  required VoidCallback share,
}) => [
  IconButton(
    onPressed: save,
    tooltip: tr('저장', 'Save'),
    icon: const Icon(Icons.download_outlined),
  ),
  IconButton(
    onPressed: share,
    tooltip: tr('공유', 'Share'),
    icon: const Icon(Icons.share_outlined),
  ),
];

/// An HTML file drawn as the page it is, with its source a tap away.
/// Links leave for the browser instead of replacing the preview.
class HtmlPreviewPage extends StatefulWidget {
  const HtmlPreviewPage({
    super.key,
    required this.file,
    required this.save,
    required this.share,
  });
  final Download file;
  final VoidCallback save;
  final VoidCallback share;

  @override
  State<HtmlPreviewPage> createState() => _HtmlPreviewPageState();
}

class _HtmlPreviewPageState extends State<HtmlPreviewPage> {
  late final String _html = utf8.decode(
    widget.file.bytes,
    allowMalformed: true,
  );
  late final WebViewController _web =
      WebViewController(onPermissionRequest: (request) => request.deny())
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(Colors.white)
        ..setNavigationDelegate(
          NavigationDelegate(
            onProgress: (value) {
              if (mounted) setState(() => _progress = value);
            },
            onNavigationRequest: (request) {
              final url = Uri.tryParse(request.url);
              if (url == null ||
                  url.scheme == 'about' ||
                  url.scheme == 'data' ||
                  !request.isMainFrame) {
                return NavigationDecision.navigate;
              }
              if (const {
                'http',
                'https',
                'mailto',
                'tel',
              }.contains(url.scheme)) {
                unawaited(launchUrl(url, mode: LaunchMode.externalApplication));
              }
              return NavigationDecision.prevent;
            },
          ),
        )
        ..loadHtmlString(_html);
  int _progress = 0;
  bool _source = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        widget.file.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      actions: [
        IconButton(
          onPressed: () => setState(() => _source = !_source),
          tooltip: _source
              ? tr('페이지로 보기', 'View page')
              : tr('소스 보기', 'View source'),
          isSelected: _source,
          icon: const Icon(Icons.code_rounded),
        ),
        ..._fileActions(save: widget.save, share: widget.share),
      ],
      bottom: !_source && _progress < 100
          ? PreferredSize(
              preferredSize: const Size.fromHeight(2),
              child: LinearProgressIndicator(
                value: _progress == 0 ? null : _progress / 100,
                minHeight: 2,
              ),
            )
          : null,
    ),
    body: SafeArea(
      child: IndexedStack(
        index: _source ? 1 : 0,
        children: [
          WebViewWidget(controller: _web),
          _SourceText(text: _html),
        ],
      ),
    ),
  );
}

class _SourceText extends StatelessWidget {
  const _SourceText({required this.text});
  final String text;

  static const _limit = 512 * 1024;

  @override
  Widget build(BuildContext context) => SelectionArea(
    child: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          text.length > _limit ? text.substring(0, _limit) : text,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
        ),
        if (text.length > _limit)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              tr(
                '파일의 앞부분만 보여요. 전체 내용을 보려면 원본을 저장하세요.',
                'This preview shows the start of the file. Save the original to see the rest.',
              ),
            ),
          ),
      ],
    ),
  );
}

String _clock(Duration time) {
  final minutes = time.inMinutes;
  final seconds = (time.inSeconds % 60).toString().padLeft(2, '0');
  if (minutes < 60) return '$minutes:$seconds';
  return '${time.inHours}:${(minutes % 60).toString().padLeft(2, '0')}:$seconds';
}

/// A video file played full screen, with a scrubber and play controls that
/// hide while it plays.
class VideoPlayerPage extends StatefulWidget {
  const VideoPlayerPage({
    super.key,
    required this.file,
    required this.name,
    required this.save,
    required this.share,
    this.openElsewhere,
  });
  final File file;
  final String name;
  final VoidCallback save;
  final VoidCallback share;

  /// Hands the file to another app when this one cannot play it.
  final VoidCallback? openElsewhere;

  @override
  State<VideoPlayerPage> createState() => _VideoPlayerPageState();
}

class _VideoPlayerPageState extends State<VideoPlayerPage> {
  late final VideoPlayerController _video = VideoPlayerController.file(
    widget.file,
  );
  late final Future<void> _ready = _video.initialize().then(
    (_) => _video.play(),
  );
  bool _controls = true;
  Timer? _hide;
  double? _scrub;

  @override
  void initState() {
    super.initState();
    _video.addListener(_changed);
    _scheduleHide();
  }

  @override
  void dispose() {
    _hide?.cancel();
    _video.removeListener(_changed);
    unawaited(_video.dispose());
    super.dispose();
  }

  bool _wasPlaying = false;
  void _changed() {
    final playing = _video.value.isPlaying;
    if (playing != _wasPlaying) {
      _wasPlaying = playing;
      if (playing) {
        _scheduleHide();
      } else {
        _hide?.cancel();
        _controls = true;
      }
    }
    if (mounted) setState(() {});
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 3), () {
      if (mounted && _video.value.isPlaying) setState(() => _controls = false);
    });
  }

  void _toggleControls() {
    setState(() => _controls = !_controls);
    if (_controls) _scheduleHide();
  }

  Future<void> _playPause() async {
    final value = _video.value;
    if (value.isPlaying) {
      await _video.pause();
    } else {
      if (value.position >= value.duration) await _video.seekTo(Duration.zero);
      await _video.play();
    }
  }

  Future<void> _skip(int seconds) async {
    final value = _video.value;
    var target = value.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (target > value.duration) target = value.duration;
    await _video.seekTo(target);
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    extendBodyBehindAppBar: true,
    appBar: AppBar(
      backgroundColor: Colors.black.withValues(alpha: _controls ? .4 : 0),
      foregroundColor: Colors.white,
      title: AnimatedOpacity(
        opacity: _controls ? 1 : 0,
        duration: const Duration(milliseconds: 200),
        child: Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      actions: _controls
          ? _fileActions(save: widget.save, share: widget.share)
          : const [],
    ),
    body: FutureBuilder<void>(
      future: _ready,
      builder: (context, snapshot) {
        if (snapshot.hasError || _video.value.hasError) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.videocam_off_outlined, color: Colors.white54),
                const SizedBox(height: 10),
                Text(
                  tr('이 영상을 재생하지 못했어요.', "Couldn't play this video."),
                  style: const TextStyle(color: Colors.white70),
                ),
                if (widget.openElsewhere case final open?)
                  TextButton(
                    onPressed: open,
                    child: Text(tr('다른 앱으로 열기', 'Open in another app')),
                  ),
              ],
            ),
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(
            child: CircularProgressIndicator(color: Colors.white54),
          );
        }
        final value = _video.value;
        final total = value.duration.inMilliseconds;
        final position = _scrub ?? value.position.inMilliseconds.toDouble();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleControls,
          child: Stack(
            children: [
              Center(
                child: AspectRatio(
                  aspectRatio: value.aspectRatio,
                  child: VideoPlayer(_video),
                ),
              ),
              IgnorePointer(
                ignoring: !_controls,
                child: AnimatedOpacity(
                  opacity: _controls ? 1 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: Stack(
                    children: [
                      Center(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _RoundButton(
                              icon: Icons.replay_10_rounded,
                              tooltip: tr('10초 뒤로', 'Back 10 seconds'),
                              onPressed: () => _skip(-10),
                            ),
                            const SizedBox(width: 28),
                            _RoundButton(
                              icon: value.isPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              tooltip: value.isPlaying
                                  ? tr('일시정지', 'Pause')
                                  : tr('재생', 'Play'),
                              size: 64,
                              onPressed: _playPause,
                            ),
                            const SizedBox(width: 28),
                            _RoundButton(
                              icon: Icons.forward_10_rounded,
                              tooltip: tr('10초 앞으로', 'Forward 10 seconds'),
                              onPressed: () => _skip(10),
                            ),
                          ],
                        ),
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: DecoratedBox(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [Color(0xAA000000), Color(0x00000000)],
                            ),
                          ),
                          child: SafeArea(
                            top: false,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
                              child: Row(
                                children: [
                                  Text(
                                    _clock(
                                      Duration(milliseconds: position.round()),
                                    ),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                  Expanded(
                                    child: Slider(
                                      value: position.clamp(
                                        0,
                                        total <= 0 ? 0 : total.toDouble(),
                                      ),
                                      max: total <= 0 ? 1 : total.toDouble(),
                                      activeColor: Colors.white,
                                      inactiveColor: Colors.white24,
                                      onChangeStart: (_) => _hide?.cancel(),
                                      onChanged: (next) =>
                                          setState(() => _scrub = next),
                                      onChangeEnd: (next) async {
                                        await _video.seekTo(
                                          Duration(milliseconds: next.round()),
                                        );
                                        if (mounted) {
                                          setState(() => _scrub = null);
                                        }
                                        _scheduleHide();
                                      },
                                    ),
                                  ),
                                  Text(
                                    _clock(value.duration),
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.size = 48,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) => IconButton(
    onPressed: onPressed,
    tooltip: tooltip,
    iconSize: size * .55,
    style: IconButton.styleFrom(
      backgroundColor: Colors.black.withValues(alpha: .45),
      foregroundColor: Colors.white,
      fixedSize: Size.square(size),
    ),
    icon: Icon(icon),
  );
}

/// What is inside a zip file: its files, their sizes, and a look at the
/// pictures and text ones without unpacking the rest.
class ArchivePreviewPage extends StatefulWidget {
  const ArchivePreviewPage({
    super.key,
    required this.file,
    required this.name,
    required this.save,
    required this.share,
  });
  final File file;
  final String name;
  final VoidCallback save;
  final VoidCallback share;

  @override
  State<ArchivePreviewPage> createState() => _ArchivePreviewPageState();
}

class _ArchivePreviewPageState extends State<ArchivePreviewPage> {
  late final Future<List<ZipEntry>> _entries = readZipEntries(widget.file).then(
    (all) =>
        all
            .where(
              (entry) =>
                  !entry.isFolder &&
                  !entry.name.startsWith('__MACOSX/') &&
                  !entry.name.endsWith('.DS_Store'),
            )
            .toList()
          ..sort((a, b) => a.name.compareTo(b.name)),
  );

  static const _peekLimit = 25 * 1024 * 1024;

  bool _canPeek(ZipEntry entry) {
    if (!entry.readable || entry.size > _peekLimit) return false;
    final base = entry.name.split('/').last;
    final kind = fileKindOf(base, null);
    return kind == FileKind.image ||
        previewFor(base, null) != null ||
        kind == FileKind.code ||
        kind == FileKind.html;
  }

  Future<void> _peek(ZipEntry entry) async {
    final base = entry.name.split('/').last;
    try {
      final bytes = await readZipEntry(widget.file, entry);
      if (!mounted) return;
      final file = Download(bytes, base, classify(base)?.mime ?? 'text/plain');
      final kind = fileKindOf(base, null);
      final page = kind == FileKind.image
          ? ImageGalleryPage(images: [GalleryImage(base, () async => file)])
          : DocumentPreviewPage(
              file: file,
              format: previewFor(base, null) ?? DocumentPreview.text,
              save: () => unawaited(saveDownload(context, file)),
              share: () => unawaited(shareDownloadFrom(context, file)),
            );
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => page));
    } catch (failure) {
      if (mounted) {
        notice(
          context,
          tr(
            '이 파일을 열지 못했어요. ${readable(failure)}',
            "Couldn't open this file. ${readable(failure)}",
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: _fileActions(save: widget.save, share: widget.share),
      ),
      body: FutureBuilder<List<ZipEntry>>(
        future: _entries,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  tr(
                    '압축 파일 내용을 읽지 못했어요. ${readable(snapshot.error!)}',
                    "Couldn't read what's in this archive. ${readable(snapshot.error!)}",
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }
          final entries = snapshot.data;
          if (entries == null) {
            return const Center(child: CircularProgressIndicator());
          }
          final total = entries.fold<int>(0, (sum, entry) => sum + entry.size);
          return ListView.builder(
            itemCount: entries.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                  child: Text(
                    tr(
                      '파일 ${entries.length}개 · 풀면 ${fileSize(total)}',
                      '${entries.length == 1 ? '1 file' : '${entries.length} files'}'
                          ' · ${fileSize(total)} unzipped',
                    ),
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                );
              }
              final entry = entries[index - 1];
              final parts = entry.name.split('/');
              final base = parts.last;
              final folder = parts.length > 1
                  ? '${parts.sublist(0, parts.length - 1).join('/')}/ · '
                  : '';
              final peek = _canPeek(entry);
              return ListTile(
                leading: FileBadge(
                  kind: fileKindOf(base, null),
                  extension: fileExtension(base),
                ),
                title: Text(base, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  '$folder${fileSize(entry.size)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: peek ? const Icon(Icons.chevron_right) : null,
                onTap: peek ? () => _peek(entry) : null,
              );
            },
          );
        },
      ),
    );
  }
}
