import '../app_language.dart';
import '../protocol.dart';
import 'profile_ui.dart';

/// GET /api/bots/:id/overview, read lossily: one malformed part never costs
/// the rest of the overview.
class Overview {
  const Overview({
    required this.name,
    required this.title,
    required this.blurb,
    required this.soulLead,
    required this.does,
    required this.reaches,
    required this.wont,
    required this.recent,
    required this.grants,
  });
  final String name;
  final String title;
  final String blurb;
  final String soulLead;
  final List<String> does;
  final List<String> reaches;
  final List<String> wont;
  final List<({DateTime? at, String summary})> recent;

  /// Null on computers older than per-bot grants; empty is an explicit
  /// "no tools" record.
  final List<Grant>? grants;

  static Overview read(Json data) {
    final who = object(data['who']);
    return Overview(
      name: field(who, 'name') ?? '',
      title: field(who, 'title') ?? '',
      blurb: field(who, 'blurb') ?? '',
      soulLead: field(who, 'soulLead') ?? '',
      does: strings(data['does']),
      reaches: strings(data['reaches']),
      wont: strings(data['wont']),
      recent: [
        for (final row in objects(data['recent']))
          if (field(row, 'summary') case final summary?)
            (at: stampOf(row['at']), summary: summary),
      ],
      grants: readGrants(data['grants']),
    );
  }
}

typedef Grant = ({String slug, String level, int toolCount});

List<Grant>? readGrants(Object? value) {
  if (value is! List) return null;
  if (value.isEmpty) return [];
  final grants = <Grant>[
    for (final row in value.whereType<Json>())
      if ((field(row, 'slug'), field(row, 'level')) case (
        final slug?,
        final level?,
      ))
        (
          slug: slug,
          // A level this build does not know reads as "some tools".
          level: const ['all', 'none'].contains(level) ? level : 'partial',
          toolCount: switch (row['toolCount']) {
            final num count => count.toInt(),
            _ => 0,
          },
        ),
  ];
  return grants.isEmpty ? null : grants;
}

String grantSummary(Grant grant) => switch (grant.level) {
  'all' => tr('모든 도구', 'All tools'),
  'none' => tr('도구 없음', 'No tools'),
  _ => tr(
    '도구 ${grant.toolCount}개',
    grant.toolCount == 1 ? '1 tool' : '${grant.toolCount} tools',
  ),
};

/// "google_calendar" → "Google calendar": the catalog's labels stay on the
/// computer, so nothing stronger is invented here.
String serviceLabel(String slug) {
  final spaced = slug.replaceAll(RegExp('[_-]'), ' ').trim();
  return spaced.isEmpty ? slug : spaced[0].toUpperCase() + spaced.substring(1);
}

/// One line of GET /api/bots/:id/activity (shared/activity.ts).
class ActivityEntry {
  const ActivityEntry({
    required this.at,
    required this.label,
    required this.tool,
    required this.outcome,
    this.app,
    this.summary,
  });
  final DateTime at;
  final String label;
  final String tool;
  final String? app;
  final String? summary;
  final String outcome;

  static ActivityEntry? read(Json row) {
    final at = stampOf(row['at']);
    final tool = field(row, 'tool') ?? '';
    final label = field(row, 'label')?.trim();
    if (at == null) return null;
    return ActivityEntry(
      at: at,
      label: label == null || label.isEmpty ? tool : label,
      tool: tool,
      app: field(row, 'app'),
      summary: field(row, 'summary'),
      outcome: field(row, 'outcome') ?? '',
    );
  }
}

List<ActivityEntry> parseActivity(Json result) =>
    objects(result['rows']).map(ActivityEntry.read).nonNulls.toList()
      ..sort((a, b) => b.at.compareTo(a.at));

/// Newest first, one group per day: 오늘, 어제, then dates.
List<(String, List<ActivityEntry>)> groupByDay(
  List<ActivityEntry> rows,
  DateTime now,
) {
  final groups = <(String, List<ActivityEntry>)>[];
  for (final row in rows) {
    final heading = dayHeading(row.at, now);
    if (groups.isNotEmpty && groups.last.$1 == heading) {
      groups.last.$2.add(row);
    } else {
      groups.add((heading, [row]));
    }
  }
  return groups;
}

String outcomeLabel(String outcome) => switch (outcome) {
  'ran' => tr('실행함', 'Ran'),
  'failed' => tr('실패', 'Failed'),
  'running' => tr('실행 중', 'Running'),
  'allowed' => tr('허용됨', 'Allowed'),
  'denied' => tr('거절됨', 'Denied'),
  'waiting' => tr('응답 대기', 'Waiting on you'),
  _ => tr('기록됨', 'Logged'),
};
