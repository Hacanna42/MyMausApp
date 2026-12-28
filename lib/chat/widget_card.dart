import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../app_language.dart';
import '../home/home_kit.dart' show pairComputer;
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'cards_kit.dart';
import 'cards_receipts.dart' show openCardThread;

/// One pressable thing in a widget, as the computer numbers them: buttons
/// and list rows by node id, then the root's `confirm` and `cancel`.
typedef WidgetPress = ({String ref, String label, Json action, String? tone});

const _fieldTypes = {
  'Select',
  'DatePicker',
  'TimePicker',
  'DayPicker',
  'Checkbox',
  'RadioGroup',
  'Input',
  'Textarea',
};
const _clientActions = {'open_url', 'open_thread', 'open_phone_pairing'};
final _conversationId = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');

Conversation? _widgetThread(Workspace store, Json? payload) {
  final room = payload?.containsKey('groupId') == true;
  if (room == (payload?.containsKey('botId') == true)) return null;
  final id = payload?[room ? 'groupId' : 'botId'];
  final thread = payload?['threadId'];
  if (id is! String ||
      thread is! String ||
      !_conversationId.hasMatch(id) ||
      !_conversationId.hasMatch(thread)) {
    return null;
  }
  final owner = (room ? store.rooms : store.bots)[id];
  if (owner == null) return null;
  final task = objects(
    owner['tasks'],
  ).where((task) => task['threadId'] == thread).firstOrNull;
  if (task == null &&
      // With these the list is not whole: finished routine runs are missing.
      object(owner['threadCounts']) == null &&
      owner['threadId'] != thread &&
      owner['mainThreadId'] != thread) {
    return null;
  }
  return Conversation(
    id,
    thread,
    words(task, 'title') ?? words(owner, 'name') ?? tr('대화', 'Chat'),
    room: room,
  );
}

List<Json> _children(Json node) => [
  for (final child in (node['children'] as List?) ?? const [])
    if (child is Json) child,
];

void _walk(
  Json node,
  void Function(Json node, List<Json> ancestors) visit, [
  List<Json> ancestors = const [],
]) {
  visit(node, ancestors);
  for (final child in _children(node)) {
    _walk(child, visit, [...ancestors, node]);
  }
}

String _firstText(Json node) {
  String? found;
  _walk(node, (child, _) {
    found ??= switch (child['type']) {
      'Text' || 'Title' || 'Caption' || 'Label' => words(child, 'value'),
      _ => null,
    };
  });
  return found ?? '';
}

/// Every press in document order, labelled the way the computer records it.
List<WidgetPress> widgetPresses(Json root) {
  final found = <({WidgetPress press, String? row})>[];
  _walk(root, (node, ancestors) {
    final type = node['type'];
    if (type == 'Button') {
      if (node['disabled'] == true) return;
      final form = ancestors.lastWhere(
        (a) => a['type'] == 'Form',
        orElse: () => const {},
      );
      final own = object(node['onClickAction']);
      final submitted = node['submit'] == true
          ? object(form['onSubmitAction'])
          : null;
      final action = own ?? submitted;
      if (action == null) return;
      final row = ancestors.lastWhere(
        (a) => const {'ListViewItem', 'Table.Row', 'Row'}.contains(a['type']),
        orElse: () => const {},
      );
      found.add((
        press: (
          ref: field(node, 'id') ?? '',
          label: field(node, 'label') ?? '',
          action: action,
          tone: node['submit'] == true ? 'submit' : null,
        ),
        row: row.isEmpty ? null : _firstText(row),
      ));
    } else if (type == 'ListViewItem' &&
        object(node['onClickAction']) != null) {
      found.add((
        press: (
          ref: field(node, 'id') ?? '',
          label: _firstText(node),
          action: object(node['onClickAction'])!,
          tone: null,
        ),
        row: null,
      ));
    }
  });
  for (final key in const ['confirm', 'cancel']) {
    final spec = object(root[key]);
    final action = object(spec?['action']);
    if (spec != null && action != null) {
      found.add((
        press: (
          ref: key,
          label: field(spec, 'label') ?? '',
          action: action,
          tone: key,
        ),
        row: null,
      ));
    }
  }
  final counts = <String, int>{};
  for (final entry in found) {
    counts[entry.press.label] = (counts[entry.press.label] ?? 0) + 1;
  }
  return [
    for (final (:press, :row) in found)
      row != null && press.label.isNotEmpty && counts[press.label]! > 1
          ? (
              ref: press.ref,
              label: '${press.label}: $row',
              action: press.action,
              tone: press.tone,
            )
          : press,
  ];
}

/// The named fields under [scope], with what each holds before any edit.
Map<String, Object> widgetInitialValues(Json scope) {
  final values = <String, Object>{};
  _walk(scope, (node, _) {
    final name = field(node, 'name');
    if (name == null) return;
    final type = node['type'];
    if (type == 'Checkbox') {
      values[name] = node['defaultChecked'] == true;
    } else if (_fieldTypes.contains(type) || type == 'ListView') {
      values[name] = field(node, 'defaultValue') ?? '';
    }
  });
  return values;
}

/// Where a press collects its values: the nearest Form around it, else all.
Json widgetScope(Json root, String ref) {
  Json scope = root;
  _walk(root, (node, ancestors) {
    if (node['id'] == ref) {
      scope = ancestors.lastWhere(
        (a) => a['type'] == 'Form',
        orElse: () => root,
      );
    }
  });
  return scope;
}

