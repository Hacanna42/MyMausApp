import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import '../voice/voice_note.dart';
import 'cards_kit.dart';
import 'document_preview.dart';
import 'file_kinds.dart';
import 'file_viewers.dart';
import 'image_gallery.dart';
import 'transcript.dart';
import 'transfer.dart';

/// Reserve this height before photos load so the transcript stays in place.
const photoPreviewHeight = 260.0;

/// Hands bytes to the Android share sheet, where the person can open them
/// in another app, save them, or send them on.
Future<void> shareDownload(Download file) => SharePlus.instance.share(
  ShareParams(
    files: [XFile.fromData(file.bytes, mimeType: file.mime, name: file.name)],
    fileNameOverrides: [file.name],
  ),
);

/// Shares a download that lives on disk; share_plus copies it first, so the
/// caller may remove [file] once this returns.
Future<void> shareFileDownload(FileDownload file) => SharePlus.instance.share(
  ShareParams(
    files: [XFile(file.file.path, mimeType: file.mime, name: file.name)],
    fileNameOverrides: [file.name],
  ),
);

const _savedFiles = MethodChannel('mymaus/savedFiles');

/// Saves a download that lives on disk and says where it went, or null when
/// the person closed the save dialog. Android 10 and later write straight to
/// Downloads; older phones fall back to the system save dialog.
Future<String?> saveFileDownload(FileDownload file, {String? name}) async {
  final fileName = name ?? file.name;
  if (Platform.isAndroid) {
    try {
      await _savedFiles.invokeMethod<void>('saveToDownloads', {
        'path': file.file.path,
        'name': fileName,
        'mime': file.mime,
      });
      return tr('다운로드 폴더에 저장했어요.', 'Saved to Downloads.');
    } on PlatformException catch (failure) {
      if (failure.code != 'unsupported') {
        throw FormatException(
          tr('휴대폰에 파일을 저장하지 못했어요.', "Couldn't save the file to your phone."),
        );
      }
    }
  }
  final destination = await FilePicker.saveFile(
    fileName: fileName,
    mimeType: file.mime,
    bytes: await file.file.readAsBytes(),
  );
  return destination == null ? null : tr('저장했어요.', 'Saved.');
}

/// Recently fetched images, so scrolling does not refetch them.
final _cache =
    <(Workspace, Connection?, String, String, String), Future<Download>>{};

/// One image a message carries, fetched once and shared by every view of it.
Future<Download> fetchAttachment(
  Workspace store,
  Conversation chat,
  String messageId,
  String path,
) {
  final key = (store, store.current, chat.thread, messageId, path);
  if (_cache[key] case final hit?) return hit;
  final future = _download(store, chat, messageId, path);
  _cache[key] = future;
  if (_cache.length > 40) _cache.remove(_cache.keys.first);
  future.then<void>(
    (_) {},
    onError: (Object _) {
      if (identical(_cache[key], future)) _cache.remove(key);
    },
  );
  return future;
}

Future<Download> _download(
  Workspace store,
  Conversation chat,
  String messageId,
  String path,
) async {
  try {
    return await store.download(chat, messageId, path);
  } catch (failure) {
    // Images uploaded from a phone also live at /api/attachments/<name>.
    final name = displayName(null, path, 'image');
    final mime = classify(name);
    if (mime?.kind != 'image') rethrow;
    try {
      return Download(await store.readImage(path), name, mime!.mime);
    } catch (_) {
      Error.throwWithStackTrace(failure, StackTrace.current);
    }
  }
}

/// Saves bytes already in memory and says where they went.
Future<void> saveDownload(BuildContext context, Download file) async {
  final folder = await Directory(
    '${(await getTemporaryDirectory()).path}/downloads/${requestId()}',
  ).create(recursive: true);
  try {
    final copy = await File(
      '${folder.path}/file',
    ).writeAsBytes(file.bytes, flush: true);
    final saved = await saveFileDownload(
      FileDownload(copy, file.name, file.mime, file.bytes.length),
    );
    if (context.mounted && saved != null) notice(context, saved);
  } catch (failure) {
    if (context.mounted) {
      notice(
        context,
        tr(
          '파일을 저장하지 못했어요. ${readable(failure)}',
          "Couldn't save the file. ${readable(failure)}",
        ),
      );
    }
  } finally {
    if (await folder.exists()) await folder.delete(recursive: true);
  }
}

/// Shares bytes already in memory, saying so when it fails.
Future<void> shareDownloadFrom(BuildContext context, Download file) async {
  try {
    await shareDownload(file);
  } catch (_) {
    if (context.mounted) {
      notice(context, tr('파일을 공유하지 못했어요.', "Couldn't share the file."));
    }
  }
}

