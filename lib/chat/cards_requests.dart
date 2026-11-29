import 'package:flutter/material.dart';

import '../app_language.dart';
import '../connection/phone_secret.dart';
import '../protocol.dart';
import '../remote/browser_view.dart';
import '../remote/computer_view.dart';
import '../remote/local_vm_control.dart';
import '../remote/place_preview.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'cards_kit.dart';
import 'message_row.dart' show senderName;

final _slug = RegExp(r'^[A-Za-z0-9_-]+$');

String? _requestingBot(Conversation chat, Json message) {
  final sender = object(message['from']);
  return words(message, 'botId') ??
      words(sender, 'botId') ??
      (chat.room ? words(sender, 'id') : chat.id);
}

/// The connector card's state line, for its `status` and flags.
String connectorState(Json connector) {
  final label =
      words(connector, 'label') ?? words(connector, 'slug') ?? tr('앱', 'App');
  if (flag(connector, 'dismissed')) {
    return tr('$label 연결은 나중에 하기로 했어요.', 'You chose to connect $label later.');
  }
  return switch (field(connector, 'status')) {
    'authorizing' => tr(
      '$label 로그인을 기다리고 있어요. 브라우저에서 마무리해 주세요.',
      'Waiting for you to sign in to $label. Finish in your browser.',
    ),
    'connected' when flag(connector, 'resumed') => tr(
      '$label에 연결했어요. 이어서 진행하고 있어요.',
      'Connected to $label. Picking up where it left off.',
    ),
    'connected' => tr(
      '$label에 연결했어요. 계속하려면 메시지를 보내 주세요.',
      'Connected to $label. Send a message to continue.',
    ),
    'failed' => tr('$label에 연결하지 못했어요.', "Couldn't connect to $label."),
    _ => tr('이 작업을 하려면 $label 연결이 필요해요.', 'Connect $label to do this.'),
  };
}

/// "Connect an app" card: authorize opens the provider's sign-in page.
class ConnectorCard extends StatefulWidget {
  const ConnectorCard({
    super.key,
    required this.store,
    required this.chat,
    required this.message,
    required this.connector,
  });

  final Workspace store;
  final Conversation chat;
  final Json message;
  final Json connector;

  @override
  State<ConnectorCard> createState() => _ConnectorCardState();
}

class _ConnectorCardState extends State<ConnectorCard> with CardAction {
  Future<void> _authorize() async {
    final slug = field(widget.connector, 'slug') ?? '';
    if (!_slug.hasMatch(slug)) {
      throw FormatException(
        tr('연결할 앱을 확인할 수 없어요.', "Couldn't tell which app to connect."),
      );
    }
    final api = widget.store.api ?? (throw const ApiError(401));
    final alias = words(widget.connector, 'alias');
    final result = await api.call(
      'POST',
      '/api/connectors/$slug/authorize',
      body: alias == null ? null : {'alias': alias},
    );
    final url = safeLink(field(result, 'url'));
    if (url == null) {
      throw FormatException(
        tr(
          '컴퓨터가 올바른 로그인 주소를 보내지 않았어요.',
          "Your computer didn't send a valid sign-in link.",
        ),
      );
    }
    if (mounted) await openLink(context, url);
    await widget.store.reload(widget.chat).catchError((Object _) {});
  }

  @override
  Widget build(BuildContext context) {
    final connector = widget.connector;
    final status = field(connector, 'status');
    final dismissed = flag(connector, 'dismissed');
    final label =
        words(connector, 'label') ?? words(connector, 'slug') ?? tr('앱', 'App');
    final from = words(object(widget.message['from']), 'name');
    final live = widget.store.connected && !sending && !dismissed;
    final action = switch (status) {
      'connected' => null,
      'authorizing' => tr('다시 열기', 'Reopen'),
      'failed' => tr('다시 시도', 'Retry'),
      _ => tr('연결하기', 'Connect'),
    };
    final tone = switch (status) {
      'failed' => cardRed,
      'connected' => moss,
      _ when dismissed => Theme.of(context).colorScheme.outline,
      _ => cardAmber,
    };
    return CardFrame(
      request: true,
      icon: status == 'connected' ? Icons.link : Icons.extension_outlined,
      label: status == 'connected'
          ? tr('앱 연결됨', 'App connected')
          : tr('앱 연결 필요', 'App connection needed'),
      tone: tone,
      children: [
        CardTitle(label),
        if (words(connector, 'description') case final description?)
          Text(description),
        CardNote(
          connectorState(connector),
          centered: true,
          icon: switch (status) {
            'connected' => Icons.check_circle_outline,
            'failed' => Icons.error_outline,
            'authorizing' => Icons.hourglass_top,
            _ => Icons.info_outline,
          },
          color: status == 'failed' ? cardRed : null,
        ),
        if (status == 'failed' && words(connector, 'error') != null)
          CardNote(words(connector, 'error')!, color: cardRed),
        if (from != null) CardNote(tr('$from이(가) 요청했어요', 'Requested by $from')),
        if (action != null && !dismissed) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              FilledButton.icon(
                onPressed: live ? () => act(_authorize) : null,
                icon: sending
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.open_in_new),
                label: Text(action),
              ),
            ],
          ),
          if (!widget.store.connected)
            CardNote(
              tr(
                '컴퓨터와 다시 연결되면 연결할 수 있어요.',
                'You can connect once your computer is back online.',
              ),
              icon: Icons.cloud_off_outlined,
            ),
        ],
      ],
    );
  }
}

