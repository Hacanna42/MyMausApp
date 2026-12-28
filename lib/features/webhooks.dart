import 'dart:async';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import 'routines_book.dart';
import 'routines_editor.dart'
    show RoutineHeading, routineEditorBar, showRoutineSheet;
import 'routines_rules.dart';
import 'routines_widgets.dart' show openRun;

/// Whether the computer lets this phone make and change webhooks.
bool canManageWebhooks(RoutineBook book) =>
    book.webhooksListed && book.store.abilities.has('automations', 3);

/// Opens the webhook editor; [hook] null makes a new one.
Future<void> showWebhookEditor(
  BuildContext context,
  RoutineBook book, {
  Json? hook,
}) async {
  final navigator = Navigator.of(context);
  final result = await showRoutineSheet<Json>(
    context,
    WebhookEditor(book: book, hook: hook),
  );
  if (hook == null && result != null && navigator.mounted) {
    await showWebhookAddress(navigator.context, result);
  }
}

/// Shows the address a webhook answers on. It holds the webhook's password,
/// and the computer sends it only when it makes or replaces one.
Future<void> showWebhookAddress(BuildContext context, Json result) async {
  final url = field(object(result['credential']), 'url');
  if (url == null) return;
  final host = Uri.tryParse(url)?.host;
  final local = const {'127.0.0.1', 'localhost', '::1'}.contains(host);
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialog) => AlertDialog(
      title: Text(tr('연결 주소', 'Webhook address')),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              tr(
                '이 주소는 지금만 볼 수 있어요. 아는 사람은 누구나 봇에게 일을 시킬 수 있으니 연결할 서비스에만 넣어 주세요.',
                'You can see this address only now. Anyone who has it can start the bot, so enter it only in the service you connect.',
              ),
            ),
            const SizedBox(height: 12),
            SelectableText(
              url,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
            if (local) ...[
              const SizedBox(height: 12),
              Text(
                tr(
                  '지금은 컴퓨터 안에서만 열리는 주소예요. 외부 서비스에서 쓰려면 컴퓨터의 OpenMausBot에서 외부 주소를 설정해 주세요.',
                  'This address only opens on the computer itself. To use it from an outside service, set up a public address in OpenMausBot on the computer.',
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        CopyButton(text: url, tooltip: tr('주소 복사', 'Copy address')),
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: Text(tr('닫기', 'Close')),
        ),
      ],
    ),
  );
}

class WebhookEditor extends StatefulWidget {
  const WebhookEditor({super.key, required this.book, this.hook});
  final RoutineBook book;
  final Json? hook;

  @override
  State<WebhookEditor> createState() => _WebhookEditorState();
}

class _WebhookEditorState extends State<WebhookEditor> {
  late final name = TextEditingController(text: field(widget.hook, 'name'));
  late final prompt = TextEditingController(text: field(widget.hook, 'prompt'));
  late String? botId =
      field(widget.hook, 'botId') ?? field(_bots.firstOrNull, 'id');
  bool saving = false;
  String? error;

  List<Json> get _bots => [
    for (final bot in widget.book.store.bots.values)
      if (bot['hidden'] != true || bot['id'] == field(widget.hook, 'botId'))
        bot,
  ];