/// Saves the file a viewer shows and says so over the viewer, with a word
/// while a big file is still being copied.
Future<void> _saveFromViewer(
  ScaffoldMessengerState messenger,
  FileDownload file,
  String name,
) async {
  void say(String text) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
  final slow = Timer(
    const Duration(milliseconds: 400),
    () => say(tr('저장하는 중이에요.', 'Saving…')),
  );
  try {
    final saved = await saveFileDownload(file, name: name);
    slow.cancel();
    if (saved != null) say(saved);
  } catch (failure) {
    slow.cancel();
    say(
      tr(
        '파일을 저장하지 못했어요. ${readable(failure)}',
        "Couldn't save the file. ${readable(failure)}",
      ),
    );
  }
}

Future<void> _shareFromViewer(
  ScaffoldMessengerState messenger,
  FileDownload file,
) async {
  try {
    await shareFileDownload(file);
  } catch (_) {
    messenger.showSnackBar(
      SnackBar(content: Text(tr('파일을 공유하지 못했어요.', "Couldn't share the file."))),
    );
  }
}

/// Hands a file on disk to the app the phone uses for its type, such as the
/// installer for an APK. False when no app takes it.
Future<bool> openWithApp(File file, String mime) async {
  if (!Platform.isAndroid) return false;
  try {
    await _savedFiles.invokeMethod<void>('open', {
      'path': file.path,
      'mime': mime,
    });
    return true;
  } on PlatformException catch (failure) {
    if (failure.code == 'no_app') return false;
    rethrow;
  }
}

/// A file being written to disk for one message. It lives outside the card,
/// so scrolling the card away or leaving the chat neither restarts it nor
/// loses its progress, and a card built later picks it up again.
class _FileJob {
  _FileJob();
  late final Future<FileDownload> future;
  final progress = ValueNotifier<double?>(null);
  bool done = false;

  /// The person asked to see the file; whichever card is on screen when it
  /// arrives opens it.
  bool wantsOpen = false;
}

/// Files opened this session, kept on disk so a second tap opens at once.
final _kept = <(Workspace, Connection?, String, String, String), _FileJob>{};
Future<Directory>? _keptFolder;

Future<Directory> _openedFolder() => _keptFolder ??= () async {
  final folder = Directory('${(await getTemporaryDirectory()).path}/opened');
  // Copies from an earlier run are stale; the system may also clear them.
  if (await folder.exists()) await folder.delete(recursive: true);
  return folder.create(recursive: true);
}();

/// One image or file a message carries.
class AttachmentView extends StatefulWidget {
  const AttachmentView({
    super.key,
    required this.store,
    required this.chat,
    required this.messageId,
    required this.item,
  });
  final Workspace store;
  final Conversation chat;
  final String messageId;
  final Json item;

  @override
  State<AttachmentView> createState() => _AttachmentViewState();
}

class _AttachmentViewState extends State<AttachmentView> {
  Future<Download>? image;
  bool downloading = false;

  /// Share of the file received so far; null while its size is unknown.
  double? progress;

  /// What the last tap did, or why it failed, shown in place of the hint.
  String? status;
  bool failed = false;

  String get path => field(widget.item, 'path')!;
  String get name => field(widget.item, 'name') ?? displayName(null, path, '');
  String? get mime => field(widget.item, 'mime');
  bool get isImage => widget.item['kind'] == 'image';
  FileKind get kind => fileKindOf(name, mime);

  _FileJob? _job;

  (Workspace, Connection?, String, String, String) get _key => (
    widget.store,
    widget.store.current,
    widget.chat.thread,
    widget.messageId,
    path,
  );

  @override
  void initState() {
    super.initState();
    if (isImage) {
      _load();
    } else if (_kept[_key] case final job? when !job.done) {
      // Still arriving from before the card was rebuilt: show where it is.
      unawaited(_follow(job));
    }
  }

  @override
  void dispose() {
    _job?.progress.removeListener(_moved);
    super.dispose();
  }

  void _watch(_FileJob job) {
    if (identical(_job, job)) return;
    _job?.progress.removeListener(_moved);
    _job = job..progress.addListener(_moved);
    progress = job.progress.value;
  }

  void _moved() {
    if (mounted) setState(() => progress = _job?.progress.value);
  }

