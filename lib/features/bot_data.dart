import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../app_language.dart';
import '../chat/transfer.dart';
import '../home/home_kit.dart' show SectionLabel;
import '../protocol.dart';
import '../workspace.dart';
import 'profile_ui.dart';

const _rowsPerPage = 25;

String _rowCount(Object? count) {
  final rows = count ?? 0;
  return tr('$rows행', rows == 1 ? '1 row' : '$rows rows');
}

String _dataError(Object error) => switch (error) {
  ApiError(:final body)
      when field(object(body?['error']), 'code') == 'engine_unavailable' =>
    tr('이 컴퓨터에서 데이터 기능을 사용할 수 없어요.', 'Data isn\'t available on this computer.'),
  ApiError(status: 403) => tr(
    '이 연결에서는 봇의 데이터를 볼 권한이 없어요.',
    'This connection can\'t view the bot\'s data.',
  ),
  _ => featureFailure(error),
};

class BotDataPage extends StatefulWidget {
  const BotDataPage({
    super.key,
    required this.store,
    required this.api,
    required this.botId,
  });

  final Workspace store;
  final MausApi api;
  final String botId;

  @override
  State<BotDataPage> createState() => _BotDataPageState();
}

class _BotDataPageState extends State<BotDataPage> {
  List<Json> _tables = [];
  Json? _sheet;
  bool _loading = false;
  String? _error;
  late final StreamSubscription<Json> _frames;
  int _sheetVersion = 0;

  String get _path => '/api/bots/${routeId(widget.botId)}/data';

  @override
  void initState() {
    super.initState();
    _frames = widget.store.frames.listen((frame) {
      if (frame['kind'] != 'data' || frame['botId'] != widget.botId) return;
      if (object(frame['sheet']) case final sheet?) {
        _sheetVersion++;
        setState(() {
          _sheet = sheet;
          _error = null;
        });
      }
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_frames.cancel());
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    final version = _sheetVersion;
    setState(() => _loading = true);
    try {
      final response = await widget.api.call('GET', _path);
      if (!mounted) return;
      setState(() {
        _tables = objects(response['tables']);
        if (version == _sheetVersion) _sheet = object(response['sheet']);
        _error = null;
      });
    } catch (error) {
      if (mounted && version == _sheetVersion) {
        setState(() => _error = _dataError(error));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _openRows(String title, Json target, {String? chartId}) {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => _DataRowsPage(
            api: widget.api,
            path: _path,
            title: title,
            target: target,
            chartId: chartId,
          ),
        ),
      ),
    );
  }

  Widget _result(Json card) {
    final id = field(card, 'id');
    final title = field(card, 'title') ?? tr('데이터 결과', 'Data result');
    final kind = field(card, 'kind');
    final status = field(card, 'status');
    final ready = status == 'ready';
    final error = field(object(card['error']), 'message');
    final summary = switch ((status, kind)) {
      ('running', _) => tr('계산 중', 'Calculating'),
      ('failed', _) =>
        error ?? tr('계산을 마치지 못했어요.', 'Couldn\'t finish calculating.'),
      ('ready', 'chart') => tr('차트', 'Chart'),
      ('ready', 'text') => tr('텍스트', 'Text'),
      _ => _rowCount(card['rowCount']),
    };
    if (ready && kind == 'text') {
      return ExpansionTile(
        leading: const Icon(Icons.notes_outlined),
        title: Text(title),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Align(
              alignment: Alignment.centerLeft,
              child: MarkdownBody(
                data: field(card, 'text') ?? '',
                selectable: true,
                imageBuilder: (_, title, alt) =>
                    Text(alt ?? title ?? tr('이미지', 'Image')),
              ),
            ),
          ),
        ],
      );
    }
    final opens = ready && id != null && (kind == 'table' || kind == 'chart');
    return ListTile(
      leading: Icon(
        kind == 'chart' ? Icons.bar_chart : Icons.table_rows_outlined,
      ),
      title: Text(title),
      subtitle: Text(summary),
      trailing: opens ? const Icon(Icons.chevron_right) : null,
      onTap: opens
          ? () => _openRows(title, {
              'cardId': id,
            }, chartId: kind == 'chart' ? id : null)
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cards = objects(_sheet?['cards']);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('봇 데이터', 'Bot data')),
        actions: [
          IconButton(
            tooltip: tr('새로고침', 'Refresh'),
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: _loading && _sheet == null && _error == null
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    if (_error case final error?)
                      StateMessage(
                        icon: Icons.info_outline,
                        text: error,
                        action: tr('다시 시도', 'Retry'),
                        onAction: _loading ? null : _load,
                      ),
                    if (_error == null && _tables.isEmpty && cards.isEmpty)
                      StateMessage(
                        icon: Icons.table_rows_outlined,
                        text: tr(
                          '이 봇에 저장된 데이터가 없어요.',
                          'This bot has no saved data.',
                        ),
                      ),
                    if (_tables.isNotEmpty) ...[
                      SectionLabel(tr('표', 'Tables')),
                      for (final table in _tables)
                        if (field(table, 'name') case final name?)
                          ListTile(
                            title: Text(name),
                            subtitle: Text(_rowCount(table['rowCount'])),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _openRows(name, {'table': name}),
                          ),
                    ],
                    if (cards.isNotEmpty) ...[
                      SectionLabel(tr('결과', 'Results')),
                      for (final card in cards) _result(card),
                    ],
                  ],
                ),
              ),
      ),
    );
  }
}

