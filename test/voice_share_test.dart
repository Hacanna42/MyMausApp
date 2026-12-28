import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/home/bot_avatar_image.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/settings/app_skin.dart';
import 'package:mymausbot/share/share_page.dart';
import 'package:mymausbot/share/share_payload.dart';
import 'package:mymausbot/voice/dictation.dart';
import 'package:mymausbot/voice/read_aloud.dart';
import 'package:mymausbot/voice/voice_note.dart';
import 'package:mymausbot/workspace.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:shared_preferences/shared_preferences.dart';

SharedMediaFile _text(String value) =>
    SharedMediaFile(path: value, type: SharedMediaType.text);

SharedMediaFile _file(String path, SharedMediaType type, [String? mime]) =>
    SharedMediaFile(path: path, type: type, mimeType: mime);

Future<int?> Function(String) _sizes(Map<String, int> sizes) =>
    (path) async => sizes[path];

class _ShareWorkspace extends Workspace {
  _ShareWorkspace(this._saved, {this.shareApi});

  final List<Connection> _saved;
  final MausApi? shareApi;

  @override
  List<Connection> get connections => _saved;

  @override
  MausApi? get api => shareApi ?? super.api;
}

class _ShareApi extends MausApi {
  _ShareApi(super.origin);

  final sends = <(String, Json)>[];

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    expect(method, 'POST');
    sends.add((path, body!));
    return {'ok': true};
  }
}