  /// Runs from [initState], before the first build.
  Future<void> _follow(_FileJob job) async {
    _watch(job);
    downloading = true;
    try {
      await job.future;
      if (!mounted) return;
      setState(() => downloading = false);
      // The card that was tapped went away before the file arrived.
      if (job.wantsOpen && (ModalRoute.of(context)?.isCurrent ?? false)) {
        unawaited(_open());
      }
    } catch (failure) {
      if (mounted) {
        setState(() {
          downloading = false;
          failed = true;
          status = tr(
            '받지 못했어요. ${readable(failure)}',
            "Couldn't download. ${readable(failure)}",
          );
        });
      }
    }
  }

  void _load() => image = fetchAttachment(
    widget.store,
    widget.chat,
    widget.messageId,
    path,
  );

  /// Files past the in-memory limit skip the preview and stream to disk.
  bool get _large {
    final bytes = widget.item['bytes'];
    return bytes is int && bytes > maxFileBytes;
  }

  /// What a tap on the card does, in a word or two.
  String get _action => switch (kind) {
    FileKind.html when !_large => tr('미리보기', 'Preview'),
    FileKind.pdf ||
    FileKind.markdown ||
    FileKind.text ||
    FileKind.code when !_large => tr('미리보기', 'Preview'),
    FileKind.video => tr('재생', 'Play'),
    FileKind.archive when fileExtension(name) == 'zip' => tr(
      '내용 보기',
      'View contents',
    ),
    FileKind.apk => tr('설치', 'Install'),
    _ => tr('열기', 'Open'),
  };

  /// Runs [task] with the card showing progress, and its failure in place of
  /// the hint.
  Future<void> _busy(Future<void> Function() task) async {
    if (downloading) return;
    setState(() {
      downloading = true;
      progress = null;
      status = null;
      failed = false;
    });
    try {
      await task();
    } catch (failure) {
      if (mounted) {
        setState(() {
          failed = true;
          status = tr(
            '받지 못했어요. ${readable(failure)}',
            "Couldn't download. ${readable(failure)}",
          );
        });
      }
    } finally {
      if (mounted) setState(() => downloading = false);
    }
  }

  /// The file on disk, downloaded once per session.
  Future<FileDownload> _keep() {
    final key = _key;
    if (_kept[key] case final hit?) {
      _watch(hit);
      return hit.future;
    }
    final job = _FileJob();
    final store = widget.store;
    final chat = widget.chat;
    final messageId = widget.messageId;
    final path = this.path;
    job.future = () async {
      final folder = await Directory(
        '${(await _openedFolder()).path}/${requestId()}',
      ).create(recursive: true);
      try {
        return await store.downloadFile(
          chat,
          messageId,
          path,
          folder,
          progress: (share) => job.progress.value = share,
        );
      } catch (_) {
        if (await folder.exists()) await folder.delete(recursive: true);
        rethrow;
      }
    }();
    _kept[key] = job;
    _watch(job);
    job.future.then<void>(
      (_) => job.done = true,
      onError: (Object _) {
        if (identical(_kept[key], job)) _kept.remove(key);
      },
    );
    return job.future;
  }

  /// The whole file in memory, for previews that read it at once.
  Future<Download> _read(FileDownload file) async =>
      Download(await file.file.readAsBytes(), file.name, file.mime);

  /// The file on disk for a preview; if this card goes away before it
  /// arrives, the card built in its place opens it.
  Future<FileDownload> _keepToOpen() {
    final future = _keep();
    if (_kept[_key] case final job? when !job.done) job.wantsOpen = true;
    return future;
  }

  /// Called once a preview is about to show, so no other card opens it too.
  bool _shown() {
    if (!mounted) return false;
    _kept[_key]?.wantsOpen = false;
    return true;
  }

  Future<void> _open() {
    if (downloading) {
      // Already arriving: open it when it lands instead of starting over.
      _job?.wantsOpen = true;
      return Future.value();
    }
    return _busy(() async {
      final navigator = Navigator.of(context);
      final messenger = ScaffoldMessenger.of(context);
      Future<void> show(Widget page) =>
          navigator.push<void>(MaterialPageRoute(builder: (_) => page));
      // The viewer saves the file it shows by itself: this card may be
      // rebuilt or gone by the time its buttons are pressed.
      VoidCallback save(FileDownload file) =>
          () => unawaited(
            _saveFromViewer(messenger, file, displayName(name, path, 'file')),
          );
      VoidCallback share(FileDownload file) =>
          () => unawaited(_shareFromViewer(messenger, file));
      switch (kind) {
        case FileKind.html when !_large:
          final kept = await _keepToOpen();
          final file = await _read(kept);
          if (!_shown()) return;
          unawaited(
            show(
              HtmlPreviewPage(file: file, save: save(kept), share: share(kept)),
            ),
          );
        case FileKind.pdf || FileKind.markdown || FileKind.text || FileKind.code
            when !_large:
          final kept = await _keepToOpen();
          final file = await _read(kept);
          if (!_shown()) return;
          unawaited(
            show(
              DocumentPreviewPage(
                file: file,
                format:
                    previewFor(file.name, file.mime) ?? DocumentPreview.text,
                save: save(kept),
                share: share(kept),
              ),
            ),
          );
        case FileKind.video:
          final file = await _keepToOpen();
          if (!_shown()) return;
          unawaited(
            show(
              VideoPlayerPage(
                file: file.file,
                name: file.name,
                save: save(file),
                share: share(file),
                openElsewhere: () => unawaited(_openElsewhere()),
              ),
            ),
          );
        case FileKind.archive when fileExtension(name) == 'zip':
          final file = await _keepToOpen();
          if (!_shown()) return;
          unawaited(
            show(
              ArchivePreviewPage(
                file: file.file,
                name: file.name,
                save: save(file),
                share: share(file),
              ),
            ),
          );
        default:
          await _handOff();
      }
    });
  }

