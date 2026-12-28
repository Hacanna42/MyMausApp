import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_language.dart';
import '../chat/model_sheet.dart';
import '../protocol.dart';
import '../ui_common.dart' show keepWords;
import 'routines_book.dart';
import 'routines_rules.dart';

/// Opens the routine editor as a tall sheet; [routine] null makes a new one.
Future<void> showRoutineEditor(
  BuildContext context,
  RoutineBook book, {
  Json? routine,
  String? botId,
}) => showRoutineSheet<void>(
  context,
  RoutineEditor(book: book, routine: routine, botId: botId),
);

Future<T?> showRoutineSheet<T>(BuildContext context, Widget editor) =>
    showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      clipBehavior: Clip.antiAlias,
      builder: (_) => FractionallySizedBox(heightFactor: 0.96, child: editor),
    );

AppBar routineEditorBar(
  BuildContext context,
  String title, {
  required bool saving,
  required VoidCallback? save,
}) => AppBar(
  leading: IconButton(
    tooltip: tr('취소', 'Cancel'),
    onPressed: saving ? null : () => Navigator.pop(context),
    icon: const Icon(Icons.close),
  ),
  titleSpacing: 8,
  title: Text(title, maxLines: 2),
  toolbarHeight: MediaQuery.textScalerOf(context).scale(20) > 21
      ? 80
      : kToolbarHeight,
  actions: [
    Padding(
      padding: const EdgeInsets.only(right: 12),
      child: FilledButton(
        onPressed: saving ? null : save,
        child: saving
            ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(tr('저장', 'Save')),
      ),
    ),
  ],
);

class RoutineEditor extends StatefulWidget {
  const RoutineEditor({
    super.key,
    required this.book,
    this.routine,
    this.botId,
  });
  final RoutineBook book;
  final Json? routine;
  final String? botId;

  @override
  State<RoutineEditor> createState() => _RoutineEditorState();
}

class _RoutineEditorState extends State<RoutineEditor> {
  late final Json? seed = widget.routine;
  late final name = TextEditingController(text: field(seed, 'name'));
  late final prompt = TextEditingController(text: field(seed, 'prompt'));
  late final draft = ScheduleDraft.from(object(seed?['schedule']));
  late final custom = TextEditingController(text: '${draft.everyMinutes}');
  late final cron = TextEditingController(text: draft.cron);
  late final zone = TextEditingController(text: draft.timeZone);
  late String botId = field(seed, 'botId') ?? widget.botId ?? '';
  late String runOn = field(seed, 'runOn') ?? 'maus';
  late int? timeout = millis(seed?['timeoutMinutes']);
  late bool customInterval =
      !intervalPresets.contains(draft.everyMinutes) &&
      draft.kind == ScheduleKind.interval;
  late bool timeoutDefaulted = seed != null;
  late final pushLine = TextEditingController(text: field(seed, 'pushLine'));

  /// A new routine continues one chat, as one made on the computer does.
  late bool sameConversation =
      seed == null || seed!['sameConversation'] == true;
  late Json? model = object(seed?['modelSelection']);
  (Json, Json)? cloud;
  bool cloudChecked = false;
  bool saving = false;
  String? error;

  bool get creating => seed == null;

  /// Older computers don't take these settings.
  bool get newer => widget.book.store.abilities.has('automations');
  bool get repeats => draft.kind != ScheduleKind.once;

  List<Json> get bots => widget.book.store.bots.values
      .where((bot) => bot['hidden'] != true)
      .toList();

  @override
  void initState() {
    super.initState();
    if (botId.isEmpty) botId = field(bots.firstOrNull, 'id') ?? '';
    unawaited(_checkCloud());
    final store = widget.book.store;
    // Only to name the chosen model.
    if (model != null && store.instances == null && store.connected) {
      unawaited(
        store.loadInstances().then<void>((_) {
          if (mounted) setState(() {});
        }, onError: (Object _) {}),
      );
    }
  }

  Future<void> _checkCloud() async {
    final status = await widget.book.cloudStatus();
    if (!mounted) return;
    setState(() {
      cloud = status;
      cloudChecked = true;
    });
  }

  @override
  void dispose() {
    for (final c in [name, prompt, custom, cron, zone, pushLine]) {
      c.dispose();
    }
    super.dispose();
  }

