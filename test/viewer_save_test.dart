import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/chat/document_preview.dart';
import 'package:mymausbot/chat/media.dart';
import 'package:mymausbot/chat/transfer.dart';
import 'package:mymausbot/workspace.dart';

class _NotesWorkspace extends Workspace {
  @override
  Future<FileDownload> downloadFile(
    Conversation chat,
    String messageId,
    String path,
    Directory folder, {
    void Function(double? share)? progress,
  }) async {
    final bytes = utf8.encode('hello');
    final file = File('${folder.path}/download')..writeAsBytesSync(bytes);
    return FileDownload(file, 'notes.txt', 'text/plain', bytes.length);
  }
}

class _SavingPicker extends FilePickerPlatform {
  final saved = <String>[];

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    saved.add(fileName);
    return Uri.file('/saved/$fileName');
  }
}

/// Lets real file work finish between frames until [ready], or gives up.
Future<void> _settle(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
}

void main() {
  testWidgets('a file viewer saves and says so even after its card is gone', (
    tester,
  ) async {
    final temp = Directory.systemTemp.createTempSync('viewer-save');
    addTearDown(() => temp.deleteSync(recursive: true));
    final messenger = tester.binding.defaultBinaryMessenger;
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(paths, (_) async => temp.path);
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final picker = _SavingPicker();
    final before = FilePickerPlatform.instance;
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = before);
    final shown = ValueNotifier(true);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: shown,
            builder: (_, on, _) => on
                ? AttachmentView(
                    store: _NotesWorkspace(),
                    chat: const Conversation('qa', 't1', 'QA', room: false),
                    messageId: 'm1',
                    item: const {'kind': 'file', 'path': '/out/notes.txt'},
                  )
                : const SizedBox(),
          ),
        ),
      ),
    );
    await tester.tap(find.text('notes.txt'));
    final page = find.byType(DocumentPreviewPage);
    final save = find.descendant(of: page, matching: find.byTooltip('원본 저장'));
    await _settle(tester, () => save.evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 500));

    // The chat may redraw under the viewer, as after a reconnect, so the
    // viewer saves and says so by itself.
    shown.value = false;
    await tester.pump();
    await tester.tap(save);
    await _settle(tester, () => picker.saved.isNotEmpty);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(picker.saved, ['notes.txt']);
    expect(
      find.descendant(of: page, matching: find.text('저장했어요.')),
      findsOneWidget,
    );
  });
}
