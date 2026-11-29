import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/connection/pairing_diagnostics.dart';
import 'package:mymausbot/my_maus.dart';
import 'package:mymausbot/settings/app_settings.dart';
import 'package:mymausbot/settings/settings_page.dart';
import 'package:mymausbot/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
      expect(saved['connections'], [renamed.toJson(), unreadable]);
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
}