/// The secret card's state line. A secret's value is never on the wire.
String secretState(Json secret, {bool phone = false}) {
  if (flag(secret, 'superseded')) {
    return tr('새 요청으로 바뀌었어요.', 'A newer request took its place.');
  }
  if (flag(secret, 'dismissed')) {
    return tr('입력하지 않기로 했어요.', 'You chose not to enter it.');
  }
  if (flag(secret, 'stopped')) {
    return tr('작업이 멈춰서 닫혔어요.', 'Closed because the task stopped.');
  }
  if (flag(secret, 'provided')) {
    return flag(secret, 'resumed')
        ? tr(
            '안전하게 저장하고 이어서 진행하고 있어요.',
            'Saved securely. Picking up where it left off.',
          )
        : tr('안전하게 저장했어요.', 'Saved securely.');
  }
  return phone
      ? tr(
          '입력한 값은 이 컴퓨터만 열 수 있게 암호화해서 보내요. 휴대폰에는 남지 않아요.',
          "It's encrypted so only this computer can read it. Nothing is kept on your phone.",
        )
      : tr(
          '이 연결에서는 컴퓨터에서 입력해 주세요. 휴대폰에서 입력하려면 컴퓨터의 새 QR로 다시 연결해 주세요.',
          'On this connection, enter it on your computer. To enter it here, reconnect with a new QR code from your computer.',
        );
}

bool secretOpen(Json secret) =>
    !flag(secret, 'provided') &&
    !flag(secret, 'dismissed') &&
    !flag(secret, 'superseded') &&
    !flag(secret, 'stopped');

/// A credential request. With a pinned computer key and a private route the
/// value is sealed on the phone (HPKE) so only that computer can open it.
class SecretCard extends StatefulWidget {
  const SecretCard({
    super.key,
    required this.store,
    required this.chat,
    required this.message,
    required this.secret,
  });

  final Workspace store;
  final Conversation chat;
  final Json message;
  final Json secret;

  @override
  State<SecretCard> createState() => _SecretCardState();
}

typedef _SecretRequest = ({
  MausApi? api,
  String? bot,
  String thread,
  String? message,
  String? recipient,
  String? device,
  String? target,
  String? request,
});

class _SecretCardState extends State<SecretCard> with CardAction {
  final _field = TextEditingController();
  bool _hidden = true;

  /// The exact envelope of an interrupted send, so a retry cannot write twice.
  Json? _sealed;
  Json? _settled;
  late _SecretRequest _scope;

  _SecretRequest get _requestScope => (
    api: widget.store.api,
    bot: _requestingBot(widget.chat, widget.message),
    thread: widget.chat.thread,
    message: words(widget.message, 'id'),
    recipient: widget.store.current?.secretKey,
    device: widget.store.current?.deviceId,
    target: words(widget.secret, 'target'),
    request: words(widget.secret, 'requestKey'),
  );

  @override
  void initState() {
    super.initState();
    _scope = _requestScope;
  }

  @override
  void didUpdateWidget(covariant SecretCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final scope = _requestScope;
    if (_scope != scope ||
        (secretOpen(oldWidget.secret) && !secretOpen(widget.secret))) {
      _scope = scope;
      _sealed = null;
      _settled = null;
      _hidden = true;
      _field.clear();
    }
  }

