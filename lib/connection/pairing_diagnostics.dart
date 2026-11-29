import 'dart:convert';

import 'package:flutter/services.dart';

import '../app_language.dart';
import '../protocol.dart';

enum PairingStoreStatus { empty, readable, locked, unavailable }

enum SavedPairingStatus { ready, missingCredential, invalid }

enum PairingLoadIssue {
  locked,
  unreadable,
  missingCredential,
  invalidRecord,
  chooseConnection,
}

typedef SavedPairingCheck = ({
  String name,
  bool selected,
  SavedPairingStatus status,
});

/// Diagnostics keep only labels and statuses. The saved credentials and
/// addresses are never returned to the UI.
typedef PairingStoreCheck = ({
  PairingStoreStatus status,
  List<SavedPairingCheck> pairings,
});

const _noPairings = <SavedPairingCheck>[];

/// The identity a saved computer keeps across re-pairing: the key-derived
/// address of an encrypted pairing, or the address of a direct one. The
/// pairing protocol names no other computer id.
String computerId(Connection connection) => connection.origin.toString();

/// One decoded snapshot used by both startup and the redacted diagnostics.
class SavedPairings {
  const SavedPairings({
    required this.report,
    this.connections = const [],
    this.unreadable = const [],
    this.selected,
    this.selectedId,
    this.usedAt = const {},
    this.since,
    this.duplicates = const [],
  });

  final PairingStoreCheck report;

  /// One per computer: rows saved twice for the same [computerId] are folded
  /// into the one in use, or else the most recently used, at the first one's
  /// place in the list.
  final List<Connection> connections;
  final List<Object?> unreadable;
  final Connection? selected;

  /// The stored selection as written, even when no readable row matches it.
  final String? selectedId;

  /// When each computer was last used on this phone, by [computerId], in
  /// milliseconds since the epoch. Rows saved before this was kept have none.
  final Map<String, int> usedAt;

  /// When the phone started keeping [usedAt] for computers saved before it.
  final int? since;

  /// Rows folded into another for the same computer.
  final List<Connection> duplicates;

  PairingLoadIssue? get issue {
    if (report.status == PairingStoreStatus.locked) {
      return PairingLoadIssue.locked;
    }
    if (report.status == PairingStoreStatus.unavailable) {
      return PairingLoadIssue.unreadable;
    }
    if (selected != null) return null;
    if (report.pairings.any(
      (row) =>
          (row.selected || connections.isEmpty) &&
          row.status == SavedPairingStatus.missingCredential,
    )) {
      return PairingLoadIssue.missingCredential;
    }
    if (connections.isNotEmpty) return PairingLoadIssue.chooseConnection;
    return unreadable.isEmpty ? null : PairingLoadIssue.invalidRecord;
  }
}

Future<PairingStoreCheck> inspectPairingStore(
  Future<String?> Function() read,
) async => (await readSavedPairings(read)).report;

Future<SavedPairings> readSavedPairings(Future<String?> Function() read) async {
  SavedPairings empty(PairingStoreStatus status) =>
      SavedPairings(report: (status: status, pairings: _noPairings));
  try {
    final raw = await read();
    if (raw == null) return empty(PairingStoreStatus.empty);
    final config = object(jsonDecode(raw));
    final rows = config?['connections'];
    if (rows is! List) {
      return empty(PairingStoreStatus.unavailable);
    }
    final selected = field(config, 'selected');
    final pairings = <SavedPairingCheck>[];
    final connections = <Connection>[];
    final unreadable = <Object?>[];
    final usedAt = <String, int>{};
    final duplicates = <Connection>[];
    final places = <String, int>{};
    Connection? selectedConnection;
    for (final (index, value) in rows.indexed) {
      final row = object(value);
      final token = field(row, 'token');
      final connection = Connection.fromJson(value);
      if (connection == null) {
        unreadable.add(value);
      } else {
        final id = computerId(connection);
        final used = _time(row?['usedAt']);
        final place = places[id];
        if (place == null) {
          places[id] = connections.length;
          connections.add(connection);
          if (used != null) usedAt[id] = used;
          if (id == selected) selectedConnection ??= connection;
        } else {
          // The same computer saved twice: the one in use stays, or else the
          // one used last. Without times, the later row is the newer pairing.
          final kept = connections[place];
          final replace =
              !identical(kept, selectedConnection) &&
              (used ?? 0) >= (usedAt[id] ?? 0);
          if (replace) {
            duplicates.add(kept);
            connections[place] = connection;
          } else {
            duplicates.add(connection);
          }
          // Either way the computer was last used at the latest of the two.
          if (used != null && used > (usedAt[id] ?? 0)) usedAt[id] = used;
        }
      }
      pairings.add((
        name:
            field(row, 'name') ??
            tr('컴퓨터 ${index + 1}', 'Computer ${index + 1}'),
        selected: selected != null && selected == field(row, 'origin'),
        status: row == null
            ? SavedPairingStatus.invalid
            : token == null || token.trim().isEmpty
            ? SavedPairingStatus.missingCredential
            : connection != null
            ? SavedPairingStatus.ready
            : SavedPairingStatus.invalid,
      ));
    }
    return SavedPairings(
      report: (
        status: pairings.isEmpty
            ? PairingStoreStatus.empty
            : PairingStoreStatus.readable,
        pairings: pairings,
      ),
      connections: connections,
      unreadable: unreadable,
      selected: selectedConnection,
      selectedId: selected,
      usedAt: usedAt,
      since: _time(config?['since']),
      duplicates: duplicates,
    );
  } on PlatformException catch (failure) {
    final detail = '${failure.code} ${failure.message} ${failure.details}'
        .toLowerCase();
    final locked =
        detail.contains('usernotauthenticatedexception') ||
        detail.contains('user not authenticated');
    return empty(
      locked ? PairingStoreStatus.locked : PairingStoreStatus.unavailable,
    );
  } catch (_) {
    return empty(PairingStoreStatus.unavailable);
  }
}

int? _time(Object? value) => value is int && value > 0 ? value : null;
