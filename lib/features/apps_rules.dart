import '../app_language.dart';
import '../protocol.dart';

/// GET /api/connectors/catalog.
class ConnectorCatalog {
  const ConnectorCatalog({
    required this.configured,
    required this.mode,
    required this.cards,
  });
  final bool configured;

  /// managed | self-hosted | unavailable.
  final String mode;
  final List<ConnectorCard> cards;

  static ConnectorCatalog read(Json data) => ConnectorCatalog(
    configured: data['configured'] == true,
    mode: field(data, 'mode') ?? 'unavailable',
    cards: [
      for (final row in objects(data['cards']))
        if ((field(row, 'slug'), field(row, 'label')) case (
          final slug?,
          final label?,
        ) when connectorSlugSafe(slug))
          (slug: slug, label: label, blurb: field(row, 'blurb') ?? ''),
    ],
  );
}

typedef ConnectorCard = ({String slug, String label, String blurb});

typedef ConnectorAccount = ({String id, String? alias, String status});

class ConnectorStatus {
  const ConnectorStatus({
    required this.connected,
    required this.pending,
    required this.accounts,
  });
  final bool connected;
  final bool pending;
  final List<ConnectorAccount> accounts;

  static ConnectorStatus read(Json row) => ConnectorStatus(
    connected: row['connected'] == true,
    pending: row['pending'] == true,
    accounts: [
      for (final account in objects(row['accounts']))
        if (field(account, 'id') case final id?)
          (
            id: id,
            alias: trimmedAlias(field(account, 'alias')),
            status: field(account, 'status') ?? '',
          ),
    ],
  );
}

/// The connection inventory. A computer that could not read its credential
/// store says "unavailable"; that answer never erases what was known.
typedef Inventory = ({Map<String, ConnectorStatus>? statuses, bool unreadable});

Inventory acceptInventory(Inventory previous, Json response) {
  if (field(response, 'credentialStore') == 'unavailable') {
    return (statuses: previous.statuses, unreadable: true);
  }
  final services = object(response['services']) ?? const {};
  return (
    statuses: {
      for (final MapEntry(:key, :value) in services.entries)
        if (object(value) case final row?) key: ConnectorStatus.read(row),
    },
    unreadable: false,
  );
}

const maxAccountsPerConnector = 5;
const maxAliasLength = 64;
String get primaryAccountLabel => tr('기본 계정', 'Main account');

bool connectorSlugSafe(String slug) =>
    RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(slug);

String? trimmedAlias(String? input) {
  final value = input?.trim();
  return value == null || value.isEmpty ? null : value;
}

String? additionalAccountAlias(String input) {
  final value = trimmedAlias(input);
  return value == null || value.length <= maxAliasLength
      ? value
      : value.substring(0, maxAliasLength);
}

bool canAddAnotherAccount(List<ConnectorAccount> accounts) =>
    accounts.length < maxAccountsPerConnector;

String accountName(ConnectorAccount account) =>
    account.alias ?? primaryAccountLabel;

bool accountActive(ConnectorAccount account) =>
    account.status.trim().toUpperCase() == 'ACTIVE';

/// The provider's status word: common ones in Korean, the rest made readable.
String accountStatusLabel(String status) =>
    switch (status.trim().toUpperCase()) {
      'ACTIVE' => tr('사용 중', 'Active'),
      'INITIATED' || 'INITIALIZING' || 'PENDING' => tr('연결 중', 'Connecting'),
      'EXPIRED' => tr('만료됨', 'Expired'),
      'FAILED' => tr('실패', 'Failed'),
      'INACTIVE' || 'DISABLED' => tr('꺼짐', 'Off'),
      '' => tr('알 수 없음', 'Unknown'),
      _ =>
        status
            .replaceAll('_', ' ')
            .split(' ')
            .map(
              (word) => word.isEmpty
                  ? word
                  : word[0].toUpperCase() + word.substring(1).toLowerCase(),
            )
            .join(' '),
    };

/// The managed service cannot sign in to X, so those cards stay closed.
bool connectUnavailable(String mode, String slug) =>
    mode == 'managed' && const ['twitter', 'x'].contains(slug.toLowerCase());

bool showSetupNotice(ConnectorCatalog? catalog, bool unreadable) =>
    catalog?.configured == false && !unreadable;

List<ConnectorCard> filterCards(List<ConnectorCard> cards, String query) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return cards;
  return cards
      .where(
        (card) =>
            card.label.toLowerCase().contains(needle) ||
            card.slug.toLowerCase().contains(needle),
      )
      .toList();
}

/// What a bot may do with an app: 'on', 'read' or 'off'. Explicit scopes win;
/// then a per-app tool list; then the bot's all-apps switch.
String botAccess(Json bot, String slug) {
  final scopes = object(bot['connectorScopes']);
  if (scopes != null) {
    return switch (field(object(scopes['apps']), slug)) {
      'read' => 'read',
      'write' => 'on',
      _ => 'off',
    };
  }
  final tools = object(bot['connectorTools']);
  if (tools != null) return tools.containsKey(slug) ? 'on' : 'off';
  return bot['composio'] == false ? 'off' : 'on';
}

String accessLabel(String access) => switch (access) {
  'on' => tr('켜짐', 'On'),
  'read' => tr('읽기 전용', 'Read only'),
  _ => tr('꺼짐', 'Off'),
};