  @override
  void dispose() {
    _sealed = null;
    _field.dispose();
    super.dispose();
  }

  Future<void> _send({required bool dismiss}) async {
    final scope = _requestScope;
    final store = widget.store;
    final chat = widget.chat;
    final (
      :api,
      :bot,
      :thread,
      :message,
      :recipient,
      :device,
      :target,
      :request,
    ) = scope;
    if (scope != _scope ||
        store.current?.canEnterSecrets != true ||
        api == null ||
        bot == null ||
        message == null ||
        recipient == null ||
        device == null ||
        target == null ||
        request == null) {
      throw FormatException(
        tr(
          '이 연결에서는 보안 정보를 보낼 수 없어요.',
          "Secure info can't be sent on this connection.",
        ),
      );
    }
    final Json body;
    if (dismiss) {
      _sealed = null;
      _field.clear();
      body = {'threadId': thread};
    } else if (_sealed case final pending?) {
      body = pending;
    } else {
      final value = _field.text;
      if (value.trim().isEmpty) {
        throw FormatException(tr('값을 입력해 주세요.', 'Enter a value first.'));
      }
      _hidden = true;
      final sealed = await sealSecret(
        recipient: recipient,
        value: value,
        deviceId: device,
        botId: bot,
        threadId: thread,
        messageId: message,
        target: target,
        requestKey: request,
      );
      if (!mounted || _requestScope != scope || !secretOpen(widget.secret)) {
        return;
      }
      _field.clear();
      body = _sealed = {
        'version': 1,
        'threadId': thread,
        'keyId': sealed.keyId,
        'deviceId': device,
        'target': target,
        'requestKey': request,
        'encapsulatedKey': sealed.encapsulatedKey,
        'ciphertext': sealed.ciphertext,
      };
    }
    final result = await api.call(
      'POST',
      '/api/bots/${routeId(bot)}/secret-cards/${routeId(message)}/${dismiss ? 'dismiss' : 'provide'}',
      body: body,
    );
    if (!mounted || _requestScope != scope) return;
    final outcome = dismiss ? 'dismissed' : 'provided';
    if (flag(result, outcome)) {
      setState(() {
        _sealed = null;
        _settled = {outcome: true, 'resumed': flag(result, 'resumed')};
      });
    }
    await store.reload(chat).catchError((Object _) {});
  }

  @override
  Widget build(BuildContext context) {
    final pending = widget.secret;
    final settled = _settled;
    final secret = settled != null && secretOpen(pending)
        ? {...pending, ...settled}
        : pending;
    final open = secretOpen(secret);
    final phone =
        widget.store.current?.canEnterSecrets == true &&
        _scope.bot != null &&
        _scope.message != null &&
        _scope.target != null &&
        _scope.request != null;
    final live = open && phone && widget.store.connected && !sending;
    final help = safeLink(field(secret, 'helpUrl'));
    final error = words(secret, 'error');
    return CardFrame(
      request: true,
      icon: Icons.key_outlined,
      label: open
          ? tr('보안 정보 필요', 'Secure info needed')
          : tr('보안 정보', 'Secure info'),
      tone: open ? cardAmber : Theme.of(context).colorScheme.outline,
      children: [
        CardTitle(
          words(secret, 'label') ??
              words(secret, 'target') ??
              tr('보안 정보', 'Secure info'),
        ),
        if (words(secret, 'description') case final description?)
          Text(description),
        CardNote(
          secretState(secret, phone: phone),
          centered: true,
          icon: open
              ? (phone ? Icons.lock_outline : Icons.computer)
              : Icons.lock_outline,
        ),
        if (error != null)
          CardNote(error, icon: Icons.error_outline, color: cardRed),
        if (open && phone) ...[
          TextField(
            controller: _field,
            enabled: live && _sealed == null,
            obscureText: _hidden,
            autocorrect: false,
            enableSuggestions: false,
            autofillHints: null,
            enableIMEPersonalizedLearning: false,
            keyboardType: TextInputType.visiblePassword,
            decoration: InputDecoration(
              hintText: _sealed != null
                  ? tr(
                      '암호화한 값을 다시 보낼 준비가 됐어요',
                      'Encrypted and ready to send again',
                    )
                  : words(secret, 'placeholder') ??
                        tr('값 붙여넣기', 'Paste it here'),
              suffixIcon: IconButton(
                tooltip: _hidden ? tr('보이기', 'Show') : tr('가리기', 'Hide'),
                icon: Icon(
                  _hidden
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                onPressed: live && _sealed == null
                    ? () => setState(() => _hidden = !_hidden)
                    : null,
              ),
            ),
          ),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 4,
            children: [
              TextButton(
                onPressed: live ? () => act(() => _send(dismiss: true)) : null,
                child: Text(tr('나중에', 'Later')),
              ),
              FilledButton.icon(
                onPressed: live ? () => act(() => _send(dismiss: false)) : null,
                icon: const Icon(Icons.lock_outline),
                label: Text(
                  _sealed != null
                      ? tr('다시 보내기', 'Send again')
                      : tr('안전하게 보내기', 'Send securely'),
                ),
              ),
            ],
          ),
        ],
        if (open && help != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => openLink(context, help),
              icon: const Icon(Icons.help_outline),
              label: Text(tr('어디서 찾나요?', 'Where do I find this?')),
            ),
          ),
      ],
    );
  }
}

