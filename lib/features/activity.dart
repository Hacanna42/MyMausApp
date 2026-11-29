import 'dart:async';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'activity_rules.dart';
import 'profile_ui.dart';

/// "What this bot does": the computer's own account of a bot's standing
/// setup (GET /api/bots/:id/overview) and its recent tool activity
/// (GET /api/bots/:id/activity). Read-only.
class ActivityPage extends StatefulWidget {
  const ActivityPage({
    super.key,
    required this.store,
    required this.botId,
    this.api,
    this.embedded = false,
  });
  final Workspace store;
  final String botId;
  final bool embedded;

  /// Replaces the store's client in tests.
  final MausApi? api;

  @override
  State<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<ActivityPage> {
  Overview? overview;
  List<ActivityEntry>? rows;
  String? overviewError;
  String? activityError;
  bool loading = true;
  StreamSubscription<Json>? _frames;
  Timer? _debounce;
  late MausApi? _api;
  int _loadId = 0;

  String get _path => '/api/bots/${routeId(widget.botId)}';

  @override
  void initState() {
    super.initState();
    _api = widget.api ?? widget.store.api;
    widget.store.addListener(_connectionChanged);
    unawaited(_load());
    _frames = widget.store.frames.listen((frame) {
      final bot = object(frame['bot']);
      final ours =
          (frame['kind'] == 'bot' && field(bot, 'id') == widget.botId) ||
          frame['kind'] == 'routine' ||
          frame['kind'] == 'routine.run';
      if (!ours) return;
      _debounce?.cancel();
      _debounce = Timer(const Duration(seconds: 2), () => unawaited(_load()));
    });
  }

  @override
  void dispose() {
    widget.store.removeListener(_connectionChanged);
    _debounce?.cancel();
    unawaited(_frames?.cancel());
    super.dispose();
  }

  void _connectionChanged() {
    final api = widget.api ?? widget.store.api;
    if (identical(_api, api)) return;
    _debounce?.cancel();
    setState(() {
      _api = api;
      overview = null;
      rows = null;
      loading = true;
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    final id = ++_loadId;
    final api = _api;
    final (details, activity) = await (
      _readOverview(api),
      _read(
        api,
        '$_path/activity',
        parseActivity,
        query: const {'limit': '50'},
        forbidden: tr(
          '이 연결에서는 활동 기록을 볼 수 없어요.',
          "You can't see activity over this connection.",
        ),
        missing: tr(
          '이 컴퓨터의 OpenMausBot 버전은 활동 기록을 지원하지 않아요.',
          "OpenMausBot on this computer doesn't support activity history.",
        ),
      ),
    ).wait;
    if (!mounted || id != _loadId || !identical(api, _api)) return;
    setState(() {
      overview = details.value;
      overviewError = details.error;
      rows = activity.value;
      activityError = activity.error;
      loading = false;
    });
  }

  Future<({Overview? value, String? error})> _readOverview(
    MausApi? api,
  ) async => widget.embedded
      ? (value: null, error: null)
      : _read(
          api,
          '$_path/overview',
          Overview.read,
          forbidden: tr(
            '이 연결에서는 봇 개요를 볼 수 없어요.',
            "You can't see the bot overview over this connection.",
          ),
          missing: tr(
            '이 컴퓨터의 OpenMausBot 버전은 봇 개요를 지원하지 않아요. 컴퓨터 앱을 업데이트해 주세요.',
            "OpenMausBot on this computer doesn't support bot overviews. Update the app on the computer.",
          ),
        );

  Future<({T? value, String? error})> _read<T>(
    MausApi? api,
    String path,
    T Function(Json) parse, {
    Map<String, String>? query,
    required String forbidden,
    required String missing,
  }) async {
    if (api == null) {
      return (
        value: null,
        error: tr('컴퓨터에 연결되어 있지 않아요.', 'Not connected to a computer.'),
      );
    }
    try {
      return (
        value: parse(await api.call('GET', path, query: query)),
        error: null,
      );
    } catch (failure) {
      return (
        value: null,
        error: featureFailure(failure, forbidden: forbidden, missing: missing),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final bot = widget.store.bots[widget.botId];
    final name = overview?.name.isNotEmpty == true
        ? overview!.name
        : field(bot, 'name') ?? '';
    final body = loading
        ? const Center(child: CircularProgressIndicator())
        : RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              primary: !widget.embedded,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
              children: [
                if (overview case final overview?)
                  ..._overview(overview, bot)
                else if (overviewError case final error?)
                  FormSection(
                    children: [NoteLine(error, icon: Icons.info_outline)],
                  ),
                ..._activity(),
              ],
            ),
          );
    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          name.isEmpty
              ? tr('이 봇이 하는 일', 'What this bot does')
              : tr('$name 봇이 하는 일', 'What $name does'),
        ),
      ),
      body: body,
    );
  }

