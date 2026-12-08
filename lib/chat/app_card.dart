import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'cards_kit.dart';

/// Where the host page is said to load from, as OpenMausBot's Android app does.
const appHostOrigin = 'https://appassets.androidplatform.net';
const _hostUrl = '$appHostOrigin/app/app-host.html';
const _hostVersion = '1.2.0';
const _rpcRefused = -32000;

/// Heights a frame reported, per (message, rev), so a row scrolled back into
/// view opens at its last size instead of jumping.
final _measured = <String, double>{};

/// The host page with a guard ahead of its script: the page talks to Dart only
/// through `appHost`, which stamps each message with [nonce]. The sandboxed
/// app frame can see the raw channel but not the nonce, so it cannot forge
/// the host's calls (open a link, send a message) around the bridge's checks.
String appHostHtml(String template, String nonce) => template
    .replaceFirst(
      '</head>',
      '<style>html[data-expanded] iframe{height:100vh!important}</style></head>',
    )
    .replaceFirst(
      '<script id="mausbot-app-host">',
      '<script>(()=>{const n=window.mausNative,k=${jsonEncode(nonce)};'
          'window.appHost={postMessage:m=>n.postMessage(JSON.stringify({k,m}))};'
          '})()</script><script id="mausbot-app-host">',
    );

/// The message a host page sent, when it carries [nonce]; null for anything
/// else, including a forged message from the app frame.
Json? readHostMessage(String raw, String nonce) {
  try {
    final outer = object(jsonDecode(raw));
    if (outer == null || outer['k'] != nonce || outer['m'] is! String) {
      return null;
    }
    final inner = object(jsonDecode(outer['m'] as String));
    return inner != null && inner['v'] == 1 ? inner : null;
  } on FormatException {
    return null;
  }
}

/// Domains only: folder apps can carry signed file paths in these URLs.
List<String> appNetworkOrigins(Json? doc) {
  final network = object(doc?['network']);
  return {
    for (final raw in [
      ...strings(network?['resources']),
      ...strings(network?['connect']),
    ])
      if (Uri.tryParse(raw) case final uri?
          when const {'http', 'https', 'wss'}.contains(uri.scheme) &&
              uri.host.isNotEmpty &&
              uri.userInfo.isEmpty)
        '${uri.scheme}://${uri.authority}',
  }.toList();
}

/// A bot's page or an MCP server's UI in a chat row: OpenMausBot's host page
/// in a web view, its sandboxed frame speaking the MCP Apps bridge, and every
/// call the bridge lets through answered by the computer.
class AppCard extends StatefulWidget {
  const AppCard({
    super.key,
    required this.store,
    required this.chat,
    required this.message,
    required this.app,
  });

  final Workspace store;
  final Conversation chat;
  final Json message;
  final Json app;

  @override
  State<AppCard> createState() => _AppCardState();
}

class _AppCardState extends State<AppCard> {
  static Future<String>? _template;
  final _viewKey = GlobalKey();
  PageRoute<void>? _expanded;
  WebViewController? _web;
  Json? _document;
  MausApi? _documentApi;
  String? _failure;
  bool _loading = true;
  bool _prompting = false;
  int _openId = 0;
  final _allowedTools = <String>{};
  late double _height;

  String get _messageId => field(widget.message, 'id') ?? '';
  int get _rev => count(widget.app, 'rev') ?? 0;
  String get _sizeKey => '${widget.chat.thread}:$_messageId:$_rev';
  String get _botId =>
      field(object(widget.message['from']), 'botId') ?? widget.chat.id;

  @override
  void initState() {
    super.initState();
    _height =
        _measured[_sizeKey] ??
        (count(widget.app, 'height') ?? 160).clamp(80, 720).toDouble();
    if (words(widget.app, 'doc') != null && widget.app['blocked'] == null) {
      unawaited(_open());
    } else {
      _loading = false;
    }
  }

  @override
  void dispose() {
    final route = _expanded;
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
    super.dispose();
  }