void main() {
  testWidgets('share keeps the destination visible with many saved computers', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final first = Connection(
      Uri.parse('http://127.0.0.1:4100'),
      'QA 컴퓨터',
      'test',
    );
    final store = _ShareWorkspace([
      first,
      for (var i = 1; i <= 9; i++)
        Connection(
          Uri.parse('http://127.0.0.1:${4100 + i}'),
          'QA 컴퓨터 $i',
          'test',
        ),
    ])..starting = false;
    addTearDown(store.dispose);
    store.current = first;
    store.bots['qa'] = {'id': 'qa', 'name': '받을 봇', 'threadId': 't-qa'};
    await tester.pumpWidget(
      MaterialApp(
        home: SharePage(
          store: store,
          payload: const SharedPayload(texts: ['시험 내용']),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('받을 봇').hitTestable(), findsOneWidget);
    expect(find.text('QA 컴퓨터 1'), findsNothing);
    await tester.tap(find.text('QA 컴퓨터'));
    await tester.pumpAndSettle();
    expect(find.text('QA 컴퓨터 1').hitTestable(), findsOneWidget);
    expect(find.text('127.0.0.1:4101'), findsOneWidget);
    await tester.tap(find.text('QA 컴퓨터').hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('받을 봇').hitTestable(), findsOneWidget);
    expect(store.current, same(first));
  });

  group('dictation text', () {
    test('draft keeps typed text and appends speech', () {
      expect(DictationText.draft('', ' 안녕 '), '안녕');
      expect(DictationText.draft('메모:', ''), '메모:');
      expect(DictationText.draft('메모:', '내일 회의'), '메모: 내일 회의');
    });

    test('a correction can shorten or replace the whole hypothesis', () {
      expect(DictationText.updateTranscript('', '안녕'), '안녕');
      expect(DictationText.updateTranscript('안녕', '안녕하세요'), '안녕하세요');
      expect(DictationText.updateTranscript('안녕하세요', '안녕'), '안녕');
      expect(
        DictationText.updateTranscript('turn on the', 'turn on the lights'),
        'turn on the lights',
      );
      expect(
        DictationText.updateTranscript('turn on the light', 'turn on a lamp'),
        'turn on a lamp',
      );
      expect(
        DictationText.updateTranscript('first part', 'second part'),
        'second part',
      );
      expect(DictationText.updateTranscript('same', '  '), 'same');
    });

    test('repeated partials after a spacing change stay in one draft', () {
      var transcript = '다음주';
      for (final words in ['다음 주', '다음 주 일정', '다음 주 일정 알려 줘']) {
        for (var i = 0; i < 20; i++) {
          transcript = DictationText.updateTranscript(transcript, words);
          expect(transcript, words);
        }
      }
    });

    test('quiet errors end silently, others explain', () {
      expect(DictationText.errorMessage('error_no_match'), isNull);
      expect(DictationText.errorMessage('error_speech_timeout'), isNull);
      expect(
        DictationText.errorMessage('error_permission'),
        DictationCopy.micDenied,
      );
      expect(
        DictationText.errorMessage('error_language_unavailable'),
        DictationCopy.unavailable,
      );
      expect(DictationText.errorMessage('error_other'), DictationCopy.failed);
    });

    test('language choice is saved and restored', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await DictationLanguage.load(), DictationLanguage.auto);
      await DictationLanguage.save('ko-KR');
      expect(await DictationLanguage.load(), 'ko-KR');
      await DictationLanguage.save(DictationLanguage.auto);
      expect(await DictationLanguage.load(), DictationLanguage.auto);
    });

    test('automatic names the phone language, a refusal lets any', () {
      // Null lets the plugin name the phone's own language to the recognizer.
      expect(DictationLanguage.localeFor(DictationLanguage.auto), isNull);
      expect(DictationLanguage.localeFor('ko-KR'), 'ko-KR');
      expect(DictationLanguage.anyLanguage, isEmpty);
      expect(
        DictationLanguage.turnedDown('error_language_not_supported'),
        isTrue,
      );
      expect(
        DictationLanguage.turnedDown('error_language_unavailable'),
        isTrue,
      );
      expect(DictationLanguage.turnedDown('error_no_match'), isFalse);
    });
  });

  group('read aloud', () {
    test('plainText drops markdown, code, links and tags', () {
      const markdown = '''
# 제목
**굵게** 그리고 _기울임_ 과 `코드`.

- 첫째
- [링크](https://example.com) 보기

```dart
print('hidden');
```
> 인용
https://example.com/raw
<attached-image path="/tmp/a.png" name="a.png" />
''';
      expect(
        ReadAloud.plainText(markdown),
        '제목\n굵게 그리고 기울임 과 코드.\n첫째\n링크 보기\n인용',
      );
    });

    test('chunks stay under the limit and keep every word', () {
      final text = List.generate(60, (i) => '문장 $i 입니다.').join(' ');
      final parts = ReadAloud.chunks(text, 100);
      expect(parts.length, greaterThan(1));
      expect(parts.every((p) => p.length <= 100), isTrue);
      expect(parts.join(' '), text);
      expect(ReadAloud.chunks('짧아요', 100), ['짧아요']);
      expect(ReadAloud.chunks('   ', 100), isEmpty);
    });

    test('the first piece is short so speech starts sooner', () {
      final text = List.generate(80, (i) => '문장 $i 입니다.').join(' ');
      final parts = ReadAloud.speechParts(text);
      expect(parts.first.length, lessThanOrEqualTo(160));
      expect(parts.skip(1).every((p) => p.length <= 480), isTrue);
      expect(parts.join(' '), text);
      expect(ReadAloud.speechParts('짧아요'), ['짧아요']);
      expect(ReadAloud.speechParts('  '), isEmpty);
    });
  });

  group('voice notes', () {
    test('only generated mp3 clips are voice notes', () {
      final notes = voiceNotesOf({
        'attachments': [
          {'kind': 'audio', 'path': 'abc-123.mp3', 'durationMs': 4200},
          {'kind': 'audio', 'path': 'abc-123.mp3'},
          {'kind': 'audio', 'path': '/Users/me/song.wav'},
          {'kind': 'audio', 'path': 'my song.mp3'},
          {'kind': 'image', 'path': 'pic-1.mp3'},
          {'kind': 'audio', 'path': 'x9.mp3', 'durationMs': 0},
        ],
      });
      expect(notes.map((n) => n.path), ['abc-123.mp3', 'x9.mp3']);
      expect(notes.first.durationMs, 4200);
      expect(notes.last.durationMs, isNull);
      expect(voiceNotesOf({}), isEmpty);
    });

    test('clock formats minutes and hours', () {
      expect(voiceClock(Duration.zero), '0:00');
      expect(voiceClock(const Duration(seconds: 65)), '1:05');
      expect(voiceClock(const Duration(hours: 1, seconds: 3)), '1:00:03');
      expect(voiceClock(const Duration(seconds: -4)), '0:00');
    });

    testWidgets('a failed load offers retry', (tester) async {
      var attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VoiceNotePlayer(
              load: () async {
                attempts++;
                throw const FormatException('nope');
              },
              durationMs: 3000,
              transcript: '받아쓴 말',
            ),
          ),
        ),
      );
      expect(find.text('0:00 / 0:03'), findsOneWidget);
      await tester.tap(find.text(VoiceNoteCopy.transcript));
      await tester.pump();
      expect(find.text('받아쓴 말'), findsOneWidget);
      await tester.tap(find.byTooltip(VoiceNoteCopy.play));
      await tester.pumpAndSettle();
      expect(attempts, 1);
      expect(find.text(VoiceNoteCopy.failed), findsOneWidget);
      await tester.tap(find.text(VoiceNoteCopy.retry));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.text(VoiceNoteCopy.retry), findsOneWidget);
    });
  });

  group('shared payload', () {
    test('text and links are split and deduplicated', () async {
      final payload = await SharedPayload.read([
        _text('읽어 볼 만한 글'),
        _text('https://example.com/post'),
        _text('https://example.com/post'),
        _text('   '),
      ], sizeOf: _sizes({}));
      expect(payload.problem, isNull);
      expect(payload.texts, ['읽어 볼 만한 글']);
      expect(payload.links, ['https://example.com/post']);
      expect(payload.summary, ['링크', '텍스트']);
    });

    test('images and documents are classified by mime and extension', () async {
      final payload = await SharedPayload.read(
        [
          _file('/cache/photo.JPG', SharedMediaType.image),
          _file('/cache/report.pdf', SharedMediaType.file, 'application/pdf'),
          _file('/cache/notes.md', SharedMediaType.text, 'text/plain'),
          _file('/cache/app.apk', SharedMediaType.file),
        ],
        sizeOf: _sizes({
          '/cache/photo.JPG': 2000,
          '/cache/report.pdf': 3000,
          '/cache/notes.md': 10,
          '/cache/app.apk': 99,
        }),
      );
      expect(payload.problem, isNull);
      expect(payload.files.map((f) => (f.name, f.mime, f.image)), [
        ('photo.JPG', 'image/jpeg', true),
        ('report.pdf', 'application/pdf', false),
        ('notes.md', 'text/plain', false),
      ]);
      expect(payload.ignored, 1);
      expect(payload.imageCount, 1);
    });

    test('pair links and videos are never shared', () async {
      final payload = await SharedPayload.read([
        _file('openmausbot://pair?token=secret', SharedMediaType.url),
      ]);
      expect(payload.isEmpty, isTrue);
      expect(payload.problem, ShareCopy.nothing);

      final video = await SharedPayload.read([
        _file('/cache/clip.mp4', SharedMediaType.video),
        _text('메모'),
      ], sizeOf: _sizes({'/cache/clip.mp4': 100}));
      expect(video.texts, ['메모']);
      expect(video.files, isEmpty);
      expect(video.ignored, 1);
    });

    test('limits produce the right problem', () async {
      expect((await SharedPayload.read([])).problem, ShareCopy.nothing);
      expect(
        (await SharedPayload.read([
          _text('a' * (ShareLimits.maxTextCharacters + 1)),
        ])).problem,
        ShareCopy.textTooLong,
      );
      expect(
        (await SharedPayload.read([
          _file('/cache/gone.png', SharedMediaType.image),
        ], sizeOf: _sizes({}))).problem,
        ShareCopy.unreadable('gone.png'),
      );
      expect(
        (await SharedPayload.read(
          [_file('/cache/big.png', SharedMediaType.image)],
          sizeOf: _sizes({'/cache/big.png': ShareLimits.maxImageBytes + 1}),
        )).problem,
        ShareCopy.tooLarge('big.png', 10),
      );
      final five = {for (var i = 0; i < 5; i++) '/cache/$i.png': 10};
      expect(
        (await SharedPayload.read([
          for (final path in five.keys) _file(path, SharedMediaType.image),
        ], sizeOf: _sizes(five))).problem,
        ShareCopy.tooManyItems,
      );
      expect(
        (await SharedPayload.read([
          _file('/cache/only.exe', SharedMediaType.file),
        ], sizeOf: _sizes({'/cache/only.exe': 10}))).problem,
        ShareCopy.nothing,
      );
    });

    test('message composition matches the OpenMausBot format', () {
      final text = composeShareMessage(
        instruction: ' 요약해 줘 ',
        texts: ['본문', '본문'],
        links: ['https://example.com'],
        attachments: const [
          SharedAttachmentRef('/up/a "b".png', 'a <b>.png', image: true),
          SharedAttachmentRef('/up/r.pdf', 'r\tx\n.pdf', image: false),
          SharedAttachmentRef('/up/n.txt', null, image: false),
        ],
      );
      expect(
        text,
        '요약해 줘\n\n본문\n\nhttps://example.com\n\n'
        '<attached-image path="/up/a &quot;b&quot;.png" name="a &lt;b&gt;.png" />\n\n'
        '<attached-file path="/up/r.pdf" name="r&#9;x&#10;.pdf" />\n\n'
        '<attached-file path="/up/n.txt" />',
      );
      expect(composeShareMessage(), '');
    });

    test(
      'sharedPayloads reads launch and later shares, skipping links',
      () async {
        final later = StreamController<List<SharedMediaFile>>();
        ReceiveSharingIntent.setMockValues(
          initialMedia: [_text('처음 공유')],
          mediaStream: later.stream,
        );
        final received = <SharedPayload>[];
        final subscription = sharedPayloads().listen(received.add);
        await pumpEventQueue();
        later.add([_file('openmausbot://pair?x=1', SharedMediaType.url)]);
        later.add([_text('https://example.com')]);
        await pumpEventQueue();
        expect(received.map((p) => p.texts), [
          ['처음 공유'],
          <String>[],
        ]);
        expect(received.last.links, ['https://example.com']);
        await subscription.cancel();
        await later.close();
      },
    );
  });

  group('share page', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    testWidgets('shows bot avatars and sends to the explicitly chosen thread', (
      tester,
    ) async {
      final connection = Connection(
        Uri.parse('http://127.0.0.1:4100'),
        'QA 컴퓨터',
        'test',
      );
      final api = _ShareApi(connection.origin);
      final store = _ShareWorkspace([connection], shareApi: api)
        ..starting = false
        ..current = connection;
      addTearDown(store.dispose);
      store.bots['qa'] = {
        'id': 'qa',
        'name': '받을 비서',
        'threadId': 't-other',
        'mainThreadId': 't-main',
        'avatarUrl': '/api/attachments/avatar.png',
        'tasks': [
          {'threadId': 't-main', 'title': '기본 작업'},
          {'threadId': 't-other', 'title': '파일 정리'},
          {'threadId': 't-archived', 'title': '끝난 작업', 'archivedAt': 1},
        ],
      };
      await tester.pumpWidget(
        MaterialApp(
          home: SharePage(
            store: store,
            payload: const SharedPayload(texts: ['공유할 문서 내용']),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final send = find.widgetWithText(FilledButton, ShareCopy.send);
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      expect(find.byType(BotAvatarImage), findsOneWidget);
      await tester.tap(find.text('받을 비서'));
      await tester.pumpAndSettle();
      expect(find.text(ShareCopy.mainThread), findsOneWidget);
      expect(find.text('끝난 작업'), findsNothing);
      await tester.tap(find.text(ShareCopy.archivedThreads));
      await tester.pumpAndSettle();
      expect(find.text('끝난 작업'), findsOneWidget);
      await tester.tap(find.text('파일 정리'));
      await tester.pumpAndSettle();
      expect(find.text('받을 비서 › 파일 정리'), findsOneWidget);
      expect(api.sends, isEmpty);
      await tester.tap(send);
      await tester.pump();
      expect(api.sends.single.$1, '/api/bots/qa/messages');
      expect(api.sends.single.$2['threadId'], 't-other');
      expect(api.sends.single.$2['text'], '공유할 문서 내용');
      await tester.pumpAndSettle();
    });

    testWidgets('shows the preview and asks to pair first', (tester) async {
      final store = Workspace()..starting = false;
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: mausTheme(Brightness.light),
          home: SharePage(
            store: store,
            payload: const SharedPayload(
              texts: ['메모'],
              links: ['https://example.com', 'https://example.org'],
              files: [
                SharedFile(
                  path: '/cache/a.png',
                  name: 'a.png',
                  mime: 'image/png',
                  bytes: 2048,
                  image: true,
                ),
              ],
              ignored: 1,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text(ShareCopy.title), findsOneWidget);
      expect(find.text('링크 2개'), findsOneWidget);
      expect(find.text('텍스트'), findsOneWidget);
      expect(find.text('a.png'), findsOneWidget);
      expect(find.text(ShareCopy.ignored(1)), findsOneWidget);
      expect(find.text(ShareCopy.notPaired), findsOneWidget);
      expect(find.text(ShareCopy.attention), findsOneWidget);
      final send = tester.widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text(ShareCopy.send),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      expect(send.onPressed, isNull);
    });

    testWidgets('explains a share that cannot be sent', (tester) async {
      final store = Workspace()..starting = false;
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: SharePage(
            store: store,
            payload: SharedPayload(problem: ShareCopy.textTooLong),
          ),
        ),
      );
      await tester.pump();
      expect(find.text(ShareCopy.textTooLong), findsOneWidget);
    });
  });
}