class _DataRowsPage extends StatefulWidget {
  const _DataRowsPage({
    required this.api,
    required this.path,
    required this.title,
    required this.target,
    this.chartId,
  });

  final MausApi api;
  final String path;
  final String title;
  final Json target;
  final String? chartId;

  @override
  State<_DataRowsPage> createState() => _DataRowsPageState();
}

class _DataRowsPageState extends State<_DataRowsPage> {
  late Future<Json> _page;
  Future<Uint8List?>? _image;
  int _offset = 0;

  /// Set for a moment after the CSV copy so the button can confirm it.
  Timer? _copied;

  @override
  void initState() {
    super.initState();
    _page = _fetch(0);
  }

  @override
  void dispose() {
    _copied?.cancel();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final brightness = Theme.of(context).brightness;
    if (widget.chartId case final id? when _image == null) {
      _image = _fetchImage(id, brightness);
    }
  }

  Future<Uint8List?> _fetchImage(String id, Brightness brightness) async {
    try {
      final result = await rawRequest(
        widget.api,
        'GET',
        '${widget.path}/cards/${routeId(id)}/image',
        query: {'theme': brightness.name, 'width': '720'},
        limit: 5 * 1024 * 1024,
      );
      return result.status == 200 ? result.bytes : null;
    } catch (_) {
      return null;
    }
  }

  Future<Json> _fetch(int offset) => widget.api.call(
    'POST',
    '${widget.path}/page',
    body: {...widget.target, 'limit': _rowsPerPage, 'offset': offset},
  );

  void _showPage(int offset) {
    setState(() {
      _offset = offset;
      _page = _fetch(offset);
    });
  }

  Future<void> _copy(List<String> columns, List<List<Object?>> rows) async {
    String cell(Object? value) =>
        '"${(value ?? '').toString().replaceAll('"', '""')}"';
    final csv = [
      columns,
      ...rows,
    ].map((row) => row.map(cell).join(',')).join('\r\n');
    await Clipboard.setData(ClipboardData(text: csv));
    if (!mounted) return;
    _copied?.cancel();
    setState(
      () => _copied = Timer(const Duration(milliseconds: 1500), () {
        if (mounted) setState(() => _copied = null);
      }),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: SafeArea(
      child: FutureBuilder<Json>(
        future: _page,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.error case final error?) {
            return Center(
              child: StateMessage(
                icon: Icons.info_outline,
                text: _dataError(error),
                action: tr('다시 시도', 'Retry'),
                onAction: () => _showPage(_offset),
              ),
            );
          }
          final data = snapshot.data ?? {};
          final columns = [
            for (final column in objects(data['columns']))
              field(column, 'name') ?? '',
          ];
          final rows = (data['rows'] is List ? data['rows'] as List : const [])
              .whereType<List<Object?>>()
              .toList();
          final count = data['rowCount'] is int
              ? data['rowCount'] as int
              : rows.length;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (_image case final image?)
                FutureBuilder<Uint8List?>(
                  future: image,
                  builder: (context, snapshot) {
                    if (snapshot.data case final bytes?) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Image.memory(
                          bytes,
                          semanticLabel: widget.title,
                          errorBuilder: (_, _, _) => Text(
                            tr(
                              '차트 이미지를 읽을 수 없어요.',
                              'Can\'t read the chart image.',
                            ),
                          ),
                        ),
                      );
                    }
                    return snapshot.connectionState == ConnectionState.done
                        ? Text(
                            tr(
                              '차트를 불러오지 못했어요. 데이터는 아래에서 확인할 수 있어요.',
                              "Couldn't load the chart. The data is available below.",
                            ),
                          )
                        : const LinearProgressIndicator();
                  },
                ),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  IconButton(
                    tooltip: tr('이전 페이지', 'Previous page'),
                    onPressed: _offset > 0
                        ? () => _showPage(_offset - _rowsPerPage)
                        : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Text(
                    rows.isEmpty
                        ? '0 / $count'
                        : '${_offset + 1}–${_offset + rows.length} / $count',
                  ),
                  IconButton(
                    tooltip: tr('다음 페이지', 'Next page'),
                    onPressed: _offset + rows.length < count && rows.isNotEmpty
                        ? () => _showPage(_offset + _rowsPerPage)
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                  if (columns.isNotEmpty)
                    TextButton.icon(
                      icon: Icon(
                        _copied == null
                            ? Icons.copy_outlined
                            : Icons.check_rounded,
                      ),
                      onPressed: () => _copy(columns, rows),
                      label: Text(
                        _copied == null
                            ? tr('이 페이지 CSV 복사', 'Copy page as CSV')
                            : tr('CSV를 복사했어요', 'CSV copied'),
                      ),
                    ),
                ],
              ),
              if (rows.isEmpty || columns.isEmpty)
                StateMessage(
                  icon: Icons.table_rows_outlined,
                  text: tr('표시할 행이 없어요.', 'No rows to show.'),
                )
              else
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columns: [
                      for (final name in columns) DataColumn(label: Text(name)),
                    ],
                    rows: [
                      for (final row in rows)
                        DataRow(
                          cells: [
                            for (var index = 0; index < columns.length; index++)
                              DataCell(
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 220,
                                  ),
                                  child: SelectableText(
                                    index < row.length
                                        ? row[index]?.toString() ?? '—'
                                        : '—',
                                    maxLines: 2,
                                  ),
                                ),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
}
