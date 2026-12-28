import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/chat/file_kinds.dart';
import 'package:mymausbot/chat/file_viewers.dart';
import 'package:mymausbot/chat/image_gallery.dart';
import 'package:mymausbot/chat/media.dart';
import 'package:mymausbot/chat/transfer.dart';
import 'package:mymausbot/chat/zip_entries.dart';
import 'package:mymausbot/workspace.dart';

/// A 1x1 transparent PNG.
final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
  '60e6kgAAAABJRU5ErkJggg==',
);

class _PictureWorkspace extends Workspace {
  /// The pictures asked for, each by whether the small copy was enough.
  final asked = <(String, bool)>[];

  @override
  Future<Download> download(
    Conversation chat,
    String messageId,
    String path, {
    bool small = false,
  }) async {
    asked.add((path, small));
    return Download(_pixel, path.split('/').last, 'image/png');
  }
}

/// A 9x20 PNG, shaped like a phone screenshot.
final _tall = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAkAAAAUCAIAAADQu4ACAAAAF0lEQVR42mPUqDjBgAMwMeAGo3Ij'
  'Uw4APi0BkKbMf/8AAAAASUVORK5CYII=',
);

class _ScreenshotWorkspace extends Workspace {
  @override
  Future<Download> download(
    Conversation chat,
    String messageId,
    String path, {
    bool small = false,
  }) async => Download(_tall, path.split('/').last, 'image/png');
}

