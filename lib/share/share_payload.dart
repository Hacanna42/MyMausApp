import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import '../app_language.dart';

/// User-facing share copy (`share.*`).
class ShareCopy {
  ShareCopy._();
  static String get title => tr('MyMausApp으로 보내기', 'Send to MyMausApp');
  static String get preparing =>
      tr('공유할 내용을 준비하고 있어요…', 'Getting your share ready…');
  static String get reading =>
      tr('공유한 내용을 읽고 있어요…', 'Reading what you shared…');
  static String get choose => tr('어디로 보낼지 골라 주세요', 'Choose where to send it');
  static String get sharing => tr('보내는 중이에요…', 'Sending…');
  static String get sent => tr('보냈어요', 'Sent');
  static String get attention => tr('확인이 필요해요', 'Needs a look');
  static String get computer => tr('컴퓨터', 'Computer');
  static String get chooseComputer => tr('컴퓨터 선택', 'Choose a computer');
  static String get destination => tr('보낼 곳', 'Send to');
  static String get chooseDestination =>
      tr('비서 또는 그룹 선택', 'Choose a bot or group');
  static String get chooseThread => tr('스레드 선택', 'Choose a thread');
  static String get mainThread => tr('메인 스레드', 'Main thread');
  static String get defaultThread => tr('기본 대화', 'Default conversation');
  static String get archivedThreads => tr('보관된 스레드', 'Archived threads');
  static String get lastUsed => tr('최근 사용', 'Last used');
  static String get bot => tr('비서', 'Bot');
  static String get group => tr('그룹', 'Group');
  static String get content => tr('공유할 내용', "What you're sharing");
  static String get instruction => tr('함께 보낼 말 (선택)', 'Add a note (optional)');
  static String get instructionHint =>
      tr('예: 이 내용을 요약해 줘', 'For example: Summarize this');
  static String get send => tr('보내기', 'Send');
  static String get retry => tr('다시 시도', 'Retry');
  static String get retrySend => tr('다시 보내기', 'Send again');
  static String get cancel => tr('취소', 'Cancel');
  static String get noDestinations => tr(
    '아직 보낼 수 있는 봇이나 그룹이 없어요. 컴퓨터에서 먼저 만들어 주세요.',
    "No bots or groups to send to. Create one on your computer first.",
  );
  static String get notPaired => tr(
    '먼저 MyMausApp을 컴퓨터와 연결해 주세요.',
    'Connect MyMausApp to your computer first.',
  );
  static String get nothing => tr(
    '보낼 수 있는 텍스트, 링크, 사진 또는 문서가 없어요.',
    "There's no text, link, photo, or document to send.",
  );
  static String get textTooLong => tr(
    '텍스트가 너무 길어요. 조금 더 짧게 골라서 공유해 주세요.',
    'The text is too long. Pick a shorter part and share it again.',
  );
  static String get tooManyItems =>
      tr('한 번에 4개까지 보낼 수 있어요.', 'You can send up to 4 items at a time.');
  static String get instructionTooLong => tr(
    '함께 보낼 말은 20,000자보다 짧게 써 주세요.',
    'Keep your note under 20,000 characters.',
  );
  static String get timedOut => tr(
    '보내는 데 너무 오래 걸렸어요. 연결을 확인하고 다시 시도해 주세요.',
    'Sending took too long. Check your connection and try again.',
  );
  static String unreadable(String name) => tr(
    '$name 파일을 읽을 수 없어요. 파일 앱에 저장한 뒤 다시 공유해 주세요.',
    "Can't read $name. Save it to the Files app, then share it again.",
  );
  static String tooLarge(String name, int mb) => tr(
    '$name 파일이 ${mb}MB를 초과해 보낼 수 없어요.',
    "Can't send $name. It exceeds the $mb MB limit.",
  );
  static String ignored(int count) => tr(
    '지원하지 않는 항목 $count개는 빠졌어요.',
    count == 1
        ? '1 unsupported item was left out.'
        : '$count unsupported items were left out.',
  );
  static String links(int count) =>
      count == 1 ? tr('링크', 'Link') : tr('링크 $count개', '$count links');
  static String texts(int count) =>
      count == 1 ? tr('텍스트', 'Text') : tr('텍스트 $count개', '$count texts');
  static String rowLabel(String name, String kind) => '$name, $kind';
  static String computerLabel(String name) =>
      tr('컴퓨터 · $name', 'Computer · $name');
}

/// Limits from OpenMausBot's `SharePolicy.kt`.
class ShareLimits {
  ShareLimits._();
  static const maxItems = 4;
  static const maxTextCharacters = 100000;
  static const maxInstructionCharacters = 20000;
  static const maxImageBytes = 10 * 1024 * 1024;
  static const maxFileBytes = 25 * 1024 * 1024;
  static const maxTotalBytes = 50 * 1024 * 1024;
  static const maxUrlBytes = 8192;
}