/// The variations of the request used by connected computers.
Json? signInPayload(Json? message) => switch (field(message, 'kind')) {
  'sign-in' || 'signIn' || 'signin' =>
    object(message?['signIn']) ?? object(message?['signin']) ?? message,
  _ => object(message?['signIn']),
};

enum _SignInStatus {
  pending,
  superseded,
  answeredInChat,
  cancelled,
  stopped,
  expired,
  completed,
}

_SignInStatus _signInStatus(Json signIn) {
  bool any(List<String> keys) => keys.any((key) => flag(signIn, key));
  final status = field(signIn, 'status');
  if (any(['superseded']) || status == 'superseded') {
    return _SignInStatus.superseded;
  }
  if (any(['answeredInChat'])) return _SignInStatus.answeredInChat;
  if (any(['expired']) || status == 'expired') return _SignInStatus.expired;
  if (any(['cancelled', 'canceled', 'dismissed', 'declined']) ||
      const {
        'cancelled',
        'canceled',
        'dismissed',
        'declined',
      }.contains(status)) {
    return _SignInStatus.cancelled;
  }
  if (any(['done', 'completed', 'signedIn', 'provided']) ||
      const {'done', 'completed', 'signed-in', 'signedIn'}.contains(status)) {
    return _SignInStatus.completed;
  }
  if (any(['stopped']) || status == 'stopped') return _SignInStatus.stopped;
  return _SignInStatus.pending;
}

bool signInPending(Json signIn) =>
    _signInStatus(signIn) == _SignInStatus.pending;

/// The sign-in card's state line. The wire shape is read defensively.
String signInState(Json signIn) {
  final site = signInSite(signIn);
  final handoff = words(signIn, 'instruction') != null;
  final savedLogin = words(signIn, 'savedLogin');
  return switch (_signInStatus(signIn)) {
    _SignInStatus.pending => switch (field(signIn, 'place')) {
      'browser' =>
        handoff
            ? tr('봇의 브라우저에서 요청을 진행해 주세요.', "Finish this in the bot's browser.")
            : tr(
                '봇의 브라우저에서 $site에 로그인해 주세요.',
                "Sign in to $site in the bot's browser.",
              ),
      'vm' =>
        handoff
            ? tr('로컬 VM을 열어 요청을 진행해 주세요.', 'Open the local VM to finish this.')
            : tr(
                '로컬 VM을 열어 $site에 로그인해 주세요.',
                'Open the local VM to sign in to $site.',
              ),
      'cloud' =>
        handoff
            ? tr(
                '원격 컴퓨터를 열어 요청을 진행해 주세요.',
                'Open the remote computer to finish this.',
              )
            : tr(
                '원격 컴퓨터를 열어 $site에 로그인해 주세요.',
                'Open the remote computer to sign in to $site.',
              ),
      _ =>
        handoff
            ? tr('컴퓨터에서 요청을 진행해 주세요.', 'You can finish this on your computer.')
            : tr(
                '컴퓨터의 브라우저에서 $site에 로그인한 뒤 완료를 눌러 주세요.',
                "Sign in to $site in your computer's browser, then tap Done.",
              ),
    },
    _SignInStatus.superseded => tr(
      '새 요청으로 바뀌었어요.',
      'A newer request took its place.',
    ),
    _SignInStatus.answeredInChat => tr('대화에서 답했어요.', 'Answered in the chat.'),
    _SignInStatus.cancelled =>
      handoff
          ? tr('요청을 건너뛰었어요.', 'You skipped this request.')
          : tr('$site 로그인을 취소했어요.', 'You canceled signing in to $site.'),
    _SignInStatus.stopped => tr(
      '작업이 멈춰서 닫혔어요.',
      'Closed because the task stopped.',
    ),
    _SignInStatus.expired => tr(
      '응답 시간이 지나 요청이 닫혔어요.',
      'This request closed because time ran out.',
    ),
    _SignInStatus.completed when savedLogin != null => tr(
      '$savedLogin 로그인 정보를 저장했어요.',
      'Saved the sign-in for $savedLogin.',
    ),
    _SignInStatus.completed when handoff => tr(
      '완료했다고 알렸어요.',
      "Told the bot it's done.",
    ),
    _SignInStatus.completed =>
      flag(signIn, 'resumed')
          ? tr(
              '$site에 로그인했어요. 이어서 진행하고 있어요.',
              'Signed in to $site. Picking up where it left off.',
            )
          : tr('$site에 로그인했어요.', "You're signed in to $site."),
  };
}