  Future<void> _expand(WebViewController web, String title) async {
    if (_expanded != null) return;
    final anchor = (context.findRenderObject() as RenderBox).localToGlobal(
      Offset.zero,
    );
    // A zero-duration transition keeps the platform view in a single route
    // at a time. Its GlobalKey lets it keep the live page as it moves.
    final route = PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => DisplayFeatureSubScreen(
        anchorPoint: anchor,
        child: Scaffold(
          appBar: AppBar(title: Text(title), leading: const CloseButton()),
          body: SafeArea(top: false, child: _webView(web, expanded: true)),
        ),
      ),
    );
    setState(() => _expanded = route);
    _setExpandedViewport(true);
    await Navigator.of(context, rootNavigator: true).push(route);
    if (!mounted) return;
    _setExpandedViewport(false);
    setState(() => _expanded = null);
  }

  void _setExpandedViewport(bool expanded) {
    unawaited(
      _web
          ?.runJavaScript(
            "document.documentElement.toggleAttribute('data-expanded', $expanded)",
          )
          .catchError((Object _) {}),
    );
  }

  static String _randomNonce() {
    final random = Random.secure();
    return base64Url.encode(List.generate(18, (_) => random.nextInt(256)));
  }

  Future<void> _open() async {
    final openId = ++_openId;
    try {
      final api = widget.store.api ?? (throw const ApiError(401));
      final doc = await api.call(
        'GET',
        '/api/threads/${routeId(widget.chat.thread)}/messages/'
            '${routeId(_messageId)}/app',
        query: {'rev': '$_rev'},
      );
      if (doc['srcdoc'] is! String || object(doc['can']) == null) {
        throw FormatException(
          tr(
            '이 앱을 여는 데 필요한 내용이 빠져 있어요.',
            "Some content this app needs is missing.",
          ),
        );
      }
      final template = await (_template ??= rootBundle.loadString(
        'assets/app-frame/app-host.html',
      ));
      if (!mounted || openId != _openId || !identical(api, widget.store.api)) {
        return;
      }
      final nonce = _randomNonce();
      final web =
          WebViewController(
              onPermissionRequest: (request) => unawaited(request.deny()),
            )
            ..setJavaScriptMode(JavaScriptMode.unrestricted)
            ..setBackgroundColor(Colors.transparent)
            ..setNavigationDelegate(
              NavigationDelegate(
                // Only the host page itself: the frame's links go through the
                // bridge's open-link, never a navigation of this view.
                onNavigationRequest: (request) =>
                    request.url == _hostUrl || request.url.startsWith('about:')
                    ? NavigationDecision.navigate
                    : NavigationDecision.prevent,
              ),
            )
            ..addJavaScriptChannel(
              'mausNative',
              onMessageReceived: (message) =>
                  _onHost(message.message, doc, nonce, openId),
            );
      setState(() {
        _web = web;
        _document = doc;
        _documentApi = api;
      });
      await web.loadHtmlString(appHostHtml(template, nonce), baseUrl: _hostUrl);
    } catch (failure) {
      if (mounted && openId == _openId) {
        setState(() {
          _loading = false;
          _failure = failure is FormatException
              ? failure.message
              : readable(failure);
        });
      }
    }
  }

  void _reload() {
    setState(() {
      _document = null;
      _documentApi = null;
      _web = null;
      _failure = null;
      _loading = true;
      _allowedTools.clear();
    });
    unawaited(_open());
  }

  Json _hostContext() {
    final media = MediaQuery.of(context);
    return {
      'theme': Theme.of(context).brightness == Brightness.dark
          ? 'dark'
          : 'light',
      'displayMode': 'inline',
      'availableDisplayModes': ['inline'],
      'containerDimensions': {
        'maxWidth': media.size.width.round(),
        'maxHeight': _maxHeight(media),
      },
      'locale': Localizations.localeOf(context).toLanguageTag(),
      'platform': 'mobile',
      'deviceCapabilities': {'touch': true, 'hover': false},
    };
  }

  int _maxHeight(MediaQueryData media) => (media.size.height * .7).round();

  Future<void> _run(String call, List<Object?> args) async {
    final web = _web;
    if (web == null) return;
    final list = args.map(jsonEncode).join(',');
    await web.runJavaScript(
      'window.mausbotAppHost&&mausbotAppHost.$call($list)',
    );
  }

  void _onHost(String raw, Json doc, String nonce, int openId) {
    final message = readHostMessage(raw, nonce);
    if (message == null ||
        !mounted ||
        openId != _openId ||
        !identical(_documentApi, widget.store.api)) {
      return;
    }
    switch (message['type']) {
      case 'ready':
        unawaited(
          _run('load', [
            {
              'v': 1,
              'doc': doc,
              'hostContext': _hostContext(),
              'limits': {
                'maxHeight': _maxHeight(MediaQuery.of(context)),
                'height': _height.round(),
              },
              'hostVersion': _hostVersion,
            },
          ]),
        );
      case 'initialized':
        setState(() => _loading = false);
      case 'size':
        final height = message['height'];
        if (_expanded == null && height is num && height > 0) {
          _measured[_sizeKey] = height.toDouble();
          setState(() {
            _height = height.toDouble();
            _loading = false;
          });
        }
      case 'call':
        final id = field(message, 'callId');
        if (id != null) {
          unawaited(
            _answer(
              id,
              field(message, 'op'),
              object(message['params']) ?? const {},
              openId,
            ),
          );
        }
    }
  }

  Widget _webView(WebViewController web, {required bool expanded}) {
    // Move the live view between the two routes so drafts and the
    // page's bridge survive opening or closing the expanded view.
    return Listener(
      key: _viewKey,
      onPointerDown: (_) =>
          unawaited(_run('engaged', [DateTime.now().millisecondsSinceEpoch])),
      child: WebViewWidget(
        controller: web,
        gestureRecognizers: expanded
            ? {Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new)}
            : {
                Factory<HorizontalDragGestureRecognizer>(
                  HorizontalDragGestureRecognizer.new,
                ),
              },
      ),
    );
  }

  Future<void> _answer(String id, String? op, Json params, int openId) async {
    Json reply;
    try {
      reply = {'result': await _perform(op, params, openId)};
    } on ApiError catch (failure) {
      reply = {
        'error': {
          'code': failure.code ?? _rpcRefused,
          'message': failure.detail ?? failure.toString(),
        },
      };
    } catch (failure) {
      reply = {
        'error': {'code': _rpcRefused, 'message': readable(failure)},
      };
    }
    if (mounted && openId == _openId) await _run('reply', [id, reply]);
  }

  Future<Object?> _perform(String? op, Json params, int openId) async {
    final api = widget.store.api ?? (throw const ApiError(401));
    final base = '/api/bots/${routeId(_botId)}/apps/${routeId(_messageId)}';
    switch (op) {
      case 'rpc':
        final method = field(params, 'method');
        final call = object(params['params']) ?? const <String, dynamic>{};
        if (method == 'tools/call') {
          final tool = field(call, 'name');
          if (tool == null ||
              tool.isEmpty ||
              tool.length > 160 ||
              !_hasCapability('serverTools') ||
              !await _approveTool(tool, openId) ||
              !identical(api, widget.store.api)) {
            throw FormatException(
              tr('이 앱의 도구 요청을 거부했어요.', "Denied this app's tool request."),
            );
          }
        }
        return api.call(
          'POST',
          '$base/rpc',
          body: {
            'threadId': widget.chat.thread,
            'method': method,
            'params': call,
          },
        );
      case 'context':
        await api.call(
          'POST',
          '$base/context',
          body: {
            'threadId': widget.chat.thread,
            'content': ?params['content'],
            'structuredContent': ?params['structuredContent'],
          },
        );
        return const {};
      case 'message':
        await api.call(
          'POST',
          '${widget.chat.path}/messages',
          body: {
            'threadId': widget.chat.thread,
            'sendId': requestId(),
            'appMessage': {
              'messageId': _messageId,
              'text': field(params, 'text') ?? '',
            },
          },
        );
        unawaited(widget.store.reload(widget.chat).catchError((Object _) {}));
        return const {};
      case 'open-link':
        final raw = field(params, 'url') ?? '';
        final link = raw.length <= 2048 ? Uri.tryParse(raw) : null;
        if (link == null ||
            !(link.isScheme('https') || link.isScheme('http')) ||
            link.host.isEmpty ||
            link.userInfo.isNotEmpty) {
          throw FormatException(
            tr('이 링크는 열 수 없어요.', "This link can't be opened."),
          );
        }
        if (_prompting) {
          throw FormatException(
            tr('다른 앱 요청을 확인하고 있어요.', 'Another app request is still open.'),
          );
        }
        _prompting = true;
        try {
          final allow = await confirm(
            context,
            title: tr('브라우저에서 링크를 열까요?', 'Open in your browser?'),
            body: link.toString(),
            action: tr('링크 열기', 'Open link'),
          );
          if (!mounted ||
              !allow ||
              openId != _openId ||
              !identical(api, widget.store.api)) {
            throw FormatException(
              tr('링크 열기를 취소했어요.', 'Opening the link was canceled.'),
            );
          }
          await openLink(context, link);
        } finally {
          _prompting = false;
        }
        return const {};
    }
    throw FormatException(tr('알 수 없는 요청이에요.', 'Unknown request.'));
  }

  bool _hasCapability(String name) => flag(object(_document?['can']), name);

  Future<bool> _approveTool(String tool, int openId) async {
    if (_allowedTools.contains(tool)) return true;
    if (_prompting) return false;
    _prompting = true;
    try {
      final decision = await showDialog<String>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(tr('앱의 도구 사용 요청', 'This app wants to use a tool')),
          content: Text(
            tr(
              '‘${words(widget.app, 'title') ?? '앱'}’에서 ‘$tool’ 도구를 실행하려고 해요.',
              '‘${words(widget.app, 'title') ?? 'App'}’ wants to run the ‘$tool’ tool.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(tr('거부', 'Deny')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialog, 'always'),
              child: Text(
                tr('이 앱이 열려 있는 동안 허용', 'Allow while this app is open'),
              ),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, 'once'),
              child: Text(tr('한 번 허용', 'Allow once')),
            ),
          ],
        ),
      );
      if (!mounted || openId != _openId || decision == null) return false;
      if (decision == 'always') _allowedTools.add(tool);
      return true;
    } finally {
      _prompting = false;
    }
  }

  void _about() {
    final doc = _document;
    final origins = appNetworkOrigins(doc);
    final mcp = widget.app['source'] == 'mcp';
    final bot =
        field(object(widget.message['from']), 'name') ??
        field(widget.store.bots[_botId], 'name') ??
        widget.chat.title;
    final server =
        words(widget.app, 'server') ?? words(object(doc?['tool']), 'server');
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (sheet) => ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            Text(
              tr('이 앱 정보', 'About this app'),
              style: Theme.of(sheet).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            Text(
              mcp
                  ? tr(
                      '${server ?? '연결된 서버'}에서 제공한 앱',
                      'Provided by ${server ?? 'a connected server'}',
                    )
                  : tr('$bot 님이 만든 앱', 'Made by $bot'),
            ),
            const SizedBox(height: 12),
            if (doc == null)
              Text(tr('앱 정보를 아직 가져오지 못했어요.', "App details haven't loaded yet."))
            else ...[
              Text(
                tr('접근할 수 있는 주소', 'Sites it can reach'),
                style: Theme.of(sheet).textTheme.titleSmall,
              ),
              if (origins.isEmpty)
                Text(
                  tr('앱은 이 페이지에서만 실행돼요.', 'The app runs on this page only.'),
                ),
              for (final origin in origins) Text(origin),
              if (_hasCapability('serverTools'))
                Text(tr('서버 도구 사용 승인 요청', 'Asks before using server tools')),
              if (_hasCapability('serverResources'))
                Text(tr('서버 자원 읽기', 'Reads server resources')),
              const SizedBox(height: 12),
            ],
            Text(
              tr('항상 차단되는 기능', 'Always blocked'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            Text(
              tr(
                '이 앱은 카메라, 마이크, 위치, 클립보드에 접근할 수 없고 팝업도 열 수 없어요. 링크를 열기 전에 먼저 물어봐요.',
                "This app cannot use the camera, microphone, location, or clipboard, or open pop-ups. MyMausApp asks before opening a link.",
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final title = words(app, 'title') ?? tr('앱', 'App');
    final blocked = field(app, 'blocked');
    final done = object(app['done']);
    final web = _web;
    final scheme = Theme.of(context).colorScheme;
    final fallback = words(widget.message, 'text');
    return CardFrame(
      icon: app['source'] == 'mcp' ? Icons.extension_outlined : Icons.web,
      label: title,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (web != null && blocked == null && !_loading && _failure == null)
            IconButton(
              tooltip: tr('전체 화면으로 열기', 'Open full screen'),
              onPressed: () => unawaited(_expand(web, title)),
              icon: const Icon(Icons.open_in_full),
            ),
          if (blocked == null && !_loading && words(app, 'doc') != null)
            IconButton(
              tooltip: tr('앱 새로고침', 'Reload app'),
              onPressed: _reload,
              icon: const Icon(Icons.refresh),
            ),
          IconButton(
            tooltip: tr('이 앱 정보', 'About this app'),
            onPressed: _about,
            icon: const Icon(Icons.info_outline),
          ),
        ],
      ),
      children: [
        if (blocked != null || _failure != null) ...[
          CardNote(
            _failure ?? _blockedText(blocked!),
            icon: Icons.info_outline,
            color: cardAmber,
          ),
          if (fallback != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(fallback),
            ),
        ] else
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              height: _height,
              child: Stack(
                children: [
                  if (web != null && _expanded == null)
                    Positioned.fill(child: _webView(web, expanded: false)),
                  if (_loading)
                    Center(
                      child: SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (done != null)
          CardNote(
            [
              words(done, 'tool'),
              words(done, 'text'),
            ].whereType<String>().join(' · '),
            icon: Icons.check_circle_outline,
          ),
      ],
    );
  }

  String _blockedText(String reason) => switch (reason) {
    'signed-out' => tr(
      '앱 서버에 다시 로그인해야 해요. 컴퓨터에서 확인해 주세요.',
      "This app's server needs you to sign in again. Check your computer.",
    ),
    'server-removed' => tr(
      '이 앱의 서버가 컴퓨터에서 제거됐어요.',
      "This app's server was removed from your computer.",
    ),
    'server-disabled' => tr(
      '이 앱의 서버가 꺼져 있어요.',
      "This app's server is turned off.",
    ),
    'apps-off' => tr(
      '컴퓨터 설정에서 대화 속 앱이 꺼져 있어요.',
      "Apps in chats are turned off in your computer's settings.",
    ),
    'too-large' => tr('앱이 너무 커서 저장되지 않았어요.', 'This app was too large to save.'),
    _ => tr('앱을 불러오지 못했어요.', "Couldn't load the app."),
  };
}
