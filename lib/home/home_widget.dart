import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_language.dart';
import '../chat/message_row.dart' show bubbleColors;
import '../protocol.dart';
import '../settings/app_skin.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'bot_widgets.dart';
import 'home_kit.dart' show BotAvatar, waitingTone;
import 'home_widget_sync.dart';

export 'home_widget_sync.dart' show HomeWidgetSync, homeWidgetThreads;

const _minChatTextSize = 11;
const _maxChatTextSize = 22;
const _chatMessageLimits = [2, 4, 6];

int _defaultChatTextSize(bool compact) => compact ? 14 : 17;

enum _WidgetKind {
  roster('내 비서', 'My agents'),
  messages('최근 채팅', 'Recent chat'),
  request('최근 요청', 'Latest request');

  const _WidgetKind(this.ko, this.en);
  final String ko;
  final String en;

  String get title => tr(ko, en);
  String get detail => switch (this) {
    roster => tr('비서 프로필과 현재 상태', 'Agent profiles and current status'),
    messages => tr('선택한 비서의 가장 최근 대화', 'The latest chat with a selected agent'),
    request => tr(
      '비서 프로필과 대기 중인 최신 요청',
      'The newest pending request and its agent',
    ),
  };
}

class HomeWidgetsPage extends StatefulWidget {
  const HomeWidgetsPage({super.key, required this.store});
  final Workspace store;

  @override
  State<HomeWidgetsPage> createState() => _HomeWidgetsPageState();
}