String signInSite(Json signIn) =>
    words(signIn, 'label') ??
    words(signIn, 'site') ??
    words(signIn, 'domain') ??
    safeLink(field(signIn, 'url'))?.host ??
    tr('웹사이트', 'the website');

/// A sign-in, as opposed to another step handed to the person: a site
/// sign-in, or a hand-off whose `need` is `sign_in`.
bool signInIsSignIn(Json signIn) =>
    words(signIn, 'instruction') == null || field(signIn, 'need') == 'sign_in';

/// The card's header while it waits, whatever has happened to it.
String signInHeader(Json signIn) => signInIsSignIn(signIn)
    ? tr('로그인이 필요해요', 'Sign-in needed')
    : tr('직접 해 주실 일이 있어요', 'Needs you to step in');

/// A settled card's folded title: the outcome first, then the site.
String signInSettledTitle(Json signIn) {
  final signingIn = signInIsSignIn(signIn);
  final outcome = switch (_signInStatus(signIn)) {
    _SignInStatus.pending => signInHeader(signIn),
    _SignInStatus.completed =>
      signingIn ? tr('로그인했어요', 'Signed in') : tr('완료했어요', 'Done'),
    _SignInStatus.cancelled =>
      signingIn
          ? tr('로그인을 취소했어요', 'Sign-in canceled')
          : tr('건너뛰었어요', 'Skipped'),
    _SignInStatus.expired => tr('시간이 지나 닫혔어요', 'Timed out'),
    _SignInStatus.stopped => tr('작업이 멈춰 닫혔어요', 'Closed when the task stopped'),
    _SignInStatus.superseded => tr('새 요청으로 바뀌었어요', 'Replaced by a newer one'),
    _SignInStatus.answeredInChat => tr('대화에서 답했어요', 'Answered in the chat'),
  };
  final site =
      words(signIn, 'label') ??
      words(signIn, 'site') ??
      words(signIn, 'domain') ??
      safeLink(field(signIn, 'url'))?.host;
  return site == null ? outcome : '$outcome · $site';
}

// Requests whose browser or desktop was opened from their card in this app
// session, by bot and request id. Memory only.
final _openedPlaces = <String>{};

/// Forgets which requests' places were opened, as a fresh app session would.
@visibleForTesting
void forgetOpenedSignInPlaces() => _openedPlaces.clear();

/// "Sign in to a website" card. Done and Cancel answer the bot from the
/// phone; a sign-in in the bot's own browser can be finished remotely. Until
/// that place is opened from the card, opening it is the main action; after,
/// Done is.
class SignInCard extends StatefulWidget {
  const SignInCard({
    super.key,
    required this.store,
    required this.chat,
    required this.message,
    required this.signIn,
  });

  final Workspace store;
  final Conversation chat;
  final Json message;
  final Json signIn;

  @override
  State<SignInCard> createState() => _SignInCardState();
}

class _SignInCardState extends State<SignInCard> with CardAction {
  ({MausApi api, Json fields})? _receipt;
  bool _viewing = false;

  String? get _botId => _requestingBot(widget.chat, widget.message);

  String? get _placeKey {
    final bot = _botId;
    final id = words(widget.message, 'id');
    return bot == null || id == null ? null : '$bot\n$id';
  }

