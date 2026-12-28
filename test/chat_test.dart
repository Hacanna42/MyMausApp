import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/chat.dart';
import 'package:mymausbot/chat/bot_exchanges.dart';
import 'package:mymausbot/chat/cards_approval.dart' show OptionsCard;
import 'package:mymausbot/chat/cards_kit.dart' show CardChip;
import 'package:mymausbot/chat/composer.dart';
import 'package:mymausbot/chat/link_preview.dart';
import 'package:mymausbot/chat/message_row.dart';
import 'package:mymausbot/chat/model_sheet.dart';
import 'package:mymausbot/chat/quick_replies.dart';
import 'package:mymausbot/chat/room_sheet.dart';
import 'package:mymausbot/chat/transcript.dart';
import 'package:mymausbot/chat/transcript_scroll.dart';
import 'package:mymausbot/chat/transcript_view.dart' show TranscriptSkeleton;
import 'package:mymausbot/chat/transfer.dart';
import 'package:mymausbot/chat/turn_fold.dart' show TurnFoldCard;
import 'package:mymausbot/home/roster.dart' show HomeFeed;
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/settings/app_settings.dart';
import 'package:mymausbot/settings/app_skin.dart';
import 'package:mymausbot/ui_common.dart' show SpotlightHalo;
import 'package:mymausbot/voice/voice_note.dart';
import 'package:mymausbot/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, Object?> user(String id, String? parent, int at, [String? text]) =>
    {
      'id': id,
      'parentId': parent,
      'role': 'user',
      'text': text ?? id,
      'at': at,
    };

Map<String, Object?> bot(String id, String? parent, int at) => {
  'id': id,
  'parentId': parent,
  'role': 'bot',
  'text': id,
  'at': at,
};

class _RoomWorkspace extends Workspace {
  Conversation? stopped;

  @override
  Future<void> stop(Conversation chat) async {
    stopped = chat;
  }
}

class _EditWorkspace extends Workspace {
  @override
  Future<void> open(Conversation chat) async {
    active = chat;
    messages = [user('original', null, 1, '원래 메시지')];
    activeLeaf = 'original';
    changed();
  }

  @override
  Future<void> edit(Conversation chat, String messageId, String text) async {
    expect(messageId, 'original');
    messages = [...messages, user('edited', null, 2, text)];
    activeLeaf = 'edited';
    changed();
  }
}

class _DeniedExportWorkspace extends _EditWorkspace {
  final formats = <String>[];

  @override
  Future<Download> export(Conversation chat, String format) async {
    formats.add(format);
    throw const ApiError(403);
  }
}

class _ComposerWorkspace extends _EditWorkspace {
  final cancelled = <String>[];
  Conversation? interrupted;
  ({String text, String? replyToId})? outgoing;
  final receipt = Completer<({bool queued, String? queueId, bool steered})>();

  @override
  Future<String> uploadAttachment({
    required String kind,
    required String name,
    required String mime,
    required Uint8List bytes,
    required String uploadId,
  }) async => 'draft.png';

  @override
  Future<({bool queued, String? queueId, bool steered})> send(
    Conversation chat,
    String text,
    String sendId, {
    String? replyToId,
  }) {
    outgoing = (text: text, replyToId: replyToId);
    return receipt.future;
  }

  @override
  Future<void> stop(Conversation chat) async {
    interrupted = chat;
  }

  @override
  Future<bool> cancelQueued(Conversation chat, String queueId) async {
    cancelled.add(queueId);
    queued[chat.thread]!.removeWhere((row) => row['queueId'] == queueId);
    changed();
    return true;
  }
}

class _HistoryWorkspace extends Workspace {
  _HistoryWorkspace(this.initial, this.earlier, {this.response}) {
    connected = true;
    instances = [];
  }

  final List<Json> initial;
  final List<Json> earlier;
  final Future<void>? response;
  var requests = 0;

  @override
  Future<void> open(Conversation chat) async {
    active = chat;
    messages = initial;
    hasOlder = true;
    changed();
  }

  @override
  Future<void> older(Conversation chat, {int limit = 40}) async {
    requests++;
    await response;
    messages = [...earlier, ...messages];
    hasOlder = false;
    changed();
  }
}

/// Answers only a fold's request for the start of its turn: the chat's own
/// look-ahead for older rows stays in flight.
class _TurnStartWorkspace extends _HistoryWorkspace {
  _TurnStartWorkspace(super.initial, super.earlier);

  @override
  Future<void> older(Conversation chat, {int limit = 40}) =>
      limit > 40 ? super.older(chat, limit: limit) : Completer<void>().future;
}

class _QuietWorkspace extends Workspace {
  _QuietWorkspace(this.history) {
    connected = true;
    instances = [];
  }

  final List<Json> history;
  bool working = false;

  @override
  bool busy(Conversation chat) => working;

  @override
  Future<void> open(Conversation chat) async {
    active = chat;
    messages = history;
    changed();
  }
}

class _PhotoWorkspace extends _QuietWorkspace {
  _PhotoWorkspace(super.history);

  final ready = Completer<void>();

  // A 90×200 PNG, shaped like a phone screenshot.
  static final _photo = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAFoAAADICAAAAABNbamWAAAAWElEQVR4nO3MMQEAAAwCIOMb'
    '2ww79kEA0jdRq9VqtVqtVqvVarVarVar1Wq1Wq1Wq9VqtVqtVqvVarVarVar1Wq1Wq1Wq9Vq'
    'tVqtVqvVarVarVar1Wq1+moWrVysov8FsgAAAABJRU5ErkJggg==',
  );

  @override
  Future<Download> download(
    Conversation chat,
    String messageId,
    String path, {
    bool small = false,
  }) async {
    await ready.future;
    return Download(_photo, path, 'image/png');
  }
}

/// Opens like the real workspace: the copy kept on the phone at once, the
/// first page only once [page] completes.
class _SlowWorkspace extends _QuietWorkspace {
  _SlowWorkspace(super.history, {this.saved});

  final ({List<Json> rows, String? leaf})? saved;
  final page = Completer<void>();

  @override
  ({List<Json> rows, String? leaf})? savedChat(String thread) => saved;

  @override
  Future<void> open(Conversation chat) async {
    active = chat;
    messages = [...?saved?.rows];
    activeLeaf = saved?.leaf;
    showingSavedChat = saved != null;
    changed();
    await page.future;
    messages = history;
    activeLeaf = null;
    showingSavedChat = false;
    changed();
  }
}

class _ModelWorkspace extends Workspace {
  bool working = false;

  @override
  bool busy(Conversation chat) => working;

  @override
  Json modelFor(Conversation chat) => {'instanceId': 'qa', 'model': 'model'};

  @override
  Future<List<Json>> loadInstances() async => [
    {
      'instanceId': 'qa',
      'displayName': 'QA 엔진',
      'snapshot': {'state': 'available'},
      'capabilities': {
        'effortLevels': ['high'],
      },
      'models': {
        'options': [
          {'id': 'model', 'label': 'QA 모델'},
        ],
      },
    },
  ];
}

class _LoopbackHttp extends HttpOverrides {}

class _JobApi extends MausApi {
  _JobApi(this.read) : super(Uri.parse('http://127.0.0.1:1'));

  final Json Function(String path, Map<String, String>? query) read;

  @override
  MausApi fork() => _JobApi(read);

  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 20),
  }) async => read(path, query);
}

