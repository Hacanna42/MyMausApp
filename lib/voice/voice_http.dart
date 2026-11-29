import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../app_language.dart';
import '../protocol.dart';

/// Byte-level requests that [MausApi.call] does not cover: binary responses
/// (computer TTS audio, message files) and raw-body uploads (`/api/files`).
///
/// Each call opens and closes its own [HttpClient] with the same bearer token
/// and the same `/api/` origin check as [MausApi].
class RawRequest {
  RawRequest._();

  static Future<HttpClientRequest> _open(
    HttpClient http,
    MausApi api,
    String method,
    String path,
    Map<String, String>? query,
  ) async {
    final url = Uri.parse(
      '${api.origin.origin}$path',
    ).replace(queryParameters: query);
    if (url.origin != api.origin.origin || !url.path.startsWith('/api/')) {
      throw FormatException(tr('잘못된 요청 주소예요.', 'Invalid request address.'));
    }
    final request = await http.openUrl(method, url);
    request.followRedirects = false;
    if (api.token != null) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${api.token}',
      );
    }
    return request;
  }

  /// Sends [body] as JSON (or nothing) and returns the raw response bytes.
  static Future<Uint8List> bytes(
    MausApi api,
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    int maxBytes = 25 * 1024 * 1024,
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final http = api.createHttpClient();
    try {
      final request = await _open(http, api, method, path, query);
      if (body != null) {
        final encoded = utf8.encode(jsonEncode(body));
        request.headers.contentType = ContentType.json;
        request.contentLength = encoded.length;
        request.add(encoded);
      }
      final response = await request.close().timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>().catchError((Object _) {});
        throw ApiError(response.statusCode);
      }
      if (response.contentLength > maxBytes) {
        throw FormatException(tr('파일이 너무 커요.', 'The file is too large.'));
      }
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        if (buffer.length + chunk.length > maxBytes) {
          throw FormatException(tr('파일이 너무 커요.', 'The file is too large.'));
        }
        buffer.add(chunk);
      }
      return buffer.takeBytes();
    } finally {
      http.close(force: true);
    }
  }

  /// Posts [data] as the raw request body and decodes a JSON reply.
  static Future<Json> upload(
    MausApi api,
    String path, {
    required String mime,
    required Uint8List data,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 90),
  }) async {
    final http = api.createHttpClient();
    try {
      final request = await _open(http, api, 'POST', path, query);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers.set(HttpHeaders.contentTypeHeader, mime);
      request.contentLength = data.length;
      request.add(data);
      final response = await request.close().timeout(timeout);
      final content = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ApiError(response.statusCode);
      }
      return content.isEmpty ? {} : object(jsonDecode(content)) ?? {};
    } finally {
      http.close(force: true);
    }
  }
}
