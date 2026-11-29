import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../protocol.dart';
import 'pairing_diagnostics.dart';

/// Owns the secure storage format and orders writes from concurrent UI actions.
class PairingStore {
  PairingStore(this._storage);

  static const _key = 'mymaus.connections.v1';
  final FlutterSecureStorage _storage;
  Future<void> _writes = Future.value();

  Future<SavedPairings> load() async {
    await _writes;
    return readSavedPairings(() => _storage.read(key: _key));
  }

  Future<PairingStoreCheck> diagnose() async {
    await _writes;
    return inspectPairingStore(
      () => _storage.read(
        key: _key,
        aOptions: const AndroidOptions(
          resetOnError: false,
          migrateOnAlgorithmChange: false,
        ),
      ),
    );
  }

  /// Each row keeps when its computer was last used, from [usedAt] by
  /// [computerId]. [since] is stored only while some computer has no time of
  /// its own, as the time those started to count from.
  Future<void> save(
    Connection? selected,
    Iterable<Connection> connections,
    Iterable<Object?> unreadable, {
    Map<String, int> usedAt = const {},
    int? since,
  }) {
    final data = jsonEncode({
      'selected': selected?.origin.toString(),
      if (since != null &&
          connections.any((c) => !usedAt.containsKey(computerId(c))))
        'since': since,
      'connections': [
        for (final connection in connections)
          {...connection.toJson(), 'usedAt': ?usedAt[computerId(connection)]},
        ...unreadable,
      ],
    });
    final write = _writes.then((_) => _storage.write(key: _key, value: data));
    _writes = write.catchError((Object _) {});
    return write;
  }
}
