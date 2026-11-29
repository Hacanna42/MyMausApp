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

/// One decoded snapshot used by both startup and the redacted diagnostics.
class SavedPairings {
  const SavedPairings({
    required this.report,
    this.connections = const [],
    this.unreadable = const [],
    this.selected,
  });

  final PairingStoreCheck report;
  final List<Connection> connections;
  final List<Object?> unreadable;
  final Connection? selected;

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
    Connection? selectedConnection;
    for (final (index, value) in rows.indexed) {
      final row = object(value);
      final token = field(row, 'token');
      final connection = Connection.fromJson(value);
      if (connection == null) {
        unreadable.add(value);
      } else {
        connections.add(connection);
        if (connection.origin.toString() == selected) {
          selectedConnection ??= connection;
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
