import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/avatar_cache.dart';
import 'package:mymausbot/protocol.dart';

void main() {
  test(
    'avatar requests share data and a fresh cache reads the saved copy',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'mymaus-avatars-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final origin = Uri.parse('https://test.invalid');
      final first = Connection(origin, 'QA', 'first');
      final second = Connection(origin, 'QA', 'second');
      const path = '/api/attachments/avatar.png';
      final key = AvatarCache.key(first, path);
      final otherKey = AvatarCache.key(second, path);
      expect(otherKey, isNot(key));
      expect(AvatarCache.key(first, '/api/attachments/new.png'), isNot(key));

      final cache = AvatarCache(cacheDirectory: () async => directory);
      final reply = Completer<Uint8List>();
      final bytes = Uint8List.fromList([1, 2, 3]);
      var requests = 0;
      Future<Uint8List> fetch() {
        requests++;
        return reply.future;
      }

      final one = cache.read(key, fetch, persist: true);
      final two = cache.read(key, fetch, persist: true);
      expect(identical(one, two), isTrue);
      reply.complete(bytes);
      expect(await two, bytes);
      expect(cache.cached(key), same(bytes));
      expect(requests, 1);

      final saved = File('${directory.path}/mymaus-avatars/$key');
      for (var i = 0; i < 100 && !await saved.exists(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await saved.exists(), isTrue);
      final fresh = AvatarCache(cacheDirectory: () async => directory);
      expect(await fresh.read(key, fetch, persist: true), bytes);
      expect(requests, 1);
      expect(await fresh.read(otherKey, fetch, persist: false), bytes);
      expect(requests, 2);
    },
  );

  test(
    'a response discarded with its pairing cannot refill the cache',
    () async {
      final connection = Connection(
        Uri.parse('https://test.invalid'),
        'QA',
        'old',
      );
      final key = AvatarCache.key(connection, '/api/attachments/avatar.png');
      final cache = AvatarCache();
      final reply = Completer<Uint8List>();
      final pending = cache.read(key, () => reply.future, persist: false);
      cache.discard(connection, persist: false);
      reply.complete(Uint8List.fromList([1, 2, 3]));
      expect(await pending, isNull);
      expect(cache.cached(key), isNull);
    },
  );
}