void main() {
  test(
    'workspace reports its retry and clears it after reconnecting',
    () => HttpOverrides.runWithHttpOverrides(() async {
      FlutterSecureStorage.setMockInitialValues({});
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var attempts = 0;
      server.listen((request) async {
        final response = request.response;
        if (request.uri.path == '/api/events') {
          attempts++;
          if (attempts == 1) {
            response.statusCode = 503;
            await response.close();
            return;
          }
          response
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream')
            ..write('id: 1\ndata: {"kind":"hello","cursor":"1"}\n\n');
          await response.flush();
          return;
        }
        response.headers.contentType = ContentType.json;
        response.write('{"bots":[],"groups":[]}');
        await response.close();
      });
      final store = Workspace(cacheChats: false);
      addTearDown(store.dispose);
      final scheduled = Completer<DateTime>();
      final recovered = Completer<void>();
      store.addListener(() {
        if (store.nextRetryAt case final retry? when !scheduled.isCompleted) {
          scheduled.complete(retry);
        }
        if (store.connected && !recovered.isCompleted) recovered.complete();
      });
      await store.choose(
        Connection(Uri.parse('http://127.0.0.1:${server.port}'), 'QA', 'test'),
      );
      final retryAt = await scheduled.future.timeout(
        const Duration(seconds: 4),
      );
      expect(retryAt.isAfter(DateTime.now()), isTrue);
      final api = store.api;
      store.retryConnection();
      expect(store.nextRetryAt, isNull);
      await recovered.future.timeout(const Duration(seconds: 4));
      expect(store.nextRetryAt, isNull);
      expect(store.api, same(api));
      expect(attempts, 2);
    }, _LoopbackHttp()),
  );

  testWidgets('agent pair only appears in the direct bot room', (tester) async {
    final store = Workspace()
      ..bots = {
        'a': {'name': '요청 에이전트'},
        'b': {'name': '담당 에이전트'},
      }
      ..rooms = {
        'dm': {
          'dm': true,
          'memberIds': ['a', 'b'],
        },
        'group': {
          'memberIds': ['a', 'b'],
        },
      };
    addTearDown(store.dispose);
    Future<void> open(String id) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BotExchangeStrip(
            store: store,
            chat: Conversation(id, 'chat-$id', id, room: true),
            api: null,
            working: false,
          ),
        ),
      ),
    );
    await open('dm');
    expect(find.text('요청 에이전트'), findsOneWidget);
    expect(find.text('담당 에이전트'), findsOneWidget);
    expect(find.byIcon(Icons.swap_horiz), findsOneWidget);
    await open('group');
    expect(find.byIcon(Icons.swap_horiz), findsNothing);
  });

  testWidgets('narrow chat fits the agent badge and keeps threads accessible', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(280, 750);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _EditWorkspace();
    addTearDown(store.dispose);
    const chat = Conversation('a', 't1', '아주 긴 한국어 에이전트 이름', room: false);
    store.bots['a'] = {'id': 'a', 'name': chat.title, 'threadId': chat.thread};
    await tester.pumpWidget(
      MaterialApp(
        theme: mausTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: ChatPage(store: store, chat: chat),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<AppBar>(find.byType(AppBar)).toolbarHeight,
      greaterThan(kToolbarHeight),
    );
    final bar = tester.getRect(find.byType(AppBar));
    final line = tester.getRect(find.text(chat.title));
    expect(line.top, greaterThanOrEqualTo(bar.top));
    expect(line.bottom, lessThanOrEqualTo(bar.bottom));
    expect(find.text('스레드'), findsNothing);
    await tester.tap(find.text(chat.title));
    await tester.pumpAndSettle();
    expect(find.text('에이전트 프로필'), findsOneWidget);
    expect(find.text('스레드'), findsOneWidget);
    Navigator.of(tester.element(find.text('스레드'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('더 보기'));
    await tester.pumpAndSettle();
    expect(find.text('컴퓨터·브라우저'), findsOneWidget);
    expect(find.text('대화 관리'), findsOneWidget);
    await tester.tap(find.text('스레드'));
    await tester.pumpAndSettle();
    expect(find.text('새 스레드'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('thread switches keep input, attachments and reply until sent', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = _ComposerWorkspace()..instances = [];
    addTearDown(store.dispose);
    const main = Conversation('qa', 'one', 'QA', room: false);
    store.bots['qa'] = {
      'name': 'QA',
      'mainThreadId': 'one',
      'tasks': [
        {'threadId': 'one', 'title': '첫 번째 스레드'},
        {'threadId': 'two', 'title': '두 번째 스레드'},
      ],
    };
    const clipboard = MethodChannel('mymaus/clipboardImages');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      clipboard,
      (_) async => base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
        '/x8AAwMCAO+a16sAAAAASUVORK5CYII=',
      ),
    );
    addTearDown(() => messenger.setMockMethodCallHandler(clipboard, null));
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: main),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('원래 메시지', findRichText: true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('답장'));
    await tester.pumpAndSettle();
    final input = find.byType(TextField);
    await tester.enterText(input, '첫 번째 초안');
    await tester.tap(find.byTooltip('첨부 및 더 보기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('복사한 이미지 첨부'));
    await tester.pumpAndSettle();

    Future<void> switchTo(String title, {bool sending = false}) async {
      await tester.tap(find.byTooltip('더 보기'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('스레드'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text(title).last);
      if (sending) {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
      } else {
        await tester.pumpAndSettle();
      }
    }

    await switchTo('두 번째 스레드');
    expect(find.text('두 번째 스레드'), findsOneWidget);
    expect(find.text('첫 번째 초안'), findsNothing);
    expect(find.text('내 메시지에 답장'), findsNothing);
    await tester.enterText(input, '두 번째 초안');
    await switchTo('첫 번째 스레드');
    expect(find.text('첫 번째 초안'), findsOneWidget);
    expect(find.text('내 메시지에 답장'), findsOneWidget);
    expect(find.textContaining('복사한 이미지.png'), findsOneWidget);
    expect(find.text('첫 번째 스레드'), findsNothing);
    await tester.tap(find.byTooltip('보내기'));
    await tester.pump();
    expect(store.outgoing?.text, contains('draft.png'));
    expect(store.outgoing?.replyToId, 'original');
    await switchTo('두 번째 스레드', sending: true);
    store.receipt.complete((queued: false, queueId: null, steered: false));
    await tester.pumpAndSettle();
    expect(find.text('두 번째 초안'), findsOneWidget);
    await switchTo('첫 번째 스레드');
    expect(find.text('첫 번째 초안'), findsNothing);
    expect(find.text('내 메시지에 답장'), findsNothing);
    expect(find.textContaining('복사한 이미지.png'), findsNothing);
  });

  testWidgets('sliding a message far enough replies to it with a vibration', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = _ComposerWorkspace()..instances = [];
    addTearDown(store.dispose);
    const main = Conversation('qa', 'one', 'QA', room: false);
    store.bots['qa'] = {'name': 'QA', 'mainThreadId': 'one'};
    final haptics = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    const strong = MethodChannel('mymaus/haptics');
    messenger.setMockMethodCallHandler(strong, (call) async {
      haptics.add(call.method);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(strong, null));
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: main),
      ),
    );
    await tester.pumpAndSettle();
    // The reply banner repeats the text, so the bubble is the first one.
    final message = find.text('원래 메시지', findRichText: true).first;
    final home = tester.getTopLeft(message);
    // The person's own message stays on the right side.
    expect(tester.getTopRight(message).dx, greaterThan(700));
    await tester.drag(message, const Offset(-40, 0));
    await tester.pumpAndSettle();
    expect(find.text('내 메시지에 답장'), findsNothing);
    expect(haptics, isEmpty);
    await tester.drag(message, const Offset(-100, 0));
    await tester.pumpAndSettle();
    // The app's full-strength pulse plays instead of the faint system one.
    expect(haptics, ['strongTick']);
    expect(find.text('내 메시지에 답장'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode?.hasFocus,
      isTrue,
    );
    // The message is back in place once released.
    expect(tester.getTopLeft(message).dx, home.dx);
    // A slide to the right does nothing.
    await tester.tap(find.byTooltip('답장 취소'));
    await tester.pumpAndSettle();
    await tester.drag(message, const Offset(140, 0));
    await tester.pumpAndSettle();
    expect(haptics, hasLength(1));
    expect(find.text('내 메시지에 답장'), findsNothing);
  });

  test('a reply quote names attachments when the message has no words', () {
    expect(quoteLine({'text': '  안녕\n하세요 '}), '안녕 하세요');
    expect(
      quoteLine({
        'text':
            '<attached-image path="/a.png" />\n<attached-image path="/b.png" />\n'
            '<attached-file path="/c.pdf" />',
      }),
      '사진 2장, 파일',
    );
    expect(quoteLine({'text': ''}), '메시지');
    expect(
      quoteLine({'text': '## 제목\n\n이건 **굵게**, `코드`, [링크](https://a.b)\n- 항목'}),
      '제목 이건 굵게, 코드, 링크 항목',
    );
    final store = Workspace();
    addTearDown(store.dispose);
    store.bots['qa'] = {'name': 'QA Echo'};
    const thread = Conversation('qa', 'one', '스레드 제목', room: false);
    expect(senderName({'role': 'bot'}, thread, store), 'QA Echo');
    expect(
      senderName(
        {
          'role': 'bot',
          'from': {'name': '다른 봇'},
        },
        thread,
        store,
      ),
      '다른 봇',
    );
  });

  test('draft identity follows the paired computer and conversation', () {
    final store = Workspace();
    addTearDown(store.dispose);
    final first = Connection(Uri.parse('http://localhost:8001'), 'QA', 'one');
    final second = Connection(Uri.parse('http://localhost:8002'), 'QA', 'two');
    const chat = Conversation('qa', 'thread', 'QA', room: false);
    store.current = first;
    store.draftFor(chat).text = '첫 컴퓨터';
    store.current = second;
    expect(store.draftFor(chat).text, isEmpty);
    store.draftFor(chat).text = '두 번째 컴퓨터';
    store.current = first.withName('이름 변경');
    expect(store.draftFor(chat).text, '첫 컴퓨터');
    expect(store.draftFor(store.threadOf(chat, 'other')).text, isEmpty);
    store.current = second;
    expect(store.draftFor(chat).text, '두 번째 컴퓨터');
  });

  testWidgets('dictation sends only the latest revision of each listen', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const speech = MethodChannel('plugin.csdcorp.com/speech_to_text');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(speech, (_) async => true);
    addTearDown(() => messenger.setMockMethodCallHandler(speech, null));

    Future<void> event(String method, String data) async {
      final call = const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, data),
      );
      await messenger.handlePlatformMessage(speech.name, call, (_) {});
      await tester.pump();
    }

    Future<void> start() async {
      await tester.tap(find.byTooltip('받아쓰기 시작'));
      await tester.pump();
      await tester.pump();
      await event('notifyStatus', 'listening');
    }

    Future<void> recognize(String words, {bool isFinal = false}) => event(
      'textRecognition',
      jsonEncode({
        'alternates': [
          {'recognizedWords': words, 'confidence': 1.0},
        ],
        'resultType': isFinal ? 2 : 0,
      }),
    );

    const chat = Conversation('qa', 'thread', 'QA', room: false);
    final store = _ComposerWorkspace()..connected = true;
    addTearDown(store.dispose);
    final draft = store.draftFor(chat)..text = '메모';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Composer(store: store, chat: chat),
        ),
      ),
    );

    await start();
    for (final words in ['내일은', '내일', '내일', '내일 회의', '내일 회의', '내일 회의 준비']) {
      await recognize(words);
    }
    expect(draft.text, '메모 내일 회의 준비');
    await recognize('내일 회의', isFinal: true);
    expect(draft.text, '메모 내일 회의');

    // A new mic press appends to the draft. Repeated spoken words are valid.
    await start();
    await recognize('꼭 꼭');
    await recognize('꼭 꼭 알려 줘', isFinal: true);
    await tester.tap(find.byTooltip('보내기'));
    await tester.pump();
    expect(store.outgoing?.text, '메모 내일 회의 꼭 꼭 알려 줘');
    store.receipt.complete((queued: false, queueId: null, steered: false));
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('small composer keeps queue and stop usable while typing', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(320, 380));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const chat = Conversation('qa', 'thread', 'QA', room: false);
    final store = _ComposerWorkspace()
      ..connected = true
      ..instances = []
      ..bots['qa'] = {'name': 'QA', 'threadId': 'thread', 'busy': true}
      ..queued['thread'] = [
        for (var i = 1; i <= 8; i++) {'queueId': 'q$i', 'text': '메시지 $i'},
      ];
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: chat),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField), '답변 중에 쓰는 초안');
    await tester.pump();
    expect(find.byTooltip('보내기').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('작업 중지'));
    await tester.pump();
    expect(store.interrupted, chat);
    expect(find.text('답변 중에 쓰는 초안'), findsOneWidget);
    expect(find.text('메시지 1'), findsNothing);

    await tester.tap(find.text('대기 메시지 8개'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final first = find.widgetWithText(ListTile, '메시지 1');
    final cancel = find.descendant(
      of: first,
      matching: find.byTooltip('보내지 않기'),
    );
    await tester.ensureVisible(cancel);
    await tester.tap(cancel);
    await tester.pump();
    expect(store.cancelled, ['q1']);
    expect(find.text('메시지 1'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('대기 메시지 7개'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('composer hint stays on one line on a narrow phone', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(300, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
    final store = _ModelWorkspace()
      ..working = true
      ..instances = [
        {
          'instanceId': 'qa',
          'capabilities': {'queueing': true},
        },
      ]
      ..bots['qa'] = {'name': '아주 길고 긴 이름을 가진 한국어 에이전트'};
    addTearDown(store.dispose);
    Future<void> show() => tester.pumpWidget(
      MaterialApp(
        theme: mausTheme(Brightness.light),
        home: Scaffold(
          body: Column(
            children: [
              const Spacer(),
              Composer(store: store, chat: chat),
            ],
          ),
        ),
      ),
    );

    void expectOneLine(String hint) {
      final found = find.text(hint);
      expect(found, findsOneWidget);
      final text = tester.widget<Text>(found);
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
      final style = text.style!;
      expect(
        tester.getSize(found).height,
        lessThan(style.fontSize! * (style.height ?? 1.2) * 1.5),
      );
    }

    await show();
    expectOneLine('진행 중인 작업에 덧붙이기');

    store.working = false;
    store.changed();
    await show();
    expectOneLine('아주 길고 긴 이름을 가진 한국어 에이전트에게 물어보기');
    expect(tester.takeException(), isNull);
  });

  test('link previews select the first eligible Markdown link', () {
    final result = previewLink('''
`https://code.example/path`
![Image](https://images.example/photo.png)
[Token](https://auth.example/reset?code=test)
https://example.org/article#heading
[Next](https://example.com)
''');
    expect(result, Uri.parse('https://example.org/article#heading'));
    expect(previewLink('[Private](https://127.0.0.1/path)'), isNull);
    expect(previewLink('[Local](https://my-device.local:8443/)'), isNull);
  });

  testWidgets('chat only joins adjacent messages from the same agent', (
    tester,
  ) async {
    final store = _EditWorkspace();
    addTearDown(store.dispose);
    const chat = Conversation('room', 'thread', '채팅방', room: true);
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: chat),
      ),
    );
    await tester.pumpAndSettle();
    store.messages = [
      {
        ...bot('first', null, 1),
        'from': {'botId': 'a', 'name': '봇'},
      },
      {
        ...bot('second', 'first', 2),
        'from': {'botId': 'a', 'name': '봇'},
      },
      {
        ...bot('third', 'second', 3),
        'from': {'botId': 'b', 'name': '봇'},
      },
    ];
    store.activeLeaf = 'third';
    store.changed();
    await tester.pumpAndSettle();

    Finder row(String id) => find.byWidgetPredicate(
      (widget) => widget is MessageRow && widget.message['id'] == id,
    );
    final first = row('first');
    final second = row('second');
    final third = row('third');
    expect(tester.widget<MessageRow>(first).joinsNext, isTrue);
    expect(tester.widget<MessageRow>(second).joinsPrevious, isTrue);
    expect(tester.widget<MessageRow>(second).joinsNext, isFalse);
    expect(tester.widget<MessageRow>(third).showName, isTrue);
    expect(tester.getTopLeft(second).dy - tester.getBottomLeft(first).dy, 2);
    expect(tester.getTopLeft(third).dy - tester.getBottomLeft(second).dy, 8);
  });

  test('preview connections reject local and special-use addresses', () {
    for (final address in [
      '127.0.0.1',
      '10.0.2.2',
      '100.64.0.1',
      '169.254.169.254',
      '192.168.1.1',
      '198.51.100.5',
      '::1',
      '::ffff:127.0.0.1',
      'fc00::1',
      '64:ff9b::7f00:1',
      '2002:7f00:1::',
    ]) {
      expect(
        isPublicPreviewAddress(InternetAddress(address)),
        isFalse,
        reason: address,
      );
    }
    expect(isPublicPreviewAddress(InternetAddress('1.1.1.1')), isTrue);
    expect(isPublicPreviewAddress(InternetAddress('2606:4700::1111')), isTrue);
  });

  test(
    'a saved chat refreshes when the event stream resumes its cursor',
    () => HttpOverrides.runWithHttpOverrides(() async {
      FlutterSecureStorage.setMockInitialValues({});
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final firstStream = Completer<HttpResponse>();
      var streamCalls = 0;
      var messageCalls = 0;
      server.listen((request) async {
        final response = request.response;
        if (request.uri.path == '/api/events') {
          final first = ++streamCalls == 1;
          response
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream')
            ..write(
              'id: $streamCalls\ndata: ${jsonEncode({'kind': 'hello', 'cursor': '$streamCalls', 'resumed': !first})}\n\n',
            );
          await response.flush();
          if (first) firstStream.complete(response);
          return;
        }
        final result = switch (request.uri.path) {
          '/api/bots' => {
            'bots': [
              {'id': 'b1', 'threadId': 't1'},
            ],
          },
          '/api/threads/t1/messages' => {
            'messages': [user('r${++messageCalls}', null, messageCalls)],
          },
          _ => <String, Object?>{},
        };
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode(result));
        await response.close();
      });
      final store = Workspace();
      addTearDown(store.dispose);
      final firstConnect = Completer<void>();
      final disconnected = Completer<void>();
      final recovered = Completer<void>();
      store.addListener(() {
        if (store.connected && !firstConnect.isCompleted) {
          firstConnect.complete();
        }
        if (store.nextRetryAt != null && !disconnected.isCompleted) {
          disconnected.complete();
        }
        if (store.connected &&
            disconnected.isCompleted &&
            !recovered.isCompleted) {
          recovered.complete();
        }
      });
      const deadline = Duration(seconds: 4);
      await store.choose(
        Connection(Uri.parse('http://127.0.0.1:${server.port}'), 'QA', 'test'),
      );
      await firstConnect.future.timeout(deadline);
      const chat = Conversation('b1', 't1', 'QA', room: false);
      await store.open(chat);
      expect(store.hasSavedChat('t1'), isTrue);
      await (await firstStream.future.timeout(deadline)).close();
      await disconnected.future.timeout(deadline);
      store.leave(chat);
      await store.open(chat);
      expect(store.showingSavedChat, isTrue);
      expect(store.messages.single['id'], 'r1');
      await recovered.future.timeout(deadline);
      expect(streamCalls, 2);
      expect(store.showingSavedChat, isFalse);
      expect(store.messages.single['id'], 'r2');
    }, _LoopbackHttp()),
  );

  testWidgets('only handoffs needing a response appear in a chat', (
    tester,
  ) async {
    final store = Workspace();
    addTearDown(store.dispose);
    final queries = <Map<String, String>?>[];
    final api = _JobApi((path, query) {
      expect(path, '/api/threads/root-thread/job');
      queries.add(query);
      final current = queries.length;
      return {
        'since': 100,
        'version': 'v$current',
        'needsInput': [
          if (current == 2) {'id': 'handoff'},
        ],
        'nodes': [
          {
            'id': 'root',
            'botId': 'a',
            'botName': '요청 에이전트',
            'status': 'running',
          },
          {
            'id': 'handoff',
            'parentId': 'root',
            'botId': 'b',
            'botName': '담당 에이전트',
            'status': current == 1
                ? 'queued'
                : current == 2
                ? 'running'
                : 'completed',
          },
          {
            'id': 'self',
            'parentId': 'root',
            'botId': 'a',
            'botName': '자기 작업',
            'status': 'running',
          },
        ],
      };
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BotExchangeStrip(
            store: store,
            chat: const Conversation('a', 'root-thread', 'QA', room: false),
            api: api,
            working: true,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byIcon(Icons.swap_horiz), findsNothing);
    expect(find.text('· 요청 중'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('· 응답 필요'), findsOneWidget);
    expect(find.text('요청 에이전트'), findsOneWidget);
    expect(find.text('담당 에이전트'), findsOneWidget);
    expect(find.text('자기 작업'), findsNothing);
    expect(queries[1], {'since': '100', 'version': 'v1', 'wait': '25000'});
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.byIcon(Icons.swap_horiz), findsNothing);
    expect(queries, hasLength(3));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'the chat shows replies, action cards and concise terminal errors',
    (tester) async {
      const chat = Conversation('a', 'thread', 'QA', room: false);
      final store = _QuietWorkspace([
        user('message', null, 1, '사용자 메시지'),
        {
          'id': 'notice',
          'kind': 'activity',
          'tool': {'name': 'notice: internal dispatch', 'ok': true},
        },
        {
          'id': 'tool',
          'kind': 'activity',
          'tool': {
            'name': 'Bash',
            'summary': 'internal command line',
            'ok': false,
          },
        },
        {
          'id': 'partial',
          'kind': 'activity',
          'tool': {'name': 'error: recoverable', 'ok': false, 'partial': true},
        },
        {
          'id': 'compact',
          'kind': 'compaction',
          'compaction': {'by': 'harness', 'summary': 'private context'},
        },
        {
          'id': 'aside',
          'kind': 'text',
          'role': 'user',
          'text': 'internal handoff',
          'aside': true,
        },
        {'id': 'reply', 'kind': 'text', 'role': 'bot', 'text': '사용자에게 보이는 답변'},
        {'id': 'digest', 'kind': 'digest', 'text': '[digest] · tools: Bash ×2'},
        {
          'id': 'failure',
          'kind': 'activity',
          'tool': {
            'name': 'error: raw provider diagnostic',
            'ok': false,
            'terminal': true,
          },
        },
        {
          'id': 'ask',
          'kind': 'options',
          'role': 'bot',
          'card': {
            'title': '어떤 색으로 할까요?',
            'options': ['민트'],
            'requestType': 'question',
            'requestId': 'q1',
          },
        },
      ]);
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ChatPage(store: store, chat: chat),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('사용자에게 보이는 답변', findRichText: true), findsOneWidget);
      expect(find.text('어떤 색으로 할까요?'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '민트'))
            .onPressed,
        isNotNull,
      );
      expect(find.text('답변이 도중에 끊겼어요.'), findsOneWidget);
      store.working = true;
      store.changed();
      await tester.pump();
      expect(find.text('어떤 색으로 할까요?'), findsOneWidget);
      expect(find.text('작업 중이에요…'), findsNothing);
      for (final hidden in [
        'internal',
        'recoverable',
        'raw provider',
        '이번에 한 일',
        '맥락을 자동으로',
        '작업 2단계',
      ]) {
        expect(find.textContaining(hidden, findRichText: true), findsNothing);
      }
      expect(store.messages, hasLength(10));
    },
  );

  testWidgets('changes that applied on their own fold into one line', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const chat = Conversation('a', 'thread', 'QA', room: false);
    Json applied(String id, String name, int at) => {
      'id': id,
      'kind': 'options',
      'role': 'bot',
      'at': at,
      'card': {
        'title': 'Skill "$name" updated',
        'subtitle': 'Long gist for $name',
        'options': <String>[],
        'answered': 'allow',
        'autoApplied': true,
        'requestId': 'r-$id',
        'skillRequest': {
          'name': name,
          'action': 'update',
          'preview': '# $name',
        },
      },
    };
    final store = _QuietWorkspace([
      user('message', null, 1, '정산해 줘'),
      {'id': 'reply', 'kind': 'text', 'role': 'bot', 'text': '정리했어요', 'at': 2},
      applied('s1', 'expense-split', 3),
      {
        'id': 'tool',
        'kind': 'activity',
        'tool': {'name': 'Bash', 'ok': true},
      },
      applied('s2', 'chat-control', 4),
      applied('s3', 'health-answers', 5),
      user('later', null, 6, '고마워'),
      applied('s4', 'cart-checkout', 7),
      {
        'id': 'ask',
        'kind': 'options',
        'role': 'bot',
        'at': 8,
        'card': {
          'title': 'Learn a skill',
          'subtitle': 'Adds deploy steps',
          'options': ['Enable', 'Deny'],
          'tool': 'stage_skill',
          'requestId': 'q1',
          'skillRequest': {
            'name': 'deploy',
            'action': 'create',
            'preview': '# deploy',
            'sha256': 'a' * 64,
          },
        },
      },
    ]);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: chat),
      ),
    );
    await tester.pumpAndSettle();

    // Three in a row share one line, a lone one keeps its own.
    expect(
      find.text('스킬 3개를 발전시켰어요 · expense-split, chat-control 외 1개'),
      findsOneWidget,
    );
    expect(find.text('스킬을 발전시켰어요 · cart-checkout'), findsOneWidget);
    expect(find.text('스킬을 발전시켰어요 · chat-control'), findsNothing);
    expect(find.textContaining('Long gist'), findsNothing);
    expect(find.textContaining('허용했어요'), findsNothing);
    // What still waits on the person stays a full card.
    expect(find.text('Adds deploy steps'), findsOneWidget);

    final chip = find.text('스킬 3개를 발전시켰어요 · expense-split, chat-control 외 1개');
    await tester.ensureVisible(chip);
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();
    for (final name in ['expense-split', 'chat-control', 'health-answers']) {
      expect(find.text('스킬을 발전시켰어요 · $name'), findsOneWidget);
    }
    expect(find.textContaining('Long gist'), findsNothing);
    final line = find.text('스킬을 발전시켰어요 · chat-control');
    await tester.ensureVisible(line);
    await tester.pumpAndSettle();
    await tester.tap(line);
    await tester.pumpAndSettle();
    expect(find.text('Long gist for chat-control'), findsOneWidget);
    expect(find.text('묻지 않고 바로 적용된 변경이에요.'), findsOneWidget);
  });

  testWidgets(
    'live reasoning can open before the first reply and updates in the fold',
    (tester) async {
      const chat = Conversation('a', 'thread', 'QA', room: false);
      final store = _QuietWorkspace([
        {
          'id': 'tool',
          'kind': 'activity',
          'tool': {'name': 'private live command'},
        },
      ]);
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ChatPage(store: store, chat: chat),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('메시지를 보내 대화를 시작해 보세요.'), findsOneWidget);

      store.working = true;
      store.changed();
      await tester.pump();
      expect(find.text('작업 중이에요…'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);

      void delta(String kind, String text) {
        store.applyFrame({
          'kind': 'runtime',
          'event': {
            'type': 'content.delta',
            'threadId': chat.thread,
            'streamKind': kind,
            'delta': text,
          },
        });
        store.changed();
      }

      delta('reasoning_text', '먼저 예시를 검토해요.');
      await tester.pump();
      final thinking = find.text('생각 중이에요…');
      expect(thinking, findsOneWidget);
      expect(find.text('먼저 예시를 검토해요.', findRichText: true), findsNothing);

      await tester.tap(thinking);
      await tester.pumpAndSettle();
      final fold = find.byType(TurnFoldCard);
      Finder inside(String text) => find.descendant(
        of: fold,
        matching: find.text(text, findRichText: true),
      );
      expect(inside('먼저 예시를 검토해요.'), findsOneWidget);

      delta('reasoning_text', ' 이어서 항목을 비교해요.');
      await tester.pumpAndSettle();
      expect(inside('먼저 예시를 검토해요. 이어서 항목을 비교해요.'), findsOneWidget);

      // A streamed reply joins the open panel before it is saved as a reply.
      delta('assistant_text', '실시간 답변');
      await tester.pumpAndSettle();
      expect(inside('실시간 답변'), findsNWidgets(2)); // Header and bubble.
      expect(find.textContaining('private'), findsNothing);

      await tester.tap(
        find.descendant(
          of: find.byType(CardChip),
          matching: find.text('실시간 답변'),
        ),
      );
      await tester.pumpAndSettle();
      expect(inside('실시간 답변'), findsOneWidget);
      expect(inside('먼저 예시를 검토해요. 이어서 항목을 비교해요.'), findsNothing);

      store.applyFrame({
        'kind': 'runtime',
        'event': {'type': 'turn.completed', 'threadId': chat.thread},
      });
      store.working = false;
      store.changed();
      await tester.pumpAndSettle();
      expect(fold, findsNothing);
    },
  );

  testWidgets('a bot\'s in-between messages fold behind how long it worked', (
    tester,
  ) async {
    const chat = Conversation('a', 'thread', 'QA', room: false);
    Json said(String id, int at, String text, {bool terminal = false}) => {
      'id': id,
      'role': 'bot',
      'kind': 'text',
      'text': text,
      'turnId': 't1',
      'at': at,
      if (terminal) 'turnTerminal': true,
    };
    final store = _QuietWorkspace([
      user('ask', null, 1000, '설정 바꿔 줘'),
      said('n1', 2000, 'Tap "마이" in the bottom bar.'),
    ])..working = true;
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: chat),
      ),
    );
    await tester.pump();
    await tester.pump();
    // While it works, only the newest line shows, in the working bubble.
    expect(find.text('Tap "마이" in the bottom bar.'), findsOneWidget);
    expect(find.text('작업 중이에요…'), findsNothing);

    store.messages = [...store.messages, said('n2', 30000, 'Open settings.')];
    store.changed();
    await tester.pump();
    await tester.pump();
    expect(find.text('Open settings.'), findsOneWidget);
    expect(find.textContaining('마이', findRichText: true), findsNothing);

    await tester.tap(find.text('Open settings.'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(TurnFoldCard),
        matching: find.textContaining('마이', findRichText: true),
      ),
      findsOneWidget,
    );

    // The answer settles the turn: the rest folds behind one line.
    store.messages = [
      ...store.messages,
      said('done', 65000, '바꿨어요.', terminal: true),
    ];
    store.working = false;
    store.changed();
    await tester.pumpAndSettle();
    expect(find.text('바꿨어요.', findRichText: true), findsOneWidget);
    expect(find.text('1분 4초 동안 작업했어요'), findsOneWidget);
    expect(
      find.text('Tap "마이" in the bottom bar.', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('Open settings.', findRichText: true), findsOneWidget);

    await tester.tap(find.text('1분 4초 동안 작업했어요'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Open settings', findRichText: true),
      findsNothing,
    );
  });

  testWidgets(
    'an opened turn loads its earlier steps into a small chat of its own',
    (tester) async {
      const chat = Conversation('a', 'thread', 'QA', room: false);
      Json said(String id, int at, String text, {bool terminal = false}) => {
        'id': id,
        'role': 'bot',
        'kind': 'text',
        'text': text,
        'turnId': 't1',
        'at': at,
        if (terminal) 'turnTerminal': true,
      };
      Json step(String id, int at) => {
        'id': id,
        'role': 'bot',
        'kind': 'activity',
        'turnId': 't1',
        'at': at,
      };
      // The latest page starts in the middle of the turn, its first steps
      // still on the computer.
      final store = _TurnStartWorkspace(
        [
          step('s2', 4000),
          said('n3', 5000, 'Third step.'),
          said('done', 125000, 'Done.', terminal: true),
        ],
        [
          user('ask', null, 1000, '해 줘'),
          said('n1', 2000, 'First step.'),
          step('s1', 2500),
          said('n2', 3000, 'Second step.'),
        ],
      );
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ChatPage(store: store, chat: chat),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('2분 0초 동안 작업했어요'), findsOneWidget);
      expect(find.text('Third step.', findRichText: true), findsNothing);

      await tester.tap(find.text('2분 0초 동안 작업했어요'));
      await tester.pumpAndSettle();
      // Opening asks for the start of the turn and keeps the fold open as
      // the earlier steps join it, all in one frame of their own.
      expect(store.requests, 1);
      expect(find.text('2분 4초 동안 작업했어요'), findsOneWidget);
      for (final text in ['First step.', 'Second step.', 'Third step.']) {
        final bubble = find.text(text, findRichText: true);
        expect(bubble, findsOneWidget);
        expect(
          find.ancestor(of: bubble, matching: find.byType(TurnFoldCard)),
          findsOneWidget,
        );
      }
      expect(
        tester.getTopLeft(find.text('First step.', findRichText: true)).dy,
        lessThan(
          tester.getTopLeft(find.text('Third step.', findRichText: true)).dy,
        ),
      );
      expect(find.text('이전 과정 더 보기'), findsNothing);

      // Closing and opening again does not page through history twice.
      await tester.tap(find.text('2분 4초 동안 작업했어요'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2분 4초 동안 작업했어요'));
      await tester.pumpAndSettle();
      expect(store.requests, 1);
    },
  );

  testWidgets('a turn that ended without its answer mark keeps its messages', (
    tester,
  ) async {
    const chat = Conversation('a', 'thread', 'QA', room: false);
    final store = _QuietWorkspace([
      user('ask', null, 1000, '설정 바꿔 줘'),
      {
        'id': 'n1',
        'role': 'bot',
        'kind': 'text',
        'text': '먼저 앱을 열게요.',
        'turnId': 't1',
        'at': 2000,
      },
      {
        'id': 'n2',
        'role': 'bot',
        'kind': 'text',
        'text': '다 바꿨어요.',
        'turnId': 't1',
        'at': 3000,
      },
    ]);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: chat),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('먼저 앱을 열게요.', findRichText: true), findsOneWidget);
    expect(find.text('다 바꿨어요.', findRichText: true), findsOneWidget);
    expect(find.textContaining('동안 작업했어요'), findsNothing);
  });

  test(
    'queue steering keeps held replies unless that thread acknowledges delivery',
    () => HttpOverrides.runWithHttpOverrides(() async {
      FlutterSecureStorage.setMockInitialValues({});
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final posted = <Json>[];
      server.listen((request) async {
        if (request.uri.path != '/api/bots/qa/queue/q1/steer') {
          request.response.statusCode = 503;
          await request.response.close();
          return;
        }
        posted.add(
          object(jsonDecode(await utf8.decoder.bind(request).join()))!,
        );
        final result = posted.length == 1
            ? {'threadId': 'qa-thread', 'queued': true, 'blockedBy': 'images'}
            : {
                'threadId': 'qa-thread',
                'steered': true,
                'queueIds': ['q1', 'q2'],
                'messages': [
                  {
                    'id': 'm1',
                    'role': 'user',
                    'queueId': 'q1',
                    'text': '첫 메시지',
                  },
                  {
                    'id': 'm2',
                    'role': 'user',
                    'queueId': 'q2',
                    'text': '다음 메시지',
                  },
                ],
              };
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(result));
        await request.response.close();
      });
      const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
      final store = Workspace(cacheChats: false);
      addTearDown(store.dispose);
      await store.choose(
        Connection(Uri.parse('http://127.0.0.1:${server.port}'), 'QA', 'test'),
      );
      store.active = chat;
      store.queued = {
        chat.thread: [
          {'queueId': 'q1'},
          {'queueId': 'q2'},
        ],
        'other-thread': [
          {'queueId': 'q3'},
        ],
      };
      expect(await store.steerQueued(chat, 'q1'), QueueDelivery.imagesWaiting);
      expect(store.queued[chat.thread], hasLength(2));
      expect(store.messages, isEmpty);
      expect(await store.steerQueued(chat, 'q1'), QueueDelivery.delivered);
      expect(store.queued.keys, ['other-thread']);
      expect(store.messages.map((message) => message['id']), ['m1', 'm2']);
      expect(posted, [
        {'threadId': 'qa-thread'},
        {'threadId': 'qa-thread'},
      ]);
    }, _LoopbackHttp()),
  );

  test(
    'queue cancellation keeps messages until the computer confirms removal',
    () => HttpOverrides.runWithHttpOverrides(() async {
      FlutterSecureStorage.setMockInitialValues({});
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <Json>[];
      server.listen((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.json;
        if (request.method != 'DELETE' ||
            !request.uri.path.startsWith('/api/groups/qa/queue/')) {
          response.statusCode = 503;
        } else {
          requests.add(
            object(jsonDecode(await utf8.decoder.bind(request).join()))!,
          );
          switch (requests.length) {
            case 1:
              response.statusCode = 503;
              response.write(jsonEncode({'error': 'server unavailable'}));
            case 2:
              response.statusCode = 404;
              response.write(jsonEncode({'error': 'route not found'}));
            case 3:
              response.statusCode = 404;
              response.write(jsonEncode({'error': 'no such queued message'}));
            default:
              response.write(jsonEncode({'ok': true}));
          }
        }
        await response.close();
      });
      const chat = Conversation('qa', 'qa-thread', 'QA', room: true);
      final store = Workspace(cacheChats: false);
      addTearDown(store.dispose);
      await store.choose(
        Connection(Uri.parse('http://127.0.0.1:${server.port}'), 'QA', 'test'),
      );
      store.active = chat;
      store.queued = {
        chat.thread: [
          {'queueId': 'q1'},
          {'queueId': 'q2'},
        ],
      };
      await expectLater(
        store.cancelQueued(chat, 'q1'),
        throwsA(isA<ApiError>().having((error) => error.status, 'status', 503)),
      );
      expect(store.queued[chat.thread], hasLength(2));
      await expectLater(store.cancelQueued(chat, 'q1'), throwsFormatException);
      expect(store.queued[chat.thread], hasLength(2));
      expect(await store.cancelQueued(chat, 'q1'), isFalse);
      expect(store.queued[chat.thread], [
        {'queueId': 'q2'},
      ]);
      expect(await store.cancelQueued(chat, 'q2'), isTrue);
      expect(store.queued, isEmpty);
      expect(requests, List.filled(4, {'threadId': 'qa-thread'}));
    }, _LoopbackHttp()),
  );

  test(
    'loading a selected branch preserves its latest reply',
    () => HttpOverrides.runWithHttpOverrides(() async {
      FlutterSecureStorage.setMockInitialValues({});
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('POST', '/api/bots/qa/active-branch'):
            await request.drain<void>();
            response.write(jsonEncode({'activeLeafId': 'selected'}));
          case ('GET', '/api/threads/qa-thread/messages'):
            response.write(
              jsonEncode({
                'activeLeafId': 'new-reply',
                'messages': [
                  user('selected', null, 10),
                  bot('new-reply', 'selected', 11),
                ],
              }),
            );
          default:
            response.statusCode = 503;
        }
        await response.close();
      });
      const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
      final store = Workspace(cacheChats: false);
      addTearDown(store.dispose);
      await store.choose(
        Connection(Uri.parse('http://127.0.0.1:${server.port}'), 'QA', 'test'),
      );
      store.active = chat;
      store.messages = [user('old', null, 9)];
      await store.showBranch(chat, 'selected');
      expect(store.activeLeaf, 'new-reply');
      expect(
        activeBranch(store.messages, store.activeLeaf).map((row) => row['id']),
        ['selected', 'new-reply'],
      );
    }, _LoopbackHttp()),
  );

  test(
    'an older search result can page without changing the active branch',
    () => HttpOverrides.runWithHttpOverrides(() async {
      FlutterSecureStorage.setMockInitialValues({});
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var writes = 0;
      Map<String, Object?> row(int id) => user('m$id', 'm${id - 1}', id);
      server.listen((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.json;
        final query = request.uri.queryParameters;
        if (request.method == 'POST') writes++;
        if (request.method == 'GET' &&
            request.uri.path == '/api/threads/qa-thread/messages') {
          final slice = switch ((query['around'], query['before'])) {
            ('m30', _) => (25, 35, true),
            (_, 'm25') => (20, 24, true),
            (_, 'm100') => (90, 99, true),
            _ => (100, 105, true),
          };
          response.write(
            jsonEncode({
              'activeLeafId': 'm105',
              'messages': [for (var i = slice.$1; i <= slice.$2; i++) row(i)],
              'hasMore': slice.$3,
            }),
          );
        } else {
          response.statusCode = 503;
        }
        await response.close();
      });
      const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
      final store = Workspace(cacheChats: false);
      addTearDown(store.dispose);
      await store.choose(
        Connection(Uri.parse('http://127.0.0.1:${server.port}'), 'QA', 'test'),
      );
      store.active = chat;
      await store.reload(chat);
      expect(await store.focus(chat, 'm30'), isTrue);
      expect(store.viewingSearch, isTrue);
      expect(store.visibleLeaf, 'm35');
      expect(store.activeLeaf, 'm105');
      await store.older(chat);
      expect(store.transcript.first['id'], 'm20');
      expect(store.messages.first['id'], 'm100');
      await store.reload(chat);
      expect(store.transcript.first['id'], 'm20');

      store.endSearch();
      expect(store.viewingSearch, isFalse);
      expect(store.visibleLeaf, 'm105');
      expect(store.transcript.first['id'], 'm100');
      await store.older(chat);
      expect(store.transcript.first['id'], 'm90');
      await store.reload(chat);
      expect(store.transcript.first['id'], 'm90');
      expect(writes, 0);
    }, _LoopbackHttp()),
  );

  testWidgets('history fills a short transcript without a scroll or button', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
    final store = _HistoryWorkspace(
      [user('latest', null, 2)],
      [user('earlier', null, 1)],
    );
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: chat),
      ),
    );
    await tester.pumpAndSettle();

    expect(store.requests, 1);
    expect(find.text('earlier', findRichText: true), findsOneWidget);
    expect(find.text('이전 메시지 불러오기'), findsNothing);
  });

  testWidgets('history loads before the end and holds the scroll position', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
    final response = Completer<void>();
    final store = _HistoryWorkspace(
      [for (var i = 20; i < 100; i++) user('message $i', null, i)],
      [for (var i = 0; i < 20; i++) user('message $i', null, i)],
      response: response.future,
    );
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: chat),
      ),
    );
    await tester.pumpAndSettle();
    final controller = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    expect(store.requests, 0);

    // Reach the prefetch area while leaving room for another upward scroll.
    controller.jumpTo(controller.position.maxScrollExtent - 200);
    await tester.pumpAndSettle();
    expect(controller.position.extentAfter, greaterThan(0));
    expect(store.requests, 1);
    final heldOffset = controller.offset;
    final heldExtent = controller.position.maxScrollExtent;

    response.complete();
    await tester.pumpAndSettle();
    expect(store.requests, 1);
    expect(controller.offset, closeTo(heldOffset, 1));
    expect(controller.position.maxScrollExtent, greaterThan(heldExtent));
  });

  testWidgets(
    'read notifications follow the active transcript and visible card',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const channel = MethodChannel('mymaus/notifications');
      final messenger = tester.binding.defaultBinaryMessenger;
      final reads = <Json>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'dismissRead');
        reads.add(Map<String, dynamic>.from(call.arguments as Map));
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      const chat = Conversation('read-bot', 'read-thread', 'QA', room: false);
      final store = _QuietWorkspace(
        [
          {
            ...bot('older-question', null, 1),
            'kind': 'options',
            'card': {
              'requestType': 'question',
              'requestId': 'still-waiting',
              'subtitle': 'Read the older card?',
              'options': ['Yes', 'No'],
            },
          },
          for (var i = 2; i < 40; i++) user('message $i', null, i),
          bot('latest reply', null, 40),
        ],
      )..current = Connection(Uri.parse('https://read-qa.test'), 'QA', 'token');
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ChatPage(store: store, chat: chat),
        ),
      );
      await tester.pumpAndSettle();

      expect(reads, isNotEmpty);
      expect(reads.first, containsPair('origin', 'https://read-qa.test'));
      expect(reads.first, containsPair('thread', 'read-thread'));
      expect(reads.first['through'], greaterThan(0));
      expect(reads.expand((read) => read['questions'] as List), isEmpty);
      reads.clear();

      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      final question = find.text('Read the older card?');
      await tester.scrollUntilVisible(
        question,
        190,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(tester.element(question), alignment: .45);
      await tester.pumpAndSettle();
      expect(reads, isEmpty);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(reads.single, containsPair('questions', ['older-question']));
      expect(reads.single, containsPair('through', 0));
      expect(find.text('Read the older card?'), findsOneWidget);
      expect(find.text('Yes'), findsOneWidget);
      expect(store.messages.first['card']['requestId'], 'still-waiting');

      reads.clear();
      store.messages = [...store.messages, bot('another reply', null, 41)];
      store.changed();
      await tester.pumpAndSettle();
      expect(reads, isEmpty);

      (scroll as TranscriptScroll).jumpToLatest();
      await tester.pumpAndSettle();
      expect(reads.single['through'], greaterThan(0));
      expect(reads.single['questions'], isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a chat scrolled back holds still while its bot works', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
    final store = _QuietWorkspace([
      for (var i = 0; i < 60; i++) user('message $i', null, i),
    ]);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: chat),
      ),
    );
    await tester.pumpAndSettle();

    // Back a little: the newest lines wait just under the screen.
    await tester.drag(find.text('message 58'), const Offset(0, 300));
    await tester.pumpAndSettle();
    final read = find.text('message 52');
    final top = tester.getTopLeft(read).dy;

    // The bot starts and stops, writes as it goes, and its lines arrive.
    for (var i = 0; i < 6; i++) {
      store.working = !store.working;
      store.streaming['qa-thread'] = 'step $i ' * (i + 1) * 8;
      if (i.isOdd) {
        store.messages = [...store.messages, bot('reply $i', null, 100 + i)];
      }
      store.changed();
      await tester.pump();
      expect(tester.getTopLeft(read).dy, top);
    }

    // Resting on the newest line, the chat follows what arrives.
    final scroll =
        tester
                .widget<CustomScrollView>(find.byType(CustomScrollView))
                .controller!
            as TranscriptScroll;
    scroll.jumpToLatest();
    await tester.pumpAndSettle();
    store
      ..working = false
      ..messages = [...store.messages, bot('the last word', null, 200)];
    store.streaming.clear();
    store.changed();
    await tester.pumpAndSettle();
    expect(scroll.fromLatest, 0);
    expect(
      tester.getBottomLeft(find.text('the last word')).dy,
      lessThan(tester.getTopLeft(find.byType(TextField)).dy),
    );
  });

  for (final count in [1, 3]) {
    testWidgets('loading $count chat photos keeps the reading position', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
      final store = _PhotoWorkspace([
        for (var i = 0; i < 45; i++)
          {
            ...(i.isOdd ? user('row $i', null, i) : bot('row $i', null, i)),
            if (i == 39)
              'attachments': [
                for (var n = 0; n < count; n++)
                  {'kind': 'image', 'path': 'photo-$n.png'},
              ],
          },
      ]);
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ChatPage(store: store, chat: chat),
        ),
      );
      await tester.pump();
      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      const offset = 310.0;
      final read = find.byWidgetPredicate(
        (widget) => widget is MessageRow && widget.message['id'] == 'row 37',
      );
      final photoRow = find.byWidgetPredicate(
        (widget) => widget is MessageRow && widget.message['id'] == 'row 39',
      );
      final photos = find.descendant(
        of: photoRow,
        matching: find.byType(RawImage),
      );
      bool photoIsReady() => photos.evaluate().any((element) {
        final image = element.widget as RawImage;
        // The gallery also measures the first photo to narrow its tiles.
        return image.image != null &&
            (count == 1 ||
                (element.renderObject as RenderBox).size.width < 140);
      });

      for (var pass = 0; pass < 2; pass++) {
        if (pass > 0) {
          scroll.jumpTo(scroll.position.maxScrollExtent);
          await tester.pumpAndSettle();
          expect(photoRow, findsNothing);
        }
        scroll.jumpTo(offset);
        await tester.pump();
        expect(read, findsOneWidget);
        final top = tester.getTopLeft(read).dy;
        if (!store.ready.isCompleted) store.ready.complete();
        for (var frame = 0; frame < 100 && !photoIsReady(); frame++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(photoIsReady(), isTrue);
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(read).dy, closeTo(top, 1));
      }
    });
  }

  testWidgets('a chat still waiting on the person opens at the card', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
    Future<TranscriptScroll> open({
      required bool waiting,
      bool onOlderPage = false,
    }) async {
      final ask = {
        'id': 'ask',
        'role': 'assistant',
        'kind': 'options',
        'at': 1,
        'card': {
          'title': '어느 쪽으로 할까요?',
          'options': [
            {'label': '왼쪽'},
            {'label': '오른쪽'},
          ],
        },
      };
      final later = [for (var i = 2; i < 60; i++) user('message $i', null, i)];
      final store = onOlderPage
          ? _HistoryWorkspace(later, [ask])
          : _HistoryWorkspace([ask, ...later], []);
      store.bots = {
        'qa': {
          'id': 'qa',
          'name': 'QA',
          'tasks': [
            {
              'threadId': 'qa-thread',
              if (waiting) 'activity': 'waiting-on-you',
            },
          ],
        },
      };
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: ChatPage(store: store, chat: chat),
        ),
      );
      await tester.pumpAndSettle();
      return tester
              .widget<CustomScrollView>(find.byType(CustomScrollView))
              .controller!
          as TranscriptScroll;
    }

    // Lines the person wrote after the card mean it was dealt with.
    expect((await open(waiting: false)).fromLatest, 0);
    expect(find.text('어느 쪽으로 할까요?'), findsNothing);
    // Unless the computer says the chat still waits on them.
    expect((await open(waiting: true)).fromLatest, greaterThan(0));
    expect(find.text('어느 쪽으로 할까요?'), findsOneWidget);
    // A card above the first page loads the older lines to reach it.
    expect(
      (await open(waiting: true, onOlderPage: true)).fromLatest,
      greaterThan(0),
    );
    expect(find.text('어느 쪽으로 할까요?'), findsOneWidget);
  });

  testWidgets('a waiting card opened under the other-chats chip clears it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(360, 720));
    const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
    final store = _HistoryWorkspace([
      for (var i = 0; i < 30; i++) user('message $i', null, i),
      {
        'id': 'ask',
        'role': 'assistant',
        'kind': 'options',
        'at': 40,
        'card': {
          'title': '어느 쪽으로 할까요?',
          'options': [
            {'label': '왼쪽'},
            {'label': '오른쪽'},
          ],
        },
      },
    ], []);
    store.bots = {
      'qa': {
        'id': 'qa',
        'name': 'QA',
        'tasks': [
          {'threadId': 'qa-thread', 'activity': 'waiting-on-you'},
        ],
      },
      'other': {
        'id': 'other',
        'name': '다른 봇',
        'tasks': [
          {'threadId': 'other-thread', 'activity': 'waiting-on-you'},
        ],
      },
    };
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: chat),
      ),
    );
    await tester.pumpAndSettle();
    final chip = find.ancestor(
      of: find.text('다른 대화 1개가 답을 기다려요'),
      matching: find.byType(TextButton),
    );
    expect(chip, findsOneWidget);
    final card = find.byType(OptionsCard);
    expect(
      tester.getRect(card).bottom,
      lessThanOrEqualTo(tester.getRect(chip).top),
    );
  });

  testWidgets('cards and bubbles keep a readable width on a wide pane', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
    final store = _QuietWorkspace([
      {...bot('answer', null, 1), 'text': '아주 긴 답장이에요. ' * 40},
      {
        'id': 'ask',
        'parentId': 'answer',
        'role': 'assistant',
        'kind': 'options',
        'at': 2,
        'card': {
          'title': '어느 쪽으로 할까요?',
          'options': [
            {'label': '왼쪽'},
            {'label': '오른쪽'},
          ],
        },
      },
    ]);
    addTearDown(store.dispose);
    Future<({Rect card, Rect bubble, Rect list})> show(
      Size screen, {
      double? pane,
    }) async {
      await tester.binding.setSurfaceSize(screen);
      final page = ChatPage(store: store, chat: chat);
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: mausTheme(Brightness.light),
          // Beside the home list the chat is narrower than the screen.
          home: pane == null
              ? page
              : Row(
                  children: [
                    const Expanded(child: SizedBox()),
                    SizedBox(width: pane, child: page),
                  ],
                ),
        ),
      );
      await tester.pumpAndSettle();
      final answer = find.byWidgetPredicate(
        (widget) => widget is MessageRow && widget.message['id'] == 'answer',
      );
      return (
        list: tester.getRect(find.byType(CustomScrollView)),
        card: tester.getRect(find.byType(OptionsCard)),
        bubble: tester.getRect(
          find.descendant(of: answer, matching: find.byType(SpotlightHalo)),
        ),
      );
    }

    // A tablet caps the card like a bubble, on the bots' side.
    var rects = await show(const Size(1100, 800));
    expect(rects.list.width, greaterThan(maxRowWidth + 100));
    expect(rects.card.width, maxRowWidth);
    expect(rects.card.left, rects.list.left + 12);
    expect(rects.bubble.width, inInclusiveRange(maxRowWidth - 60, maxRowWidth));
    expect(rects.bubble.left, rects.list.left + 12);

    // A phone keeps the full width for the card.
    rects = await show(const Size(360, 800));
    expect(rects.card.width, 360 - 24);
    expect(
      rects.bubble.width,
      inInclusiveRange(360 * .87 - 40, 360 * .87 + .01),
    );

    // A split screen sizes rows to the chat pane, not the whole screen.
    rects = await show(const Size(1100, 800), pane: 420);
    expect(rects.card.width, 420 - 24);
    expect(rects.card.left, 1100 - 420 + 12);
    expect(
      rects.bubble.width,
      inInclusiveRange(420 * .87 - 40, 420 * .87 + .01),
    );
  });

  testWidgets('a chat opens on what the phone already knows', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
    Finder row(String id) => find.byWidgetPredicate(
      (widget) => widget is MessageRow && widget.message['id'] == id,
    );
    final line = find.byType(LinearProgressIndicator);
    final skeleton = find.byType(TranscriptSkeleton);
    final synced = find.text('마지막으로 동기화한 대화를 보여요.');
    Future<_SlowWorkspace> open(
      List<Json> history, {
      Json? homeLast,
      ({List<Json> rows, String? leaf})? saved,
    }) async {
      final store = _SlowWorkspace(history, saved: saved);
      addTearDown(store.dispose);
      final feed = HomeFeed(store);
      addTearDown(feed.dispose);
      if (homeLast != null) feed.last = {chat.thread: homeLast};
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: mausTheme(Brightness.light),
          home: ChatPage(store: store, chat: chat, homeFeed: feed),
        ),
      );
      return store;
    }

    // The newest line from the home list shows at once, where the loaded
    // page puts it, with a thin line while the rest arrives.
    final older = bot('older', null, 1);
    final newest = {...bot('newest', 'older', 2), 'at': 1000000};
    var store = await open([older, newest], homeLast: newest);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(row('newest'), findsOneWidget);
    expect(line, findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    final before = tester.getRect(row('newest'));
    expect(row('older'), findsNothing);
    store.page.complete();
    await tester.pumpAndSettle();
    expect(row('older'), findsOneWidget);
    expect(tester.getRect(row('newest')).bottom, before.bottom);
    expect(line, findsNothing);

    // The copy kept on the phone shows from the first frame, without the
    // offline note while the newest page is on its way.
    store = await open(
      [older, newest],
      saved: (rows: [older], leaf: 'older'),
      homeLast: newest,
    );
    expect(row('older'), findsOneWidget);
    expect(row('newest'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(row('older'), findsOneWidget);
    expect(line, findsOneWidget);
    expect(synced, findsNothing);
    store.page.complete();
    await tester.pumpAndSettle();
    expect(row('newest'), findsOneWidget);
    expect(line, findsNothing);

    // With nothing known, placeholder bubbles hold the place in light and
    // dark, and an empty chat still invites the first message.
    for (final brightness in Brightness.values) {
      store = _SlowWorkspace([]);
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: mausTheme(brightness),
          home: ChatPage(store: store, chat: chat),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(skeleton, findsOneWidget);
      expect(line, findsOneWidget);
      expect(find.text('메시지를 보내 대화를 시작해 보세요.'), findsNothing);
      store.page.complete();
      await tester.pumpAndSettle();
      expect(skeleton, findsNothing);
      expect(line, findsNothing);
      expect(find.text('메시지를 보내 대화를 시작해 보세요.'), findsOneWidget);
    }
  });

  testWidgets('the newest message stays clear of the other-chats chip', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
    final store = _QuietWorkspace([
      for (var i = 0; i < 40; i++) user('m$i', null, i),
    ]);
    store.bots = {
      'other': {
        'id': 'other',
        'name': '다른 봇',
        'tasks': [
          {'threadId': 'other-thread', 'activity': 'waiting-on-you'},
        ],
      },
    };
    addTearDown(store.dispose);
    final newest = find.byWidgetPredicate(
      (widget) => widget is MessageRow && widget.message['id'] == 'm39',
    );
    final chip = find.ancestor(
      of: find.text('다른 대화 1개가 답을 기다려요'),
      matching: find.byType(TextButton),
    );
    final jump = find.byTooltip('최신 메시지로');

    // A cover screen, a phone with large text and a wide pane.
    for (final (size, scale) in [
      (const Size(300, 620), 1.0),
      (const Size(360, 720), 2.0),
      (const Size(1000, 760), 1.0),
    ]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: mausTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: ChatPage(store: store, chat: chat),
        ),
      );
      await tester.pumpAndSettle();
      expect(chip, findsOneWidget);
      final label = tester.widget<Text>(find.text('다른 대화 1개가 답을 기다려요'));
      expect(label.maxLines, 1);
      expect(label.overflow, TextOverflow.ellipsis);
      final top = tester.getRect(chip).top;
      expect(tester.getRect(newest).bottom, lessThanOrEqualTo(top));

      // Scrolled back, the jump button sits above the chip and lands the
      // newest message above it too.
      for (var i = 0; i < 3; i++) {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
        await tester.pumpAndSettle();
      }
      expect(jump, findsOneWidget);
      expect(tester.getRect(jump).bottom, lessThanOrEqualTo(top));
      await tester.tap(jump);
      await tester.pumpAndSettle();
      expect(jump, findsNothing);
      expect(tester.getRect(newest).bottom, lessThanOrEqualTo(top));
    }
  });

  testWidgets('saving a message edit leaves the conversation mounted', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
    final store = _EditWorkspace()..instances = [];
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: chat),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('원래 메시지', findRichText: true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('수정'));
    await tester.pumpAndSettle();
    final input = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(input, '수정한 메시지\n두 번째 줄');
    await tester.tap(find.text('수정해서 보내기'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsNothing);
    expect(store.messages.last['text'], '수정한 메시지\n두 번째 줄');
    expect(find.text('2개 중 2번째 버전'), findsOneWidget);
  });

  testWidgets('export shows both formats and explains a denied export', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
    final store = _DeniedExportWorkspace()..instances = [];
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ChatPage(store: store, chat: chat),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('더 보기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('대화 관리'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('대화 내보내기'));
    await tester.pumpAndSettle();
    expect(find.text('마크다운으로 공유'), findsOneWidget);
    await tester.tap(find.text('JSON으로 공유'));
    await tester.pumpAndSettle();
    expect(store.formats, ['json']);
    expect(find.textContaining('컴퓨터에서 OpenMausBot을 열어 주세요'), findsOneWidget);
  });

  testWidgets('model controls react when a turn starts in an open picker', (
    tester,
  ) async {
    const chat = Conversation('qa', 'qa-thread', 'QA', room: false);
    final store = _ModelWorkspace();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showModelPicker(context, store, chat),
              child: const Text('모델 열기'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('모델 열기'));
    await tester.pumpAndSettle();
    final model = find.widgetWithText(ListTile, 'QA 모델');
    expect(tester.widget<ListTile>(model).enabled, isTrue);
    expect(find.text('추론 강도').hitTestable(), findsOneWidget);

    store.working = true;
    store.changed();
    await tester.pump();
    expect(tester.widget<ListTile>(model).enabled, isFalse);
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '높음'))
          .onSelected,
      isNull,
    );
    expect(find.text('모델을 바꾸려면 먼저 봇을 멈춰 주세요.'), findsOneWidget);
  });

  testWidgets('group info tracks the speaker of the open thread', (
    tester,
  ) async {
    const chat = Conversation('room', 'thread-2', '그룹', room: true);
    final store = _RoomWorkspace()
      ..connected = true
      ..active = chat
      ..bots = {
        'alpha': {'name': '첫 번째 봇'},
        'beta': {'name': '두 번째 봇'},
      }
      ..rooms = {
        'room': {
          'name': '그룹',
          'threadId': 'thread-1',
          'memberIds': ['alpha', 'beta'],
          'working': true,
          'busyBotId': 'alpha',
        },
      };
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showRoomInfo(context, store, chat),
              child: const Text('그룹 정보'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('그룹 정보'));
    await tester.pumpAndSettle();
    expect(find.text('멤버 2명'), findsOneWidget);
    expect(find.text('첫 번째 봇'), findsOneWidget);
    expect(find.text('두 번째 봇'), findsOneWidget);
    expect(find.text('응답 중'), findsNothing);
    expect(find.text('현재 응답 중지'), findsNothing);

    store.rooms['room']!['queue'] = [
      {'botId': 'alpha', 'state': 'queued', 'threadId': 'thread-2'},
      {'botId': 'beta', 'state': 'running', 'threadId': 'thread-2'},
    ];
    store.changed();
    await tester.pump();
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.text('두 번째 봇'),
          matching: find.byType(ListTile),
        ),
        matching: find.text('응답 중'),
      ),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('현재 응답 중지'));
    await tester.tap(find.text('현재 응답 중지'));
    await tester.pump();
    expect(store.stopped, same(chat));
  });

  group('branches', () {
    final all = [
      user('u1', null, 1),
      bot('b1', 'u1', 2),
      user('u2', 'b1', 3),
      bot('b2', 'u2', 4),
      user('u2b', 'b1', 5, 'edited'),
      bot('b2b', 'u2b', 6),
    ];

    test('walks the active leaf up to the root', () {
      expect(activeBranch(all, 'b2').map((m) => m['id']), [
        'u1',
        'b1',
        'u2',
        'b2',
      ]);
      expect(activeBranch(all, 'b2b').map((m) => m['id']), [
        'u1',
        'b1',
        'u2b',
        'b2b',
      ]);
    });

    test('an unknown or missing leaf shows everything', () {
      expect(activeBranch(all, null), all);
      expect(activeBranch(all, 'gone'), all);
    });

    test('versions are user siblings, oldest first', () {
      expect(versionsOf(all, all[4]).map((m) => m['id']), ['u2', 'u2b']);
      expect(versionsOf(all, all[1]), isEmpty);
    });

    test('live bot frames without a leaf keep the newer local leaf', () {
      final store = Workspace();
      addTearDown(store.dispose);
      const chat = Conversation('echo', 't1', 'Echo', room: false);
      // The bot list said the greeting was the leaf; messages came since.
      store.bots = {
        'echo': {'id': 'echo', 'threadId': 't1', 'activeLeafId': 'b1'},
      };
      store.active = chat;
      store.messages = [user('u1', null, 1), bot('b1', 'u1', 2)];
      store.activeLeaf = 'b1';
      store.applyFrame({
        'kind': 'message',
        'threadId': 't1',
        'message': user('u2', 'b1', 3),
      });
      expect(store.activeLeaf, 'u2');
      store.applyFrame({
        'kind': 'bot',
        'bot': {'id': 'echo', 'threadId': 't1', 'busy': true},
      });
      expect(store.activeLeaf, 'u2');
      expect(store.bots['echo']?['busy'], isTrue);
      store.applyFrame({
        'kind': 'bot',
        'bot': {'id': 'echo', 'threadId': 't1', 'activeLeafId': 'b1'},
      });
      expect(store.activeLeaf, 'b1');
    });
  });

  group('attachments', () {
    test('tags round-trip with escaping', () {
      final tag = attachmentTag('file', '/tmp/a "b".pdf', 'a "b".pdf');
      final split = splitAttachments('hello\n$tag');
      expect(split.text, 'hello');
      expect(split.attachments.single, {
        'kind': 'file',
        'path': '/tmp/a "b".pdf',
        'name': 'a "b".pdf',
      });
    });

    test('tags inside fenced code stay text', () {
      final tag = attachmentTag('image', '/x.png', 'x.png');
      final split = splitAttachments('```\n$tag\n```');
      expect(split.attachments, isEmpty);
      expect(split.text, contains('attached-image'));
    });

    test('message attachments merge wire rows and tags by path', () {
      final message = {
        'text': 'see\n${attachmentTag('image', '/a/x.png', '')}',
        'attachments': [
          {'kind': 'image', 'path': '/a/x.png'},
          {'kind': 'file', 'path': '/a/doc.pdf', 'name': 'Doc'},
        ],
      };
      final items = messageAttachments(message);
      expect(items.map((i) => i['name']), ['x.png', 'Doc']);
    });

    test('limits and types', () {
      expect(classify('A.PNG'), (kind: 'image', mime: 'image/png'));
      expect(classify('notes.pdf')?.kind, 'file');
      expect(classify('program.exe'), isNull);
      expect(attachmentProblem([(kind: 'image', name: 'a', bytes: 10)]), null);
      expect(
        attachmentProblem([
          for (var i = 0; i < 5; i++) (kind: 'file', name: '$i', bytes: 1),
        ]),
        contains('4개'),
      );
      expect(
        attachmentProblem([
          (kind: 'image', name: 'big.png', bytes: maxImageBytes + 1),
        ]),
        contains('big.png'),
      );
      expect(fileSize(2048), '2 KB');
    });
  });

  group('message actions', () {
    test('copy drops tags; only plain user text is editable', () {
      final tagged = {
        'role': 'user',
        'text': 'hi\n${attachmentTag('file', '/f.txt', 'f.txt')}',
      };
      expect(copyableText(tagged), 'hi');
      expect(editableText(tagged), isNull);
      expect(editableText({'role': 'user', 'text': 'fix it'}), 'fix it');
      expect(editableText({'role': 'bot', 'text': 'no'}), isNull);
      expect(
        copyableText({
          'card': {'title': 'Pick', 'subtitle': 'one'},
        }),
        'Pick\none',
      );
    });

    test('reactions group by emoji in first-seen order', () {
      final groups = reactionGroups({
        'reactions': [
          {'emoji': '👍', 'by': 'bot'},
          {'emoji': '🎉', 'by': 'user'},
          {'emoji': '👍', 'by': 'user'},
        ],
      });
      expect(groups.map((g) => (g.emoji, g.count, g.mine)), [
        ('👍', 2, true),
        ('🎉', 1, true),
      ]);
    });

    test('plain text strips markdown', () {
      expect(
        plainText('# Title\n**bold** and `code` [link](http://x)\n```\nx\n```'),
        'Title\nbold and code link\n\nx',
      );
    });

    test('time dividers after a 30 minute gap', () {
      expect(showsTime(null, {'at': 0}), isTrue);
      expect(showsTime({'at': 0}, {'at': 60000}), isFalse);
      expect(showsTime({'at': 0}, {'at': 31 * 60000}), isTrue);
    });
  });

  group('threads', () {
    test('order: pinned, open, closed, archived; newest first', () {
      final ordered = orderTasks([
        {'threadId': 'archived', 'archivedAt': 1, 'updatedAt': 9},
        {'threadId': 'old', 'updatedAt': 1},
        {'threadId': 'closed', 'closedBy': 'user', 'updatedAt': 8},
        {'threadId': 'new', 'updatedAt': 5},
        {'threadId': 'pinned', 'pinned': true, 'updatedAt': 0},
      ]);
      expect(ordered.map((t) => t['threadId']), [
        'pinned',
        'new',
        'old',
        'closed',
        'archived',
      ]);
    });

    test('the last or a working thread cannot be deleted', () {
      final one = {'threadId': 'a'};
      final busy = {'threadId': 'b', 'busy': true};
      expect(canDeleteTask([one], one), isFalse);
      expect(canDeleteTask([one, busy], busy), isFalse);
      expect(canDeleteTask([one, busy], one), isTrue);
      expect(taskTitle({'title': '  '}), untitledThread);
      expect(taskTitle({'title': 'New task'}), untitledThread);
      expect(taskTitle({'title': 'New thread'}), untitledThread);
      expect(taskTitle({'title': 'New task workflow'}), 'New task workflow');
    });

    test('snooze presets', () {
      final morning = DateTime(2026, 3, 2, 10);
      final presets = snoozePresets(morning);
      expect(presets.map((p) => p.label), [
        '새 활동이 있을 때까지',
        '오후 6시까지',
        '내일 오전 9시까지',
      ]);
      expect(presets[0].until, 0);
      expect(presets[1].until, DateTime(2026, 3, 2, 18).millisecondsSinceEpoch);
      expect(presets[2].until, DateTime(2026, 3, 3, 9).millisecondsSinceEpoch);
      final late = snoozePresets(DateTime(2026, 3, 2, 19), snoozed: true);
      expect(late[1].until, DateTime(2026, 3, 3, 18).millisecondsSinceEpoch);
      expect(late.last, (label: '다시 알림 받기', until: null));
      expect(taskSnoozed({'snoozedUntil': 0}), isTrue);
      expect(taskSnoozed({'snoozedUntil': 1}), isFalse);
    });
  });

  group('composer rules', () {
    test('mentions', () {
      final pool = ['everyone', 'Coder', 'Writer'];
      expect(mentionQuery('hi @co'), 'co');
      expect(mentionQuery('mail@co'), isNull);
      expect(mentionChoices('hi @co', pool), ['Coder']);
      expect(mentionChoices('@Coder ', pool), isEmpty);
      expect(completeMention('hi @co', 'Coder'), 'hi @Coder ');
    });

    test('hint and receipt', () {
      expect(composerHint('봇', busy: false, steers: true), '봇에게 물어보기');
      expect(composerHint('봇', busy: true, steers: true), '진행 중인 작업에 덧붙이기');
      expect(composerHint('봇', busy: true, steers: false), contains('끝나면'));
      final receipt = readReceipt({'queued': true, 'queueId': 'q1'});
      expect(
        (receipt.queued, receipt.queueId, receipt.steered),
        (true, 'q1', false),
      );
      expect(readReceipt({'steered': true}).steered, isTrue);
      expect(effortLabel(null), '기본');
      expect(effortLabel('high'), '높음');
    });

    test('download names from Content-Disposition', () {
      expect(
        dispositionName(
          "attachment; filename*=UTF-8''%EB%8C%80%ED%99%94.md",
          'x',
        ),
        '대화.md',
      );
      expect(dispositionName('attachment; filename="a.json"', 'x'), 'a.json');
      expect(dispositionName('attachment; filename="../"', 'x'), 'x');
      expect(dispositionName(null, 'transcript.md'), 'transcript.md');
    });

    test('quick replies decode with defaults', () async {
      expect(decodeQuickReplies(null), defaultQuickReplies);
      expect(decodeQuickReplies('not json'), defaultQuickReplies);
      expect(decodeQuickReplies('[]'), isEmpty);
      final custom = const QuickReply('c1', '빌드', '빌드해 주세요.', 'terminal');
      final round = decodeQuickReplies(jsonEncode([custom.toJson()]));
      expect(round.single.prompt, '빌드해 주세요.');

      SharedPreferences.setMockInitialValues({});
      expect(await loadQuickReplies(), defaultQuickReplies);
      await saveQuickReplies([custom]);
      expect((await loadQuickReplies()).single.id, 'c1');
    });
  });

  testWidgets('markdown code blocks get a copy button', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: MessageMarkdown(text: '안녕하세요\n\n```dart\nprint(1);\n```'),
        ),
      ),
    );
    expect(find.text('안녕하세요'), findsOneWidget);
    expect(find.byType(CodeBlock), findsOneWidget);
    await tester.tap(find.byTooltip('코드 복사'));
    await tester.pump();
    expect(copied, ['print(1);']);
    // The button confirms in place instead of a snackbar.
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_rounded), findsNothing);
  });

  test('voice notes are bare generated mp3 clips', () {
    final notes = voiceNotesOf({
      'attachments': [
        {'kind': 'audio', 'path': 'abc-123.mp3', 'durationMs': 4200},
        {'kind': 'audio', 'path': '/Users/me/song.wav'},
        {'kind': 'file', 'path': 'abc-123.mp3'},
      ],
    });
    expect(notes.map((n) => (n.path, n.durationMs)), [('abc-123.mp3', 4200)]);
  });

  testWidgets('appearance settings restyle bubbles and spacing', (
    tester,
  ) async {
    final settings = AppSettings()
      ..colorMyMessages = false
      ..density = ListDensity.compact;
    late ({Color fill, Color text}) mine;
    late double gap;
    late EdgeInsets padding;
    await tester.pumpWidget(
      AppSettingsScope(
        settings: settings,
        child: MaterialApp(
          home: Builder(
            builder: (context) {
              mine = bubbleColors(context, true);
              gap = rowGap(context);
              padding = bubblePadding(context);
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    final scheme = ThemeData().colorScheme;
    expect(mine.fill, isNot(scheme.primaryContainer));
    expect(gap, 4);
    expect(padding.top, 7);

    settings
      ..colorMyMessages = true
      ..density = ListDensity.comfortable;
    settings.notifyListeners();
    await tester.pump();
    expect(mine.fill, scheme.primary);
    expect(mine.text, scheme.onPrimary);
    expect(gap, 14);
  });

  testWidgets('composer spans an iPhone side inset and keeps Android\'s', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = Workspace();
    addTearDown(store.dispose);
    const chat = Conversation('bot', 'task', '시험 봇', room: false);

    Future<double> fieldRight(TargetPlatform platform) async {
      debugDefaultTargetPlatformOverride = platform;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(466, 678),
              padding: EdgeInsets.only(right: 90, bottom: 20),
              viewPadding: EdgeInsets.only(right: 90, bottom: 20),
            ),
            child: Scaffold(
              body: Column(
                children: [
                  const Spacer(),
                  Composer(store: store, chat: chat),
                ],
              ),
            ),
          ),
        ),
      );
      final right = tester.getRect(find.byType(TextField)).right;
      debugDefaultTargetPlatformOverride = null;
      return right;
    }

    final ios = await fieldRight(TargetPlatform.iOS);
    final android = await fieldRight(TargetPlatform.android);
    expect(ios - android, closeTo(90, .01));
  });

  testWidgets('chat font size scales text and persists', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings();
    final store = Workspace();
    addTearDown(settings.dispose);
    addTearDown(store.dispose);
    final theme = mausTheme(Brightness.light);
    const chat = Conversation('bot', 'task', '시험 봇', room: false);
    await tester.pumpWidget(
      AppSettingsScope(
        settings: settings,
        child: MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Column(
              children: [
                const MessageMarkdown(text: '대화 글자 크기'),
                Composer(store: store, chat: chat),
              ],
            ),
          ),
        ),
      ),
    );

    void expectFontSize(double size) {
      final markdown = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
      final input = tester.widget<TextField>(find.byType(TextField));
      expect(markdown.styleSheet?.p?.fontSize, closeTo(size, .01));
      expect(input.style?.fontSize, closeTo(size, .01));
      expect(input.decoration?.hintStyle?.fontSize, closeTo(size, .01));
    }

    final bodySize = theme.textTheme.bodyMedium!.fontSize!;
    expectFontSize(bodySize);
    await settings.setChatFontSize(ChatFontSize.extraLarge);
    await tester.pump();
    expectFontSize(bodySize * 1.3);

    final reloaded = AppSettings();
    addTearDown(reloaded.dispose);
    await reloaded.load();
    expect(reloaded.chatFontSize, ChatFontSize.extraLarge);
  });
}
