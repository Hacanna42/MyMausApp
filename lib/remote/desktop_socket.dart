import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../protocol.dart';

typedef LocalVmSocketTarget = ({Uri route, String? password});

final _localProxy = RegExp(
  r'^/api/desktop-viewer/local/(?:shared|bot-[a-f0-9]{64}|pool-[0-9]{1,6})/websockify$',
);
final _relayPage = RegExp(r'^/vps-viewer/([A-Za-z0-9_-]{32})/vnc\.html$');
const _invalidViewer = FormatException('Invalid desktop viewer response');

LocalVmSocketTarget localVmSocketTarget(
  Json response, {
  required String botId,
  required String threadId,
  required String lease,
}) {
  final raw = field(response, 'socketPath');
  if (raw != null) {
    final uri = _relativeViewerUri(raw);
    final query = uri.queryParametersAll;
    if (!_localProxy.hasMatch(uri.path) ||
        uri.hasFragment ||
        query.length != 3 ||
        !_hasValue(query, 'botId', botId) ||
        !_hasValue(query, 'threadId', threadId) ||
        !_hasValue(query, 'controlLeaseId', lease)) {
      throw _invalidViewer;
    }
    return (route: uri, password: _viewerPassword(field(response, 'password')));
  }

  return relayDesktopSocketTarget(response);
}

LocalVmSocketTarget relayDesktopSocketTarget(Json response) {
  final uri = _relativeViewerUri(field(response, 'joinUrl') ?? '');
  final relay = _relayPage.firstMatch(uri.path);
  if (relay == null || uri.hasQuery) throw _invalidViewer;
  final options = Uri.splitQueryString(uri.fragment);
  return (
    route: Uri(path: '/vps-viewer/${relay[1]}/websockify'),
    password: _viewerPassword(options['password']),
  );
}

Uri _relativeViewerUri(String raw) {
  if (raw.isEmpty || raw.length > 4096) throw _invalidViewer;
  final parsed = Uri.tryParse(raw);
  if (parsed == null || parsed.hasAuthority || parsed.hasScheme) {
    throw _invalidViewer;
  }
  return parsed.path.startsWith('/')
      ? parsed
      : parsed.replace(path: '/${parsed.path}');
}

bool _hasValue(Map<String, List<String>> query, String key, String value) =>
    query[key]?.length == 1 && query[key]!.single == value;

String? _viewerPassword(String? raw) {
  if (raw != null && raw.length > 256) throw _invalidViewer;
  return raw;
}

/// Open the upgrade on the paired computer. Disable HTTP redirects before
/// writing its bearer token, including for direct (unencrypted) pairings.
Future<WebSocket> openLocalVmSocket(
  MausApi api,
  LocalVmSocketTarget target,
) async {
  final token = api.token;
  final endpoint = api.origin.resolveUri(target.route);
  if (token == null || endpoint.origin != api.origin.origin) {
    throw _invalidViewer;
  }
  final client = api.createHttpClient();
  try {
    return await _upgrade(
      client,
      endpoint,
      token,
    ).timeout(const Duration(seconds: 15));
  } finally {
    client.close(force: true);
  }
}

Future<WebSocket> _upgrade(
  HttpClient client,
  Uri endpoint,
  String token,
) async {
  final random = Random.secure();
  final key = base64Encode(List.generate(16, (_) => random.nextInt(256)));
  final request = await client.getUrl(endpoint);
  request.followRedirects = false;
  request.headers
    ..set(HttpHeaders.authorizationHeader, 'Bearer $token')
    ..set(HttpHeaders.connectionHeader, 'Upgrade')
    ..set(HttpHeaders.upgradeHeader, 'websocket')
    ..set('Sec-WebSocket-Key', key)
    ..set('Sec-WebSocket-Version', '13')
    ..set('Sec-WebSocket-Protocol', 'binary');
  final response = await request.close();
  final expected = base64Encode(
    sha1
        .convert(ascii.encode('${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11'))
        .bytes,
  );
  if (response.statusCode != HttpStatus.switchingProtocols) {
    throw ApiError(response.statusCode);
  }
  final protocol = response.headers.value('Sec-WebSocket-Protocol');
  if (response.headers.value('Sec-WebSocket-Accept') != expected ||
      response.headers.value(HttpHeaders.upgradeHeader)?.toLowerCase() !=
          'websocket' ||
      !(response.headers[HttpHeaders.connectionHeader] ?? const <String>[])
          .expand((value) => value.split(','))
          .any((value) => value.trim().toLowerCase() == 'upgrade') ||
      (protocol != null && protocol != 'binary')) {
    throw _invalidViewer;
  }
  return WebSocket.fromUpgradedSocket(
    await response.detachSocket(),
    serverSide: false,
    protocol: protocol,
    compression: CompressionOptions.compressionOff,
  );
}
