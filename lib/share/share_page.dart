import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../voice/voice_http.dart';
import '../workspace.dart';
import 'share_payload.dart';

enum _Phase { loading, ready, sending, sent, failed }

class _Destination {
  const _Destination(
    this.id,
    this.name,
    this.thread,
    this.color, {
    required this.room,
  });
  final String id;
  final String name;
  final String? thread;
  final String? color;
  final bool room;

  String get key => '${room ? 'groups' : 'bots'}:$id';
  String get routeKey => '$key/${thread ?? ''}';
  String get path => '/api/${room ? 'groups' : 'bots'}/${routeId(id)}/messages';
}

/// One prepared send: kept across retries so the computer can tell a retry
/// from a second message (same `sendId`, same `uploadId`s).
class _Delivery {
  _Delivery(this.connection, this.destination, this.instruction, int files)
    : uploadIds = List.generate(files, (_) => requestId());
  final Connection connection;
  final String destination;
  final String instruction;
  final String sendId = requestId();
  final List<String> uploadIds;
  final refs = <int, SharedAttachmentRef>{};
}

/// The share sheet: what was shared, where it goes (computer, then a bot
/// or group), an optional note, and Send. Pops with `true` once sent.
///
/// It never changes the app's selected computer: another saved computer is
/// reached with its own short-lived client.
class SharePage extends StatefulWidget {
  const SharePage({super.key, required this.store, required this.payload});

  final Workspace store;
  final SharedPayload payload;

  @override
  State<SharePage> createState() => _SharePageState();
}

class _SharePageState extends State<SharePage> {
  final _instruction = TextEditingController();
  var _phase = _Phase.loading;
  Connection? _connection;
  MausApi? _own;
  List<_Destination> _destinations = const [];
  String? _selected;
  String? _last;
  String? _error;
  _Delivery? _delivery;
  int _load = 0;

  Workspace get _store => widget.store;
  bool get _blocked => widget.payload.problem != null || widget.payload.isEmpty;

  @override
  void initState() {
    super.initState();
    if (_store.starting) {
      _store.addListener(_storeReady);
    } else {
      _begin();
    }
  }

  void _storeReady() {
    if (_store.starting) return;
    _store.removeListener(_storeReady);
    if (mounted) _begin();
  }

  void _begin() {
    final first = _store.current ?? _store.connections.firstOrNull;
    if (first == null) {
      setState(() {
        _phase = _Phase.failed;
        _error = ShareCopy.notPaired;
      });
      return;
    }
    unawaited(_choose(first));
  }

  @override
  void dispose() {
    _store.removeListener(_storeReady);
    _own?.close();
    _instruction.dispose();
    super.dispose();
  }

  MausApi _apiFor(Connection connection) {
    if (identical(connection, _store.current) && _store.api != null) {
      return _store.api!;
    }
    return _own ??= MausApi.forConnection(connection);
  }

  Future<void> _choose(Connection connection) async {
    final load = ++_load;
    if (!identical(connection, _connection)) {
      _own?.close();
      _own = null;
    }
    setState(() {
      _connection = connection;
      _phase = _Phase.loading;
      _error = null;
      _destinations = const [];
      _selected = null;
    });
    try {
      var bots = <Json>[];
      var rooms = <Json>[];
      if (identical(connection, _store.current) && _store.bots.isNotEmpty) {
        bots = _store.bots.values.toList();
        rooms = _store.rooms.values.toList();
      } else {
        final result = await _apiFor(
          connection,
        ).call('GET', '/api/bots', query: {'messages': '0'});
        bots = objects(result['bots']).toList();
        rooms = objects(result['groups']).toList();
      }
      final destinations = [
        for (final bot in bots)
          if (bot['hidden'] != true)
            if (field(bot, 'id') case final id? when id.isNotEmpty)
              _Destination(
                id,
                field(bot, 'name') ?? tr('봇', 'Bot'),
                field(bot, 'threadId'),
                field(bot, 'color'),
                room: false,
              ),
        for (final room in rooms)
          if (field(room, 'id') case final id? when id.isNotEmpty)
            _Destination(
              id,
              field(room, 'name') ?? tr('그룹', 'Group'),
              field(room, 'threadId'),
              field(room, 'color'),
              room: true,
            ),
      ];
      String? last;
      try {
        last = (await SharedPreferences.getInstance()).getString(
          _lastKey(connection),
        );
      } catch (_) {
        last = null;
      }
      if (!mounted || load != _load) return;
      final keys = destinations.map((d) => d.key).toSet();
      setState(() {
        _destinations = destinations;
        _last = keys.contains(last) ? last : null;
        _selected =
            _last ?? (destinations.length == 1 ? destinations.first.key : null);
        _phase = _blocked ? _Phase.failed : _Phase.ready;
        _error = destinations.isEmpty ? ShareCopy.noDestinations : null;
      });
    } catch (failure) {
      if (!mounted || load != _load) return;
      setState(() {
        _phase = _Phase.failed;
        _error = readable(failure);
      });
    }
  }

