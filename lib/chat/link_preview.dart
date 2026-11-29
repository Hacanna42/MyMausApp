import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:html/parser.dart' as html;
import 'package:markdown/markdown.dart' as md;

import '../ui_common.dart';
import 'cards_kit.dart' show openLink;

const _maxHtml = 256 * 1024;
const _maxImage = 1024 * 1024;
const _cacheSize = 24;
final _previews = <Uri, Future<_Preview?>>{};

/// Finds the first eligible link in the rendered Markdown, skipping code and images.
Uri? previewLink(String text) {
  if (!text.contains('https://') && !text.contains('HTTPS://')) return null;
  Uri? find(Iterable<md.Node> nodes) {
    for (final node in nodes.whereType<md.Element>()) {
      if (node.tag == 'a') {
        final link = Uri.tryParse(node.attributes['href'] ?? '');
        if (_previewUri(link) != null) return link;
      }
      if (node.children case final children?) {
        final link = find(children);
        if (link != null) return link;
      }
    }
    return null;
  }

  return find(
    md.Document(extensionSet: md.ExtensionSet.gitHubFlavored).parse(text),
  );
}

Uri? _previewUri(Uri? uri, {bool image = false}) {
  // Signed links and URLs carrying tokens commonly use query strings.
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      (!image && uri.hasQuery) ||
      !uri.host.contains('.') ||
      uri.host.endsWith('.') ||
      InternetAddress.tryParse(uri.host) != null ||
      uri.toString().length > 2048) {
    return null;
  }
  return uri.removeFragment();
}

bool isPublicPreviewAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv6) {
    // Global unicast only. Exclude special-use and IPv4 transition ranges.
    return bytes[0] & 0xe0 == 0x20 &&
        !(bytes[0] == 0x20 &&
            bytes[1] == 0x01 &&
            (bytes[2] <= 1 || (bytes[2] == 0x0d && bytes[3] == 0xb8))) &&
        !(bytes[0] == 0x20 && bytes[1] == 0x02) &&
        !(bytes[0] == 0x3f && bytes[1] & 0xf0 == 0xf0);
  }
  final a = bytes[0], b = bytes[1], c = bytes[2];
  return a != 0 &&
      a != 10 &&
      a != 127 &&
      a < 224 &&
      !(a == 100 && b >= 64 && b <= 127) &&
      !(a == 169 && b == 254) &&
      !(a == 172 && b >= 16 && b <= 31) &&
      !(a == 192 &&
          ((b == 0 && (c == 0 || c == 2)) ||
              b == 168 ||
              (b == 88 && c == 99))) &&
      !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) &&
      !(a == 203 && b == 0 && c == 113);
}

typedef _Page = ({Uri uri, Uint8List bytes, String? charset});
typedef _Preview = ({String title, Uint8List? image});

Future<_Page?> _download(Uri url, {required bool image}) async {
  final client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 4)
    ..connectionFactory = (uri, _, _) async {
      final addresses = await InternetAddress.lookup(uri.host);
      final public = addresses.where(isPublicPreviewAddress);
      final address = public.firstWhere(
        (ip) => ip.type == InternetAddressType.IPv4,
        orElse: () => public.first,
      );
      // Pin the TCP address while verifying TLS against the URL's host.
      final task = await Socket.startConnect(address, uri.port);
      return ConnectionTask.fromSocket(
        task.socket.then(
          (socket) => SecureSocket.secure(socket, host: uri.host),
        ),
        task.cancel,
      );
    };
  var uri = url;
  try {
    return await (() async {
      for (var hop = 0; hop <= 3; hop++) {
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        request.persistentConnection = false;
        final response = await request.close();
        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          final next = location == null
              ? null
              : _previewUri(uri.resolve(location), image: image);
          if (next == null) return null;
          // Give up the current connection without downloading a redirect body.
          await response.listen(null).cancel();
          uri = next;
          continue;
        }
        final content = response.headers.contentType;
        final types = image
            ? const {
                'image/jpeg',
                'image/png',
                'image/webp',
                'image/gif',
                'image/avif',
              }
            : const {'text/html', 'application/xhtml+xml'};
        if (response.statusCode != HttpStatus.ok ||
            !types.contains(content?.mimeType)) {
          return null;
        }
        final limit = image ? _maxImage : _maxHtml;
        if (image && response.contentLength > limit) return null;
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          final remaining = limit - bytes.length;
          if (chunk.length > remaining) {
            if (image) return null;
            bytes.add(chunk.sublist(0, remaining));
            break;
          }
          bytes.add(chunk);
        }
        return (uri: uri, bytes: bytes.takeBytes(), charset: content?.charset);
      }
      return null;
    })().timeout(const Duration(seconds: 7));
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<_Preview?> _fetch(Uri uri) async {
  final page = await _download(uri, image: false);
  if (page == null) return null;
  final head = html.parse(page.bytes, encoding: page.charset).head;
  String? meta(String key) => head
      ?.querySelector('meta[property="$key"], meta[name="$key"]')
      ?.attributes['content']
      ?.trim();
  final title =
      [
            meta('og:title'),
            meta('twitter:title'),
            head?.querySelector('title')?.text,
          ]
          .whereType<String>()
          .map((value) => value.replaceAll(RegExp(r'\s+'), ' ').trim())
          .firstWhere((value) => value.isNotEmpty, orElse: () => '');
  final imageUrl = [
    meta('og:image:secure_url'),
    meta('og:image'),
    meta('twitter:image'),
  ].whereType<String>().where((value) => value.isNotEmpty).firstOrNull;
  final relative = imageUrl == null ? null : Uri.tryParse(imageUrl);
  final image = relative == null
      ? null
      : _previewUri(page.uri.resolveUri(relative), image: true);
  final picture = image == null ? null : await _download(image, image: true);
  return (title: title, image: picture?.bytes);
}

Future<_Preview?> _preview(Uri uri) {
  uri = uri.removeFragment();
  final cached = _previews.remove(uri);
  final result = cached ?? _fetch(uri).catchError((Object _) => null);
  if (_previews.length >= _cacheSize) _previews.remove(_previews.keys.first);
  _previews[uri] = result;
  return result;
}

class ChatLinkPreview extends StatefulWidget {
  const ChatLinkPreview({super.key, required this.url});

  final Uri url;

  @override
  State<ChatLinkPreview> createState() => _ChatLinkPreviewState();
}

class _ChatLinkPreviewState extends State<ChatLinkPreview> {
  late Future<_Preview?> _data = _preview(widget.url);

  @override
  void didUpdateWidget(covariant ChatLinkPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) _data = _preview(widget.url);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final domain = widget.url.host;
    return FutureBuilder<_Preview?>(
      future: _data,
      builder: (context, snapshot) {
        final data = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        final title = data?.title ?? '';
        return Material(
          color: softSurface(context, strength: .065),
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => unawaited(openLink(context, widget.url)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (data?.image case final image?)
                  Image.memory(
                    image,
                    height: 138,
                    fit: BoxFit.cover,
                    cacheWidth: 720,
                    excludeFromSemantics: true,
                    errorBuilder: (context, error, stack) =>
                        const SizedBox.shrink(),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 9, 10, 9),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (title.isNotEmpty)
                              Text(
                                title,
                                style: theme.textTheme.titleSmall,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            Text(
                              domain,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        Icons.north_east_rounded,
                        size: 16,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
