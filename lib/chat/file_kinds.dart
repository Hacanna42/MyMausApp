import 'package:flutter/material.dart';

import '../app_language.dart';
import 'transcript.dart' show documentTypes, imageTypes;

/// What a sent file is, which decides how its card looks and what a tap does.
enum FileKind {
  html(Icons.language_rounded, Color(0xFFE8590C)),
  video(Icons.play_circle_outline_rounded, Color(0xFF7048E8)),
  audio(Icons.graphic_eq_rounded, Color(0xFFD6336C)),
  pdf(Icons.picture_as_pdf_outlined, Color(0xFFE03131)),
  markdown(Icons.article_outlined, Color(0xFF1971C2)),
  text(Icons.notes_rounded, Color(0xFF495057)),
  code(Icons.code_rounded, Color(0xFF0C8599)),
  archive(Icons.folder_zip_outlined, Color(0xFFE67700)),
  apk(Icons.android_rounded, Color(0xFF2F9E44)),
  sheet(Icons.table_chart_outlined, Color(0xFF2B8A3E)),
  slides(Icons.slideshow_outlined, Color(0xFFD9480F)),
  word(Icons.description_outlined, Color(0xFF1C7ED6)),
  image(Icons.image_outlined, Color(0xFF5F3DC4)),
  other(Icons.insert_drive_file_outlined, Color(0xFF868E96));

  const FileKind(this.icon, this.color);
  final IconData icon;
  final Color color;

  String get label => switch (this) {
    FileKind.html => tr('HTML 페이지', 'HTML page'),
    FileKind.video => tr('영상', 'Video'),
    FileKind.audio => tr('오디오', 'Audio'),
    FileKind.pdf => tr('PDF 문서', 'PDF document'),
    FileKind.markdown => tr('마크다운 문서', 'Markdown document'),
    FileKind.text => tr('텍스트', 'Text'),
    FileKind.code => tr('코드', 'Code'),
    FileKind.archive => tr('압축 파일', 'Archive'),
    FileKind.apk => tr('APK 설치 파일', 'APK installer'),
    FileKind.sheet => tr('스프레드시트', 'Spreadsheet'),
    FileKind.slides => tr('프레젠테이션', 'Presentation'),
    FileKind.word => tr('워드 문서', 'Word document'),
    FileKind.image => tr('이미지', 'Image'),
    FileKind.other => tr('파일', 'File'),
  };
}

/// The lower-case extension of [name] without the dot, or '' when it has none.
String fileExtension(String name) {
  final base = name.split(RegExp(r'[/\\]')).last;
  final dot = base.lastIndexOf('.');
  return dot <= 0 || dot == base.length - 1
      ? ''
      : base.substring(dot + 1).toLowerCase();
}

const _video = {'mp4', 'm4v', 'mov', 'webm', 'mkv', '3gp', 'avi'};
const _audio = {'mp3', 'm4a', 'aac', 'wav', 'ogg', 'oga', 'opus', 'flac'};
const _archives = {'zip', 'tar', 'gz', 'tgz', 'bz2', 'xz', '7z', 'rar'};
const _code = {
  'js', 'mjs', 'ts', 'tsx', 'jsx', 'dart', 'py', 'kt', 'java', 'swift', //
  'rs', 'go', 'c', 'h', 'cpp', 'cs', 'rb', 'php', 'sh', 'sql', 'css', 'scss',
};
const _text = {'txt', 'log', 'csv', 'tsv', 'json', 'xml', 'yaml', 'yml'};
const _images = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'heic', 'bmp', 'svg'};

