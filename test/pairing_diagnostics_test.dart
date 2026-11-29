import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/app_language.dart';
import 'package:mymausbot/connection/encrypted_route.dart';
import 'package:mymausbot/connection/noise.dart';
import 'package:mymausbot/connection/pairing_diagnostics.dart';
import 'package:mymausbot/my_maus.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/settings/app_settings.dart';
import 'package:mymausbot/settings/settings_page.dart';
import 'package:mymausbot/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _key = 'mymaus.connections.v1';

class _LoopbackHttp extends HttpOverrides {}

Map<String, Object?> _row(
  String origin,
  String name, {
  String token = 'test',
  DateTime? usedAt,
}) => {
  'origin': origin,
  'name': name,
  'token': token,
  if (usedAt != null) 'usedAt': usedAt.millisecondsSinceEpoch,
};

/// An encrypted pairing reached only through the relay.
Map<String, Object?> _relayRow(String name) {
  final descriptor = {
    'v': 1,
    'k': wireBase64([4, for (var i = 1; i < 65; i++) i]),
    'h': wireBase64(List.filled(16, 7)),
    'r': ['relay1.openmausbot.com'],
  };
  final route = EncryptedRoute.read(descriptor, const []);
  return {
    'origin': route.identity.toString(),
    'name': name,
    'token': 'test',
    'e2e': descriptor,
    'direct': <String>[],
  };
}

Future<Map<String, Object?>> _stored() async =>
    jsonDecode((await const FlutterSecureStorage().read(key: _key))!)
        as Map<String, Object?>;

List<String> _names(Iterable<Connection> connections) => [
  for (final connection in connections) connection.name,
];