  Future<void> _answer(String verb) async {
    final store = widget.store;
    final chat = widget.chat;
    final api = store.api ?? (throw const ApiError(401));
    final bot = _botId!;
    final id = words(widget.message, 'id')!;
    final result = await api.call(
      'POST',
      '/api/bots/${routeId(bot)}/sign-in-cards/${routeId(id)}/$verb',
      body: {'threadId': chat.thread},
    );
    final outcome = verb == 'done' ? 'done' : 'cancelled';
    if (mounted && identical(api, store.api) && flag(result, outcome)) {
      setState(
        () => _receipt = (
          api: api,
          fields: {outcome: true, 'resumed': flag(result, 'resumed')},
        ),
      );
    }
    if (identical(api, store.api)) {
      await store.reload(chat).catchError((Object _) {});
    }
  }

  /// Whether the request still waits on the person, as the chat knows it now:
  /// it may be answered from its open view, this card or elsewhere.
  bool _stillPending() {
    final store = widget.store;
    final receipt = _receipt;
    if (receipt != null && identical(receipt.api, store.api)) return false;
    var signIn = widget.signIn;
    final id = words(widget.message, 'id');
    if (store.active?.thread == widget.chat.thread) {
      for (final message in store.messages) {
        if (field(message, 'id') == id) {
          signIn = signInPayload(message) ?? signIn;
          break;
        }
      }
    }
    return signInPending(signIn);
  }

