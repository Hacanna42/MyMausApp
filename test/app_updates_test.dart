import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/settings/app_settings.dart';
import 'package:mymausbot/settings/app_updates.dart';
import 'package:mymausbot/settings/settings_page.dart' show fallbackVersion;
import 'package:shared_preferences/shared_preferences.dart';

Map<String, Object?> _asset(String name, {String? digest, int size = 100}) => {
  'name': name,
  'size': size,
  'browser_download_url':
      'https://github.com/Hacanna42/MyMausApp/releases/download/v1.2.0/$name',
  'digest': ?digest,
};

Map<String, Object?> _release(List<Map<String, Object?>> assets) => {
  'tag_name': 'v1.2.0',
  'html_url': 'https://github.com/Hacanna42/MyMausApp/releases/tag/v1.2.0',
  'assets': assets,
};

void main() {
  test('the About fallback follows the packaged release version', () {
    final version = File(
      'pubspec.yaml',
    ).readAsLinesSync().singleWhere((line) => line.startsWith('version: '));
    expect(version.split('+').first, 'version: $fallbackVersion');
  });

  group('compareVersions', () {
    test('orders dotted numbers, not strings', () {
      expect(compareVersions('1.10.0', '1.9.2'), 1);
      expect(compareVersions('v1.1.0', '1.1.0'), 0);
      expect(compareVersions('1.1', '1.1.0'), 0);
      expect(compareVersions('1.1.0+2', '1.1.0'), 0);
      expect(compareVersions('1.0.9', '1.1.0'), -1);
      expect(compareVersions('nightly', '1.1.0'), isNull);
    });
  });

  group('AppRelease.parse', () {
    test('picks the APK built for the phone, else the universal one', () {
      final json = _release([
        _asset('MyMausApp-1.2.0-universal.apk', size: 300),
        _asset(
          'MyMausApp-1.2.0-arm64-v8a.apk',
          digest: 'sha256:ABC123',
          size: 120,
        ),
        _asset('notes.txt'),
      ]);
      final arm = AppRelease.parse(json, ['arm64-v8a', 'armeabi-v7a'])!;
      expect(arm.version, '1.2.0');
      expect(arm.apk.name, 'MyMausApp-1.2.0-arm64-v8a.apk');
      expect(arm.apk.size, 120);
      expect(arm.apk.sha256, 'abc123');
      expect(arm.page.toString(), endsWith('/tag/v1.2.0'));
      final x86 = AppRelease.parse(json, ['x86_64'])!;
      expect(x86.apk.name, 'MyMausApp-1.2.0-universal.apk');
      expect(x86.apk.sha256, isNull);
    });

    test('leaves out releases it cannot install', () {
      expect(AppRelease.parse(_release([_asset('notes.txt')]), []), isNull);
      expect(
        AppRelease.parse({
          ..._release([_asset('MyMausApp.apk')]),
          'tag_name': 'nightly',
        }, []),
        isNull,
      );
      final plain = {
        ..._asset('MyMausApp.apk'),
        'browser_download_url': 'http://example.com/MyMausApp.apk',
      };
      expect(AppRelease.parse(_release([plain]), []), isNull);
      expect(
        AppRelease.parse(_release([_asset('MyMausApp.apk')]), [])?.apk.name,
        'MyMausApp.apk',
      );
    });
  });

  group('settings', () {
    testWidgets('automatic updates start on and turning them off is kept', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettings();
      await settings.load();
      final updates = AppUpdates(settings);
      addTearDown(updates.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: ListenableBuilder(
              listenable: updates,
              builder: (context, _) => Column(
                children: [
                  AutoUpdateTile(updates: updates),
                  UpdateStatusTile(updates: updates),
                ],
              ),
            ),
          ),
        ),
      );
      final toggle = find.byType(Switch);
      expect(tester.widget<Switch>(toggle).value, isTrue);
      expect(find.text('업데이트 확인'), findsOneWidget);
      await tester.tap(toggle);
      await tester.pump();
      expect(tester.widget<Switch>(toggle).value, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('mymaus.settings.autoUpdate'), isFalse);
      final reloaded = AppSettings();
      await reloaded.load();
      expect(reloaded.autoUpdate, isFalse);
    });

    testWidgets('the status row shows each step of an update', (tester) async {
      final updates = AppUpdates(AppSettings());
      addTearDown(updates.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: ListenableBuilder(
              listenable: updates,
              builder: (context, _) => UpdateStatusTile(updates: updates),
            ),
          ),
        ),
      );
      updates
        ..release = AppRelease.parse(
          _release([_asset('MyMausApp.apk', size: 52934064)]),
          [],
        )
        ..stage = UpdateStage.available
        ..notifyListeners();
      await tester.pump();
      expect(find.text('1.2.0 받아서 설치'), findsOneWidget);
      expect(find.text('새 버전이 있어요 · 50MB'), findsOneWidget);
      expect(find.byTooltip('바뀐 점 보기'), findsOneWidget);

      updates
        ..stage = UpdateStage.downloading
        ..progress = .42
        ..notifyListeners();
      await tester.pump();
      expect(find.text('1.2.0 받는 중 · 42%'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      updates
        ..stage = UpdateStage.ready
        ..needsYes = true
        ..notifyListeners();
      await tester.pump();
      expect(find.text('1.2.0 설치하기'), findsOneWidget);
      expect(
        find.text('이번 업데이트에는 Android의 설치 확인이 필요해요. 눌러서 설치를 시작하세요.'),
        findsOneWidget,
      );
    });
  });
}