/// Opens Settings → 연결·관리 with [rows] saved and the saved list expanded.
/// [current] becomes the computer in use without connecting to it.
Future<Workspace> _openComputers(
  WidgetTester tester,
  List<Map<String, Object?>> rows, {
  String? current,
  DateTime? since,
}) async {
  await tester.binding.setSurfaceSize(const Size(420, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  FlutterSecureStorage.setMockInitialValues({
    _key: jsonEncode({
      'selected': null,
      'since': ?since?.millisecondsSinceEpoch,
      'connections': rows,
    }),
  });
  final store = Workspace(cacheChats: false);
  final settings = AppSettings();
  addTearDown(store.dispose);
  addTearDown(settings.dispose);
  await store.init();
  if (current != null) {
    store
      ..current = store.connections.firstWhere((c) => c.name == current)
      ..connected = true;
  }
  await tester.pumpWidget(
    AppSettingsScope(
      settings: settings,
      child: MaterialApp(home: SettingsPage(store: store)),
    ),
  );
  await tester.tap(find.text('연결·관리'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('저장된 다른 컴퓨터'));
  await tester.pumpAndSettle();
  return store;
}

const _storedPairings = {
  'selected': 'https://fixture.example',
  'connections': [
    {
      'origin': 'https://fixture.example',
      'name': '테스트 컴퓨터',
      'token': 'fixture-token-do-not-display',
    },
    {'name': '인증 없이 저장됨', 'origin': 'https://other.example'},
    {'name': '손상된 연결', 'origin': 'not an origin', 'token': 'fixture-invalid'},
  ],
};

void main() {
  test(
    'diagnostics distinguish empty, locked and unreadable storage',
    () async {
      expect(
        (await inspectPairingStore(() async => null)).status,
        PairingStoreStatus.empty,
      );
      expect(
        (await inspectPairingStore(() async => '{broken')).status,
        PairingStoreStatus.unavailable,
      );
      final locked = await inspectPairingStore(
        () async => throw PlatformException(
          code: 'Exception encountered',
          details: 'android.security.keystore.UserNotAuthenticatedException',
        ),
      );
      expect(locked.status, PairingStoreStatus.locked);
      expect(locked.pairings, isEmpty);
    },
  );

  test(
    'saved computer management keeps the active chat and damaged rows',
    () async {
      const key = 'mymaus.connections.v1';
      final unreadable = {
        'name': '인증 없이 저장됨',
        'origin': 'https://other.example',
      };
      FlutterSecureStorage.setMockInitialValues({
        key: jsonEncode({
          'selected': null,
          'connections': [
            {'origin': 'http://127.0.0.1:1', 'name': '첫 컴퓨터', 'token': 'test'},
            {'origin': 'http://127.0.0.1:2', 'name': '둘째 컴퓨터', 'token': 'test'},
            unreadable,
          ],
        }),
      });
      final store = Workspace(cacheChats: false);
      addTearDown(store.dispose);
      await store.init();
      final [first, second] = store.connections;
      await store.choose(first);
      final api = store.api;
      const chat = Conversation('bot', 'thread', '대화', room: false);
      store.active = chat;

      final renamed = first.withName('이름 변경');
      await store.replaceSavedConnection(first, renamed);
      await store.removeSavedConnection(second);

      expect(store.current, same(renamed));
      expect(store.api, same(api));
      expect(store.active, same(chat));
      final saved = jsonDecode(
        (await const FlutterSecureStorage().read(key: key))!,
      );
      expect(saved['selected'], renamed.origin.toString());
      // choosing a computer stamps when it was used; the rename keeps it
      expect(saved['connections'], [
        {...renamed.toJson(), 'usedAt': isA<int>()},
        unreadable,
      ]);
      expect(saved.containsKey('since'), isFalse);
    },
  );

  test(
    'removing the last unselected computer persists the empty list',
    () async {
      const key = 'mymaus.connections.v1';
      FlutterSecureStorage.setMockInitialValues({
        key: jsonEncode({
          'selected': null,
          'connections': [
            {'origin': 'http://127.0.0.1:1', 'name': '첫 컴퓨터', 'token': 'test'},
          ],
        }),
      });
      final store = Workspace(cacheChats: false);
      addTearDown(store.dispose);
      await store.init();
      expect(store.current, isNull);
      await store.removeSavedConnection(store.connections.single);
      final saved = jsonDecode(
        (await const FlutterSecureStorage().read(key: key))!,
      );
      expect(saved, {'selected': null, 'connections': []});
    },
  );

  testWidgets('settings show pairing states without exposing stored values', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({
      'mymaus.connections.v1': jsonEncode(_storedPairings),
    });
    final store = Workspace();
    final settings = AppSettings();
    addTearDown(store.dispose);
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      AppSettingsScope(
        settings: settings,
        child: MaterialApp(home: SettingsPage(store: store)),
      ),
    );
    await tester.tap(find.text('연결·관리'));
    await tester.pumpAndSettle();
    final diagnostics = find.text('저장된 연결 진단');
    await tester.scrollUntilVisible(diagnostics, 350);
    await tester.tap(diagnostics);
    await tester.pumpAndSettle();
    expect(find.text('인증 정보 저장됨'), findsOneWidget);
    expect(find.text('선택됨'), findsOneWidget);
    expect(find.text('인증 정보 없음'), findsOneWidget);
    expect(find.text('저장된 연결 정보 읽기 실패'), findsOneWidget);
    expect(find.textContaining('fixture'), findsNothing);
    FlutterSecureStorage.setMockInitialValues({});
    await tester.tap(find.byTooltip('다시 확인'));
    await tester.pumpAndSettle();
    expect(find.text('저장된 연결이 없어요.'), findsOneWidget);
  });

  testWidgets('startup offers saved alternatives for missing credentials', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final raw = jsonEncode({
      ..._storedPairings,
      'selected': 'https://other.example',
    });
    FlutterSecureStorage.setMockInitialValues({'mymaus.connections.v1': raw});
    await tester.pumpWidget(const MyMaus());
    await tester.pumpAndSettle();
    expect(find.text('이 기기에 연결 인증 정보가 없어요'), findsOneWidget);
    expect(find.text('다시 페어링해 주세요'), findsNothing);
    await tester.tap(find.text('저장된 컴퓨터 선택'));
    await tester.pumpAndSettle();
    expect(find.text('테스트 컴퓨터'), findsOneWidget);
    expect(
      await const FlutterSecureStorage().read(key: 'mymaus.connections.v1'),
      raw,
    );
  });

  testWidgets('unreadable startup storage can be retried without writing it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      'mymaus.connections.v1': '{broken',
    });
    await tester.pumpWidget(const MyMaus());
    await tester.pumpAndSettle();
    expect(find.text('저장된 연결을 읽을 수 없어요'), findsOneWidget);
    expect(find.text('컴퓨터 다시 연결'), findsNothing);
    expect(
      await const FlutterSecureStorage().read(key: 'mymaus.connections.v1'),
      '{broken',
    );
    FlutterSecureStorage.setMockInitialValues({});
    await tester.tap(find.text('다시 확인'));
    await tester.pumpAndSettle();
    expect(find.text('저장된 연결을 읽을 수 없어요'), findsNothing);
  });

  group('saved computers', () {
    test('a computer saved twice loads once, as the one used last', () async {
      final saved = await readSavedPairings(
        () async => jsonEncode({
          'selected': null,
          'connections': [
            _row('http://192.168.0.12:8810', '서재 예전', usedAt: DateTime(2026)),
            _row('http://192.168.0.20:8810', '거실'),
            _row('http://192.168.0.12:8810', '서재', usedAt: DateTime(2026, 3)),
            _row('http://192.168.0.30:8810', '작업실 예전'),
            _row('http://192.168.0.30:8810', '작업실'),
          ],
        }),
      );
      // the newer pairing takes the older one's place in the list
      expect(_names(saved.connections), ['서재', '거실', '작업실']);
      expect(_names(saved.duplicates), ['서재 예전', '작업실 예전']);
      expect(saved.usedAt, {
        'http://192.168.0.12:8810': DateTime(2026, 3).millisecondsSinceEpoch,
      });
      // diagnostics still list every stored row
      expect(saved.report.pairings, hasLength(5));
    });

    test('the computer in use keeps its own row when saved twice', () async {
      final saved = await readSavedPairings(
        () async => jsonEncode({
          'selected': 'http://192.168.0.12:8810',
          'connections': [
            _row('http://192.168.0.12:8810', '사용 중', usedAt: DateTime(2026)),
            _row('http://192.168.0.12:8810', '다른 줄', usedAt: DateTime(2026, 3)),
          ],
        }),
      );
      expect(_names(saved.connections), ['사용 중']);
      expect(saved.selected, same(saved.connections.single));
      expect(_names(saved.duplicates), ['다른 줄']);
      // the computer was still last used at the later time
      expect(
        saved.usedAt['http://192.168.0.12:8810'],
        DateTime(2026, 3).millisecondsSinceEpoch,
      );
    });

    test(
      'startup writes the folded list back and keeps the selection',
      () async {
        FlutterSecureStorage.setMockInitialValues({
          _key: jsonEncode({
            'selected': 'http://127.0.0.1:1',
            'connections': [
              _row(
                'http://127.0.0.1:1',
                '첫 줄',
                token: 'a',
                usedAt: DateTime(2026),
              ),
              _row('http://127.0.0.1:2', '다른 컴퓨터'),
              _row('http://127.0.0.1:1', '둘째 줄', token: 'b'),
            ],
          }),
        });
        final store = Workspace(cacheChats: false);
        addTearDown(store.dispose);
        await store.init();
        expect(_names(store.connections), ['첫 줄', '다른 컴퓨터']);
        expect(store.current, same(store.connections.first));
        final saved = await _stored();
        expect(saved['selected'], 'http://127.0.0.1:1');
        expect(saved['connections'], [
          {
            ...store.connections.first.toJson(),
            'usedAt': DateTime(2026).millisecondsSinceEpoch,
          },
          store.connections.last.toJson(),
        ]);
        // the computer saved before times were kept counts from now
        expect(saved['since'], isA<int>());
      },
    );

    test(
      'startup leaves duplicates stored while the selection is unreadable',
      () async {
        final raw = jsonEncode({
          'selected': 'https://other.example',
          'connections': [
            _row('http://127.0.0.1:1', '첫 줄'),
            _row('http://127.0.0.1:1', '둘째 줄'),
            {'name': '인증 없이 저장됨', 'origin': 'https://other.example'},
          ],
        });
        FlutterSecureStorage.setMockInitialValues({_key: raw});
        final store = Workspace(cacheChats: false);
        addTearDown(store.dispose);
        await store.init();
        expect(_names(store.connections), ['둘째 줄']);
        expect(await const FlutterSecureStorage().read(key: _key), raw);
      },
    );

    test(
      'pairing a saved computer again updates its row where it stands',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          final response = request.response;
          if (request.method == 'POST' && request.uri.path == '/api/pair') {
            await utf8.decoder.bind(request).join();
            response.headers.contentType = ContentType.json;
            response.write('{"token":"new-token","serverName":"새 이름"}');
          } else {
            response.statusCode = 503;
          }
          await response.close();
        });
        final origin = 'http://127.0.0.1:${server.port}';
        FlutterSecureStorage.setMockInitialValues({
          _key: jsonEncode({
            'selected': null,
            'connections': [
              _row('http://127.0.0.1:1', '앞 컴퓨터'),
              _row(origin, '이 컴퓨터', token: 'old-token'),
              _row('http://127.0.0.1:2', '뒤 컴퓨터'),
            ],
          }),
        });
        final store = Workspace(cacheChats: false);
        addTearDown(store.dispose);
        await store.init();
        await store.pair(PairInvite.read('123456', '127.0.0.1:${server.port}'));
        expect(_names(store.connections), ['앞 컴퓨터', '새 이름', '뒤 컴퓨터']);
        expect(store.current, same(store.connections[1]));
        expect(store.current!.token, 'new-token');
        expect(store.lastUsed(store.current!), isNotNull);
        final rows = (await _stored())['connections']! as List;
        expect(rows, hasLength(3));
        expect(rows[1], {...store.current!.toJson(), 'usedAt': isA<int>()});
      }, _LoopbackHttp()),
    );

    test(
      'only computers unused for 30 days are offered for clean-up',
      () async {
        final now = DateTime.now();
        FlutterSecureStorage.setMockInitialValues({
          _key: jsonEncode({
            'selected': null,
            'since': now
                .subtract(const Duration(days: 40))
                .millisecondsSinceEpoch,
            'connections': [
              _row('http://127.0.0.1:1', '예전부터 저장됨'),
              _row(
                'http://127.0.0.1:2',
                '오래 안 씀',
                usedAt: now.subtract(const Duration(days: 31)),
              ),
              _row(
                'http://127.0.0.1:3',
                '요즘 씀',
                usedAt: now.subtract(const Duration(days: 2)),
              ),
            ],
          }),
        });
        final store = Workspace(cacheChats: false);
        addTearDown(store.dispose);
        await store.init();
        expect(_names(store.staleConnections()), ['예전부터 저장됨', '오래 안 씀']);
        await store.removeSavedConnections(store.staleConnections());
        expect(_names(store.connections), ['요즘 씀']);
        expect(store.staleConnections(), isEmpty);
        final saved = await _stored();
        expect(saved['connections'], [
          {...store.connections.single.toJson(), 'usedAt': isA<int>()},
        ]);
        expect(saved.containsKey('since'), isFalse);
      },
    );

    test(
      'computers saved before times were kept wait 30 days from then',
      () async {
        FlutterSecureStorage.setMockInitialValues({
          _key: jsonEncode({
            'selected': null,
            'connections': [_row('http://127.0.0.1:1', '예전부터 저장됨')],
          }),
        });
        final store = Workspace(cacheChats: false);
        addTearDown(store.dispose);
        await store.init();
        expect(store.lastUsed(store.connections.single), isNull);
        expect(store.staleConnections(), isEmpty);
        expect(store.staleConnections(unused: Duration.zero), hasLength(1));
      },
    );

    test('last use reads in calendar days', () {
      final now = DateTime(2026, 11, 29, 0, 10);
      expect(lastUsedLabel(DateTime(2026, 11, 29), now: now), '오늘 사용');
      expect(lastUsedLabel(DateTime(2026, 11, 28, 23, 50), now: now), '어제 사용');
      expect(lastUsedLabel(DateTime(2026, 11, 26, 9), now: now), '3일 전 사용');
      expect(lastUsedLabel(DateTime(2026, 10, 10), now: now), '1개월 전 사용');
      // 212 days
      expect(lastUsedLabel(DateTime(2026, 5, 1), now: now), '7개월 전 사용');
      expect(lastUsedLabel(DateTime(2025, 6, 1), now: now), '1년 전 사용');
      appLanguage = AppLanguage.en;
      addTearDown(() => appLanguage = AppLanguage.ko);
      expect(lastUsedLabel(DateTime(2026, 11, 29), now: now), 'Used today');
      expect(lastUsedLabel(DateTime(2026, 11, 28), now: now), 'Used yesterday');
      expect(
        lastUsedLabel(DateTime(2026, 11, 26), now: now),
        'Used 3 days ago',
      );
      expect(
        lastUsedLabel(DateTime(2026, 10, 10), now: now),
        'Used a month ago',
      );
      expect(lastUsedLabel(DateTime(2024, 6, 1), now: now), 'Used 2 years ago');
    });

    test('a port shows only when two saved computers share a host', () {
      final first = Connection(Uri.parse('http://192.168.0.12:8810'), 'A', 't');
      final second = Connection(
        Uri.parse('http://192.168.0.12:8811'),
        'B',
        't',
      );
      final other = Connection(Uri.parse('http://192.168.0.20:8810'), 'C', 't');
      expect(computerPlace(first, [first, other]), '192.168.0.12');
      expect(computerPlace(first, [first, second, other]), '192.168.0.12:8810');
      final relay = Connection.fromJson(_relayRow('R'))!;
      expect(computerPlace(relay, [relay]), '릴레이');
    });

    testWidgets('rows show where each computer is and when it was used', (
      tester,
    ) async {
      final today = DateTime.now();
      final store = await _openComputers(tester, [
        _row('http://192.168.0.5:8810', '지금 컴퓨터'),
        _row(
          'http://192.168.0.12:8810',
          '서재 컴퓨터',
          // noon three calendar days ago, clear of daylight saving shifts
          usedAt: DateTime(today.year, today.month, today.day - 3, 12),
        ),
        _row('http://192.168.0.20:8810', '예전 컴퓨터'),
        _relayRow('밖에서 쓰는 컴퓨터'),
      ], current: '지금 컴퓨터');
      expect(store.current?.name, '지금 컴퓨터');
      expect(find.text('192.168.0.12 · 3일 전 사용'), findsOneWidget);
      // saved before times were kept: just where it is
      expect(find.text('192.168.0.20'), findsOneWidget);
      expect(find.text('릴레이'), findsOneWidget);
      expect(find.text('저장됨'), findsNothing);
      Finder swipeable(String name) => find.ancestor(
        of: find.text(name),
        matching: find.byType(Dismissible),
      );
      expect(swipeable('지금 컴퓨터'), findsNothing);
      expect(swipeable('서재 컴퓨터'), findsOneWidget);
      // nothing has gone unused for 30 days yet
      expect(find.text('정리'), findsNothing);
    });

    testWidgets('a swiped-away computer comes back with undo', (tester) async {
      final store = await _openComputers(tester, [
        _row('http://192.168.0.5:8810', '지금 컴퓨터'),
        _row('http://192.168.0.12:8810', '서재 컴퓨터'),
        _row('http://192.168.0.20:8810', '거실 컴퓨터'),
      ], current: '지금 컴퓨터');
      await tester.drag(find.text('서재 컴퓨터'), const Offset(-600, 0));
      await tester.pumpAndSettle();
      expect(find.text('서재 컴퓨터'), findsNothing);
      expect(find.text('삭제했어요'), findsOneWidget);
      expect(_names(store.connections), ['지금 컴퓨터', '거실 컴퓨터']);
      expect(
        _names([
          for (final row in (await _stored())['connections']! as List)
            Connection.fromJson(row)!,
        ]),
        ['지금 컴퓨터', '거실 컴퓨터'],
      );

      await tester.tap(find.text('되돌리기'));
      await tester.pumpAndSettle();
      expect(_names(store.connections), ['지금 컴퓨터', '서재 컴퓨터', '거실 컴퓨터']);
      expect(find.text('서재 컴퓨터'), findsOneWidget);
      expect(find.text('삭제했어요'), findsNothing);
      expect((await _stored())['connections'], hasLength(3));
    });

    testWidgets('clean-up removes old computers after one confirmation', (
      tester,
    ) async {
      final now = DateTime.now();
      final store = await _openComputers(
        tester,
        [
          _row('http://192.168.0.5:8810', '지금 컴퓨터'),
          _row('http://192.168.0.12:8810', '예전부터 저장됨'),
          _row(
            'http://192.168.0.20:8810',
            '오래 안 씀',
            usedAt: now.subtract(const Duration(days: 45)),
          ),
          _row(
            'http://192.168.0.30:8810',
            '요즘 씀',
            usedAt: now.subtract(const Duration(days: 1)),
          ),
        ],
        current: '지금 컴퓨터',
        since: now.subtract(const Duration(days: 60)),
      );
      expect(find.text('192.168.0.20 · 1개월 전 사용'), findsOneWidget);
      await tester.tap(find.text('정리'));
      await tester.pumpAndSettle();
      expect(find.text('오래된 컴퓨터 2대를 지울까요?'), findsOneWidget);
      await tester.tap(find.text('지우기'));
      await tester.pumpAndSettle();
      expect(_names(store.connections), ['지금 컴퓨터', '요즘 씀']);
      expect(find.text('컴퓨터 2대를 지웠어요.'), findsOneWidget);
      expect(find.text('정리'), findsNothing);
    });
  });
}