FileKind fileKindOf(String name, String? mime) {
  final extension = fileExtension(name);
  final type = (mime ?? '').toLowerCase();
  if (extension == 'html' || extension == 'htm' || type == 'text/html') {
    return FileKind.html;
  }
  if (extension == 'apk' || type == 'application/vnd.android.package-archive') {
    return FileKind.apk;
  }
  if (extension == 'pdf' || type == 'application/pdf') return FileKind.pdf;
  if (extension == 'md' || extension == 'markdown' || type == 'text/markdown') {
    return FileKind.markdown;
  }
  if (_video.contains(extension) || type.startsWith('video/')) {
    return FileKind.video;
  }
  if (_audio.contains(extension) || type.startsWith('audio/')) {
    return FileKind.audio;
  }
  if (_archives.contains(extension) ||
      type == 'application/zip' ||
      type == 'application/x-zip-compressed') {
    return FileKind.archive;
  }
  if (const {'xls', 'xlsx', 'numbers', 'ods'}.contains(extension) ||
      type.contains('spreadsheet')) {
    return FileKind.sheet;
  }
  if (const {'ppt', 'pptx', 'key', 'odp'}.contains(extension) ||
      type.contains('presentation')) {
    return FileKind.slides;
  }
  if (const {'doc', 'docx', 'hwp', 'hwpx', 'odt', 'rtf'}.contains(extension) ||
      type.contains('wordprocessing') ||
      type == 'application/msword') {
    return FileKind.word;
  }
  if (_code.contains(extension)) return FileKind.code;
  if (_text.contains(extension) ||
      type.startsWith('text/') ||
      type == 'application/json') {
    return FileKind.text;
  }
  if (_images.contains(extension) || type.startsWith('image/')) {
    return FileKind.image;
  }
  return FileKind.other;
}

/// A tinted square with the kind's icon and the file's extension under it.
class FileBadge extends StatelessWidget {
  const FileBadge({
    super.key,
    required this.kind,
    required this.extension,
    this.progress,
    this.busy = false,
  });
  final FileKind kind;
  final String extension;

  /// Share received while [busy]; null spins without a value.
  final double? progress;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tint = dark ? Color.lerp(kind.color, Colors.white, .25)! : kind.color;
    final label = extension.length > 4 ? extension.substring(0, 4) : extension;
    return SizedBox.square(
      dimension: 46,
      child: Stack(
        alignment: Alignment.center,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: tint.withValues(alpha: dark ? .22 : .12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const SizedBox.expand(),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(kind.icon, color: tint, size: label.isEmpty ? 24 : 21),
              if (label.isNotEmpty)
                Text(
                  label.toUpperCase(),
                  maxLines: 1,
                  style: TextStyle(
                    color: tint,
                    fontSize: 9.5,
                    height: 1.2,
                    fontWeight: FontWeight.w800,
                    letterSpacing: .3,
                  ),
                ),
            ],
          ),
          if (busy)
            SizedBox.square(
              dimension: 46,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                value: progress,
                color: tint,
                backgroundColor: tint.withValues(alpha: .15),
              ),
            ),
        ],
      ),
    );
  }
}

const _openTypes = {
  'html': 'text/html',
  'htm': 'text/html',
  'apk': 'application/vnd.android.package-archive',
  'zip': 'application/zip',
  'mp4': 'video/mp4',
  'm4v': 'video/mp4',
  'mov': 'video/quicktime',
  'webm': 'video/webm',
  'mkv': 'video/x-matroska',
  'mp3': 'audio/mpeg',
  'm4a': 'audio/mp4',
  'wav': 'audio/wav',
  'ogg': 'audio/ogg',
  'hwp': 'application/x-hwp',
  'hwpx': 'application/haansofthwpx',
  'key': 'application/vnd.apple.keynote',
  'numbers': 'application/vnd.apple.numbers',
};

/// The type other apps are asked to open [name] as, preferring the one the
/// computer sent unless it only said "some bytes".
String openTypeOf(String name, String? mime, {String fallback = '*/*'}) {
  final extension = fileExtension(name);
  if (extension == 'apk') return _openTypes['apk']!;
  if (mime != null && mime.isNotEmpty && mime != 'application/octet-stream') {
    return mime;
  }
  return _openTypes[extension] ??
      documentTypes[extension] ??
      imageTypes[extension] ??
      fallback;
}
