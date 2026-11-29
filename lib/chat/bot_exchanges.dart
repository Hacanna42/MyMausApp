import 'dart:async';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../home/home_kit.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';

typedef _Agent = ({String? id, String name});
typedef _Exchange = ({_Agent asker, _Agent helper, String? status});

/// The pair in a direct bot conversation and handoffs waiting for a person.
class BotExchangeStrip extends StatefulWidget {
  const BotExchangeStrip({
    super.key,
    required this.store,
    required this.chat,
    required this.api,
    required this.working,
  });

  final Workspace store;
  final Conversation chat;
  final MausApi? api;
  final bool working;

  @override
  State<BotExchangeStrip> createState() => _BotExchangeStripState();
}

class _BotExchangeStripState extends State<BotExchangeStrip> {
  MausApi? _reader;
  Timer? _nextRead;
  List<_Exchange> _exchanges = [];

  @override
  void initState() {
    super.initState();
    _watch();
  }

  @override
  void didUpdateWidget(BotExchangeStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final switched =
        !identical(oldWidget.api, widget.api) ||
        oldWidget.chat.thread != widget.chat.thread ||
        oldWidget.chat.room != widget.chat.room;
    if (switched) _exchanges = [];
    if (switched || oldWidget.working != widget.working) _watch();
  }

  @override
  void dispose() {
    _nextRead?.cancel();
    _reader?.close();
    super.dispose();
  }

  void _watch() {
    _nextRead?.cancel();
    _reader?.close();
    final reader = _reader = widget.chat.room ? null : widget.api?.fork();
    if (reader == null) return;
    final path = '/api/threads/${routeId(widget.chat.thread)}/job';
    unawaited(_read(reader, path));
  }

  Future<void> _read(MausApi reader, String path, {Json? previous}) async {
    final started = DateTime.now();
    try {
      final version = field(previous, 'version');
      final since = previous?['since'];
      final job = await reader.call(
        'GET',
        path,
        query: version != null && since is int
            ? {'since': '$since', 'version': version, 'wait': '25000'}
            : null,
        timeout: const Duration(seconds: 35),
      );
      if (!mounted || !identical(_reader, reader)) return;
      if (job['nodes'] is! List) {
        setState(() => _exchanges = []);
        return;
      }
      setState(() => _exchanges = _activeHandoffs(job));
      if (!widget.working && _exchanges.isEmpty) return;
      final paced =
          const Duration(seconds: 1) - DateTime.now().difference(started);
      _nextRead = Timer(
        paced,
        () => unawaited(_read(reader, path, previous: job)),
      );
    } catch (_) {
      if (mounted && identical(_reader, reader)) {
        setState(() => _exchanges = []);
      }
    }
  }

  _Exchange? _directPair() {
    if (!widget.chat.room) return null;
    final room = widget.store.entryFor(widget.chat);
    final raw = room?['memberIds'];
    if (room?['dm'] != true || raw is! List) return null;
    final members = raw
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet();
    if (members.length != 2) return null;
    _Agent agent(String id) => (
      id: id,
      name: field(widget.store.bots[id], 'name') ?? tr('에이전트', 'Agent'),
    );
    return (
      asker: agent(members.first),
      helper: agent(members.last),
      status: null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final direct = _directPair();
    final rows = direct == null ? _exchanges : [direct];
    if (rows.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final labelStyle = theme.textTheme.labelMedium?.copyWith(
      color: scheme.onSurface,
    );

    Widget avatar(_Agent agent) => BotAvatar(
      store: widget.store,
      item: widget.store.bots[agent.id] ?? {'name': agent.name},
      size: 21,
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 3),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 100),
        child: SingleChildScrollView(
          child: Column(
            spacing: 4,
            children: [
              for (final row in rows)
                Semantics(
                  container: true,
                  liveRegion: true,
                  label: [
                    row.asker.name,
                    row.helper.name,
                    ?row.status,
                  ].join(' · '),
                  excludeSemantics: true,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: softSurface(context, strength: .075),
                      shape: const StadiumBorder(),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 6,
                        children: [
                          avatar(row.asker),
                          Flexible(
                            child: Text(
                              row.asker.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: labelStyle,
                            ),
                          ),
                          Icon(
                            Icons.swap_horiz,
                            size: 17,
                            color: scheme.onSurfaceVariant,
                          ),
                          avatar(row.helper),
                          Flexible(
                            child: Text(
                              row.helper.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: labelStyle,
                            ),
                          ),
                          if (row.status case final status?)
                            Flexible(
                              child: Text(
                                '· $status',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

List<_Exchange> _activeHandoffs(Json job) {
  final nodes = objects(job['nodes']);
  final byId = {for (final node in nodes) ?field(node, 'id'): node};
  final needsYou = {
    for (final node in objects(job['needsInput'])) field(node, 'id'),
  };
  final exchanges = <_Exchange>[];
  for (final node in nodes) {
    final parentId = field(node, 'parentId');
    final helperId = field(node, 'botId');
    final helperName = field(node, 'botName');
    if (parentId == null ||
        helperId == null ||
        helperName == null ||
        field(node, 'groupId') != null) {
      continue;
    }
    final parent = byId[parentId];
    final askerId = field(parent, 'botId');
    if (askerId == helperId) continue;
    if (node['status'] != 'needs_input' &&
        !needsYou.contains(field(node, 'id'))) {
      continue;
    }
    exchanges.add((
      asker: (
        id: askerId,
        name: field(parent, 'botName') ?? tr('동료 에이전트', 'Fellow agent'),
      ),
      helper: (id: helperId, name: helperName),
      status: tr('응답 필요', 'Needs a reply'),
    ));
  }
  return exchanges;
}