const imageMimes = {'image/png', 'image/jpeg', 'image/gif', 'image/webp'};
const documentMimes = {
  'text/plain',
  'text/markdown',
  'text/csv',
  'text/tab-separated-values',
  'application/json',
  'application/pdf',
  'application/rtf',
  'text/rtf',
  'application/msword',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.ms-excel',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'application/vnd.ms-powerpoint',
  'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'application/vnd.oasis.opendocument.text',
  'application/vnd.oasis.opendocument.spreadsheet',
  'application/vnd.oasis.opendocument.presentation',
};

String? mimeForExtension(String extension) => switch (extension.toLowerCase()) {
  'png' => 'image/png',
  'jpg' || 'jpeg' => 'image/jpeg',
  'gif' => 'image/gif',
  'webp' => 'image/webp',
  'txt' => 'text/plain',
  'md' => 'text/markdown',
  'csv' => 'text/csv',
  'tsv' => 'text/tab-separated-values',
  'json' => 'application/json',
  'pdf' => 'application/pdf',
  'rtf' => 'application/rtf',
  'doc' => 'application/msword',
  'docx' =>
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls' => 'application/vnd.ms-excel',
  'xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt' => 'application/vnd.ms-powerpoint',
  'pptx' =>
    'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'odt' => 'application/vnd.oasis.opendocument.text',
  'ods' => 'application/vnd.oasis.opendocument.spreadsheet',
  'odp' => 'application/vnd.oasis.opendocument.presentation',
  _ => null,
};

/// True for a single http(s) link with a host, under the URL size limit.
bool isWebLink(String value) {
  final text = value.trim();
  if (text.isEmpty || text.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(text);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      text.length <= ShareLimits.maxUrlBytes;
}

/// One shared image or document, already copied into the app's cache by
/// the share plugin.
class SharedFile {
  const SharedFile({
    required this.path,
    required this.name,
    required this.mime,
    required this.bytes,
    required this.image,
  });
  final String path;
  final String name;
  final String mime;
  final int bytes;
  final bool image;
}

/// What another app shared into MyMaus, already checked against the limits.
/// When [problem] is set the share cannot be sent and the sheet says why.
class SharedPayload {
  const SharedPayload({
    this.texts = const [],
    this.links = const [],
    this.files = const [],
    this.ignored = 0,
    this.problem,
  });

  final List<String> texts;
  final List<String> links;
  final List<SharedFile> files;
  final int ignored;
  final String? problem;

  bool get isEmpty => texts.isEmpty && links.isEmpty && files.isEmpty;
  int get imageCount => files.where((f) => f.image).length;

  /// Preview lines for the sheet: links, texts, then file names.
  List<String> get summary => [
    if (links.isNotEmpty) ShareCopy.links(links.length),
    if (texts.isNotEmpty) ShareCopy.texts(texts.length),
    for (final file in files) file.name,
  ];

  /// Classifies the plugin's items. [sizeOf] returns a file's length, or
  /// null when [path] is not a readable file (defaults to the file system).
  static Future<SharedPayload> read(
    List<SharedMediaFile> media, {
    Future<int?> Function(String path)? sizeOf,
  }) async {
    final measure = sizeOf ?? _sizeOf;
    // `url` items are VIEW intents (such as an `openmausbot://pair` link),
    // never a share; video is not accepted, as in OpenMausBot's app.
    final items = media
        .where(
          (m) =>
              m.type != SharedMediaType.url && m.type != SharedMediaType.video,
        )
        .toList();
    final skipped = media.length - items.length;
    if (items.isEmpty) {
      return SharedPayload(problem: ShareCopy.nothing);
    }
    final texts = <String>[];
    final links = <String>[];
    final files = <SharedFile>[];
    var ignored = skipped;
    var characters = 0;
    var total = 0;
    var streams = 0;

    for (final item in items) {
      final raw = item.path;
      final declared = item.mimeType?.split(';').first.trim().toLowerCase();
      final looksLikeFile = raw.startsWith('/') && !raw.contains('\n');
      final size = looksLikeFile ? await measure(raw) : null;

      if (item.type == SharedMediaType.text && size == null) {
        final value = raw.trim();
        if (value.isEmpty) continue;
        if (isWebLink(value)) {
          if (!links.contains(value)) links.add(value);
          continue;
        }
        characters += value.length;
        if (characters > ShareLimits.maxTextCharacters) {
          return SharedPayload(problem: ShareCopy.textTooLong);
        }
        if (!texts.contains(value)) texts.add(value);
        continue;
      }

      streams++;
      if (streams > ShareLimits.maxItems) {
        return SharedPayload(problem: ShareCopy.tooManyItems);
      }
      final name = _safeName(raw);
      if (size == null || size <= 0) {
        return SharedPayload(problem: ShareCopy.unreadable(name));
      }
      final extension = name.contains('.') ? name.split('.').last : '';
      final inferred = mimeForExtension(extension);
      final mime = switch (declared) {
        final value? when imageMimes.contains(value) => value,
        final value? when documentMimes.contains(value) => value,
        _ => inferred ?? declared ?? '',
      };
      final image = imageMimes.contains(mime);
      if (!image && !documentMimes.contains(mime)) {
        ignored++;
        continue;
      }
      final limit = image
          ? ShareLimits.maxImageBytes
          : ShareLimits.maxFileBytes;
      if (size > limit) {
        return SharedPayload(
          problem: ShareCopy.tooLarge(name, limit ~/ (1024 * 1024)),
        );
      }
      total += size;
      if (total > ShareLimits.maxTotalBytes) {
        return SharedPayload(
          problem: appLanguage == AppLanguage.en
              ? "Your files together are larger than 50 MB, so they can't be sent."
              : ShareCopy.tooLarge('모든 파일을 합친 크기가', 50),
        );
      }
      files.add(
        SharedFile(
          path: raw,
          name: name,
          mime: mime,
          bytes: size,
          image: image,
        ),
      );
    }

    final payload = SharedPayload(
      texts: texts,
      links: links,
      files: files,
      ignored: ignored,
    );
    if (payload.isEmpty) {
      return SharedPayload(ignored: ignored, problem: ShareCopy.nothing);
    }
    return payload;
  }

  static Future<int?> _sizeOf(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      return await file.length();
    } catch (_) {
      return null;
    }
  }

  static String _safeName(String path) {
    final leaf = path.split(RegExp(r'[/\\]')).last.trim();
    final cleaned = leaf.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '');
    return cleaned.isEmpty ? tr('파일', 'File') : cleaned;
  }

  /// Removes the plugin's cached copies once the share is done with.
  Future<void> cleanUp() async {
    for (final file in files) {
      try {
        await File(file.path).delete();
      } catch (_) {
        // Already gone.
      }
    }
  }
}