  /// Opens the file in another app, or the share sheet when none takes it.
  Future<void> _handOff() async {
    final file = await _keep();
    final type = openTypeOf(file.name, file.mime);
    if (await openWithApp(file.file, type)) return;
    if (!mounted) return;
    setState(
      () => status = tr(
        '이 파일을 열 수 있는 앱이 없어 공유 메뉴를 열었어요.',
        'No installed app can open this file. Choose an app from the share menu.',
      ),
    );
    await shareFileDownload(file);
  }

  Future<void> _openElsewhere() => _busy(_handOff);

  Future<void> _save() => _busy(() async {
    final file = await _keep();
    final saved = await saveFileDownload(
      file,
      name: displayName(name, path, 'file'),
    );
    if (mounted && saved != null) setState(() => status = saved);
  });

  Future<void> _share() => _busy(() async => shareFileDownload(await _keep()));

  String get _hint {
    if (downloading) {
      return progress == null
          ? tr('받는 중', 'Downloading')
          : tr(
              '받는 중 ${(progress! * 100).floor()}%',
              'Downloading ${(progress! * 100).floor()}%',
            );
    }
    if (status case final text?) return text;
    final bytes = widget.item['bytes'];
    return [
      kind.label,
      if (bytes is int) fileSize(bytes),
      if (kind != FileKind.audio || _large) _action,
    ].join(' · ');
  }

  Widget _menu(Color? color) => PopupMenuButton<String>(
    tooltip: tr('더 보기', 'More'),
    enabled: !downloading,
    icon: Icon(Icons.more_vert_rounded, color: color),
    onSelected: (choice) => unawaited(switch (choice) {
      'save' => _save(),
      'share' => _share(),
      _ => _openElsewhere(),
    }),
    itemBuilder: (_) => [
      PopupMenuItem(
        value: 'save',
        child: ListTile(
          leading: const Icon(Icons.download_outlined),
          title: Text(tr('휴대폰에 저장', 'Save to phone')),
        ),
      ),
      PopupMenuItem(
        value: 'share',
        child: ListTile(
          leading: const Icon(Icons.share_outlined),
          title: Text(tr('공유', 'Share')),
        ),
      ),
      PopupMenuItem(
        value: 'open',
        child: ListTile(
          leading: const Icon(Icons.open_in_new_rounded),
          title: Text(tr('다른 앱으로 열기', 'Open in another app')),
        ),
      ),
    ],
  );