/// A widget the bot drew in the chat: text, tables, charts, form fields and
/// buttons. A press goes back as one message the bot reads.
class WidgetCard extends StatefulWidget {
  const WidgetCard({
    super.key,
    required this.store,
    required this.chat,
    required this.message,
    required this.payload,
    this.bare = false,
  });

  final Workspace store;
  final Conversation chat;
  final Json message;
  final Json payload;

  /// Without the frame and label of a chat card, as on the home screen.
  final bool bare;

  @override
  State<WidgetCard> createState() => _WidgetCardState();
}

class _WidgetCardState extends State<WidgetCard> with CardAction {
  final _edits = <String, Object>{};
  final _controllers = <String, TextEditingController>{};
  String? _pressed;
  Json? _settledHere;
  late final MausApi? _api;

  @override
  void initState() {
    super.initState();
    _api = widget.store.api;
  }

  Json get _root => object(widget.payload['root']) ?? const {};
  Json? get _settled => object(widget.payload['settled']) ?? _settledHere;

  @override
  void didUpdateWidget(WidgetCard old) {
    super.didUpdateWidget(old);
    // A new revision renumbers the nodes, so earlier edits no longer fit.
    if (old.payload['rev'] != widget.payload['rev']) {
      _edits.clear();
      for (final controller in _controllers.values) {
        controller.dispose();
      }
      _controllers.clear();
      _settledHere = null;
    }
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Map<String, Object> get _values => {
    ...widgetInitialValues(_root),
    ..._edits,
    ...?(object(_settled?['values'])?.cast<String, Object>()),
  };

  bool get _live => _settled == null && widget.store.connected && !sending;

  bool _enabled(WidgetPress? press) =>
      press != null &&
      identical(_api, widget.store.api) &&
      (_clientActions.contains(field(press.action, 'type')) || _live);

  Future<void> _press(String ref) async {
    final press = widgetPresses(_root).where((p) => p.ref == ref).firstOrNull;
    if (press == null || !_enabled(press)) return;
    final type = field(press.action, 'type');
    if (_clientActions.contains(type)) {
      final payload = object(press.action['payload']);
      switch (type) {
        case 'open_url':
          final link = safeLink(field(payload, 'url'));
          if (link != null) await openLink(context, link);
        case 'open_thread':
          final target = _widgetThread(widget.store, payload);
          if (target == null) {
            notice(
              context,
              tr(
                '이 컴퓨터에서 해당 대화를 열 수 없어요.',
                "That chat can't be opened on this computer.",
              ),
            );
          } else if (target.thread != widget.chat.thread) {
            await openCardThread(context, widget.store, widget.chat, target);
          }
        case 'open_phone_pairing':
          final store = widget.store;
          final navigator = Navigator.of(context);
          await pairComputer(context, store);
          if (navigator.mounted && !identical(_api, store.api)) {
            navigator.popUntil((route) => route.isFirst);
          }
      }
      return;
    }
    Map<String, Object>? values;
    if (press.tone != 'cancel') {
      final scope = widgetScope(_root, ref);
      final all = _values;
      values = {};
      String? missing;
      _walk(scope, (node, _) {
        final name = field(node, 'name');
        if (name == null ||
            !(_fieldTypes.contains(node['type']) ||
                node['type'] == 'ListView')) {
          return;
        }
        final value = all[name] ?? (node['type'] == 'Checkbox' ? false : '');
        values![name] = value;
        if (press.tone != null &&
            node['required'] == true &&
            (value == '' || value == false)) {
          missing ??= field(node, 'label') ?? name;
        }
      });
      if (missing != null) {
        notice(context, tr('$missing 항목을 채워 주세요.', 'Fill in $missing.'));
        return;
      }
    }
    setState(() => _pressed = ref);
    final sendId = requestId();
    final done = await act(() async {
      final api = widget.store.api ?? (throw const ApiError(401));
      await api.call(
        'POST',
        '${widget.chat.path}/messages',
        body: {
          'threadId': widget.chat.thread,
          'sendId': sendId,
          'widgetAction': {
            'messageId': field(widget.message, 'id'),
            'ref': ref,
            'values': ?values,
            'rev': widget.payload['rev'] ?? 0,
          },
        },
      );
    });
    if (!mounted) return;
    setState(() {
      _pressed = null;
      if (done) {
        _settledHere = {
          'ref': ref,
          'label': press.label,
          'tone': press.tone,
          'values': ?values,
        };
      }
    });
    if (done) await widget.store.reload(widget.chat).catchError((Object _) {});
  }

  @override
  Widget build(BuildContext context) {
    final root = _root;
    final settled = _settled;
    final title = words(root, 'title');
    final caption = words(root, 'caption');
    final status = object(root['status']) ?? const {};
    final presses = {for (final p in widgetPresses(root)) p.ref: p};
    final confirm = presses['confirm'];
    final cancel = presses['cancel'];
    bool showFooter(WidgetPress? press) =>
        press != null &&
        (settled == null ||
            _clientActions.contains(field(press.action, 'type')));
    final scheme = Theme.of(context).colorScheme;
    // The computer's own brief cards say what they are instead of "Widget".
    final (kindIcon, kind) = switch (field(
      object(object(root['i18n'])?['title']),
      'key',
    )) {
      'brief.card.title' => (Icons.wb_sunny_outlined, tr('브리핑', 'Brief')),
      'brief.card.prepTitle' => (
        Icons.event_note_outlined,
        tr('회의 준비', 'Meeting prep'),
      ),
      'brief.card.reminderOne' || 'brief.card.reminderMany' => (
        Icons.alarm_outlined,
        tr('곧 시작하는 회의', 'Starting soon'),
      ),
      _ => (Icons.widgets_outlined, tr('위젯', 'Widget')),
    };
    final children = [
      if (title != null) CardTitle(title),
      if (caption != null)
        Padding(
          padding: const EdgeInsets.only(top: 2, bottom: 4),
          child: Text(
            caption,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      if (root['type'] == 'ListView')
        _list(root)
      else
        ..._children(root).map(_node),
      if (showFooter(confirm) || showFooter(cancel))
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              if (showFooter(cancel))
                OutlinedButton(
                  onPressed: _enabled(cancel) ? () => _press('cancel') : null,
                  child: Text(cancel!.label),
                ),
              if (showFooter(confirm))
                FilledButton(
                  onPressed: _enabled(confirm) ? () => _press('confirm') : null,
                  child: _pressed == 'confirm'
                      ? const _Spinner()
                      : Text(confirm!.label),
                ),
            ],
          ),
        ),
      if (settled != null)
        CardNote(
          words(settled, 'label') ?? tr('답했어요', 'Answered'),
          icon: settled['tone'] == 'cancel'
              ? Icons.close
              : Icons.check_circle_outline,
        ),
    ];
    if (widget.bare) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: children,
      );
    }
    return CardFrame(
      icon: kindIcon,
      label: words(status, 'text') ?? words(root, 'meta') ?? kind,
      tone: settled == null ? moss : scheme.outline,
      children: children,
    );
  }

  Widget _node(Json node) {
    final type = field(node, 'type');
    return switch (type) {
      'Box' => field(node, 'direction') == 'row' ? _row(node) : _col(node),
      'Row' => _row(node),
      'Col' || 'Form' || 'Transition' => _col(node),
      'Spacer' => SizedBox(
        height: (node['minSize'] as num?)?.toDouble() ?? 8,
        width: (node['minSize'] as num?)?.toDouble() ?? 8,
      ),
      'Divider' => Divider(
        height: ((node['spacing'] as num?) ?? 12).toDouble(),
      ),
      'Table' => _table(node),
      'Text' || 'Title' || 'Caption' || 'Label' => _text(node),
      'Markdown' => MarkdownBody(
        data: field(node, 'value') ?? '',
        onTapLink: (_, href, _) {
          final link = safeLink(href);
          if (link != null) openLink(context, link);
        },
      ),
      'Image' => _image(node),
      'Icon' => Icon(
        _icon(field(node, 'name')),
        color: _ink(field(node, 'color')),
        size: _iconSize(field(node, 'size')),
      ),
      'Chart' => WidgetChart(node: node),
      'Badge' => _badge(node),
      'Progress' => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (words(node, 'label') case final label?)
              Text(label, style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: (node['value'] as num?)?.toDouble() ?? 0,
            ),
          ],
        ),
      ),
      'Button' => _button(node),
      'Select' => _select(node),
      'RadioGroup' => _radio(node),
      'Checkbox' => _checkbox(node),
      'Input' || 'Textarea' => _input(node),
      'DatePicker' => _date(node),
      'TimePicker' => _time(node),
      'DayPicker' => _days(node),
      'ListView' => _list(node),
      _ => const SizedBox.shrink(),
    };
  }

  double _gap(Json node) => ((node['gap'] as num?) ?? 8).toDouble();

  EdgeInsets? _padding(Json node) => switch (node['padding']) {
    final List<dynamic> sides when sides.length == 4 => EdgeInsets.fromLTRB(
      (sides[3] as num).toDouble(),
      (sides[0] as num).toDouble(),
      (sides[1] as num).toDouble(),
      (sides[2] as num).toDouble(),
    ),
    _ => null,
  };

  Widget _boxed(Json node, Widget child) {
    final padding = _padding(node);
    final scheme = Theme.of(context).colorScheme;
    final fill = switch (field(node, 'background')) {
      'secondary' || 'elevated' => scheme.surfaceContainerHighest,
      'tertiary' => scheme.surfaceContainerHigh,
      _ => null,
    };
    final border = node['border'] is num;
    if (padding == null && fill == null && !border) return child;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: fill,
        border: border ? Border.all(color: scheme.outlineVariant) : null,
        borderRadius: BorderRadius.circular(
          ((node['radius'] as num?) ?? 8).toDouble().clamp(0, 24),
        ),
      ),
      child: child,
    );
  }

  Widget _row(Json node) {
    final kids = _children(node);
    if (const {'Row', 'Box'}.contains(node['type'])) {
      if (_opener(kids) case final open?) return _openRow(node, kids, open);
    }
    final justify = switch (field(node, 'justify')) {
      'center' => MainAxisAlignment.center,
      'end' => MainAxisAlignment.end,
      'between' => MainAxisAlignment.spaceBetween,
      'around' => MainAxisAlignment.spaceAround,
      'evenly' => MainAxisAlignment.spaceEvenly,
      _ => MainAxisAlignment.start,
    };
    if (node['wrap'] == true) {
      return _boxed(
        node,
        Wrap(
          spacing: _gap(node),
          runSpacing: _gap(node),
          children: kids.map(_node).toList(),
        ),
      );
    }
    return _boxed(
      node,
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: justify,
          crossAxisAlignment: field(node, 'align') == 'start'
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            for (final (index, child) in kids.indexed) ...[
              if (index > 0) SizedBox(width: _gap(node)),
              if (child['type'] == 'Spacer')
                const Spacer()
              else if (child['flex'] is num || child['type'] != 'Icon')
                Flexible(
                  flex:
                      ((child['flex'] as num?) ??
                              (_fieldTypes.contains(child['type']) ? 4 : 1))
                          .ceil(),
                  fit: child['flex'] is num ? FlexFit.tight : FlexFit.loose,
                  child: _node(child),
                )
              else
                _node(child),
            ],
          ],
        ),
      ),
    );
  }

  /// The one button that opens a chat beside some text, like a routine row
  /// in the brief. Any other button there may only open a link.
  Json? _opener(List<Json> kids) {
    String? kind(Json button) => button['disabled'] == true
        ? null
        : field(object(button['onClickAction']), 'type');
    final buttons = kids.where((kid) => kid['type'] == 'Button').toList();
    final opens = buttons.where((b) => kind(b) == 'open_thread').toList();
    if (opens.length != 1 || buttons.length == kids.length) return null;
    if (!buttons.every(
      (b) => identical(b, opens.single) || kind(b) == 'open_url',
    )) {
      return null;
    }
    return opens.single;
  }

  /// The whole row opens the chat, marked by a chevron instead of a repeated
  /// "Open" button; link buttons sit under the text.
  Widget _openRow(Json node, List<Json> kids, Json open) {
    final ref = field(open, 'id') ?? '';
    final press = widgetPresses(_root).where((p) => p.ref == ref).firstOrNull;
    final onTap = _enabled(press) ? () => _press(ref) : null;
    // A preview under the name stays at two lines; the chat has the rest.
    Json clamp(Json node) => {
      ...node,
      if (node['type'] == 'Caption' && node['maxLines'] == null) 'maxLines': 2,
      if (node['children'] is List)
        'children': _children(node).map(clamp).toList(),
    };
    final content = [
      for (final kid in kids)
        if (kid['type'] != 'Button') clamp(kid),
    ];
    final links = [
      for (final kid in kids)
        if (kid['type'] == 'Button' && !identical(kid, open)) kid,
    ];
    final said = <String>[];
    for (final kid in content) {
      _walk(kid, (child, _) {
        if (const {
          'Text',
          'Title',
          'Caption',
          'Label',
        }.contains(child['type'])) {
          if (words(child, 'value') case final value?) said.add(value);
        }
      });
    }
    final scheme = Theme.of(context).colorScheme;
    return _boxed(
      node,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            enabled: onTap != null,
            label: said.join(', '),
            hint: tr('대화 열기', 'Opens the chat'),
            excludeSemantics: true,
            onTap: onTap,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: EdgeInsets.only(top: 8, bottom: links.isEmpty ? 8 : 0),
                child: Row(
                  children: [
                    Expanded(
                      child: content.length == 1
                          ? _node(content.single)
                          : _row({...node, 'children': content}),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.chevron_right,
                      size: 20,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (links.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Wrap(
                spacing: 12,
                children: [for (final link in links) _linkButton(link)],
              ),
            ),
        ],
      ),
    );
  }

  Widget _linkButton(Json node) {
    final ref = field(node, 'id') ?? '';
    final press = widgetPresses(_root).where((p) => p.ref == ref).firstOrNull;
    return TextButton.icon(
      onPressed: _enabled(press) ? () => _press(ref) : null,
      icon: const Icon(Icons.open_in_new, size: 16),
      label: Text(field(node, 'label') ?? ''),
      style: TextButton.styleFrom(
        padding: const EdgeInsetsDirectional.only(end: 8),
        minimumSize: const Size(0, 40),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _col(Json node) {
    final kids = _children(node);
    return _boxed(
      node,
      Column(
        crossAxisAlignment: switch (field(node, 'align')) {
          'center' => CrossAxisAlignment.center,
          'end' => CrossAxisAlignment.end,
          _ => CrossAxisAlignment.stretch,
        },
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, child) in kids.indexed) ...[
            if (index > 0) SizedBox(height: _gap(node)),
            _node(child),
          ],
        ],
      ),
    );
  }

  Color? _ink(String? color) {
    final scheme = Theme.of(context).colorScheme;
    return switch (color) {
      'secondary' || 'tertiary' => scheme.onSurfaceVariant,
      'success' => moss,
      'warning' => cardAmber,
      'danger' => cardRed,
      _ => null,
    };
  }

  Widget _text(Json node) {
    final type = node['type'];
    final theme = Theme.of(context).textTheme;
    final size = field(node, 'size');
    var style = switch (type) {
      'Title' => switch (size) {
        'sm' => theme.titleSmall,
        'lg' || 'xl' => theme.titleLarge,
        '2xl' || '3xl' || '4xl' || '5xl' => theme.headlineSmall,
        _ => theme.titleMedium,
      },
      'Caption' => theme.bodySmall,
      'Label' => theme.labelLarge,
      _ => switch (size) {
        'xs' || 'sm' => theme.bodySmall,
        'lg' || 'xl' => theme.bodyLarge,
        _ => theme.bodyMedium,
      },
    };
    style = style?.copyWith(
      color:
          _ink(field(node, 'color')) ??
          (type == 'Caption'
              ? Theme.of(context).colorScheme.onSurfaceVariant
              : null),
      fontWeight: switch (field(node, 'weight')) {
        'medium' => FontWeight.w500,
        'semibold' => FontWeight.w600,
        'bold' => FontWeight.w700,
        _ => type == 'Title' ? FontWeight.w600 : null,
      },
      fontStyle: node['italic'] == true ? FontStyle.italic : null,
      decoration: node['lineThrough'] == true
          ? TextDecoration.lineThrough
          : null,
    );
    final lines =
        (node['maxLines'] as num?)?.toInt() ??
        (node['truncate'] == true ? 1 : null);
    return Text(
      field(node, 'value') ?? '',
      style: style,
      maxLines: lines,
      overflow: lines == null ? null : TextOverflow.ellipsis,
      textAlign: switch (field(node, 'textAlign')) {
        'center' => TextAlign.center,
        'end' => TextAlign.end,
        _ => null,
      },
    );
  }

  Widget _image(Json node) {
    final src = safeLink(field(node, 'src'));
    if (src == null) return const SizedBox.shrink();
    final height = (node['height'] as num?)?.toDouble();
    final width = (node['width'] as num?)?.toDouble();
    final ratio = (node['aspectRatio'] as num?)?.toDouble();
    Widget image = Image.network(
      src.toString(),
      height: height,
      width: width,
      fit: field(node, 'fit') == 'contain' ? BoxFit.contain : BoxFit.cover,
      semanticLabel: field(node, 'alt'),
      errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
    );
    if (ratio != null && height == null) {
      image = AspectRatio(aspectRatio: ratio, child: image);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(
        ((node['radius'] as num?) ?? 8).toDouble().clamp(0, 24),
      ),
      child: image,
    );
  }

  Widget _badge(Json node) {
    final scheme = Theme.of(context).colorScheme;
    final tone = switch (field(node, 'color')) {
      'success' => moss,
      'danger' => cardRed,
      'warning' => cardAmber,
      'info' => scheme.primary,
      'discovery' => scheme.tertiary,
      _ => scheme.onSurfaceVariant,
    };
    final solid = field(node, 'variant') == 'solid';
    return Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: solid ? tone : tone.withValues(alpha: .12),
          border: field(node, 'variant') == 'outline'
              ? Border.all(color: tone)
              : null,
          borderRadius: BorderRadius.circular(node['pill'] == false ? 6 : 99),
        ),
        child: Text(
          field(node, 'label') ?? '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: solid ? Colors.white : tone,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _button(Json node) {
    final ref = field(node, 'id') ?? '';
    final press = widgetPresses(_root).where((p) => p.ref == ref).firstOrNull;
    final enabled = _enabled(press);
    final label = field(node, 'label') ?? '';
    final start = field(node, 'iconStart');
    // The computer names one of five looks; older widgets used variants.
    final look = switch (node['style']) {
      final String style => style,
      _ => switch (field(object(node['style']), 'variant') ??
          field(node, 'variant')) {
        'solid' => 'primary',
        'ghost' || 'link' => 'quiet',
        final String other => other,
        null => node['submit'] == true ? 'primary' : 'secondary',
      },
    };
    final scheme = Theme.of(context).colorScheme;
    final child = _pressed == ref
        ? const _Spinner()
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (start != null) ...[
                Icon(_icon(start), size: 18),
                const SizedBox(width: 6),
              ],
              Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
              if (field(node, 'iconEnd') case final end?) ...[
                const SizedBox(width: 6),
                Icon(_icon(end), size: 18),
              ],
            ],
          );
    final onPressed = enabled ? () => _press(ref) : null;
    final button = switch (look) {
      'primary' => FilledButton(onPressed: onPressed, child: child),
      'danger' => FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: scheme.error,
          foregroundColor: scheme.onError,
        ),
        child: child,
      ),
      'outline' => OutlinedButton(onPressed: onPressed, child: child),
      'quiet' => TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(foregroundColor: scheme.onSurfaceVariant),
        child: child,
      ),
      // Secondary is a quiet gray, so the one primary press stands out.
      _ => FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: scheme.onSurface.withValues(alpha: 0.07),
          foregroundColor: scheme.onSurface,
        ),
        child: child,
      ),
    };
    return node['block'] == true
        ? SizedBox(width: double.infinity, child: button)
        : Align(alignment: Alignment.centerLeft, widthFactor: 1, child: button);
  }

  void _set(String name, Object value) => setState(() => _edits[name] = value);

  List<({String label, String value})> _options(Json node) => [
    for (final option in (node['options'] as List?) ?? const [])
      if (option is Json)
        (
          label: field(option, 'label') ?? field(option, 'value') ?? '',
          value: field(option, 'value') ?? '',
        ),
  ];

  Widget _labelled(Json node, Widget child) {
    final label = words(node, 'label');
    if (label == null || node['type'] == 'Checkbox') return child;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          node['required'] == true ? '$label *' : label,
          style: Theme.of(context).textTheme.labelLarge,
        ),
        const SizedBox(height: 4),
        child,
      ],
    );
  }

  bool _editable(Json node) => _live && node['disabled'] != true;

  Widget _select(Json node) {
    final name = field(node, 'name') ?? '';
    final value = '${_values[name] ?? ''}';
    final options = _options(node);
    return _labelled(
      node,
      DropdownButtonFormField<String>(
        initialValue: options.any((o) => o.value == value) ? value : null,
        isExpanded: true,
        hint: Text(field(node, 'placeholder') ?? tr('선택', 'Choose')),
        items: [
          for (final option in options)
            DropdownMenuItem(value: option.value, child: Text(option.label)),
        ],
        onChanged: _editable(node)
            ? (picked) => _set(name, picked ?? '')
            : null,
      ),
    );
  }

  Widget _radio(Json node) {
    final name = field(node, 'name') ?? '';
    final value = '${_values[name] ?? ''}';
    final editable = _editable(node);
    return _labelled(
      node,
      RadioGroup<String>(
        groupValue: value,
        onChanged: (picked) {
          if (editable && picked != null) _set(name, picked);
        },
        child: Wrap(
          direction: field(node, 'direction') == 'row'
              ? Axis.horizontal
              : Axis.vertical,
          children: [
            for (final option in _options(node))
              InkWell(
                onTap: editable ? () => _set(name, option.value) : null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Radio<String>(value: option.value, enabled: editable),
                    Text(option.label),
                    const SizedBox(width: 8),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _checkbox(Json node) {
    final name = field(node, 'name') ?? '';
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(field(node, 'label') ?? name),
      value: _values[name] == true,
      onChanged: _editable(node)
          ? (checked) => _set(name, checked == true)
          : null,
    );
  }

  Widget _input(Json node) {
    final name = field(node, 'name') ?? '';
    final controller = _controllers.putIfAbsent(
      name,
      () => TextEditingController(text: '${_values[name] ?? ''}'),
    );
    final area = node['type'] == 'Textarea';
    return _labelled(
      node,
      TextField(
        controller: controller,
        enabled: _editable(node),
        minLines: area ? ((node['rows'] as num?) ?? 3).toInt() : 1,
        maxLines: area ? ((node['maxRows'] as num?) ?? 8).toInt() : 1,
        keyboardType: switch (field(node, 'inputType')) {
          'number' => TextInputType.number,
          'email' => TextInputType.emailAddress,
          'tel' => TextInputType.phone,
          'url' => TextInputType.url,
          _ => area ? TextInputType.multiline : TextInputType.text,
        },
        decoration: InputDecoration(
          hintText: field(node, 'placeholder'),
          isDense: true,
          border: const OutlineInputBorder(),
        ),
        onChanged: (text) => _edits[name] = text,
      ),
    );
  }

  Widget _pickerField(
    Json node,
    String shown,
    VoidCallback? onTap,
    IconData icon,
  ) => _labelled(
    node,
    OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 18),
      label: Text(
        shown.isEmpty
            ? field(node, 'placeholder') ?? tr('선택', 'Choose')
            : shown,
      ),
    ),
  );

  Widget _date(Json node) {
    final name = field(node, 'name') ?? '';
    final value = '${_values[name] ?? ''}';
    DateTime? read(String? text) =>
        text == null ? null : DateTime.tryParse(text);
    return _pickerField(
      node,
      value,
      _editable(node)
          ? () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: read(value) ?? DateTime.now(),
                firstDate: read(field(node, 'min')) ?? DateTime(1900),
                lastDate: read(field(node, 'max')) ?? DateTime(2200),
              );
              if (picked != null) {
                _set(
                  name,
                  '${picked.year.toString().padLeft(4, '0')}-'
                  '${picked.month.toString().padLeft(2, '0')}-'
                  '${picked.day.toString().padLeft(2, '0')}',
                );
              }
            }
          : null,
      Icons.calendar_today_outlined,
    );
  }

  Widget _time(Json node) {
    final name = field(node, 'name') ?? '';
    final value = '${_values[name] ?? ''}';
    final parts = value.split(':');
    return _pickerField(
      node,
      value,
      _editable(node)
          ? () async {
              final picked = await showTimePicker(
                context: context,
                initialTime: parts.length == 2
                    ? TimeOfDay(
                        hour: int.tryParse(parts[0]) ?? 9,
                        minute: int.tryParse(parts[1]) ?? 0,
                      )
                    : const TimeOfDay(hour: 9, minute: 0),
              );
              if (picked != null) {
                _set(
                  name,
                  '${picked.hour.toString().padLeft(2, '0')}:'
                  '${picked.minute.toString().padLeft(2, '0')}',
                );
              }
            }
          : null,
      Icons.schedule,
    );
  }

  Widget _days(Json node) {
    const days = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
    final names = [
      tr('월', 'Mon'),
      tr('화', 'Tue'),
      tr('수', 'Wed'),
      tr('목', 'Thu'),
      tr('금', 'Fri'),
      tr('토', 'Sat'),
      tr('일', 'Sun'),
    ];
    final name = field(node, 'name') ?? '';
    final picked = '${_values[name] ?? ''}'
        .split(',')
        .where((d) => d.isNotEmpty)
        .toSet();
    return _labelled(
      node,
      Wrap(
        spacing: 4,
        children: [
          for (final (index, day) in days.indexed)
            FilterChip(
              label: Text(names[index]),
              selected: picked.contains(day),
              onSelected: _editable(node)
                  ? (on) {
                      final next = {...picked};
                      on ? next.add(day) : next.remove(day);
                      _set(name, days.where(next.contains).join(','));
                    }
                  : null,
            ),
        ],
      ),
    );
  }

  Widget _list(Json node) {
    final name = field(node, 'name');
    final limit = (node['limit'] as num?)?.toInt();
    var rows = _children(node);
    if (limit != null && rows.length > limit) rows = rows.sublist(0, limit);
    final chosen = name == null ? null : '${_values[name] ?? ''}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, row) in rows.indexed) ...[
          if (index > 0) const Divider(height: 1),
          InkWell(
            onTap: () {
              final value = field(row, 'value');
              if (name != null && value != null && _live) {
                _set(name, value);
              } else if (object(row['onClickAction']) != null) {
                _press(field(row, 'id') ?? '');
              }
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  if (name != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Icon(
                        chosen == field(row, 'value')
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        size: 20,
                      ),
                    ),
                  Expanded(child: _row({...row, 'gap': row['gap'] ?? 8})),
                  if (object(row['onClickAction']) != null)
                    const Icon(Icons.chevron_right, size: 20),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _table(Json node) {
    final rows = _children(node);
    final columns = rows.fold<int>(
      0,
      (most, row) => math.max(most, _children(row).length),
    );
    if (columns == 0) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          border: TableBorder(
            horizontalInside: BorderSide(color: scheme.outlineVariant),
          ),
          children: [
            for (final row in rows)
              TableRow(
                decoration: row['header'] == true
                    ? BoxDecoration(color: scheme.surfaceContainerHighest)
                    : null,
                children: [
                  for (var i = 0; i < columns; i++)
                    if (i < _children(row).length)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 220),
                          child: DefaultTextStyle.merge(
                            style: row['header'] == true
                                ? const TextStyle(fontWeight: FontWeight.w600)
                                : null,
                            textAlign: switch (field(
                              _children(row)[i],
                              'align',
                            )) {
                              'center' => TextAlign.center,
                              'end' => TextAlign.end,
                              _ => TextAlign.start,
                            },
                            child: _col(_children(row)[i]),
                          ),
                        ),
                      )
                    else
                      const SizedBox.shrink(),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: 16,
    child: CircularProgressIndicator(strokeWidth: 2),
  );
}

double _iconSize(String? size) => switch (size) {
  'xs' => 12,
  'sm' => 16,
  'lg' => 24,
  'xl' => 28,
  '2xl' => 32,
  '3xl' => 40,
  _ => 20,
};

IconData _icon(String? name) => switch (name) {
  'info' => Icons.info_outline,
  'agent' || 'sparkle' || 'sparkle-double' => Icons.auto_awesome,
  'analytics' || 'chart' => Icons.bar_chart,
  'bolt' => Icons.bolt,
  'book-open' || 'book-closed' || 'book-clock' => Icons.menu_book,
  'bug' => Icons.bug_report_outlined,
  'calendar' => Icons.calendar_today_outlined,
  'check' => Icons.check,
  'check-circle' => Icons.check_circle_outline,
  'check-circle-filled' => Icons.check_circle,
  'chevron-left' => Icons.chevron_left,
  'chevron-right' => Icons.chevron_right,
  'circle-question' => Icons.help_outline,
  'compass' => Icons.explore_outlined,
  'confetti' => Icons.celebration_outlined,
  'cube' => Icons.view_in_ar_outlined,
  'desktop' => Icons.desktop_windows_outlined,
  'document' ||
  'page-blank' ||
  'file' ||
  'square-text' => Icons.description_outlined,
  'dots-horizontal' => Icons.more_horiz,
  'dots-vertical' => Icons.more_vert,
  'empty-circle' => Icons.circle_outlined,
  'external-link' => Icons.open_in_new,
  'globe' => Icons.public,
  'keys' || 'lock' => Icons.lock_outline,
  'images' || 'square-image' => Icons.image_outlined,
  'lightbulb' => Icons.lightbulb_outline,
  'mail' => Icons.mail_outline,
  'map-pin' || 'maps' => Icons.place_outlined,
  'mobile' || 'phone' => Icons.smartphone,
  'notebook' || 'notebook-pencil' => Icons.note_alt_outlined,
  'play' => Icons.play_arrow,
  'plus' => Icons.add,
  'profile' || 'profile-card' || 'user' || 'name' => Icons.person_outline,
  'reload' => Icons.refresh,
  'star' => Icons.star_border,
  'star-filled' => Icons.star,
  'search' => Icons.search,
  'square-code' || 'pull-request' => Icons.code,
  'suitcase' => Icons.work_outline,
  'settings-slider' => Icons.tune,
  'write' || 'write-alt' || 'write-alt2' => Icons.edit_outlined,
  'upload' => Icons.upload,
  'download' => Icons.download,
  'clock' => Icons.schedule,
  'link' => Icons.link,
  'folder' => Icons.folder_outlined,
  'bell' => Icons.notifications_none,
  'warning' => Icons.warning_amber,
  'close' => Icons.close,
  'arrow-right' => Icons.arrow_forward,
  _ => Icons.circle,
};

/// Bar, line and area series over one x axis, drawn without a chart package.
class WidgetChart extends StatelessWidget {
  const WidgetChart({super.key, required this.node});
  final Json node;

  static const _palette = [
    moss,
    Color(0xff3b6fb6),
    cardAmber,
    Color(0xff8a4fbf),
  ];

  @override
  Widget build(BuildContext context) {
    final data = [
      for (final row in (node['data'] as List?) ?? const [])
        if (row is Json) row,
    ];
    final series = [
      for (final item in (node['series'] as List?) ?? const [])
        if (item is Json && field(item, 'dataKey') != null) item,
    ];
    if (data.isEmpty || series.isEmpty) return const SizedBox.shrink();
    final xKey = field(object(node['xAxis']), 'dataKey');
    final height = (node['height'] as num?)?.toDouble() ?? 180;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: height,
            width: double.infinity,
            child: CustomPaint(
              painter: _ChartPainter(
                data: data,
                series: series,
                xKey: xKey,
                colors: _palette,
                ink: scheme.onSurfaceVariant,
                grid: node['showGrid'] == false ? null : scheme.outlineVariant,
                yAxis: node['showYAxis'] == true,
              ),
            ),
          ),
          if (node['showLegend'] != false && series.length > 1)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 12,
                children: [
                  for (final (index, item) in series.indexed)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          color: _palette[index % _palette.length],
                        ),
                        const SizedBox(width: 4),
                        Text(
                          field(item, 'label') ?? field(item, 'dataKey')!,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({
    required this.data,
    required this.series,
    required this.xKey,
    required this.colors,
    required this.ink,
    required this.grid,
    required this.yAxis,
  });

  final List<Json> data;
  final List<Json> series;
  final String? xKey;
  final List<Color> colors;
  final Color ink;
  final Color? grid;
  final bool yAxis;

  double _value(Json row, String key) => (row[key] as num?)?.toDouble() ?? 0;

  @override
  void paint(Canvas canvas, Size size) {
    const labelHeight = 18.0;
    final left = yAxis ? 36.0 : 0.0;
    final plot = Rect.fromLTRB(left, 4, size.width, size.height - labelHeight);
    // Stacked bars add up per stack name.
    final stacks = <String, List<double>>{};
    var top = 0.0;
    var bottom = 0.0;
    for (final item in series) {
      final key = field(item, 'dataKey')!;
      final stack = field(item, 'stack');
      for (final (index, row) in data.indexed) {
        final v = _value(row, key);
        if (stack != null) {
          final sums = stacks.putIfAbsent(
            stack,
            () => List.filled(data.length, 0),
          );
          sums[index] += v;
          top = math.max(top, sums[index]);
        } else {
          top = math.max(top, v);
        }
        bottom = math.min(bottom, v);
      }
    }
    if (top == bottom) top = bottom + 1;
    double y(double v) =>
        plot.bottom - (v - bottom) / (top - bottom) * plot.height;
    final slot = plot.width / data.length;

    if (grid != null) {
      final line = Paint()
        ..color = grid!
        ..strokeWidth = .5;
      for (var i = 0; i <= 4; i++) {
        final at = plot.top + plot.height * i / 4;
        canvas.drawLine(Offset(plot.left, at), Offset(plot.right, at), line);
      }
    }
    if (yAxis) {
      for (var i = 0; i <= 4; i++) {
        final v = top - (top - bottom) * i / 4;
        _label(
          canvas,
          _short(v),
          Offset(0, plot.top + plot.height * i / 4 - 6),
          34,
        );
      }
    }

    final bars = [
      for (final item in series)
        if ((field(item, 'type') ?? 'bar') == 'bar') item,
    ];
    final groups = <String>{
      for (final item in bars) field(item, 'stack') ?? field(item, 'dataKey')!,
    }.toList();
    final base = <String, List<double>>{};
    for (final (index, item) in series.indexed) {
      final key = field(item, 'dataKey')!;
      final paint = Paint()..color = colors[index % colors.length];
      final type = field(item, 'type') ?? 'bar';
      if (type == 'bar') {
        final group = field(item, 'stack') ?? key;
        final g = groups.indexOf(group);
        final width = slot * .7 / groups.length;
        final offsets = base.putIfAbsent(
          group,
          () => List.filled(data.length, 0),
        );
        for (final (i, row) in data.indexed) {
          final v = _value(row, key);
          final x = plot.left + slot * i + slot * .15 + width * g;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTRB(x, y(offsets[i] + v), x + width - 1, y(offsets[i])),
              const Radius.circular(2),
            ),
            paint,
          );
          offsets[i] += v;
        }
      } else {
        final path = Path();
        for (final (i, row) in data.indexed) {
          final point = Offset(
            plot.left + slot * (i + .5),
            y(_value(row, key)),
          );
          i == 0
              ? path.moveTo(point.dx, point.dy)
              : path.lineTo(point.dx, point.dy);
        }
        if (type == 'area') {
          final fill = Path.from(path)
            ..lineTo(
              plot.left + slot * (data.length - .5),
              y(math.max(bottom, 0)),
            )
            ..lineTo(plot.left + slot * .5, y(math.max(bottom, 0)))
            ..close();
          canvas.drawPath(
            fill,
            Paint()..color = paint.color.withValues(alpha: .25),
          );
        }
        canvas.drawPath(
          path,
          Paint()
            ..color = paint.color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
    }
    if (xKey != null) {
      final every = math.max(
        1,
        (data.length / math.max(1, plot.width / 48)).ceil(),
      );
      for (final (i, row) in data.indexed) {
        if (i % every != 0) continue;
        _label(
          canvas,
          '${row[xKey] ?? ''}',
          Offset(plot.left + slot * i, plot.bottom + 3),
          slot * every,
          center: true,
        );
      }
    }
  }

  String _short(double v) {
    final a = v.abs();
    if (appLanguage == AppLanguage.en) {
      if (a >= 1e9) return '${(v / 1e9).toStringAsFixed(1)}B';
      if (a >= 1e6) return '${(v / 1e6).toStringAsFixed(1)}M';
      if (a >= 1e3) return '${(v / 1e3).toStringAsFixed(1)}K';
      return v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);
    }
    if (a >= 1e8) return '${(v / 1e8).toStringAsFixed(1)}억';
    if (a >= 1e4) return '${(v / 1e4).toStringAsFixed(1)}만';
    return v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);
  }

  void _label(
    Canvas canvas,
    String text,
    Offset at,
    double width, {
    bool center = false,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: ink, fontSize: 10),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
      textAlign: center ? TextAlign.center : TextAlign.right,
    )..layout(minWidth: width, maxWidth: width);
    painter.paint(canvas, at);
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.data != data || old.series != series;
}
