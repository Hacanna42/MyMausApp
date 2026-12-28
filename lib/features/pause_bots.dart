import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'computer_page.dart';
import 'profile_ui.dart';

/// Stops bots from taking new work until they are resumed.
class PauseBotsPage extends StatelessWidget {
  const PauseBotsPage({super.key, required this.store});
  final Workspace store;

  Future<void> _set(
    BuildContext context,
    ComputerPageState<Json> page,
    Json target,
    bool paused,
  ) async {
    if (paused && target['kind'] == 'all') {
      final sure = await confirm(
        context,
        title: tr('모든 봇을 멈출까요?', 'Pause every bot?'),
        body: tr(
          '지금 하는 일과 예약된 루틴도 멈춰요. 다시 켤 때까지 새 일을 받지 않아요.',
          'Running work and scheduled routines stop too. Bots take no new work until you resume them.',
        ),
        action: tr('모두 멈추기', 'Pause all'),
        destructive: true,
      );
      if (!sure) return;
    }
    await page.change(
      (api) =>
          api.call('POST', '/api/paused', body: {...target, 'paused': paused}),
    );
  }

  @override
  Widget build(BuildContext context) => ComputerPage<Json>(
    store: store,
    title: tr('봇 일시정지', 'Pause bots'),
    load: (api) => api.call('GET', '/api/paused'),
    builder: (context, state, page) {
      final all = state['all'] == true;
      final own = strings(state['bots']).toSet();
      final held = strings(state['heldBots']).toSet();
      final stopped = state['stopped'];
      final departments = strings(state['departments']).toSet();
      bool heldByDepartment(Json bot, String id) =>
          departments.contains(bot['section']) ||
          !own.contains(id) && held.contains(id);
      return [
        FormSection(
          footer: tr(
            '멈춘 봇은 메시지와 루틴을 처리하지 않아요. 대화와 설정은 그대로예요.',
            "A paused bot handles no messages or routines. Its chats and settings stay as they are.",
          ),
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.pause_circle_outline),
              title: Text(tr('모든 봇 멈추기', 'Pause every bot')),
              value: all,
              onChanged: page.working
                  ? null
                  : (on) => _set(context, page, {'kind': 'all'}, on),
            ),
            if (stopped is num && stopped > 0)
              NoteLine(
                tr(
                  '진행 중인 작업 ${stopped.toInt()}개를 멈췄어요.',
                  stopped == 1
                      ? 'Stopped one running task.'
                      : 'Stopped ${stopped.toInt()} running tasks.',
                ),
                icon: Icons.info_outline,
              ),
          ],
        ),
        FormSection(
          title: tr('봇별로 멈추기', 'Pause one bot'),
          children: [
            for (final bot in store.bots.values)
              if (field(bot, 'id') case final id? when bot['hidden'] != true)
                SwitchListTile(
                  secondary: BotAvatar(store: store, bot: bot, size: 32),
                  title: Text(field(bot, 'name') ?? tr('봇', 'Bot')),
                  subtitle: !all && heldByDepartment(bot, id)
                      ? Text(
                          tr('부서 전체가 멈춰 있어요', 'Its whole department is paused'),
                        )
                      : null,
                  value: held.contains(id),
                  // One held with all or its department resumes with them.
                  onChanged: page.working || all || heldByDepartment(bot, id)
                      ? null
                      : (on) =>
                            _set(context, page, {'kind': 'bot', 'id': id}, on),
                ),
          ],
        ),
      ];
    },
  );
}