  Future<void> _openPlace(String place) async {
    final api = widget.store.api;
    final bot = _botId;
    if (api == null || bot == null || _viewing) return;
    final thread = widget.chat.thread;
    final title = tr(
      '${signInSite(widget.signIn)} 로그인',
      'Sign in to ${signInSite(widget.signIn)}',
    );
    final navigator = Navigator.of(context);
    setState(() {
      _viewing = true;
      if (_placeKey case final key?) _openedPlaces.add(key);
    });
    try {
      await navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => place == 'browser'
              ? BrowserViewPage(
                  api: api,
                  botId: bot,
                  threadId: thread,
                  title: title,
                  finish: words(widget.message, 'id') == null
                      ? null
                      : PlaceFinish(
                          label: signInIsSignIn(widget.signIn)
                              ? tr('로그인 다 했어요', "I'm signed in")
                              : tr('다 했어요', "I'm done"),
                          pending: _stillPending,
                          done: () => _answer('done'),
                          changes: widget.store,
                        ),
                )
              : LocalVmViewPage(
                  api: api,
                  botId: bot,
                  threadId: thread,
                  surface: place == 'vm'
                      ? DesktopSurface.localVm
                      : DesktopSurface.remote,
                ),
        ),
      );
    } finally {
      if (mounted) setState(() => _viewing = false);
    }
  }

  /// The place the bot works in, live; tapping it opens it too.
  Widget? _placeView(String place, String label, {required bool live}) {
    final api = widget.store.api;
    final bot = _botId;
    if (api == null || bot == null) return null;
    return PlacePreview(
      api: api,
      botId: bot,
      threadId: widget.chat.thread,
      place: switch (place) {
        'browser' => PreviewPlace.browser,
        'vm' => PreviewPlace.localVm,
        _ => PreviewPlace.remote,
      },
      label: label,
      enabled: live,
      paused: _viewing,
      onOpen: () => _openPlace(place),
    );
  }

  @override
  Widget build(BuildContext context) {
    final receipt = _receipt;
    final signIn =
        receipt != null &&
            identical(receipt.api, widget.store.api) &&
            signInPending(widget.signIn)
        ? {...widget.signIn, ...receipt.fields}
        : widget.signIn;
    final status = _signInStatus(signIn);
    final state = signInState(signIn);
    final open = status == _SignInStatus.pending;
    final targetKnown = _botId != null && words(widget.message, 'id') != null;
    final live = targetKnown && widget.store.connected && !sending;
    final place = field(signIn, 'place');
    final placeLabel = switch (place) {
      'browser' => tr('봇의 브라우저 열기', "Open the bot's browser"),
      'vm' => tr('로컬 VM 열기', 'Open the local VM'),
      'cloud' => tr('원격 컴퓨터 열기', 'Open the remote computer'),
      _ => null,
    };
    final preview = open && place != null && placeLabel != null
        ? _placeView(place, placeLabel, live: live)
        : null;
    // Opened once from this card, the place steps back and Done leads.
    final visited = _openedPlaces.contains(_placeKey);
    final openPlace = place != null && placeLabel != null
        ? (
            onPressed: live && widget.store.api != null
                ? () => _openPlace(place)
                : null,
            icon: Icon(
              place == 'browser'
                  ? Icons.open_in_browser
                  : Icons.desktop_windows_outlined,
            ),
            label: Text(placeLabel),
          )
        : null;
    final instruction = words(signIn, 'instruction');
    final doneLabel = Text(
      instruction == null ? tr('로그인 완료', 'Done') : tr('완료', 'Done'),
    );
    final done = live ? () => act(() => _answer('done')) : null;
    final error = words(signIn, 'error');
    final resumed = flag(signIn, 'resumed');
    final stopped =
        flag(signIn, 'stopped') || field(signIn, 'status') == 'stopped';
    final answered = const {
      _SignInStatus.completed,
      _SignInStatus.cancelled,
      _SignInStatus.expired,
    }.contains(status);
    final waiting =
        answered &&
        signIn.containsKey('resumed') &&
        !resumed &&
        !stopped &&
        error == null;
    final title = CardTitle(
      instruction ??
          tr('${signInSite(signIn)} 로그인', 'Sign in to ${signInSite(signIn)}'),
    );
    final description = words(signIn, 'description') ?? words(signIn, 'reason');
    final waitingNote = waiting
        ? CardNote(
            tr('작업이 이어지기를 기다리고 있어요.', 'Waiting for the task to continue.'),
            icon: Icons.schedule,
          )
        : null;
    final stoppedNote = answered && stopped
        ? CardNote(
            tr('이전에 진행하던 작업은 멈췄어요.', 'The task it was working on has stopped.'),
            icon: Icons.stop_circle_outlined,
          )
        : null;
    // Answered, it folds to its outcome; a failed answer stays open to retry.
    if (!open && error == null) {
      return SettledCard(
        title: signInSettledTitle(signIn),
        detail: senderName(widget.message, widget.chat, widget.store),
        positive: switch (status) {
          _SignInStatus.completed => true,
          _SignInStatus.cancelled => false,
          _ => null,
        },
        note: waitingNote ?? stoppedNote,
        children: [
          title,
          if (description != null) Text(description),
          CardNote(state, icon: Icons.info_outline),
        ],
      );
    }
    return CardFrame(
      request: true,
      icon: Icons.login,
      label: signInHeader(signIn),
      tone: open ? cardAmber : Theme.of(context).colorScheme.outline,
      children: [
        title,
        if (description != null) Text(description),
        CardNote(
          state,
          centered: true,
          icon: open ? Icons.computer : Icons.check_circle_outline,
        ),
        if (open)
          CardNote(
            tr('비밀번호는 채팅에 쓰지 마세요.', "Don't type passwords in the chat."),
            icon: Icons.lock_outline,
          ),
        if (error != null)
          CardNote(error, icon: Icons.error_outline, color: cardRed),
        ?waitingNote,
        ?stoppedNote,
        ?preview,
        if (open && targetKnown)
          Wrap(
            spacing: 8,
            runSpacing: 4,
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                onPressed: live ? () => act(() => _answer('cancel')) : null,
                child: Text(
                  instruction == null ? tr('취소', 'Cancel') : tr('건너뛰기', 'Skip'),
                ),
              ),
              if (openPlace != null && !visited) ...[
                OutlinedButton.icon(
                  onPressed: done,
                  icon: const Icon(Icons.check),
                  label: doneLabel,
                ),
                FilledButton.icon(
                  onPressed: openPlace.onPressed,
                  icon: openPlace.icon,
                  label: openPlace.label,
                ),
              ] else ...[
                if (openPlace != null)
                  OutlinedButton.icon(
                    onPressed: openPlace.onPressed,
                    icon: openPlace.icon,
                    label: openPlace.label,
                  ),
                FilledButton.icon(
                  onPressed: done,
                  icon: const Icon(Icons.check),
                  label: doneLabel,
                ),
              ],
            ],
          ),
        if (!resumed &&
            !stopped &&
            error != null &&
            (status == _SignInStatus.completed ||
                status == _SignInStatus.cancelled))
          TextButton.icon(
            onPressed: live
                ? () => act(
                    () => _answer(
                      status == _SignInStatus.completed ? 'done' : 'cancel',
                    ),
                  )
                : null,
            icon: const Icon(Icons.refresh),
            label: Text(tr('다시 시도', 'Retry')),
          ),
      ],
    );
  }
}