  List<Widget> _overview(Overview overview, Json? bot) {
    final now = DateTime.now();
    final grants = overview.grants;
    return [
      FormSection(
        children: [
          ListTile(
            leading: bot == null
                ? null
                : BotAvatar(store: widget.store, bot: bot, size: 44),
            title: Text(
              overview.name,
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            subtitle: overview.title.isEmpty ? null : Text(overview.title),
          ),
          if (overview.blurb.isNotEmpty) NoteLine(overview.blurb),
          if (overview.soulLead.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(overview.soulLead, style: quiet),
            ),
        ],
      ),
      FormSection(
        title: tr('하는 일', "What it's for"),
        children: overview.does.isEmpty
            ? [
                NoteLine(
                  tr('아직 예약했거나 익힌 일이 없어요.', 'No routines or memories yet.'),
                ),
              ]
            : [
                for (final line in overview.does)
                  NoteLine(line, icon: Icons.schedule),
              ],
      ),
      if (overview.reaches.isNotEmpty)
        FormSection(
          title: tr('닿을 수 있는 곳', 'What it can access'),
          children: [
            for (final line in overview.reaches)
              NoteLine(line, icon: Icons.hub_outlined),
          ],
        ),
      if (grants != null)
        FormSection(
          title: tr('연결된 앱 도구', 'Connected app tools'),
          footer: tr(
            '도구 허용은 컴퓨터의 OpenMausBot에서 정해요. 휴대폰에서는 볼 수만 있어요.',
            'Tool access is set in OpenMausBot on the computer. On your phone you can only view it.',
          ),
          children: grants.isEmpty
              ? [
                  NoteLine(
                    tr(
                      '어떤 연결된 앱의 도구도 허용되지 않았어요.',
                      'No connected app tools are allowed.',
                    ),
                  ),
                ]
              : [
                  for (final grant in grants)
                    ListTile(
                      dense: true,
                      leading: Icon(switch (grant.level) {
                        'all' => Icons.check_circle_outline,
                        'none' => Icons.block,
                        _ => Icons.tune,
                      }, color: moss),
                      title: Text(serviceLabel(grant.slug)),
                      trailing: Text(grantSummary(grant)),
                    ),
                ],
        ),
      if (overview.wont.isNotEmpty)
        FormSection(
          title: tr('하지 않는 일', 'Off limits'),
          children: [
            for (final line in overview.wont) NoteLine(line, icon: Icons.block),
          ],
        ),
      FormSection(
        title: tr('최근 변경', 'Recent changes'),
        children: overview.recent.isEmpty
            ? [NoteLine(tr('아직 기록된 변경이 없어요.', 'No changes yet.'))]
            : [
                for (final entry in overview.recent)
                  ListTile(
                    dense: true,
                    title: Text(entry.summary),
                    subtitle: entry.at == null
                        ? null
                        : Text(dateAndTime(entry.at!, now)),
                  ),
              ],
      ),
    ];
  }

  List<Widget> _activity() {
    final rows = this.rows;
    if (rows == null) {
      return [
        FormSection(
          title: tr('최근 활동', 'Recent activity'),
          children: [
            NoteLine(
              activityError ??
                  tr('활동 기록을 불러오지 못했어요.', "Couldn't load activity."),
              icon: Icons.info_outline,
            ),
          ],
        ),
      ];
    }
    if (rows.isEmpty) {
      return [
        FormSection(
          title: tr('최근 활동', 'Recent activity'),
          children: [NoteLine(tr('아직 기록된 활동이 없어요.', 'No activity yet.'))],
        ),
      ];
    }
    return [
      if (!widget.embedded)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 10),
          child: Text(
            tr('최근 활동', 'Recent activity'),
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
          ),
        ),
      for (final (heading, group) in groupByDay(rows, DateTime.now())) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
          child: Text(heading, style: Theme.of(context).textTheme.titleSmall),
        ),
        for (final row in group) ActivityTile(row),
      ],
    ];
  }
}

class ActivityTile extends StatelessWidget {
  const ActivityTile(this.row, {super.key});
  final ActivityEntry row;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, color) = switch (row.outcome) {
      'ran' => (Icons.check_circle_outline, scheme.primary),
      'failed' => (Icons.error_outline, scheme.error),
      'running' => (Icons.autorenew, scheme.primary),
      'allowed' => (Icons.verified_outlined, scheme.primary),
      'denied' => (Icons.do_not_disturb_on_outlined, scheme.error),
      'waiting' => (Icons.hourglass_empty, scheme.tertiary),
      _ => (Icons.circle_outlined, scheme.onSurfaceVariant),
    };
    final detail = [
      ?row.app,
      if (row.summary?.trim().isNotEmpty == true) row.summary!.trim(),
    ].join(' · ');
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      leading: Icon(icon, color: color),
      title: Text(row.label),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (detail.isNotEmpty)
            Text(detail, maxLines: 2, overflow: TextOverflow.ellipsis),
          Wrap(
            spacing: 8,
            children: [
              Text(
                outcomeLabel(row.outcome),
                style: quiet.copyWith(color: color),
              ),
              Text(clock(row.at), style: quiet),
            ],
          ),
        ],
      ),
      trailing: detail.isEmpty ? null : const Icon(Icons.chevron_right),
      onTap: detail.isEmpty
          ? null
          : () => showDialog<void>(
              context: context,
              builder: (dialog) => AlertDialog(
                title: Text(row.label),
                scrollable: true,
                content: SelectableText(detail),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: Text(tr('닫기', 'Close')),
                  ),
                ],
              ),
            ),
    );
  }
}
