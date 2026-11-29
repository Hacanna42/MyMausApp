import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../app_language.dart';
import '../protocol.dart';

/// A raw (non-JSON) response body: downloads and transcript exports.
class Download {
  const Download(this.bytes, this.name, this.mime);
  final Uint8List bytes;
  final String name;
  final String mime;
}

/// Raw byte requests [MausApi.call] cannot make: file uploads with a custom
/// content type, and binary downloads. Each call opens and closes its own
/// client so a large transfer never blocks the shared JSON client.
Future<({int status, HttpHeaders headers, Uint8List bytes})> rawRequest(
  MausApi api,
  String method,
  String path, {
  Map<String, String>? query,
  List<int>? body,
  String? contentType,
  int limit = 26 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final url = Uri.parse(
    '${api.origin.origin}$path',
  ).replace(queryParameters: query);
  if (url.origin != api.origin.origin || !url.path.startsWith('/api/')) {
    throw FormatException(tr('잘못된 요청 주소예요.', 'That request address is wrong.'));
  }
  final http = api.createHttpClient();
  try {
    final request = await http.openUrl(method, url);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${api.token}');
    if (body != null) {
      if (contentType != null) {
        request.headers.set(HttpHeaders.contentTypeHeader, contentType);
      }
      request.contentLength = body.length;
      request.add(body);
    }
    final response = await request.close().timeout(timeout);
    final declared = response.contentLength;
    if (declared > limit) {
      request.abort();
      throw FormatException(
        tr(
          '파일이 ${limit ~/ 1024 ~/ 1024}MB보다 커요.',
          'The file is over ${limit ~/ 1024 ~/ 1024} MB.',
        ),
      );
    }
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      if (buffer.length + chunk.length > limit) {
        throw FormatException(
          tr(
            '파일이 ${limit ~/ 1024 ~/ 1024}MB보다 커요.',
            'The file is over ${limit ~/ 1024 ~/ 1024} MB.',
          ),
        );
      }
      buffer.add(chunk);
    }
    return (
      status: response.statusCode,
      headers: response.headers,
      bytes: buffer.takeBytes(),
    );
  } finally {
    http.close(force: true);
  }
}

/// A download written straight to [file], for files too large to hold in
/// memory. The caller removes [file] once it is done with it.
class FileDownload {
  const FileDownload(this.file, this.name, this.mime, this.bytes);
  final File file;
  final String name;
  final String mime;
  final int bytes;
}

/// Streams a JSON request's binary answer into [target]. [progress] gets the
/// share received so far, or null while the size is unknown.
Future<({HttpHeaders headers, int bytes})> downloadToFile(
  MausApi api,
  String path, {
  required Json json,
  required File target,
  required int limit,
  void Function(double? share)? progress,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final url = Uri.parse('${api.origin.origin}$path');
  if (url.origin != api.origin.origin || !url.path.startsWith('/api/')) {
    throw FormatException(tr('잘못된 요청 주소예요.', 'That request address is wrong.'));
  }
  final tooLarge = FormatException(
    tr(
      '파일이 ${limit ~/ 1024 ~/ 1024}MB보다 커요.',
      'The file is over ${limit ~/ 1024 ~/ 1024} MB.',
    ),
  );
  final http = api.createHttpClient();
  IOSink? sink;
  try {
    final request = await http.openUrl('POST', url);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${api.token}');
    final body = utf8.encode(jsonEncode(json));
    request.headers.contentType = ContentType.json;
    request.contentLength = body.length;
    request.add(body);
    final response = await request.close().timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final error = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        if (error.length < 64 * 1024) error.add(chunk);
      }
      throw TransferError(
        response.statusCode,
        serverMessage(error.takeBytes()),
      );
    }
    final total = response.contentLength;
    if (total > limit) {
      request.abort();
      throw tooLarge;
    }
    await target.parent.create(recursive: true);
    sink = target.openWrite();
    var received = 0;
    progress?.call(total > 0 ? 0 : null);
    await for (final chunk in response.timeout(timeout)) {
      received += chunk.length;
      if (received > limit) throw tooLarge;
      sink.add(chunk);
      if (total > 0) progress?.call(received / total);
    }
    await sink.flush();
    return (headers: response.headers, bytes: received);
  } finally {
    await sink?.close();
    http.close(force: true);
  }
}

Json jsonOf(Uint8List bytes) {
  if (bytes.isEmpty) return {};
  try {
    return object(jsonDecode(utf8.decode(bytes))) ?? {};
  } on FormatException {
    return {};
  }
}

/// The server's own error sentence, when the body carries one.
String? serverMessage(Uint8List bytes) {
  final body = jsonOf(bytes);
  return field(body, 'error') ?? field(body, 'message');
}

/// An HTTP failure that keeps the server's message for callers that branch
/// on it (an already-drained queued send answers 404 with its reason).
class TransferError extends ApiError {
  const TransferError(super.status, this.message);
  final String? message;
}