/// Builds a zip with one stored and one deflated file, the way most tools do.
Uint8List _zip(Map<String, String> files, {Set<String> deflate = const {}}) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  var count = 0;
  void u16(BytesBuilder b, int v) =>
      b.add((ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List());
  void u32(BytesBuilder b, int v) =>
      b.add((ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List());
  for (final MapEntry(key: name, value: text) in files.entries) {
    final plain = utf8.encode(text);
    final packed = deflate.contains(name)
        ? ZLibEncoder(raw: true).convert(plain)
        : plain;
    final method = deflate.contains(name) ? 8 : 0;
    final nameBytes = utf8.encode(name);
    final offset = out.length;
    u32(out, 0x04034b50);
    for (final v in [20, 0x800, method, 0, 0]) {
      u16(out, v);
    }
    for (final v in [0, packed.length, plain.length]) {
      u32(out, v);
    }
    u16(out, nameBytes.length);
    u16(out, 0);
    out
      ..add(nameBytes)
      ..add(packed);
    u32(central, 0x02014b50);
    for (final v in [20, 20, 0x800, method, 0, 0]) {
      u16(central, v);
    }
    for (final v in [0, packed.length, plain.length]) {
      u32(central, v);
    }
    for (final v in [nameBytes.length, 0, 0, 0, 0]) {
      u16(central, v);
    }
    u32(central, 0);
    u32(central, offset);
    central.add(nameBytes);
    count++;
  }
  final start = out.length;
  final directory = central.takeBytes();
  out.add(directory);
  u32(out, 0x06054b50);
  for (final v in [0, 0, count, count]) {
    u16(out, v);
  }
  u32(out, directory.length);
  u32(out, start);
  u16(out, 0);
  return out.takeBytes();
}

void main() {
  fileDownloadTests();
  test('files are sorted into kinds by name and type', () {
    expect(fileKindOf('report.HTML', null), FileKind.html);
    expect(fileKindOf('page', 'text/html'), FileKind.html);
    expect(fileKindOf('app-release.apk', 'application/zip'), FileKind.apk);
    expect(fileKindOf('clip.mov', null), FileKind.video);
    expect(fileKindOf('voice', 'audio/ogg'), FileKind.audio);
    expect(fileKindOf('bundle.zip', null), FileKind.archive);
    expect(fileKindOf('README.md', null), FileKind.markdown);
    expect(fileKindOf('main.dart', null), FileKind.code);
    expect(fileKindOf('data.csv', null), FileKind.text);
    expect(fileKindOf('계획서.hwp', null), FileKind.word);
    expect(fileKindOf('blob', null), FileKind.other);
    expect(fileExtension('a/b.tar.GZ'), 'gz');
    expect(fileExtension('.env'), '');
    expect(fileExtension('trailing.'), '');
  });

  test('other apps are asked for the right type', () {
    expect(
      openTypeOf('x.apk', 'application/octet-stream'),
      'application/vnd.android.package-archive',
    );
    expect(openTypeOf('x.apk', 'application/zip'), contains('android'));
    expect(openTypeOf('a.mp4', 'application/octet-stream'), 'video/mp4');
    expect(openTypeOf('a.bin', 'application/x-custom'), 'application/x-custom');
    expect(openTypeOf('a.unknown', null), '*/*');
  });

  test('zip archives list and unpack without extracting', () async {
    final folder = await Directory.systemTemp.createTemp('zip-test');
    addTearDown(() => folder.delete(recursive: true));
    final archive = File('${folder.path}/a.zip')
      ..writeAsBytesSync(
        _zip(
          {
            'site/': '',
            'site/index.html': '<h1>안녕</h1>',
            'notes.txt': 'hello ' * 200,
          },
          deflate: {'notes.txt'},
        ),
      );
    final entries = await readZipEntries(archive);
    expect(entries.map((e) => e.name), [
      'site/',
      'site/index.html',
      'notes.txt',
    ]);
    expect(entries.first.isFolder, isTrue);
    final notes = entries.last;
    expect(notes.method, 8);
    expect(notes.compressedSize, lessThan(notes.size));
    expect(utf8.decode(await readZipEntry(archive, notes)), 'hello ' * 200);
    expect(utf8.decode(await readZipEntry(archive, entries[1])), '<h1>안녕</h1>');
  });

  test('a file that is not a zip says so', () async {
    final folder = await Directory.systemTemp.createTemp('zip-test');
    addTearDown(() => folder.delete(recursive: true));
    final bogus = File('${folder.path}/b.zip')
      ..writeAsBytesSync(List.filled(100, 7));
    await expectLater(readZipEntries(bogus), throwsFormatException);
  });

  testWidgets('several pictures sit side by side and show how many', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const chat = Conversation('qa', 't1', 'QA', room: false);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            child: ImageStrip(
              store: _PictureWorkspace(),
              chat: chat,
              messageId: 'm1',
              items: [
                for (var i = 1; i <= 4; i++)
                  {'kind': 'image', 'path': '/out/p$i.png', 'name': 'p$i.png'},
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 / 4'), findsOneWidget);
    final first = tester.getRect(find.bySemanticsLabel('사진 1/4'));
    final second = tester.getRect(find.bySemanticsLabel('사진 2/4'));
    expect(second.top, first.top);
    expect(second.left, greaterThan(first.left));
    // The next picture peeks in at the edge so the person knows to swipe.
    expect(second.left, lessThan(300));

    await tester.fling(find.byType(ListView), const Offset(-200, 0), 800);
    await tester.pumpAndSettle();
    expect(find.text('1 / 4'), findsNothing);
    final page = find.textContaining(RegExp(r'^[2-4] / 4$'));
    expect(page, findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(-2000, 0));
    await tester.pumpAndSettle();
    expect(find.text('4 / 4'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('사진 4/4'));
    await tester.pumpAndSettle();
    expect(find.byType(ImageGalleryPage), findsOneWidget);
    expect(find.text('4 / 4'), findsWidgets);
  });

  testWidgets('the chat shows a small copy and full screen the original', (
    tester,
  ) async {
    final store = _PictureWorkspace();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AttachmentView(
            store: store,
            chat: const Conversation('b', 't', 'QA', room: false),
            messageId: 'small-first',
            item: const {'kind': 'image', 'path': '/tmp/photo.png'},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(store.asked, [('/tmp/photo.png', true)]);
    await tester.tap(find.byType(Image));
    await tester.pumpAndSettle();
    expect(store.asked, [('/tmp/photo.png', true), ('/tmp/photo.png', false)]);
  });

  testWidgets('tall screenshots show whole in narrower tiles', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const chat = Conversation('qa', 't1', 'QA', room: false);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            child: ImageStrip(
              store: _ScreenshotWorkspace(),
              chat: chat,
              messageId: 'm1',
              items: [
                for (var i = 1; i <= 3; i++)
                  {'kind': 'image', 'path': '/out/s$i.png', 'name': 's$i.png'},
              ],
            ),
          ),
        ),
      ),
    );
    final images = find.byType(Image);
    await settle(
      tester,
      () =>
          images.evaluate().isNotEmpty &&
          tester.getSize(images.first).height > 250,
    );
    // The tile has the screenshot's own shape, so nothing is cut off.
    final first = tester.getRect(images.at(0));
    expect(first.height, 260);
    expect(first.width, closeTo(260 * 9 / 20, .01));
    expect(
      tester.widgetList<Image>(images).map((image) => image.fit),
      everyElement(BoxFit.contain),
    );
    expect(tester.getRect(images.at(1)).left, closeTo(first.right + 6, .01));
  });
}

