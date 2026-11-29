import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'protocol.dart';

/// Shares avatar downloads and retains recently seen pictures across launches.
class AvatarCache {
  AvatarCache({Future<Directory> Function()? cacheDirectory})
    : _cacheDirectory = cacheDirectory ?? getApplicationCacheDirectory;

  static const _memoryLimit = 16 * 1024 * 1024;
  static const _diskLimit = 48 * 1024 * 1024;
  static const _diskItems = 128;
  static const _entryLimit = 10 * 1024 * 1024;

  final Future<Directory> Function() _cacheDirectory;
  final _memory = <String, Uint8List>{};
  final _requests = <String, Future<Uint8List?>>{};
  final _failedAt = <String, DateTime>{};
  int _memoryBytes = 0;
  Future<Directory?>? _directory;
  Future<void> _diskWrites = Future.value();

  static String _scope(Connection connection) => sha256
      .convert(utf8.encode('${connection.origin}\u0000${connection.token}'))
      .toString();

  static String key(Connection connection, String path) =>
      '${_scope(connection)}-${sha256.convert(utf8.encode(path))}';

  Uint8List? cached(String key) {
    final bytes = _memory.remove(key);
    if (bytes != null) _memory[key] = bytes;
    return bytes;
  }

  Future<Uint8List?> read(
    String key,
    Future<Uint8List> Function() fetch, {
    required bool persist,
  }) {
    if (cached(key) case final bytes?) return Future.value(bytes);
    if (_requests[key] case final pending?) return pending;
    if (_failedAt[key] case final failed?
        when DateTime.now().difference(failed) < const Duration(seconds: 10)) {
      return Future.value();
    }

    final request = Completer<Uint8List?>();
    _requests[key] = request.future;
    request.complete(_load(key, fetch, persist, request.future));
    return request.future;
  }

  Future<Directory?> _location() => _directory ??= Future.sync(_cacheDirectory)
      .then<Directory?>((root) => Directory('${root.path}/mymaus-avatars'))
      .catchError((Object _) => null);

  Future<Uint8List?> _load(
    String key,
    Future<Uint8List> Function() fetch,
    bool persist,
    Future<Uint8List?> request,
  ) async {
    try {
      final directory = persist ? await _location() : null;
      final file = directory == null ? null : File('${directory.path}/$key');
      final stored = file == null ? null : await _readFile(file);
      if (!identical(_requests[key], request)) return null;
      final bytes = stored ?? await fetch();
      if (!identical(_requests[key], request)) return null;
      if (bytes.isEmpty || bytes.length > _entryLimit) {
        throw const FormatException('Invalid avatar size');
      }
      _remember(key, bytes);
      _failedAt.remove(key);
      if (file != null && stored == null) {
        _write(() async {
          await file.parent.create(recursive: true);
          final temporary = File('${file.path}.tmp');
          await temporary.writeAsBytes(bytes, flush: true);
          await temporary.rename(file.path);
          await _trim(file.parent);
        });
      }
      return bytes;
    } catch (_) {
      if (identical(_requests[key], request)) {
        if (_failedAt.length >= _diskItems) {
          _failedAt.remove(_failedAt.keys.first);
        }
        _failedAt[key] = DateTime.now();
      }
      return null;
    } finally {
      if (identical(_requests[key], request)) _requests.remove(key);
    }
  }

  Future<Uint8List?> _readFile(File file) async {
    try {
      final length = await file.length();
      if (length <= 0 || length > _entryLimit) return null;
      final bytes = await file.readAsBytes();
      unawaited(
        file
            .setLastModified(DateTime.now())
            .then<void>((_) {}, onError: (Object _) {}),
      );
      return bytes;
    } on FileSystemException {
      return null;
    }
  }

  void _remember(String key, Uint8List bytes) {
    _memoryBytes += bytes.length;
    _memory[key] = bytes;
    while (_memoryBytes > _memoryLimit || _memory.length > 64) {
      _memoryBytes -= _memory.remove(_memory.keys.first)!.length;
    }
  }

  void _write(Future<void> Function() action) {
    _diskWrites = _diskWrites.then((_) => action()).catchError((Object _) {});
  }

  Future<void> _trim(Directory directory) async {
    final entries = <(File, FileStat)>[];
    await for (final file in directory.list(followLinks: false)) {
      if (file is File) entries.add((file, await file.stat()));
    }
    entries.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
    var bytes = 0;
    for (var index = 0; index < entries.length; index++) {
      final (file, info) = entries[index];
      bytes += info.size;
      if (index >= _diskItems || bytes > _diskLimit) await file.delete();
    }
  }

  void discard(Connection connection, {required bool persist}) {
    final prefix = '${_scope(connection)}-';
    _requests.removeWhere((key, _) => key.startsWith(prefix));
    _failedAt.removeWhere((key, _) => key.startsWith(prefix));
    _memory.removeWhere((key, bytes) {
      if (!key.startsWith(prefix)) return false;
      _memoryBytes -= bytes.length;
      return true;
    });
    if (!persist) return;
    _write(() async {
      final directory = await _location();
      if (directory == null || !await directory.exists()) return;
      await for (final file in directory.list(followLinks: false)) {
        if (file is File && file.uri.pathSegments.last.startsWith(prefix)) {
          await file.delete();
        }
      }
    });
  }
}