  @override
  void dispose() {
    name.dispose();
    prompt.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final issue = name.text.trim().isEmpty
        ? tr('이름을 입력해 주세요.', 'Enter a name.')
        : botId == null || !_bots.any((bot) => bot['id'] == botId)
        ? tr('외부 연결을 맡을 봇을 골라 주세요.', 'Pick a bot for this webhook.')
        : prompt.text.trim().isEmpty
        ? tr('봇이 할 일을 입력해 주세요.', 'Enter what the bot should do.')
        : null;
    if (issue != null) return setState(() => error = issue);
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final result = await widget.book.saveWebhook({
        'name': name.text.trim(),
        'prompt': prompt.text.trim(),
        'botId': botId,
      }, id: field(widget.hook, 'id'));
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, result);
      }
    } catch (failure) {
      if (mounted) setState(() => error = routineError(failure));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: routineEditorBar(
      context,
      widget.hook == null
          ? tr('새 외부 연결', 'New webhook')
          : tr('외부 연결 편집', 'Edit webhook'),
      saving: saving,
      save: _save,
    ),
    body: SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
            children: [
              if (error case final text?)
                Card(
                  elevation: 0,
                  color: Theme.of(context).colorScheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(text),
                  ),
                ),
              RoutineHeading(tr('할 일', 'What to do')),
              TextField(
                controller: name,
                maxLength: nameLimit,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(labelText: tr('이름', 'Name')),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: _bots.any((bot) => bot['id'] == botId)
                    ? botId
                    : null,
                hint: Text(tr('봇을 골라 주세요', 'Pick a bot')),
                isExpanded: true,
                decoration: InputDecoration(labelText: tr('맡을 봇', 'Bot')),
                items: [
                  for (final bot in _bots)
                    DropdownMenuItem(
                      value: field(bot, 'id'),
                      child: Text(
                        field(bot, 'name') ?? tr('봇', 'Bot'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) => setState(() => botId = value),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: prompt,
                minLines: 4,
                maxLines: 10,
                maxLength: promptLimit,
                decoration: InputDecoration(
                  labelText: tr('봇이 할 일', 'What the bot should do'),
                  hintText: tr(
                    '예: 받은 주문 내용을 정리해서 알려 줘',
                    'e.g. Sum up the order you received',
                  ),
                  alignLabelWithHint: true,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// What a webhook row can do besides opening its last result.
class WebhookMenu extends StatelessWidget {
  const WebhookMenu({super.key, required this.book, required this.hook});
  final RoutineBook book;
  final Json hook;

  String get _id => field(hook, 'id')!;

  Future<void> _run(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } catch (failure) {
      if (context.mounted) notice(context, routineError(failure));
    }
  }

  Future<void> _rotate(BuildContext context) async {
    final sure = await confirm(
      context,
      title: tr('주소를 새로 만들까요?', 'Make a new address?'),
      body: tr(
        '지금 주소는 바로 멈춰요. 연결한 서비스에 새 주소를 넣어 주세요.',
        'The current address stops working right away. Enter the new one in the service you connected.',
      ),
      action: tr('새로 만들기', 'Make new'),
      destructive: true,
    );
    if (!sure || !context.mounted) return;
    await _run(context, () async {
      final result = await book.rotateWebhook(_id);
      if (context.mounted) await showWebhookAddress(context, result);
    });
  }

  Future<void> _delete(BuildContext context) async {
    final sure = await confirm(
      context,
      title: tr('외부 연결을 삭제할까요?', 'Delete this webhook?'),
      body: tr(
        '연결 주소가 바로 멈추고 되돌릴 수 없어요.',
        "Its address stops working right away. You can't undo this.",
      ),
      action: tr('삭제', 'Delete'),
      destructive: true,
    );
    if (!sure || !context.mounted) return;
    await _run(context, () => book.deleteWebhook(_id));
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: tr('외부 연결 메뉴', 'Webhook menu'),
    onSelected: (action) => unawaited(switch (action) {
      'edit' => showWebhookEditor(context, book, hook: hook),
      'toggle' => _run(
        context,
        () => book.saveWebhook({'enabled': hook['enabled'] != true}, id: _id),
      ),
      'test' => _run(context, () async {
        await book.testWebhook(_id);
        if (context.mounted) {
          notice(context, tr('테스트 요청을 보냈어요.', 'Test request sent.'));
        }
      }),
      'rotate' => _rotate(context),
      'delete' => _delete(context),
      'open' => openRun(context, book.store, {
        'botId': hook['botId'],
        'threadId': hook['resultsThreadId'],
        'routineName': field(hook, 'name') ?? tr('외부 연결', 'Webhook'),
      }),
      _ => Future<void>.value(),
    }),
    itemBuilder: (_) => [
      if (field(hook, 'resultsThreadId') != null)
        PopupMenuItem(
          value: 'open',
          child: Text(tr('결과 대화 열기', 'Open results')),
        ),
      PopupMenuItem(value: 'edit', child: Text(tr('편집', 'Edit'))),
      PopupMenuItem(
        value: 'toggle',
        child: Text(
          hook['enabled'] == true ? tr('끄기', 'Turn off') : tr('켜기', 'Turn on'),
        ),
      ),
      PopupMenuItem(value: 'test', child: Text(tr('테스트', 'Test'))),
      PopupMenuItem(
        value: 'rotate',
        child: Text(tr('주소 새로 만들기', 'New address')),
      ),
      PopupMenuItem(value: 'delete', child: Text(tr('삭제', 'Delete'))),
    ],
  );
}