  String? get engine => field(
    object(widget.book.store.bots[botId]?['modelSelection']),
    'instanceId',
  );

  bool get cloudSelectable =>
      field(seed, 'runOn') == 'cloud' ||
      (cloud != null && cloudReady(cloud!.$1, cloud!.$2, engine));

  String? get problem {
    if (name.text.trim().isEmpty) {
      return tr('루틴 이름을 입력해 주세요.', 'Enter a routine name.');
    }
    if (botId.isEmpty) {
      return tr('루틴을 맡을 봇을 골라 주세요.', 'Pick a bot for this routine.');
    }
    if (prompt.text.trim().isEmpty) {
      return tr('봇이 할 일을 입력해 주세요.', 'Enter what the bot should do.');
    }
    return draft.problem();
  }

  Future<void> _save() async {
    final issue = problem;
    if (issue != null) {
      setState(() => error = issue);
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final body = routineBody(
        name: name.text,
        prompt: prompt.text,
        botId: botId,
        runOn: runOn,
        schedule: draft.toJson(),
        creating: creating,
        durationMinutes:
            millis(seed?['durationMinutes']) ?? legacyDurationMinutes,
        timeoutMinutes: timeout,
        extra: _newerFields(),
      );
      await widget.book.save(body, id: field(seed, 'id'));
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (failure) {
      if (mounted) setState(() => error = routineError(failure));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Json _newerFields() {
    if (!newer) return const {};
    final line = pushLine.text.trim();
    return {
      if (repeats) 'sameConversation': sameConversation,
      if (model != null || !creating) 'modelSelection': model,
      if (line.isNotEmpty || !creating) 'pushLine': line.isEmpty ? null : line,
    };
  }

  void _pickModel() => unawaited(
    showModelChoice(
      context,
      widget.book.store,
      selected: model,
      inherit: tr('봇의 모델 그대로', "The bot's own model"),
      onChanged: (selection) => setState(() => model = selection),
    ),
  );

  void _kind(ScheduleKind kind) => setState(() {
    draft.kind = kind;
    error = null;
    if (kind == ScheduleKind.interval && !timeoutDefaulted) {
      timeout ??= defaultIntervalTimeout;
      timeoutDefaulted = true;
    }
  });

  Future<DateTime?> _pickInstant(DateTime start, {required bool future}) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final first = future ? today : DateTime(now.year - 1);
    final date = await showDatePicker(
      context: context,
      initialDate: start.isBefore(first) ? first : start,
      firstDate: first,
      lastDate: DateTime(now.year + 5),
      helpText: tr('날짜 고르기', 'Pick a date'),
      cancelText: tr('취소', 'Cancel'),
      confirmText: tr('다음', 'Next'),
    );
    if (date == null || !mounted) return null;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(start),
      helpText: tr('시간 고르기', 'Pick a time'),
      cancelText: tr('취소', 'Cancel'),
      confirmText: tr('확인', 'OK'),
    );
    if (time == null) return null;
    return DateTime(date.year, date.month, date.day, time.hour, time.minute);
  }

  Future<void> _pickTime() async {
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: draft.hour, minute: draft.minute),
      helpText: tr('시간 고르기', 'Pick a time'),
      cancelText: tr('취소', 'Cancel'),
      confirmText: tr('확인', 'OK'),
    );
    if (time != null) {
      setState(() {
        draft.hour = time.hour;
        draft.minute = time.minute;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: routineEditorBar(
      context,
      creating ? tr('새 루틴', 'New routine') : tr('루틴 편집', 'Edit routine'),
      saving: saving,
      save: draft.kind == ScheduleKind.unknown ? null : _save,
    ),
    body: ListView(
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
          decoration: InputDecoration(labelText: tr('루틴 이름', 'Routine name')),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          initialValue: botId.isEmpty ? null : botId,
          isExpanded: true,
          decoration: InputDecoration(labelText: tr('맡을 봇', 'Bot')),
          hint: Text(tr('봇을 골라 주세요', 'Pick a bot')),
          items: [
            for (final bot in bots)
              DropdownMenuItem(
                value: field(bot, 'id'),
                child: Text(field(bot, 'name') ?? tr('봇', 'Bot')),
              ),
            if (botId.isNotEmpty && !bots.any((bot) => bot['id'] == botId))
              DropdownMenuItem(
                value: botId,
                child: Text(tr('삭제된 봇', 'Removed bot')),
              ),
          ],
          onChanged: (value) => setState(() => botId = value ?? ''),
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
              '예: 오늘 일정과 받은 메일을 정리해서 알려 줘',
              "e.g. Sum up today's schedule and new email for me",
            ),
            alignLabelWithHint: true,
          ),
        ),
        RoutineHeading(tr('실행 위치', 'Where it runs')),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(
              value: 'maus',
              icon: const Icon(Icons.computer_outlined),
              label: Text(tr('이 컴퓨터', 'This computer')),
            ),
            ButtonSegment(
              value: 'cloud',
              enabled: cloudSelectable,
              icon: const Icon(Icons.cloud_outlined),
              label: Text(tr('클라우드 컴퓨터', 'Cloud computer')),
            ),
          ],
          selected: {runOn},
          onSelectionChanged: (value) => setState(() => runOn = value.first),
        ),
        _Footer(
          !cloudChecked
              ? tr(
                  keepWords('클라우드 컴퓨터를 쓸 수 있는지 확인하는 중이에요…'),
                  'Checking whether a cloud computer is available…',
                )
              : runOn == 'maus'
              ? tr(
                  keepWords('연결된 컴퓨터에서 이 봇의 모델과 컴퓨터 설정으로 실행해요.'),
                  "Runs on the connected computer with this bot's model and computer settings.",
                )
              : cloud != null && cloudReady(cloud!.$1, cloud!.$2, engine)
              ? tr(
                  keepWords(
                    '봇의 모델이 루틴을 실행할 때마다 클라우드 컴퓨터가 켜져요. 예약 시간에 실행하려면 OpenMausBot을 켜 두세요.',
                  ),
                  "The cloud computer starts each time the bot runs the routine. Keep OpenMausBot running for scheduled runs to start.",
                )
              : cloud == null
              ? tr(
                  keepWords('클라우드 컴퓨터 상태를 확인할 수 없어요.'),
                  "Can't check the cloud computer right now.",
                )
              : tr(
                  keepWords(
                    '실행 위치는 클라우드로 유지돼요. 루틴을 실행하려면 클라우드 컴퓨터를 준비하고, 봇에 컴퓨터를 쓸 수 있는 모델을 설정하세요.',
                  ),
                  "The routine keeps its cloud setting. To run it, set up a cloud computer and choose a model that can use it.",
                ),
        ),
        RoutineHeading(tr('일정', 'Schedule')),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (draft.kind == ScheduleKind.unknown)
              ChoiceChip(
                label: Text(tr('새 버전의 일정', 'Schedule from a newer version')),
                selected: true,
              ),
            for (final entry in scheduleKindLabels.entries)
              ChoiceChip(
                label: Text(entry.value),
                selected: draft.kind == entry.key,
                onSelected: (_) => _kind(entry.key),
              ),
          ],
        ),
        const SizedBox(height: 8),
        ..._schedule(),
        if (newer && repeats)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('한 대화에서 이어가기', 'Keep one conversation')),
            subtitle: Text(
              sameConversation
                  ? tr(
                      keepWords('지난 실행의 내용을 기억하며 같은 대화에서 이어서 일해요.'),
                      'Each run continues the same chat and remembers the last one.',
                    )
                  : tr(
                      keepWords('실행할 때마다 새 대화에서 처음부터 시작해요.'),
                      'Each run starts over in a new chat.',
                    ),
            ),
            value: sameConversation,
            onChanged: (on) => setState(() => sameConversation = on),
          ),
        _Footer(
          [
            if (!newer)
              tr(
                keepWords('실행할 때마다 새로운 맥락으로 시작하고 결과는 한 대화에 모여요.'),
                'Each run starts fresh, and the results collect in one chat.',
              ),
            draft.kind == ScheduleKind.interval
                ? tr(
                    keepWords('아직 실행 중인 작업이 있으면 다음 차례를 건너뛰어요.'),
                    'If a run is still going, the next one is skipped.',
                  )
                : tr(
                    keepWords('시간은 연결된 컴퓨터의 시간대를 따라요.'),
                    "Times follow the connected computer's time zone.",
                  ),
          ].join(' '),
        ),
        if (newer) ...[
          RoutineHeading(tr('모델과 알림', 'Model and alert')),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('이 루틴의 모델', "This routine's model")),
            subtitle: Text(
              selectionLabel(widget.book.store, model) ??
                  tr('봇의 모델 그대로', "The bot's own model"),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: _pickModel,
          ),
          TextField(
            controller: pushLine,
            maxLength: pushLineLimit,
            decoration: InputDecoration(
              labelText: tr('완료 알림 문구 (선택)', 'Finished alert (optional)'),
              hintText: tr('예: 아침 브리핑이 준비됐어요', 'e.g. Morning brief is ready'),
            ),
          ),
        ],
        RoutineHeading(tr('고급', 'Advanced')),
        DropdownButtonFormField<int?>(
          initialValue: timeout,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: tr('이 시간이 지나도 실행 중이면 멈추기', 'Time limit per run'),
          ),
          items: [
            DropdownMenuItem<int?>(
              value: null,
              child: Text(
                noLimitText(
                  widget.book.runLimits,
                  room: seed?['groupId'] != null,
                ),
              ),
            ),
            for (final minutes in {...timeoutOptions, ?timeout})
              DropdownMenuItem<int?>(
                value: minutes,
                child: Text(durationText(Duration(minutes: minutes))),
              ),
          ],
          onChanged: (value) => setState(() => timeout = value),
        ),
        _Footer(
          tr(
            keepWords('실행 시간 한도는 선택 사항이에요. 한도를 넘긴 실행만 멈추며 반복 일정은 그대로예요.'),
            "Optional. Stops a run that exceeds this limit and keeps the repeat schedule.",
          ),
        ),
      ],
    ),
  );

  List<Widget> _schedule() {
    final timeRow = _ValueRow(
      label: tr('시간', 'Time'),
      value: timeText(draft.hour, draft.minute),
      onTap: _pickTime,
    );
    switch (draft.kind) {
      case ScheduleKind.unknown:
        return [
          _Footer(
            tr(
              keepWords(
                '새 버전의 OpenMausBot에서 만든 일정이에요. 저장하려면 위에서 다른 일정 방식을 골라 주세요.',
              ),
              'This schedule was made in a newer version of OpenMausBot. To save, pick a different schedule type above.',
            ),
          ),
        ];
      case ScheduleKind.once:
        return [
          _ValueRow(
            label: tr('실행 시각', 'Run at'),
            value: stampText(draft.onceAt),
            onTap: () async {
              final picked = await _pickInstant(draft.onceAt, future: true);
              if (picked != null) setState(() => draft.onceAt = picked);
            },
          ),
        ];
      case ScheduleKind.daily || ScheduleKind.weekdays:
        return [timeRow];
      case ScheduleKind.weekly:
        return [
          timeRow,
          Wrap(
            spacing: 6,
            children: [
              for (final day in const [1, 2, 3, 4, 5, 6, 0])
                FilterChip(
                  label: Text(weekdayNames[day]),
                  selected: draft.days.contains(day),
                  onSelected: (on) => setState(
                    () => on ? draft.days.add(day) : draft.days.remove(day),
                  ),
                ),
            ],
          ),
        ];
      case ScheduleKind.monthly:
        return [
          DropdownButtonFormField<int>(
            initialValue: draft.monthDay,
            decoration: InputDecoration(labelText: tr('날짜', 'Day')),
            items: [
              for (var day = 1; day <= 31; day++)
                DropdownMenuItem(
                  value: day,
                  child: Text(tr('매월 $day일', '${ordinal(day)} of every month')),
                ),
              DropdownMenuItem(
                value: 0,
                child: Text(tr('매월 마지막 날', 'Last day of every month')),
              ),
            ],
            onChanged: (value) => setState(() => draft.monthDay = value ?? 1),
          ),
          timeRow,
          if (draft.monthDay > 28)
            _Footer(
              tr('그 날짜가 없는 달에는 건너뛰어요.', 'Months without that day are skipped.'),
            ),
          _zoneField(),
        ];
      case ScheduleKind.interval:
        return [
          Wrap(
            spacing: 8,
            children: [
              for (final minutes in intervalPresets)
                ChoiceChip(
                  label: Text(everyLabel(minutes)),
                  selected: !customInterval && draft.everyMinutes == minutes,
                  onSelected: (_) => setState(() {
                    customInterval = false;
                    draft.everyMinutes = minutes;
                    custom.text = '$minutes';
                  }),
                ),
              ChoiceChip(
                label: Text(tr('직접 입력', 'Custom')),
                selected: customInterval,
                onSelected: (_) => setState(() => customInterval = true),
              ),
            ],
          ),
          if (customInterval)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: TextField(
                controller: custom,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(4),
                ],
                decoration: InputDecoration(
                  labelText: tr('반복 간격', 'Interval'),
                  suffixText: tr('분', 'min'),
                  helperText: tr(
                    '5분부터 1440분(24시간)까지',
                    '5 to 1440 minutes (24 hours)',
                  ),
                  errorText: draft.problem() != null && custom.text.isNotEmpty
                      ? tr(
                          '5부터 1440 사이의 숫자를 입력해 주세요.',
                          'Enter a number from 5 to 1440.',
                        )
                      : null,
                ),
                onChanged: (text) =>
                    setState(() => draft.everyMinutes = int.tryParse(text)),
              ),
            ),
          _ValueRow(
            label: tr('시작 기준', 'Starts from'),
            value: stampText(draft.anchor),
            onTap: () async {
              final picked = await _pickInstant(draft.anchor, future: false);
              if (picked != null) setState(() => draft.anchor = picked);
            },
          ),
          if (object(draft.original?['window']) != null ||
              draft.original?['weekdays'] is List ||
              draft.original?['endsAt'] != null)
            _Footer(
              tr(
                keepWords('요일, 실행 시간대, 종료 날짜 제한은 컴퓨터에서 정한 값으로 실행해요.'),
                'The routine uses the day, time window, and end date limits set on your computer.',
              ),
            ),
        ];
      case ScheduleKind.cron:
        final issue = draft.problem();
        final local = localTimeZone();
        final zoneText = zone.text.trim();
        List<DateTime> preview = [];
        if (issue == null && (zoneText == 'UTC' || zoneText == local)) {
          final parsed = CronSchedule.parse(cron.text);
          preview = zoneText == 'UTC'
              ? parsed
                    .nextRuns(DateTime.now().toUtc(), 3)
                    .map((at) => at.toLocal())
                    .toList()
              : parsed.nextRuns(DateTime.now(), 3);
        }
        return [
          TextField(
            controller: cron,
            autocorrect: false,
            style: const TextStyle(fontFamily: 'monospace'),
            decoration: InputDecoration(
              labelText: tr(
                '크론 식 (분 시 일 월 요일)',
                'Cron expression (minute hour day month weekday)',
              ),
              hintText: '0 9 * * 1-5',
              errorText: issue,
              errorMaxLines: 3,
              helperText: issue == null
                  ? cronLabel(cron.text, zoneText, localZone: local)
                  : null,
            ),
            onChanged: (text) => setState(() => draft.cron = text),
          ),
          const SizedBox(height: 10),
          _zoneField(),
          if (preview.isNotEmpty)
            _Footer(
              tr(
                '다음 실행: ${preview.map((at) => stampText(at)).join(', ')}',
                'Next runs: ${preview.map((at) => stampText(at)).join('; ')}',
              ),
            ),
        ];
    }
  }

  Widget _zoneField() => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: TextField(
      controller: zone,
      autocorrect: false,
      decoration: InputDecoration(
        labelText: tr('시간대', 'Time zone'),
        helperText: tr(
          'Asia/Seoul, UTC처럼 IANA 이름으로 입력해요.',
          'Use an IANA name, like America/New_York or UTC.',
        ),
      ),
      onChanged: (text) => setState(() => draft.timeZone = text),
    ),
  );
}

class RoutineHeading extends StatelessWidget {
  const RoutineHeading(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 22, bottom: 10),
    child: Text(
      text,
      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
    ),
  );
}

class _Footer extends StatelessWidget {
  const _Footer(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 13,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

class _ValueRow extends StatelessWidget {
  const _ValueRow({
    required this.label,
    required this.value,
    required this.onTap,
  });
  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    trailing: Text(
      value,
      style: TextStyle(
        color: Theme.of(context).colorScheme.primary,
        fontSize: 16,
        fontWeight: FontWeight.w600,
      ),
    ),
    onTap: onTap,
  );
}
