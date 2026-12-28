import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'transcript.dart';

/// A short label for the model a chat runs on.
String modelLabel(Workspace store, Conversation chat) =>
    selectionLabel(store, store.modelFor(chat)) ?? tr('모델', 'Model');

/// The label of a saved model [selection], or null while none is saved.
String? selectionLabel(Workspace store, Json? selection) {
  final model = field(selection, 'model');
  if (model == null) return null;
  final instance = objects(
    store.instances,
  ).where((i) => i['instanceId'] == selection!['instanceId']).firstOrNull;
  final label = objects(
    object(instance?['models'])?['options'],
  ).where((o) => o['id'] == model).map((o) => field(o, 'label')).firstOrNull;
  final effort = field(selection, 'effort');
  return effort == null
      ? label ?? model
      : '${label ?? model} · ${effortLabel(effort)}';
}

/// Picks the engine, model and effort for this thread (bots only).
Future<void> showModelPicker(
  BuildContext context,
  Workspace store,
  Conversation chat,
) => _showPicker(
  context,
  store,
  current: () => store.modelFor(chat),
  busy: () => store.busy(chat),
  apply: (selection) => store.setModel(chat, selection!),
);

/// Picks a model that is kept by the caller, or null for [inherit]'s own.
Future<void> showModelChoice(
  BuildContext context,
  Workspace store, {
  required Json? selected,
  required String inherit,
  required ValueChanged<Json?> onChanged,
}) {
  var current = selected;
  return _showPicker(
    context,
    store,
    current: () => current,
    busy: () => false,
    inherit: inherit,
    apply: (selection) async => onChanged(current = selection),
  );
}

Future<void> _showPicker(
  BuildContext context,
  Workspace store, {
  required Json? Function() current,
  required bool Function() busy,
  required Future<void> Function(Json? selection) apply,
  String? inherit,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (sheet) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: .6,
    maxChildSize: .95,
    builder: (sheet, scroll) => _ModelPicker(
      store: store,
      current: current,
      busy: busy,
      apply: apply,
      inherit: inherit,
      scroll: scroll,
    ),
  ),
);

class _ModelPicker extends StatefulWidget {
  const _ModelPicker({
    required this.store,
    required this.current,
    required this.busy,
    required this.apply,
    required this.inherit,
    required this.scroll,
  });
  final Workspace store;
  final Json? Function() current;
  final bool Function() busy;
  final Future<void> Function(Json? selection) apply;

  /// Offers no model of its own, under this name.
  final String? inherit;
  final ScrollController scroll;

  @override
  State<_ModelPicker> createState() => _ModelPickerState();
}

class _ModelPickerState extends State<_ModelPicker> {
  late final _connectionApi = widget.store.api;
  late Future<List<Json>> instances = widget.store.loadInstances();
  bool saving = false;

  Future<void> _apply(String instance, String model, String? effort) =>
      _save({'instanceId': instance, 'model': model, 'effort': ?effort});

  Future<void> _save(Json? selection) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await widget.apply(selection);
    } catch (failure) {
      if (mounted) notice(context, readable(failure));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      if (!identical(widget.store.api, _connectionApi)) {
        return Center(
          child: Text(
            tr(
              '연결된 컴퓨터가 바뀌었어요. 모델 설정을 다시 열어 주세요.',
              'You switched computers. Open model settings again.',
            ),
          ),
        );
      }
      return _modelList();
    },
  );

  Widget _modelList() => FutureBuilder<List<Json>>(
    future: instances,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Center(
          child: TextButton.icon(
            onPressed: () =>
                setState(() => instances = widget.store.loadInstances()),
            icon: const Icon(Icons.refresh),
            label: Text(
              tr('모델 목록을 불러오지 못했어요. 다시 시도', "Couldn't load models. Try again"),
            ),
          ),
        );
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final current = widget.current();
      final busy = widget.busy();
      final theme = Theme.of(context);
      return ListView(
        controller: widget.scroll,
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    tr('모델', 'Model'),
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                if (saving)
                  const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
          ),
          if (busy)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
              child: Text(
                tr(
                  '모델을 바꾸려면 먼저 봇을 멈춰 주세요.',
                  'Stop the bot first to change its model.',
                ),
              ),
            ),
          if (widget.inherit case final label?)
            ListTile(
              enabled: !saving,
              leading: Icon(
                current == null
                    ? Icons.radio_button_checked
                    : Icons.radio_button_off,
              ),
              title: Text(label),
              onTap: () => _save(null),
            ),
          for (final instance in snapshot.data!)
            ..._instance(instance, current, busy),
        ],
      );
    },
  );

  List<Widget> _instance(Json instance, Json? current, bool busy) {
    final id = field(instance, 'instanceId');
    if (id == null) return const [];
    final available =
        field(object(instance['snapshot']), 'state') == 'available';
    final models = object(instance['models']);
    final options = objects(models?['options']);
    final efforts = (object(instance['capabilities'])?['effortLevels'] is List)
        ? (object(instance['capabilities'])!['effortLevels'] as List)
              .whereType<String>()
              .toList()
        : const <String>[];
    final selected = current?['instanceId'] == id;
    final effort = selected ? field(current, 'effort') : null;
    final enabled = available && !busy && !saving;
    return [
      ListTile(
        dense: true,
        title: Text(
          field(instance, 'displayName') ?? field(instance, 'driverKind') ?? id,
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
        subtitle: available
            ? null
            : Text(tr('지금은 사용할 수 없어요.', 'Unavailable for now.')),
      ),
      if (selected && efforts.isNotEmpty && field(current, 'model') != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(tr('추론 강도', 'Reasoning effort')),
              ChoiceChip(
                label: Text(tr('기본', 'Default')),
                selected: effort == null,
                onSelected: enabled
                    ? (_) => _apply(id, field(current, 'model')!, null)
                    : null,
              ),
              for (final level in efforts)
                ChoiceChip(
                  label: Text(effortLabel(level)),
                  selected: effort == level,
                  onSelected: enabled
                      ? (_) => _apply(id, field(current, 'model')!, level)
                      : null,
                ),
            ],
          ),
        ),
      for (final option in options)
        if (field(option, 'id') case final model?)
          ListTile(
            enabled: enabled,
            leading: Icon(
              selected && current?['model'] == model
                  ? Icons.radio_button_checked
                  : Icons.radio_button_off,
            ),
            title: Text(field(option, 'label') ?? model),
            subtitle: model == field(models, 'default')
                ? Text(tr('기본 모델', 'Default model'))
                : null,
            onTap: () =>
                _apply(id, model, efforts.contains(effort) ? effort : null),
          ),
    ];
  }
}
