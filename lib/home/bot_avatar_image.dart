import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../avatar_cache.dart';
import '../protocol.dart';
import '../workspace.dart';

/// Loads the same pairing-scoped picture on the roster, chat and bot profile.
class BotAvatarImage extends StatelessWidget {
  const BotAvatarImage({
    super.key,
    required this.store,
    required this.path,
    required this.size,
    required this.borderRadius,
    required this.fallback,
    this.source,
  });

  final Workspace store;
  final String path;
  final double size;
  final BorderRadius borderRadius;
  final Widget fallback;
  final ({Connection connection, MausApi api})? source;

  @override
  Widget build(BuildContext context) {
    final connection = source?.connection ?? store.current;
    final api = source?.api ?? store.api;
    if (connection == null || api == null) return fallback;
    final cache = store.avatars;
    final key = AvatarCache.key(connection, path);
    Widget picture(Uint8List bytes) => ClipRRect(
      borderRadius: borderRadius,
      child: Image(
        image: ResizeImage(
          MemoryImage(bytes),
          width: 256,
          height: 256,
          policy: ResizeImagePolicy.fit,
        ),
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
    if (cache.cached(key) case final bytes?) return picture(bytes);
    return FutureBuilder<Uint8List?>(
      key: ValueKey(key),
      future: cache.read(
        key,
        () => api.readImage(path),
        persist: store.cacheChats,
      ),
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        return bytes == null ? fallback : picture(bytes);
      },
    );
  }
}