  String _lastKey(Connection connection) =>
      'share.last-destination.${connection.origin.origin}';

  _Destination? get _target =>
      _destinations.where((d) => d.key == _selected).firstOrNull;

  bool get _canSend =>
      !_blocked &&
      _target != null &&
      (_phase == _Phase.ready || _phase == _Phase.failed);

  Future<void> _send() async {
    final connection = _connection;
    final target = _target;
    if (connection == null || target == null || !_canSend) return;
    final note = _instruction.text.trim();
    if (note.length > ShareLimits.maxInstructionCharacters) {
      setState(() {
        _phase = _Phase.failed;
        _error = ShareCopy.instructionTooLong;
      });
      return;
    }
    final payload = widget.payload;
    var delivery = _delivery;
    if (delivery == null ||
        !identical(delivery.connection, connection) ||
        delivery.destination != target.routeKey ||
        delivery.instruction != note) {
      // Something changed since the last try: this is a new message. Files
      // already on the same computer are reused.
      final previous = delivery;
      delivery = _Delivery(
        connection,
        target.routeKey,
        note,
        payload.files.length,
      );
      if (previous != null && identical(previous.connection, connection)) {
        delivery.refs.addAll(previous.refs);
        for (var i = 0; i < previous.uploadIds.length; i++) {
          delivery.uploadIds[i] = previous.uploadIds[i];
        }
      }
      _delivery = delivery;
    }
    setState(() {
      _phase = _Phase.sending;
      _error = null;
    });
    final api = _apiFor(connection);
    try {
      for (var i = 0; i < payload.files.length; i++) {
        if (delivery.refs.containsKey(i)) continue;
        final file = payload.files[i];
        final Uint8List data;
        try {
          data = await File(file.path).readAsBytes();
        } catch (_) {
          throw FormatException(ShareCopy.unreadable(file.name));
        }
        final result = await RawRequest.upload(
          api,
          file.image ? '/api/attachments' : '/api/files',
          mime: file.mime,
          data: data,
          query: {
            if (!file.image) 'name': file.name,
            'uploadId': delivery.uploadIds[i],
          },
        );
        final path = field(result, 'path');
        if (path == null || path.isEmpty) {
          throw FormatException(
            tr('업로드 결과를 읽지 못했어요.', "Couldn't read the upload result."),
          );
        }
        delivery.refs[i] = SharedAttachmentRef(
          path,
          field(result, 'name') ?? file.name,
          image: file.image,
        );
      }
      final text = composeShareMessage(
        instruction: note,
        texts: payload.texts,
        links: payload.links,
        attachments: [
          for (var i = 0; i < payload.files.length; i++) delivery.refs[i]!,
        ],
      );
      await api
          .call(
            'POST',
            target.path,
            body: {
              'threadId': ?target.thread,
              'text': text,
              'sendId': delivery.sendId,
            },
          )
          .timeout(const Duration(seconds: 30));
      try {
        await (await SharedPreferences.getInstance()).setString(
          _lastKey(connection),
          target.key,
        );
      } catch (_) {
        // Remembering is a convenience.
      }
      unawaited(payload.cleanUp());
      if (!mounted) return;
      setState(() => _phase = _Phase.sent);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      if (mounted) Navigator.of(context).pop(true);
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.failed;
        _error = failure is TimeoutException
            ? ShareCopy.timedOut
            : readable(failure);
      });
    }
  }

  String get _subtitle => switch (_phase) {
    _Phase.loading => ShareCopy.preparing,
    _Phase.ready => ShareCopy.choose,
    _Phase.sending => ShareCopy.sharing,
    _Phase.sent => ShareCopy.sent,
    _Phase.failed => ShareCopy.attention,
  };

  String _address(Connection connection) => connection.encrypted == null
      ? connection.origin.authority
      : connection.addressLabel;

  Future<void> _pickComputer() async {
    final selected = await showModalBottomSheet<Connection>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheet) => FractionallySizedBox(
        heightFactor: .72,
        child: SafeArea(
          top: false,
          child: ListView(
            children: [
              for (final connection in _store.connections)
                ListTile(
                  selected: identical(connection, _connection),
                  leading: const Icon(Icons.computer_outlined),
                  title: Text(connection.name),
                  subtitle: Text(_address(connection)),
                  trailing: identical(connection, _connection)
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => Navigator.pop(sheet, connection),
                ),
            ],
          ),
        ),
      ),
    );
    if (mounted && selected != null && !identical(selected, _connection)) {
      await _choose(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final payload = widget.payload;
    final problem = payload.problem;
    final busy = _phase == _Phase.sending || _phase == _Phase.sent;
    final page = Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: ShareCopy.cancel,
          onPressed: busy ? null : () => Navigator.of(context).pop(false),
          icon: const Icon(Icons.close),
        ),
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              ShareCopy.title,
              style: TextStyle(
                color: heading(context),
                fontWeight: FontWeight.w700,
                fontSize: 18,
              ),
            ),
            Text(
              _subtitle,
              style: TextStyle(
                color: colors.onSurfaceVariant,
                fontSize: 13,
                fontWeight: FontWeight.w400,
              ),
            ),
          ],
        ),
        bottom: _phase == _Phase.loading || _phase == _Phase.sending
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            _Label(ShareCopy.content),
            _Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (payload.links.isNotEmpty)
                    _ContentRow(
                      Icons.link,
                      ShareCopy.links(payload.links.length),
                      payload.links.first,
                    ),
                  if (payload.texts.isNotEmpty)
                    _ContentRow(
                      Icons.notes,
                      ShareCopy.texts(payload.texts.length),
                      payload.texts.first,
                    ),
                  for (final file in payload.files)
                    _ContentRow(
                      file.image
                          ? Icons.image_outlined
                          : Icons.description_outlined,
                      file.name,
                      _size(file.bytes),
                    ),
                  if (payload.isEmpty)
                    _ContentRow(
                      Icons.block,
                      problem ?? ShareCopy.nothing,
                      null,
                    ),
                  if (payload.ignored > 0)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                      child: Text(
                        ShareCopy.ignored(payload.ignored),
                        style: TextStyle(
                          color: colors.onSurfaceVariant,
                          fontSize: 13,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (_connection case final connection?
                when _store.connections.length > 1) ...[
              _Label(ShareCopy.computer),
              _Panel(
                child: ListTile(
                  leading: const Icon(Icons.computer_outlined),
                  title: Text(
                    connection.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(_address(connection)),
                  trailing: const Icon(Icons.expand_more),
                  enabled: !busy,
                  onTap: busy ? null : _pickComputer,
                ),
              ),
            ],
            if (_destinations.isNotEmpty) ...[
              _Label(ShareCopy.destination),
              _Panel(
                child: RadioGroup<String>(
                  groupValue: _selected,
                  onChanged: (value) {
                    if (busy) return;
                    setState(() {
                      _selected = value;
                      if (_phase == _Phase.failed && !_blocked) {
                        _phase = _Phase.ready;
                        _error = null;
                      }
                    });
                  },
                  child: Column(
                    children: [
                      for (final destination in _destinations)
                        RadioListTile<String>(
                          value: destination.key,
                          enabled: !busy,
                          secondary: CircleAvatar(
                            radius: 16,
                            backgroundColor: botColor(destination.color),
                            foregroundColor: Colors.white,
                            child: Icon(
                              destination.room
                                  ? Icons.groups_outlined
                                  : Icons.smart_toy_outlined,
                              size: 18,
                            ),
                          ),
                          title: Text(
                            destination.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              destination.room
                                  ? ShareCopy.group
                                  : ShareCopy.bot,
                              if (destination.key == _last) ShareCopy.lastUsed,
                            ].join(' · '),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            if (!_blocked && _connection != null) ...[
              _Label(ShareCopy.instruction),
              TextField(
                controller: _instruction,
                enabled: !busy,
                minLines: 2,
                maxLines: 5,
                textInputAction: TextInputAction.newline,
                decoration: InputDecoration(
                  hintText: ShareCopy.instructionHint,
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
            if (_error case final error? when error != problem) ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: colors.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.error_outline, color: colors.onErrorContainer),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        error,
                        style: TextStyle(color: colors.onErrorContainer),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (_phase == _Phase.sent) ...[
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.check_circle, color: moss),
                  const SizedBox(width: 8),
                  Text(
                    ShareCopy.sent,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => Navigator.of(context).pop(false),
                  child: Text(ShareCopy.cancel),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(child: _primary(busy)),
            ],
          ),
        ),
      ),
    );
    return PopScope(canPop: _phase != _Phase.sending, child: page);
  }

  Widget _primary(bool busy) {
    final connection = _connection;
    final loadFailed =
        _phase == _Phase.failed &&
        _destinations.isEmpty &&
        connection != null &&
        !_blocked;
    if (loadFailed) {
      return FilledButton.icon(
        onPressed: () => _choose(connection),
        icon: const Icon(Icons.refresh),
        label: Text(ShareCopy.retry),
      );
    }
    final retry = _phase == _Phase.failed && _delivery != null;
    return FilledButton.icon(
      onPressed: _canSend ? _send : null,
      icon: _phase == _Phase.sending
          ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.send),
      label: Text(retry ? ShareCopy.retrySend : ShareCopy.send),
    );
  }

  static String _size(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
    child: Text(
      text,
      style: TextStyle(
        color: heading(context),
        fontWeight: FontWeight.w700,
        fontSize: 14,
      ),
    ),
  );
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: raised(context),
    borderRadius: BorderRadius.circular(14),
    clipBehavior: Clip.antiAlias,
    child: child,
  );
}

class _ContentRow extends StatelessWidget {
  const _ContentRow(this.icon, this.title, this.detail);
  final IconData icon;
  final String title;
  final String? detail;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon, color: moss),
    title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
    subtitle: detail == null
        ? null
        : Text(detail!, maxLines: 2, overflow: TextOverflow.ellipsis),
  );
}