/// An uploaded attachment reference on the computer.
class SharedAttachmentRef {
  const SharedAttachmentRef(this.path, this.name, {required this.image});
  final String path;
  final String? name;
  final bool image;
}

/// Builds the one message a share sends, as OpenMausBot's
/// `SharedMessageComposer` does: instruction, texts, links, then attachment
/// tags (`<attached-image …/>` / `<attached-file …/>`), separated by blank
/// lines.
String composeShareMessage({
  String instruction = '',
  List<String> texts = const [],
  List<String> links = const [],
  List<SharedAttachmentRef> attachments = const [],
}) {
  final parts = <String>[];
  void add(String value) {
    final trimmed = value.trim();
    if (trimmed.isNotEmpty && !parts.contains(trimmed)) parts.add(trimmed);
  }

  add(instruction);
  texts.forEach(add);
  links.forEach(add);
  for (final item in attachments) {
    final tag = item.image ? 'attached-image' : 'attached-file';
    final name = item.name?.trim() ?? '';
    final nameAttribute = name.isEmpty ? '' : ' name="${_attribute(name)}"';
    parts.add('<$tag path="${_attribute(item.path)}"$nameAttribute />');
  }
  return parts.join('\n\n');
}

String _attribute(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('\t', '&#9;')
    .replaceAll('\r', '&#13;')
    .replaceAll('\n', '&#10;');

/// Every share sent into MyMaus: first the one that launched the app (if
/// any), then each later one while it runs. Listen once at startup and push
/// a [SharePage] for each payload. Events that carry nothing shareable
/// (such as a pair link opening the app) are skipped. Emits nothing on
/// platforms without the share plugin.
Stream<SharedPayload> sharedPayloads() {
  if (kIsWeb ||
      !(defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS)) {
    return const Stream.empty();
  }
  final plugin = ReceiveSharingIntent.instance;
  StreamSubscription<List<SharedMediaFile>>? live;
  var cancelled = false;
  var queue = Future<void>.value();
  late final StreamController<SharedPayload> out;

  void receive(List<SharedMediaFile> media) {
    if (cancelled || media.every((m) => m.type == SharedMediaType.url)) {
      return;
    }
    // One at a time, in arrival order.
    queue = queue
        .then((_) async {
          final payload = await SharedPayload.read(media);
          unawaited(Future.sync(plugin.reset).catchError((Object _) {}));
          if (!cancelled) out.add(payload);
        })
        .catchError((Object _) {});
  }

  out = StreamController<SharedPayload>(
    onListen: () async {
      try {
        receive(await plugin.getInitialMedia());
      } catch (_) {
        // No plugin here, or a broken launch share: later shares still come.
      }
      if (cancelled) return;
      try {
        live = plugin.getMediaStream().listen(receive, onError: (Object _) {});
      } catch (_) {
        // No plugin here.
      }
    },
    onCancel: () async {
      cancelled = true;
      await live?.cancel();
    },
  );
  return out.stream;
}
