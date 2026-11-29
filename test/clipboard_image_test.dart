import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/chat/composer.dart';
import 'package:mymausbot/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
  '/x8AAwMCAO+a16sAAAAASUVORK5CYII=',
);

void main() {
  testWidgets(
    'copied images become editable attachments after an explicit tap',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      const channel = MethodChannel('mymaus/clipboardImages');
      final messenger = tester.binding.defaultBinaryMessenger;
      final store = Workspace();
      addTearDown(store.dispose);
      var reads = 0;
      Uint8List? image;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expectSync(call.method, 'readImage');
        reads++;
        return image;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Composer(
              store: store,
              chat: const Conversation('qa', 'thread', 'QA', room: false),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> openMenu() async {
        await tester.tap(find.byTooltip('첨부 및 더 보기'));
        await tester.pumpAndSettle();
      }

      Future<void> pasteImage() async {
        await tester.tap(find.text('복사한 이미지 첨부'));
        await tester.pumpAndSettle();
      }

      await openMenu();
      expect(reads, 0);
      await pasteImage();
      expect(find.text('복사한 이미지가 없어요.'), findsOneWidget);

      image = _png;
      await openMenu();
      await pasteImage();
      expect(reads, 2);
      final composer = tester.state<ComposerState>(find.byType(Composer));
      expect(composer.attachments.single.name, '복사한 이미지.png');
      expect(composer.attachments.single.mime, 'image/png');
      expect(composer.attachments.single.path, isNull);
    },
  );
}