class _SlowFileWorkspace extends Workspace {
  int calls = 0;
  void Function(double? share)? report;
  final arrived = Completer<void>();

  @override
  Future<FileDownload> downloadFile(
    Conversation chat,
    String messageId,
    String path,
    Directory folder, {
    void Function(double? share)? progress,
  }) async {
    calls++;
    report = progress;
    await arrived.future;
    final bytes = _zip({'a.txt': 'hello'});
    final file = File('${folder.path}/download')..writeAsBytesSync(bytes);
    return FileDownload(file, 'data.zip', 'application/zip', bytes.length);
  }
}

/// Lets real file work finish between frames until [ready], or gives up.
Future<void> settle(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
}

void fileDownloadTests() {
  testWidgets('a file keeps arriving when its card is rebuilt', (tester) async {
    final temp = await tester.runAsync(
      () => Directory.systemTemp.createTemp('opened-test'),
    );
    addTearDown(() => temp!.deleteSync(recursive: true));
    final messenger = tester.binding.defaultBinaryMessenger;
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(paths, (_) async => temp!.path);
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final pages = find.byType(ArchivePreviewPage);
    final store = _SlowFileWorkspace();
    const chat = Conversation('qa', 't1', 'QA', room: false);
    Widget card(Key key) => MaterialApp(
      home: Scaffold(
        body: AttachmentView(
          key: key,
          store: store,
          chat: chat,
          messageId: 'm1',
          item: const {'kind': 'file', 'path': '/out/data.zip'},
        ),
      ),
    );
    await tester.pumpWidget(card(const ValueKey(1)));
    await tester.tap(find.text('data.zip'));
    await settle(tester, () => store.report != null);
    store.report!(.3);
    await tester.pump();
    expect(find.textContaining('받는 중 30%'), findsOneWidget);

    // Scrolled away and back: a new card for the same file.
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpWidget(card(const ValueKey(2)));
    expect(find.textContaining('받는 중 30%'), findsOneWidget);
    store.report!(.6);
    await tester.pump();
    expect(find.textContaining('받는 중 60%'), findsOneWidget);

    // The card on screen when it lands opens what the first one was asked to.
    store.arrived.complete();
    await settle(tester, () => pages.evaluate().isNotEmpty);
    expect(pages, findsOneWidget);
    expect(store.calls, 1);

    // Back in the chat, a second tap opens the copy already on the phone.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('받는 중'), findsNothing);
    await tester.tap(find.text('data.zip'));
    await settle(tester, () => pages.evaluate().isNotEmpty);
    expect(pages, findsOneWidget);
    expect(store.calls, 1);
  });
}