class _HomeWidgetsPageState extends State<HomeWidgetsPage>
    with WidgetsBindingObserver {
  late Future<List<Json>> _installed;

  @override
  void initState() {
    super.initState();
    _installed = _loadInstalled();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _reload();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _installed = _loadInstalled();
    });
  }

  Future<List<Json>> _loadInstalled() async {
    try {
      final rows = await homeWidgetChannel.invokeListMethod<Object?>(
        'installed',
      );
      return [
        for (final row in rows?.whereType<Map>() ?? const <Map>[])
          row.cast<String, dynamic>(),
      ];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('홈 화면 위젯', 'Home screen widgets'))),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                for (final kind in _WidgetKind.values)
                  ListTile(
                    title: Text(kind.title),
                    subtitle: Text(kind.detail),
                    trailing: const Icon(Icons.chevron_right, size: 16),
                    onTap: () async {
                      await Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => _WidgetSetupPage(widget.store, kind),
                        ),
                      );
                      _reload();
                    },
                  ),
                // The computer doesn't name this one; those with `files`
                // are new enough to have it.
                if (widget.store.abilities.has('files'))
                  ListTile(
                    title: Text(tr('봇이 만든 위젯', 'Made by your bots')),
                    subtitle: Text(
                      tr(
                        '봇이 만들고 새로 고치는 위젯',
                        'Widgets a bot makes and keeps up to date',
                      ),
                    ),
                    trailing: const Icon(Icons.chevron_right, size: 16),
                    onTap: () async {
                      await Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => BotWidgetsPage(store: widget.store),
                        ),
                      );
                      _reload();
                    },
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
            child: Text(
              tr(
                '앱을 닫아도 위젯을 갱신하려면 설정 → 알림에서 ‘백그라운드에서도 연결 유지’를 켜 주세요.',
                'To keep widgets updated when the app is closed, turn on Stay connected in the background in notification settings.',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          FutureBuilder<List<Json>>(
            future: _installed,
            builder: (context, snapshot) {
              final installed = snapshot.data ?? const [];
              if (installed.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('추가한 위젯', 'Installed widgets')),
                    for (final item in installed)
                      if (item['id'] case final int id)
                        ListTile(
                          title: Text(
                            item['kind'] == 'roster'
                                ? _WidgetKind.roster.title
                                : item['kind'] == 'bot'
                                ? field(item, 'title') ??
                                      tr('봇이 만든 위젯', 'Made by your bots')
                                : field(
                                        item['origin'] ==
                                                widget.store.current?.origin
                                                    .toString()
                                            ? widget.store.bots[field(
                                                item,
                                                'bot',
                                              )]
                                            : null,
                                        'name',
                                      ) ??
                                      _WidgetKind.messages.title,
                          ),
                          subtitle: item['kind'] == 'roster'
                              ? Text(
                                  tr(
                                    "${item['columns']}열",
                                    "${item['columns']} columns",
                                  ),
                                )
                              : Text(
                                  item['kind'] == 'bot'
                                      ? tr('봇이 만든 위젯', 'Made by your bots')
                                      : _WidgetKind.messages.title,
                                ),
                          trailing: const Icon(Icons.chevron_right, size: 16),
                          onTap: () async {
                            await configureHomeWidget(
                              context,
                              widget.store,
                              id,
                            );
                            _reload();
                          },
                        ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    ),
  );
}

class _WidgetSetupPage extends StatefulWidget {
  const _WidgetSetupPage(this.store, this.kind, {this.id, this.current});

  final Workspace store;
  final _WidgetKind kind;
  final int? id;
  final Json? current;

  @override
  State<_WidgetSetupPage> createState() => _WidgetSetupPageState();
}

class _WidgetSetupPageState extends State<_WidgetSetupPage> {
  late var _columns = widget.current?['columns'] == 3 ? 3 : 2;
  late var _bot = field(widget.current, 'bot');
  late var _origin = field(widget.current, 'origin');
  late int? _chatTextSize = switch (widget.current?['chatTextSize']) {
    final int size when size >= _minChatTextSize && size <= _maxChatTextSize =>
      size,
    _ => null,
  };
  late int? _chatMessageLimit = switch (widget.current?['chatMessageLimit']) {
    final int limit when _chatMessageLimits.contains(limit) => limit,
    _ => null,
  };
  bool _compact = false;
  bool _saving = false;

  bool get _chat => widget.kind == _WidgetKind.messages;

  bool _canSave(Json? agent) =>
      !_chat ||
      agent != null ||
      (widget.id != null && _bot != null && _origin != null);

  Future<void> _save(Json? agent) async {
    if (_saving || !_canSave(agent)) return;
    setState(() => _saving = true);
    final config = {
      'kind': widget.kind.name,
      'id': ?widget.id,
      if (widget.kind == _WidgetKind.roster) 'columns': _columns,
      if (_chat) ...{
        'bot': _bot,
        'origin': _origin,
        'chatTextSize': ?_chatTextSize,
        'chatMessageLimit': ?_chatMessageLimit,
      },
    };
    try {
      if (widget.id != null) {
        await homeWidgetChannel.invokeMethod<void>('configure', config);
        if (mounted) Navigator.pop(context);
      } else {
        final shown = await homeWidgetChannel.invokeMethod<bool>('pin', config);
        if (!mounted) return;
        if (shown == true) {
          Navigator.pop(context);
        } else {
          notice(
            context,
            tr(
              '홈 화면을 길게 눌러 위젯 목록에서 추가해 주세요.',
              'Touch and hold the home screen to add it from the widget picker.',
            ),
          );
        }
      }
    } on PlatformException {
      if (mounted) {
        notice(context, tr('위젯을 설정하지 못했어요.', 'Couldn’t set up the widget.'));
      }
    } on MissingPluginException {
      if (mounted) {
        notice(
          context,
          tr(
            '안드로이드 홈 화면에서 위젯을 추가해 주세요.',
            'Add the widget from your Android home screen.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.kind.title)),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) {
          final store = widget.store;
          final origin = store.current?.origin.toString();
          final bots = {
            if (origin != null)
              for (final MapEntry(key: id, value: bot) in store.bots.entries)
                if (bot['hidden'] != true) id: bot,
          };
          final bot = _origin == origin ? bots[_bot] : null;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  children: [
                    if (widget.kind == _WidgetKind.roster) ...[
                      Text(tr('기본 열 수', 'Base columns')),
                      const SizedBox(height: 8),
                      SegmentedButton<int>(
                        segments: [
                          ButtonSegment(
                            value: 2,
                            label: Text(tr('2열', '2 columns')),
                          ),
                          ButtonSegment(
                            value: 3,
                            label: Text(tr('3열', '3 columns')),
                          ),
                        ],
                        selected: {_columns},
                        onSelectionChanged: (value) =>
                            setState(() => _columns = value.single),
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (_chat) ...[
                      DropdownButtonFormField<String>(
                        key: ValueKey((origin, bot == null ? null : _bot)),
                        isExpanded: true,
                        initialValue: bot == null ? null : _bot,
                        decoration: InputDecoration(
                          labelText: tr('비서', 'Agent'),
                        ),
                        hint: Text(
                          bots.isEmpty
                              ? tr('컴퓨터를 연결해 주세요', 'Connect your computer')
                              : tr('비서를 선택해 주세요', 'Choose an agent'),
                        ),
                        items: [
                          for (final MapEntry(key: id, value: item)
                              in bots.entries)
                            DropdownMenuItem(
                              value: id,
                              child: Text(
                                field(item, 'name') ?? id,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: bots.isEmpty
                            ? null
                            : (value) => setState(() {
                                _origin = origin;
                                _bot = value;
                              }),
                      ),
                      const SizedBox(height: 16),
                    ],
                    Text(tr('미리보기 · 예시 데이터', 'Preview · Sample data')),
                    const SizedBox(height: 8),
                    SegmentedButton<bool>(
                      segments: [
                        ButtonSegment(
                          value: false,
                          label: Text(
                            widget.kind == _WidgetKind.request
                                ? '4 × 2'
                                : '4 × 3',
                          ),
                        ),
                        const ButtonSegment(value: true, label: Text('2 × 2')),
                      ],
                      selected: {_compact},
                      onSelectionChanged: (value) =>
                          setState(() => _compact = value.single),
                    ),
                    const SizedBox(height: 8),
                    if (_chat) ...[
                      Row(
                        children: [
                          Expanded(
                            child: Text(tr('말풍선 글자 크기', 'Message text size')),
                          ),
                          Text(
                            '${_chatTextSize ?? _defaultChatTextSize(_compact)} sp',
                          ),
                          if (_chatTextSize != null)
                            TextButton(
                              onPressed: () =>
                                  setState(() => _chatTextSize = null),
                              child: Text(tr('기본값', 'Reset')),
                            ),
                        ],
                      ),
                      Slider(
                        min: _minChatTextSize.toDouble(),
                        max: _maxChatTextSize.toDouble(),
                        divisions: _maxChatTextSize - _minChatTextSize,
                        value: (_chatTextSize ?? _defaultChatTextSize(_compact))
                            .toDouble(),
                        semanticFormatterCallback: (value) => tr(
                          '${value.round()} 포인트',
                          '${value.round()} points',
                        ),
                        onChanged: (value) =>
                            setState(() => _chatTextSize = value.round()),
                      ),
                      DropdownButtonFormField<int>(
                        initialValue: _chatMessageLimit ?? 0,
                        decoration: InputDecoration(
                          labelText: tr('최대 메시지 수', 'Maximum messages'),
                        ),
                        items: [
                          DropdownMenuItem(
                            value: 0,
                            child: Text(tr('자동', 'Automatic')),
                          ),
                          for (final limit in _chatMessageLimits)
                            DropdownMenuItem(
                              value: limit,
                              child: Text(tr('$limit개', '$limit messages')),
                            ),
                        ],
                        onChanged: (limit) => setState(
                          () => _chatMessageLimit = limit == 0 ? null : limit,
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: SizedBox(
                        width: _compact ? 172 : double.infinity,
                        child: LayoutBuilder(
                          builder: (context, constraints) => _WidgetPreview(
                            kind: widget.kind,
                            compact: _compact,
                            columns: _columns,
                            width: constraints.maxWidth,
                            store: store,
                            bot: bot,
                            chatTextSize: _chatTextSize,
                            chatMessageLimit: _chatMessageLimit,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      widget.kind == _WidgetKind.roster
                          ? tr(
                              '홈 화면에서 위젯을 넓히면 한 줄에 비서가 더 보여요.',
                              'Widen the widget on the home screen to see more agents per row.',
                            )
                          : tr(
                              '크기는 홈 화면에서 조절해요.',
                              'Resize the widget on the home screen.',
                            ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: FilledButton(
                  onPressed: _saving || !_canSave(bot)
                      ? null
                      : () => _save(bot),
                  child: Text(
                    widget.id == null
                        ? tr('홈 화면에 추가', 'Add to home screen')
                        : tr('저장', 'Save'),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

class _WidgetPreview extends StatelessWidget {
  const _WidgetPreview({
    required this.kind,
    required this.compact,
    required this.columns,
    required this.width,
    required this.store,
    this.bot,
    this.chatTextSize,
    this.chatMessageLimit,
  });

  final _WidgetKind kind;
  final bool compact;
  final int columns;
  final double width;
  final Workspace store;
  final Json? bot;
  final int? chatTextSize;
  final int? chatMessageLimit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = theme.extension<SkinColors>();
    final panel = colors?.card ?? scheme.surfaceContainerLow;
    final muted = colors?.inkSecondary ?? scheme.onSurfaceVariant;
    final warning = waitingTone(scheme);
    final dark = theme.brightness == Brightness.dark;
    final composer = colors?.composer ?? scheme.surface;
    final rosterBase = dark
        ? Color.lerp(composer, scheme.onSurface, .06)!
        : composer;
    final rosterSurface = dark
        ? Color.lerp(scheme.surface, composer, .55)!
        : scheme.surface;
    final rosterInset = width < 220 ? 6.0 : 10.0;
    // Match the Android launcher's width breakpoints.
    final rosterColumns = ((width - 2 * rosterInset) ~/ 108).clamp(columns, 8);
    final name = field(bot, 'name') ?? tr('개발 비서', 'Dev agent');
    final arrow = Icon(Icons.chevron_right, size: 15, color: muted);
    final messageSize = (chatTextSize ?? _defaultChatTextSize(compact))
        .toDouble();

    Widget label(
      String value, {
      double size = 13,
      Color? color,
      bool strong = false,
      int lines = 1,
    }) => Text(
      value,
      maxLines: lines,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodySmall?.copyWith(
        color: color ?? scheme.onSurface,
        fontSize: size,
        height: 1.2,
        fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
      ),
    );

    Widget avatar(double size, Json item) =>
        BotAvatar(store: store, item: item, size: size);
    final dev = bot ?? {'name': name, 'color': 'blue', 'mascotBody': 'cursor'};
    final samples = [
      (dev, tr('작업 중', 'Working'), scheme.primary),
      (
        {
          'name': tr('리서치 비서', 'Research'),
          'color': 'purple',
          'mascotBody': 'diamond',
        },
        compact && columns == 3
            ? tr('응답 필요', 'Reply')
            : tr('나를 기다려요', 'Your turn'),
        warning,
      ),
      (
        {
          'name': tr('운영 비서', 'Operations'),
          'color': 'teal',
          'mascotBody': 'shield',
        },
        tr('읽지 않음', 'Unread'),
        scheme.primary,
      ),
      (
        {
          'name': tr('일정 비서', 'Calendar'),
          'color': 'orange',
          'mascotBody': 'circle',
        },
        tr('준비됨', 'Ready'),
        muted,
      ),
      (
        {
          'name': tr('콘텐츠 비서', 'Content'),
          'color': 'pink',
          'mascotBody': 'circle',
        },
        tr('준비됨', 'Ready'),
        muted,
      ),
      (
        {
          'name': tr('검토 비서', 'Review'),
          'color': 'green',
          'mascotBody': 'diamond',
        },
        tr('준비됨', 'Ready'),
        muted,
      ),
      (
        {
          'name': tr('채용 비서', 'Hiring'),
          'color': 'blue',
          'mascotBody': 'shield',
        },
        tr('읽지 않음', 'Unread'),
        scheme.primary,
      ),
      (
        {
          'name': tr('기록 비서', 'Journal'),
          'color': 'purple',
          'mascotBody': 'circle',
        },
        tr('준비됨', 'Ready'),
        muted,
      ),
      (
        {
          'name': tr('번역 비서', 'Translation'),
          'color': 'orange',
          'mascotBody': 'diamond',
        },
        tr('작업 중', 'Working'),
        scheme.primary,
      ),
    ];

    Widget rosterRow(int row) {
      final items = samples.skip(row * rosterColumns).take(rosterColumns);
      return Row(
        spacing: compact ? 4 : 6,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (item, state, tone) in items)
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  gradient: RadialGradient(
                    center: const Alignment(0, -.52),
                    radius: .85,
                    colors: [
                      Color.alphaBlend(
                        botColor(
                          field(item, 'color'),
                        ).withValues(alpha: dark ? .28 : .25),
                        rosterBase,
                      ),
                      rosterBase,
                    ],
                  ),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: compact ? 3 : 5,
                  children: [
                    avatar(
                      compact
                          ? (columns == 3 ? 28 : 48)
                          : (columns == 3 ? 44 : 56),
                      item,
                    ),
                    label(
                      field(item, 'name') ?? '·',
                      size: compact ? 10 : 13,
                      strong: true,
                    ),
                    label(
                      state,
                      size: compact && columns == 3 ? 9 : 11,
                      color: tone,
                    ),
                  ],
                ),
              ),
            ),
          for (var column = items.length; column < rosterColumns; column++)
            const Spacer(),
        ],
      );
    }

    Widget pill(String text, Color fill, Color ink) => Container(
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(20),
      ),
      child: label(text, size: 12, color: ink, strong: true),
    );

    Widget chatPreview() {
      final messages = [
        (tr('위젯 테스트도 돌려줘.', 'Run the widget tests too.'), true),
        (
          tr('폴드 화면 크기까지 확인하고 있어요.', 'I’m checking the foldable layout.'),
          false,
        ),
        (tr('테스트 끝났어?', 'Are the tests done?'), true),
        (tr('네, 모두 통과했어요.', 'Yes, they all passed.'), false),
      ];
      final capacity = compact ? 2 : 4;
      final count = (chatMessageLimit ?? capacity).clamp(0, capacity);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 4,
        children: [
          if (!compact)
            Center(
              child: label(
                tr('안드로이드 빌드', 'Android build'),
                size: 11,
                color: muted,
              ),
            ),
          for (final (text, mine) in messages.skip(messages.length - count))
            Expanded(
              child: FractionallySizedBox(
                alignment: mine
                    ? AlignmentDirectional.centerEnd
                    : AlignmentDirectional.centerStart,
                widthFactor: compact ? .95 : .84,
                child: Align(
                  alignment: mine
                      ? AlignmentDirectional.centerEnd
                      : AlignmentDirectional.centerStart,
                  child: Builder(
                    builder: (context) {
                      final bubble = bubbleColors(context, mine);
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: bubble.fill,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: label(
                          text,
                          size: messageSize,
                          color: bubble.text,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          pill(tr('대화 열기', 'Open chat'), panel, muted),
        ],
      );
    }

    Widget requestPreview() => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 5,
      children: [
        Expanded(
          child: Container(
            alignment: AlignmentDirectional.centerStart,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: panel,
              borderRadius: BorderRadius.circular(15),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                label(
                  tr('승인 요청', 'Approval request'),
                  color: warning,
                  size: 11,
                  strong: true,
                ),
                label(
                  tr('새 테스트 빌드를 설치할까요?', 'Install the new test build?'),
                  strong: true,
                  lines: 2,
                ),
                if (!compact)
                  label(
                    tr(
                      '폴드에서 홈 화면 배치를 확인할 빌드예요.',
                      'This build checks the foldable layout.',
                    ),
                    color: muted,
                    size: 11,
                  ),
              ],
            ),
          ),
        ),
        Row(
          spacing: 6,
          children: [
            Expanded(
              child: pill(tr('승인', 'Allow'), scheme.primary, scheme.onPrimary),
            ),
            Expanded(child: pill(tr('거절', 'Deny'), panel, scheme.onSurface)),
          ],
        ),
      ],
    );

    final height = switch (kind) {
      _WidgetKind.roster => compact ? 210.0 : 268.0,
      _WidgetKind.request => compact ? 134.0 : 172.0,
      _WidgetKind.messages =>
        compact ? 134.0 + (messageSize - 14).clamp(0.0, 8.0) * 3 : 268.0,
    };
    final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
    final header = Row(
      spacing: 7,
      children: [
        avatar(compact ? 22 : 28, dev),
        Expanded(child: label(name, strong: true)),
        arrow,
      ],
    );
    return Container(
      height: height * scale.clamp(1.0, 2.0),
      padding: EdgeInsets.all(
        kind == _WidgetKind.roster ? rosterInset : (compact ? 9 : 12),
      ),
      decoration: BoxDecoration(
        color: kind == _WidgetKind.roster ? rosterSurface : scheme.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: colors?.hairline ?? scheme.outlineVariant),
      ),
      child: Column(
        spacing: 6,
        children: [
          if (kind == _WidgetKind.messages && !compact)
            Stack(
              alignment: Alignment.topRight,
              children: [
                Center(
                  child: Column(
                    spacing: 4,
                    children: [
                      avatar(28, dev),
                      pill(name, panel, scheme.onSurface),
                    ],
                  ),
                ),
                arrow,
              ],
            )
          else if (kind != _WidgetKind.roster)
            header,
          Expanded(
            child: switch (kind) {
              _WidgetKind.roster => Column(
                spacing: compact ? 4 : 6,
                children: [
                  for (var row = 0; row < (columns == 3 ? 3 : 2); row++)
                    Expanded(child: rosterRow(row)),
                ],
              ),
              _WidgetKind.messages => chatPreview(),
              _WidgetKind.request => requestPreview(),
            },
          ),
        ],
      ),
    );
  }
}

Future<void> configureHomeWidget(
  BuildContext context,
  Workspace store,
  int id,
) async {
  try {
    final config = await homeWidgetChannel.invokeMapMethod<String, dynamic>(
      'configuration',
      {'id': id},
    );
    if (!context.mounted) return;
    if (config?['kind'] == 'bot') {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => BotWidgetsPage(store: store, id: id),
        ),
      );
      return;
    }
    final kind = switch (config?['kind']) {
      'messages' => _WidgetKind.messages,
      'roster' => _WidgetKind.roster,
      _ => null,
    };
    if (kind == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _WidgetSetupPage(store, kind, id: id, current: config),
      ),
    );
  } on PlatformException {
    if (context.mounted) {
      notice(
        context,
        tr('홈 위젯 설정을 열지 못했어요.', 'Couldn’t open widget settings.'),
      );
    }
  } on MissingPluginException {
    if (context.mounted) {
      notice(
        context,
        tr(
          '안드로이드 홈 화면에서 위젯 설정을 열어 주세요.',
          'Open widget settings from your Android home screen.',
        ),
      );
    }
  }
}
