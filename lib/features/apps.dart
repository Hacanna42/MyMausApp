import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'apps_rules.dart';
import 'profile_ui.dart';

/// Apps the computer's bots can use (Gmail, Calendar, Slack…): what is
/// connected, which bots may reach each one, and connecting another account
/// through the browser. Credentials stay on the computer.
class ConnectedAppsPage extends StatefulWidget {
  const ConnectedAppsPage({
    super.key,
    required this.store,
    this.botId,
    this.api,
    this.openUrl,
  });
  final Workspace store;
  final String? botId;

  /// Replace the store's client and the browser in tests.
  final MausApi? api;
  final Future<bool> Function(Uri url)? openUrl;

  @override
  State<ConnectedAppsPage> createState() => _ConnectedAppsPageState();
}

class _ConnectedAppsPageState extends State<ConnectedAppsPage>
    with WidgetsBindingObserver {
  final search = TextEditingController();
  ConnectorCatalog? catalog;
  Inventory inventory = (statuses: null, unreadable: false);
  String? error;
  bool forbidden = false;
  bool loading = true;
  bool refreshing = false;
  bool _wentAway = false;
  bool _completeInventory = true;
  final connecting = <String>{};
  MausApi? _loadedFrom;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    search.addListener(() => setState(() {}));
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    search.dispose();
    super.dispose();
  }

  /// Coming back from the browser after signing in: check again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _wentAway = true;
    if (state == AppLifecycleState.resumed && _wentAway) {
      _wentAway = false;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    if (refreshing) return;
    setState(() => refreshing = true);
    try {
      final api = requireApi(widget.store, widget.api);
      final [cards, connected] = await Future.wait([
        api.call('GET', '/api/connectors/catalog'),
        api.call('GET', '/api/connectors/connected'),
      ]);
      if (!mounted || !identical(widget.api ?? widget.store.api, api)) return;
      setState(() {
        final previous = identical(_loadedFrom, api)
            ? inventory
            : (statuses: null, unreadable: false);
        _loadedFrom = api;
        catalog = ConnectorCatalog.read(cards);
        inventory = acceptInventory(previous, connected);
        _completeInventory = connected['inventoryComplete'] != false;
        error = null;
        forbidden = false;
      });
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        forbidden = isForbidden(failure);
        error = featureFailure(
          failure,
          forbidden: tr(
            '이 연결에서는 연결된 앱을 볼 권한이 없어요. 컴퓨터의 OpenMausBot에서 이 휴대폰의 권한을 확인해 주세요.',
            'This connection can\'t view connected apps. Check this phone\'s permissions in OpenMausBot on the computer.',
          ),
          missing: tr(
            '이 컴퓨터의 OpenMausBot 버전은 휴대폰에서 연결된 앱을 보여 주지 않아요. 컴퓨터 앱을 업데이트해 주세요.',
            'This computer\'s OpenMausBot version doesn\'t show connected apps on phones. Update the app on the computer.',
          ),
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          loading = false;
          refreshing = false;
        });
      }
    }
  }

  Future<void> _connect(ConnectorCard card, {String? alias}) async {
    if (connecting.contains(card.slug) || !connectorSlugSafe(card.slug)) return;
    setState(() => connecting.add(card.slug));
    try {
      final result = await requireApi(widget.store, widget.api).call(
        'POST',
        '/api/connectors/${card.slug}/authorize',
        body: {'alias': ?trimmedAlias(alias)},
      );
      final url = Uri.tryParse(field(result, 'url') ?? '');
      if (url == null || url.scheme != 'https' || url.host.isEmpty) {
        throw FormatException(
          tr(
            '컴퓨터가 보낸 로그인 주소가 올바르지 않아요.',
            'The sign-in link from the computer isn\'t valid.',
          ),
        );
      }
      final open =
          widget.openUrl ??
          (Uri target) =>
              launchUrl(target, mode: LaunchMode.externalApplication);
      final opened = await open(url).catchError((Object _) => false);
      if (!opened && mounted) {
        notice(
          context,
          tr(
            '브라우저를 열 수 없어요. 휴대폰의 브라우저 설정을 확인한 뒤 다시 시도해 주세요.',
            'Can\'t open the browser. Check your phone\'s browser settings and try again.',
          ),
        );
      }
    } catch (failure) {
      if (mounted) {
        final reason = featureFailure(
          failure,
          forbidden: tr(
            '이 연결에서는 앱을 연결할 권한이 없어요.',
            'This connection can\'t connect apps.',
          ),
          missing: tr(
            '이 컴퓨터에서는 이 앱을 연결할 수 없어요.',
            'This app can\'t be connected on this computer.',
          ),
        );
        notice(
          context,
          tr(
            '${card.label} 연결을 시작하지 못했어요. $reason',
            'Couldn\'t start connecting ${card.label}. $reason',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => connecting.remove(card.slug));
    }
  }

  Future<void> _addAccount(ConnectorCard card) async {
    String? value;
    final alias = await showDialog<String>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, redraw) {
          return AlertDialog(
            title: Text(tr('계정 이름', 'Account name')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  autofocus: true,
                  maxLength: maxAliasLength,
                  onChanged: (text) => redraw(() {
                    value = additionalAccountAlias(text);
                  }),
                  decoration: InputDecoration(
                    labelText: tr(
                      '예: 회사, 개인, 고객사',
                      'e.g. Work, Personal, Client',
                    ),
                  ),
                ),
                Text(
                  tr(
                    '이름을 붙여 두면 봇이 어느 ${card.label} 계정을 쓸지 분명해져요.',
                    'A name makes it clear which ${card.label} account the bot should use.',
                  ),
                  style: quiet,
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: Text(tr('취소', 'Cancel')),
              ),
              FilledButton(
                onPressed: value == null
                    ? null
                    : () => Navigator.pop(dialog, value),
                child: Text(tr('계속', 'Continue')),
              ),
            ],
          );
        },
      ),
    );
    if (alias != null && mounted) await _connect(card, alias: alias);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: Text(
          widget.botId == null
              ? tr('연결된 앱', 'Connected apps')
              : tr('봇의 앱 접근', 'Bot\'s app access'),
        ),
        actions: [
          IconButton(
            tooltip: refreshing
                ? tr('새로 고치는 중…', 'Refreshing…')
                : tr('새로 고침', 'Refresh'),
            onPressed: refreshing ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(18, 6, 18, 30),
                children: _body(),
              ),
            ),
    ),
  );

  List<Widget> _body() {
    if (_loadedFrom != null &&
        !identical(_loadedFrom, widget.api ?? widget.store.api)) {
      return [
        StateMessage(
          icon: Icons.devices_outlined,
          text: tr('연결된 컴퓨터가 바뀌었어요.', 'The connected computer changed.'),
          action: widget.botId == null ? tr('새로 고침', 'Refresh') : null,
          onAction: widget.botId == null ? _load : null,
        ),
      ];
    }
    final catalog = this.catalog;
    if (catalog == null) {
      return [
        StateMessage(
          icon: forbidden ? Icons.lock_outline : Icons.cloud_off_outlined,
          text:
              error ??
              tr('연결된 앱을 불러오지 못했어요.', 'Couldn\'t load connected apps.'),
          action: forbidden ? null : tr('다시 시도', 'Retry'),
          onAction: forbidden ? null : _load,
        ),
      ];
    }
    if (widget.botId != null) return _botAccessBody(catalog);
    final statuses = inventory.statuses;
    final cards = filterCards(catalog.cards, search.text);
    bool isConnected(ConnectorCard card) {
      final status = statuses?[card.slug];
      return status != null &&
          (status.connected || status.pending || status.accounts.isNotEmpty);
    }

    final connected = cards.where(isConnected).toList();
    final others = cards.where((card) => !isConnected(card)).toList();
    return [
      TextField(
        controller: search,
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.search),
          hintText: tr('앱 검색', 'Search apps'),
          suffixIcon: search.text.isEmpty
              ? null
              : IconButton(
                  tooltip: tr('지우기', 'Clear'),
                  onPressed: search.clear,
                  icon: const Icon(Icons.close),
                ),
        ),
      ),
      const SizedBox(height: 14),
      if (error != null)
        FormSection(children: [NoteLine(error!, icon: Icons.info_outline)]),
      if (inventory.unreadable)
        FormSection(
          children: [
            NoteLine(
              statuses == null
                  ? tr(
                      '컴퓨터가 앱 계정 정보를 열지 못했어요. 연결 상태를 아직 알 수 없어요. 컴퓨터의 OpenMausBot을 확인해 주세요.',
                      'The computer couldn\'t open its app account info, so connection status is unknown for now. Check OpenMausBot on the computer.',
                    )
                  : tr(
                      '계정을 다시 확인하지 못했어요. 마지막으로 확인한 연결 상태를 보여 드려요.',
                      'Couldn\'t check the accounts again. Showing the last known status.',
                    ),
              icon: Icons.warning_amber_outlined,
            ),
          ],
        ),
      if (showSetupNotice(catalog, inventory.unreadable))
        FormSection(
          title: tr(
            '연결된 앱을 쓰려면 설정이 필요해요',
            'Connected apps need setting up first',
          ),
          children: [
            NoteLine(
              tr(
                '컴퓨터의 OpenMausBot 설정에서 연결된 앱을 켜 주세요. 설정한 뒤 여기서 앱을 연결할 수 있어요.',
                'Turn on connected apps in OpenMausBot settings on the computer. Then you can connect apps here.',
              ),
              icon: Icons.settings_outlined,
            ),
          ],
        ),
      if (catalog.cards.isEmpty)
        StateMessage(
          icon: Icons.apps_outlined,
          text: tr(
            '이 컴퓨터에서 연결할 수 있는 앱이 없어요.',
            'No apps can be connected on this computer.',
          ),
        )
      else if (cards.isEmpty)
        StateMessage(
          icon: Icons.search_off,
          text: tr('검색과 일치하는 앱이 없어요.', 'No apps match your search.'),
        )
      else ...[
        FormSection(
          title: tr('연결된 앱', 'Connected apps'),
          children: connected.isEmpty
              ? [
                  NoteLine(
                    statuses == null
                        ? tr(
                            '연결 상태를 확인할 수 없어요.',
                            'Can\'t check connection status.',
                          )
                        : search.text.trim().isEmpty
                        ? tr(
                            '아직 연결된 앱이 없어요. 아래에서 앱을 골라 연결해 보세요.',
                            'No apps connected yet. Pick one below to connect it.',
                          )
                        : tr(
                            '검색과 일치하는 연결된 앱이 없어요.',
                            'No connected apps match your search.',
                          ),
                  ),
                ]
              : [for (final card in connected) _card(catalog, card)],
        ),
        if (others.isNotEmpty)
          FormSection(
            title: tr('더 연결할 수 있는 앱', 'More apps to connect'),
            children: [for (final card in others) _card(catalog, card)],
          ),
      ],
      Padding(
        padding: const EdgeInsets.fromLTRB(6, 0, 6, 0),
        child: Text(
          [
            tr(
              '앱 로그인은 브라우저에서 하고, 계정 정보는 컴퓨터에만 저장돼요.',
              'You sign in to apps in the browser, and account info stays only on the computer.',
            ),
            if (catalog.mode == 'managed')
              tr(
                'OpenMausBot이 관리하는 연결 서비스를 쓰고 있어요.',
                'You\'re using the connection service run by OpenMausBot.',
              ),
            tr(
              '봇별 접근과 연결 해제는 컴퓨터의 OpenMausBot에서 바꿀 수 있어요.',
              'Change per-bot access or disconnect apps in OpenMausBot on the computer.',
            ),
          ].join(' '),
          style: quiet,
        ),
      ),
    ];
  }

  List<Widget> _botAccessBody(ConnectorCatalog catalog) {
    final bot = widget.store.bots[widget.botId];
    if (bot == null) {
      return [
        StateMessage(
          icon: Icons.person_off_outlined,
          text: tr('이 봇을 찾을 수 없어요.', 'Can\'t find this bot.'),
        ),
      ];
    }
    if (inventory.unreadable || inventory.statuses == null) {
      return [
        StateMessage(
          icon: Icons.cloud_off_outlined,
          text: tr(
            '앱 연결 상태를 확인할 수 없어요.',
            'Can\'t check app connection status.',
          ),
          action: tr('다시 시도', 'Retry'),
          onAction: _load,
        ),
      ];
    }
    final connected = catalog.cards.where((card) {
      final status = inventory.statuses?[card.slug];
      return status?.connected == true ||
          status?.accounts.any(accountActive) == true;
    });
    return [
      FormSection(
        title: field(bot, 'name') ?? tr('봇', 'Bot'),
        footer: tr(
          '앱 접근 권한은 컴퓨터의 OpenMausBot에서 바꿀 수 있어요.',
          'Change app access in OpenMausBot on the computer.',
        ),
        children: [
          if (!_completeInventory)
            NoteLine(
              tr(
                '일부 앱의 연결 상태를 확인하지 못했어요.',
                'Couldn\'t check the status of some apps.',
              ),
            )
          else if (connected.isEmpty)
            NoteLine(
              tr('컴퓨터에 연결된 앱이 없어요.', 'No apps are connected on the computer.'),
            ),
          for (final card in connected)
            ListTile(
              leading: Icon(switch (botAccess(bot, card.slug)) {
                'on' => Icons.check_circle_outline,
                'read' => Icons.visibility_outlined,
                _ => Icons.block,
              }),
              title: Text(card.label),
              trailing: Text(accessLabel(botAccess(bot, card.slug))),
            ),
        ],
      ),
      if (catalog.configured)
        ListTile(
          leading: const Icon(Icons.add_link),
          title: Text(tr('연결된 앱 관리', 'Manage connected apps')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) =>
                  ConnectedAppsPage(store: widget.store, api: widget.api),
            ),
          ),
        ),
    ];
  }

  Widget _card(ConnectorCatalog catalog, ConnectorCard card) {
    final status = inventory.statuses?[card.slug];
    final known = inventory.statuses != null;
    final accounts = status?.accounts ?? const <ConnectorAccount>[];
    final pending = status?.pending == true;
    final linked = status != null && (status.connected || accounts.isNotEmpty);
    final busy = connecting.contains(card.slug);
    final blocked = connectUnavailable(catalog.mode, card.slug);
    final canConnect = catalog.configured && !busy && !blocked;
    final bots = widget.store.bots.values.toList()
      ..sort(
        (a, b) => (field(a, 'name') ?? '').compareTo(field(b, 'name') ?? ''),
      );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: const Color(0xffe7edd5),
                foregroundColor: ink,
                child: Text(
                  card.label.characters.firstOrNull ?? '·',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      card.label,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    if (card.blurb.isNotEmpty)
                      Text(
                        card.blurb,
                        style: quiet,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _StateLabel(
                !known
                    ? tr('알 수 없음', 'Unknown')
                    : pending
                    ? tr('연결 중', 'Connecting')
                    : linked
                    ? tr('연결됨', 'Connected')
                    : null,
                good: linked && !pending,
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (!known)
            Text(
              tr('연결 상태를 확인할 수 없어요.', 'Can\'t check connection status.'),
              style: quiet,
            )
          else if (!linked && !pending)
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                onPressed: canConnect ? () => _connect(card) : null,
                icon: busy
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.link),
                label: Text(
                  busy
                      ? tr('여는 중…', 'Opening…')
                      : tr('${card.label} 연결', 'Connect ${card.label}'),
                ),
              ),
            )
          else if (accounts.isEmpty)
            Text(
              tr(
                '이 컴퓨터는 계정 정보를 보내지 않아요.',
                'This computer doesn\'t send account info.',
              ),
              style: quiet,
            )
          else ...[
            for (final account in accounts)
              Padding(
                padding: const EdgeInsets.only(left: 48, bottom: 4),
                child: Row(
                  children: [
                    Icon(
                      accountActive(account)
                          ? Icons.check_circle_outline
                          : Icons.hourglass_empty,
                      size: 17,
                      color: accountActive(account) ? moss : Colors.grey,
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(accountName(account))),
                    Text(accountStatusLabel(account.status), style: quiet),
                  ],
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: canConnect && canAddAnotherAccount(accounts)
                    ? () => _addAccount(card)
                    : null,
                icon: const Icon(Icons.add),
                label: Text(
                  canAddAnotherAccount(accounts)
                      ? tr('다른 계정 연결', 'Connect another account')
                      : tr(
                          '계정은 $maxAccountsPerConnector개까지 연결할 수 있어요',
                          'You can connect up to $maxAccountsPerConnector accounts',
                        ),
                ),
              ),
            ),
          ],
          if (blocked)
            Text(
              tr(
                '관리형 연결 서비스에서는 이 앱을 연결할 수 없어요.',
                'This app can\'t be connected through the managed service.',
              ),
              style: quiet,
            ),
          if (linked && bots.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(tr('봇별 접근', 'Access by bot'), style: quiet),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final bot in bots)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    avatar: Icon(switch (botAccess(bot, card.slug)) {
                      'on' => Icons.check,
                      'read' => Icons.visibility_outlined,
                      _ => Icons.block,
                    }, size: 16),
                    label: Text(
                      '${field(bot, 'name') ?? tr('봇', 'Bot')} · ${accessLabel(botAccess(bot, card.slug))}',
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _StateLabel extends StatelessWidget {
  const _StateLabel(this.text, {required this.good});
  final String? text;
  final bool good;

  @override
  Widget build(BuildContext context) => text == null
      ? const SizedBox.shrink()
      : Text(
          text!,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: good ? moss : const Color(0xff5d6b63),
          ),
        );
}
