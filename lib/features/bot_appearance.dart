import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';

Map<String, ({String label, IconData icon})> get _shapes => {
  'cursor': (label: tr('화살표', 'Arrow'), icon: Icons.near_me),
  'blob': (label: tr('구름', 'Cloud'), icon: Icons.cloud),
  'circle': (label: tr('원', 'Circle'), icon: Icons.circle),
  'squircle': (
    label: tr('둥근 네모', 'Rounded square'),
    icon: Icons.rounded_corner,
  ),
  'capsule': (label: tr('캡슐', 'Capsule'), icon: Icons.medication_liquid),
  'drop': (label: tr('물방울', 'Drop'), icon: Icons.water_drop),
  'shield': (label: tr('방패', 'Shield'), icon: Icons.shield),
  'hexagon': (label: tr('육각형', 'Hexagon'), icon: Icons.hexagon),
  'diamond': (label: tr('마름모', 'Diamond'), icon: Icons.diamond),
  'star': (label: tr('별', 'Star'), icon: Icons.star_rounded),
};
Map<String, String> get _palette => {
  'green': tr('초록', 'Green'),
  'blue': tr('파랑', 'Blue'),
  'red': tr('빨강', 'Red'),
  'orange': tr('주황', 'Orange'),
  'purple': tr('보라', 'Purple'),
  'cyan': tr('하늘', 'Sky blue'),
  'pink': tr('분홍', 'Pink'),
  'yellow': tr('노랑', 'Yellow'),
  'teal': tr('청록', 'Teal'),
  'coral': tr('산호', 'Coral'),
  'silver': tr('은색', 'Silver'),
};
final _hex = RegExp(r'^#[0-9a-fA-F]{6}$');

Color? _parseColor(String? hex) => hex == null || !_hex.hasMatch(hex)
    ? null
    : Color(0xFF000000 | int.parse(hex.substring(1), radix: 16));

bool hasBotAppearance(Json bot) =>
    _shapes.containsKey(field(bot, 'mascotBody')) ||
    _parseColor(field(bot, 'mascotBodyColor')) != null;

IconData? botMonogramIcon(Json bot) => _shapes[field(bot, 'mascotBody')]?.icon;

Color botMonogramColor(Json bot) =>
    _parseColor(field(bot, 'mascotBodyColor')) ?? botColor(field(bot, 'color'));

class BotMonogram extends StatelessWidget {
  const BotMonogram({super.key, required this.bot, required this.size});

  final Json bot;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = botMonogramColor(bot);
    final name = field(bot, 'name') ?? '';
    final initial = name.characters.firstOrNull?.toUpperCase() ?? '·';
    final shape = field(bot, 'mascotBody');
    final icon = botMonogramIcon(bot);
    if (icon == null) {
      return CircleAvatar(
        radius: size / 2,
        backgroundColor: color.withValues(alpha: .15),
        foregroundColor: color,
        child: Text(
          initial,
          style: TextStyle(fontSize: size * .4, fontWeight: FontWeight.w800),
        ),
      );
    }
    final ink = ThemeData.estimateBrightnessForColor(color) == Brightness.dark
        ? Colors.white
        : Colors.black;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (shape == 'squircle' || shape == 'capsule')
            Container(
              width: size * .9,
              height: size * (shape == 'squircle' ? .9 : .62),
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(
                  size * (shape == 'squircle' ? .23 : .4),
                ),
              ),
            )
          else
            Icon(icon, size: size, color: color),
          Text(
            initial,
            style: TextStyle(
              color: ink,
              fontSize: size * .29,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

Future<Json?> pickBotAppearance(
  BuildContext context,
  Json bot, {
  bool creating = false,
}) => showModalBottomSheet<Json>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => _AppearancePicker(bot, creating: creating),
);

class _AppearancePicker extends StatefulWidget {
  const _AppearancePicker(this.bot, {required this.creating});
  final Json bot;
  final bool creating;

  @override
  State<_AppearancePicker> createState() => _AppearancePickerState();
}

class _AppearancePickerState extends State<_AppearancePicker> {
  late String? _shape = field(widget.bot, 'mascotBody');
  late String? _accent = field(widget.bot, 'color');
  late final _color = TextEditingController(
    text: field(widget.bot, 'mascotBodyColor') ?? '',
  );

  @override
  void dispose() {
    _color.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final custom = _color.text.trim().toLowerCase();
    final tint = _parseColor(custom);
    final changedAccent =
        widget.creating || _accent != field(widget.bot, 'color')
        ? _accent
        : null;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .8,
      ),
      child: ListView(
        shrinkWrap: true,
        padding: EdgeInsets.fromLTRB(
          22,
          0,
          22,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        children: [
          Text(
            tr('봇 외형', 'Bot look'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 10),
          Center(
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              child: BotMonogram(
                key: ValueKey((_shape, _accent, tint)),
                bot: {
                  ...widget.bot,
                  'color': _accent,
                  'mascotBody': _shape,
                  'mascotBodyColor': tint == null ? null : custom,
                },
                size: 72,
              ),
            ),
          ),
          Text(tr('모양', 'Shape')),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final entry in _shapes.entries)
                ChoiceChip(
                  label: Text(entry.value.label),
                  selected: _shape == entry.key,
                  onSelected: (_) => setState(() => _shape = entry.key),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Text(tr('색', 'Color')),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              ChoiceChip(
                label: Text(tr('기본', 'Default')),
                selected: custom.isEmpty && !_palette.containsKey(_accent),
                onSelected: (_) => setState(() {
                  _accent = widget.creating ? null : field(widget.bot, 'color');
                  _color.clear();
                }),
              ),
              for (final entry in _palette.entries)
                ChoiceChip(
                  avatar: CircleAvatar(backgroundColor: botColor(entry.key)),
                  label: Text(entry.value),
                  selected: custom.isEmpty && _accent == entry.key,
                  onSelected: (_) => setState(() {
                    _accent = entry.key;
                    _color.clear();
                  }),
                ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _color,
            onChanged: (_) => setState(() {}),
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: tr('사용자 지정 색', 'Custom color'),
              hintText: '#2e8b57',
              errorText: custom.isNotEmpty && tint == null
                  ? tr(
                      '# 뒤에 16진수 여섯 자리를 입력해 주세요.',
                      'Enter # followed by six hex digits.',
                    )
                  : null,
              suffixIcon: tint == null ? null : Icon(Icons.circle, color: tint),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: custom.isNotEmpty && tint == null
                ? null
                : () => Navigator.pop(context, <String, dynamic>{
                    'color': ?changedAccent,
                    'mascotBody': ?_shape,
                    'mascotBodyColor': tint == null ? null : custom,
                  }),
            child: Text(tr('외형 적용', 'Apply look')),
          ),
        ],
      ),
    );
  }
}
