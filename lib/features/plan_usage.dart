import 'package:flutter/material.dart';

import '../app_language.dart';
import '../chat/transcript.dart' show numberOf;
import '../protocol.dart';
import '../workspace.dart';
import 'computer_page.dart';
import 'profile_ui.dart';

/// One allowance of a plan: how much is left and when it fills up again.
typedef PlanMeter = ({String label, double left, DateTime? resets});

/// The meters of one account, in the order people run into them.
List<PlanMeter> planMeters(Json row) {
  PlanMeter? read(String label, Json? window) {
    if (window == null || window['available'] == false) return null;
    final left = window['remainingPercent'], used = window['usedPercent'];
    if (left is! num && used is! num) return null;
    return (
      label: label,
      left: (left is num ? left : 100 - numberOf(used)).toDouble().clamp(
        0,
        100,
      ),
      resets: stampOf(window['resetsAt']),
    );
  }

  return [
    ?read(tr('5시간 한도', '5-hour limit'), object(row['fiveHour'])),
    ?read(tr('주간 한도', 'Weekly limit'), object(row['weekly'])),
    for (final extra in objects(row['extra']))
      ?read(field(extra, 'label') ?? tr('추가 한도', 'Extra limit'), extra),
    for (final model in objects(row['models']))
      for (final window in objects(model['windows']))
        ?read(
          [?field(model, 'name'), ?field(window, 'label')].join(' · '),
          window,
        ),
  ];
}

/// How much of each AI subscription on the computer is left.
class PlanUsagePage extends StatelessWidget {
  const PlanUsagePage({super.key, required this.store});
  final Workspace store;

  @override
  Widget build(BuildContext context) => ComputerPage<List<Json>>(
    store: store,
    title: tr('AI 사용량', 'AI usage'),
    // The computer asks each AI's own tool, which can take a while.
    load: (api) async => objects(
      (await api.call(
        'GET',
        '/api/plan-usage',
        timeout: const Duration(seconds: 60),
      ))['providers'],
    ),
    builder: (context, rows, _) => [
      if (rows.isEmpty)
        StateMessage(
          icon: Icons.data_usage,
          text: tr(
            '사용량을 알려 주는 구독이 없어요.',
            'No subscription here reports its usage.',
          ),
        ),
      for (final row in rows) _account(context, row),
    ],
  );

  Widget _account(BuildContext context, Json row) {
    final meters = planMeters(row);
    final plan = field(row, 'plan')?.trim();
    return FormSection(
      title: [
        field(row, 'name') ?? tr('AI 계정', 'AI account'),
        if (plan != null && plan.isNotEmpty) plan,
      ].join(' · '),
      children: [
        if (row['ok'] != true || meters.isEmpty)
          NoteLine(
            tr(
              '사용량을 읽지 못했어요. 컴퓨터에서 이 AI에 로그인돼 있는지 확인해 주세요.',
              "Couldn't read the usage. Check that this AI is signed in on the computer.",
            ),
            icon: Icons.info_outline,
          )
        else
          for (final meter in meters) _meter(context, meter),
      ],
    );
  }

  Widget _meter(BuildContext context, PlanMeter meter) {
    final scheme = Theme.of(context).colorScheme;
    final low = meter.left <= 10;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Row(
            children: [
              Expanded(child: Text(meter.label)),
              Text(
                tr('${meter.left.round()}% 남음', '${meter.left.round()}% left'),
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: low ? scheme.error : null,
                ),
              ),
            ],
          ),
          LinearProgressIndicator(
            value: meter.left / 100,
            color: low ? scheme.error : null,
            minHeight: 6,
            borderRadius: BorderRadius.circular(3),
          ),
          if (meter.resets case final at?)
            Text(
              tr(
                '${dateAndTime(at, DateTime.now())}에 다시 채워져요',
                'Refills ${dateAndTime(at, DateTime.now())}',
              ),
              style: quiet,
            ),
        ],
      ),
    );
  }
}