  Widget _videoCard(BuildContext context) {
    final bytes = widget.item['bytes'];
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: Material(
            color: const Color(0xFF17171C),
            child: InkWell(
              onTap: _open,
              child: Stack(
                children: [
                  const Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFF2B2540), Color(0xFF111116)],
                        ),
                      ),
                    ),
                  ),
                  Center(
                    child: SizedBox.square(
                      dimension: 58,
                      child: downloading
                          ? Stack(
                              alignment: Alignment.center,
                              children: [
                                SizedBox.expand(
                                  child: CircularProgressIndicator(
                                    value: progress,
                                    strokeWidth: 3,
                                    color: Colors.white,
                                    backgroundColor: Colors.white24,
                                  ),
                                ),
                                if (progress case final share?)
                                  Text(
                                    '${(share * 100).floor()}%',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                              ],
                            )
                          : DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: .92),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.play_arrow_rounded,
                                size: 36,
                                color: const Color(0xFF17171C),
                                semanticLabel: tr('영상 재생', 'Play video'),
                              ),
                            ),
                    ),
                  ),
                  Positioned(top: 0, right: 0, child: _menu(Colors.white)),
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 10,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          downloading || status != null
                              ? _hint
                              : [
                                  tr('영상', 'Video'),
                                  if (bytes is int) fileSize(bytes),
                                ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: failed && !downloading
                                ? const Color(0xFFFFA8A8)
                                : Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ],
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

  Widget _fileCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final audio = kind == FileKind.audio && !_large;
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 0, 8),
      child: Row(
        children: [
          FileBadge(
            kind: kind,
            extension: fileExtension(name),
            busy: downloading,
            progress: progress,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  _hint,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: failed && !downloading
                        ? scheme.error
                        : scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          _menu(scheme.onSurfaceVariant),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 240),
        child: Material(
          color: scheme.surface.withValues(alpha: .7),
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: audio
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    header,
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 8, 6),
                      child: VoiceNotePlayer(
                        load: () async => (await _read(await _keep())).bytes,
                      ),
                    ),
                  ],
                )
              : InkWell(onTap: _open, child: header),
        ),
      ),
    );
  }

  void _openImage(Download file) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          ImageGalleryPage(images: [GalleryImage(name, () async => file)]),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (!isImage) {
      return kind == FileKind.video ? _videoCard(context) : _fileCard(context);
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: SizedBox(
        width: double.infinity,
        height: photoPreviewHeight,
        child: FutureBuilder<Download>(
          future: image,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(
                child: TextButton.icon(
                  onPressed: () => setState(_load),
                  icon: const Icon(Icons.broken_image_outlined),
                  label: Text(
                    tr(
                      '사진을 불러오지 못했어요. 다시 시도',
                      "Couldn't load the photo. Try again",
                    ),
                  ),
                ),
              );
            }
            if (!snapshot.hasData) {
              return const Center(child: LinearProgressIndicator());
            }
            final file = snapshot.data!;
            return GestureDetector(
              onTap: () => _openImage(file),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.memory(
                  file.bytes,
                  fit: BoxFit.contain,
                  semanticLabel: name,
                  errorBuilder: (_, _, _) => Center(
                    child: Text(tr('사진을 표시할 수 없어요.', "Can't show this photo.")),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// A screen capture message: inline base64 pixels, or fetched once.
class ScreenShot extends StatefulWidget {
  const ScreenShot({
    super.key,
    required this.store,
    required this.chat,
    required this.message,
  });
  final Workspace store;
  final Conversation chat;
  final Json message;

  @override
  State<ScreenShot> createState() => _ScreenShotState();
}

class _ScreenShotState extends State<ScreenShot> {
  late Future<Uint8List> bytes = _load();

  Future<Uint8List> _load() async {
    if (field(widget.message, 'png') case final encoded?) {
      final comma = encoded.indexOf(',');
      return base64Decode(
        encoded.startsWith('data:') && comma > 0
            ? encoded.substring(comma + 1).trim()
            : encoded.trim(),
      );
    }
    return widget.store.messageImage(widget.chat, field(widget.message, 'id')!);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: bytes,
    builder: (context, snapshot) {
      if (snapshot.error case ApiError(status: 404)) {
        // The computer keeps only the latest few screens.
        return CardNote(
          tr(
            '컴퓨터에 이전 화면이 남아 있지 않아요.',
            'Your computer no longer has this earlier screen.',
          ),
          icon: Icons.image_not_supported_outlined,
        );
      }
      if (snapshot.hasError) {
        return TextButton.icon(
          onPressed: () => setState(() => bytes = _load()),
          icon: const Icon(Icons.desktop_access_disabled_outlined),
          label: Text(
            tr('화면을 불러오지 못했어요. 다시 시도', "Couldn't load the screen. Try again"),
          ),
        );
      }
      if (!snapshot.hasData) return const LinearProgressIndicator();
      final file = Download(snapshot.data!, 'screen.png', 'image/png');
      return GestureDetector(
        onTap: () => Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => ImageViewer(file: file))),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.memory(file.bytes, fit: BoxFit.contain),
        ),
      );
    },
  );
}

/// Full-screen, zoomable image with a share action.
class ImageViewer extends StatelessWidget {
  const ImageViewer({super.key, required this.file});
  final Download file;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
      title: Text(file.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      actions: [
        IconButton(
          tooltip: tr('공유', 'Share'),
          onPressed: () async {
            try {
              await shareDownload(file);
            } catch (_) {
              if (context.mounted) {
                notice(context, tr('공유하지 못했어요.', "Couldn't share."));
              }
            }
          },
          icon: const Icon(Icons.share_outlined),
        ),
      ],
    ),
    body: InteractiveViewer(
      maxScale: 6,
      child: Center(child: Image.memory(file.bytes)),
    ),
  );
}
