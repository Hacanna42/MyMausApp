import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_language.dart';
import '../chat/transcript.dart'
    show namedTaskTitle, orderTasks, taskArchived, untitledThread;
import '../home/home_kit.dart' show BotAvatar;
import '../protocol.dart';
import '../ui_common.dart';
import '../voice/voice_http.dart';
import '../workspace.dart';
import 'share_payload.dart';

enum _Phase { loading, ready, sending, sent, failed }

typedef _ShareThread = ({String? id, String title, bool main, bool archived});

class _Destination {
  _Destination(this.id, this.item, {required this.room});
  final String id;
  final Json item;
  final bool room;

  String get name =>
      field(item, 'name') ?? (room ? ShareCopy.group : ShareCopy.bot);
  String get key => '${room ? 'groups' : 'bots'}:$id';
  String get path => '/api/${room ? 'groups' : 'bots'}/${routeId(id)}/messages';

  late final threads = _threads();

  List<_ShareThread> _threads() {
    final main = field(item, 'mainThreadId');
    final current = field(item, 'threadId');
    final tasks = <String, Json>{};
    for (final task in objects(item['tasks'])) {
      final id = field(task, 'threadId');
      if (id != null && id.isNotEmpty) tasks[id] = task;
    }
    // Older computers can supply just the default thread on the roster.
    if (tasks.isEmpty) {
      final id = main?.isNotEmpty == true ? main : current;
      return [
        (
          id: id?.isNotEmpty == true ? id : null,
          title: ShareCopy.defaultThread,
          main: false,
          archived: false,
        ),
      ];
    }
    return [
      for (final task in orderTasks(tasks.values.toList(), mainThread: main))
        (
          id: field(task, 'threadId'),
          title:
              namedTaskTitle(task) ??
              (task['threadId'] == main
                  ? ShareCopy.mainThread
                  : untitledThread),
          main: task['threadId'] == main,
          archived: taskArchived(task),
        ),
    ];
  }
}

/// One prepared send: kept across retries so the computer can tell a retry
/// from a second message (same `sendId`, same `uploadId`s).
class _Delivery {
  _Delivery(this.connection, this.destination, this.instruction, int files)
    : uploadIds = List.generate(files, (_) => requestId());
  final Connection connection;
  final (String, String?) destination;
  final String instruction;
  final String sendId = requestId();
  final List<String> uploadIds;
  final refs = <int, SharedAttachmentRef>{};
}

/// Shares content to a thread on a saved computer. Pops with `true` once sent.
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
  _Destination? _selected;
  _ShareThread? _thread;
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
      _thread = null;
      _last = null;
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
              _Destination(id, bot, room: false),
        for (final room in rooms)
          if (field(room, 'id') case final id? when id.isNotEmpty)
            _Destination(id, room, room: true),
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
      final recent = destinations
          .where((entry) => entry.key == last)
          .firstOrNull;
      final initial =
          recent ?? (destinations.length == 1 ? destinations.single : null);
      setState(() {
        _destinations = destinations;
        _last = recent?.key;
        if (initial != null &&
            initial.threads.length == 1 &&
            !initial.threads.single.archived) {
          _selected = initial;
          _thread = initial.threads.single;
        }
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

  bool get _canSend =>
      !_blocked &&
      _thread != null &&
      (_phase == _Phase.ready || _phase == _Phase.failed);

  Future<void> _send() async {
    final connection = _connection;
    final target = _selected;
    final thread = _thread;
    if (connection == null || target == null || thread == null || !_canSend) {
      return;
    }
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
        delivery.destination != (target.key, thread.id) ||
        delivery.instruction != note) {
      // Something changed since the last try: this is a new message. Files
      // already on the same computer are reused.
      final previous = delivery;
      delivery = _Delivery(
        connection,
        (target.key, thread.id),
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
              'threadId': ?thread.id,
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

  Widget _avatar(
    _Destination destination,
    Connection connection, {
    double size = 44,
  }) => BotAvatar(
    store: _store,
    item: destination.item,
    room: destination.room,
    size: size,
    source: (connection: connection, api: _apiFor(connection)),
  );

  Future<void> _pickThread(
    _Destination destination,
    Connection connection,
  ) async {
    final threads = destination.threads;
    final selected = identical(_selected, destination) ? _thread : null;
    final thread = threads.length == 1 && !threads.single.archived
        ? threads.single
        : await showModalBottomSheet<_ShareThread>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            showDragHandle: true,
            builder: (context) => _ThreadPicker(
              name: destination.name,
              avatar: _avatar(destination, connection),
              threads: threads,
              selected: selected,
            ),
          );
    if (!mounted || thread == null || !identical(_connection, connection)) {
      return;
    }
    setState(() {
      _selected = destination;
      _thread = thread;
      if (_phase == _Phase.failed && !_blocked && thread != selected) {
        _phase = _Phase.ready;
        _error = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final payload = widget.payload;
    final problem = payload.problem;
    final busy = _phase == _Phase.sending || _phase == _Phase.sent;
    final connection = _connection;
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
            if (_phase != _Phase.ready)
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
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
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
                if (connection != null && _store.connections.length > 1) ...[
                  const SizedBox(height: 16),
                  _Panel(
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                      ),
                      leading: const Icon(Icons.computer_outlined),
                      title: Text(
                        connection.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(_address(connection)),
                      trailing: const Icon(Icons.unfold_more),
                      enabled: !busy,
                      onTap: busy ? null : _pickComputer,
                    ),
                  ),
                ],
                if (connection != null && _destinations.isNotEmpty) ...[
                  _Label(ShareCopy.chooseDestination),
                  _Panel(
                    child: Column(
                      children: [
                        for (final (index, destination)
                            in _destinations.indexed) ...[
                          if (index > 0) const Divider(height: 1, indent: 70),
                          _destinationTile(
                            destination,
                            connection,
                            enabled: !busy && !_blocked,
                          ),
                        ],
                      ],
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
                      filled: true,
                      fillColor: raised(context),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none,
                      ),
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
                        Icon(
                          Icons.error_outline,
                          color: colors.onErrorContainer,
                        ),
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
        ),
      ),
      bottomNavigationBar: Material(
        child: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.center,
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if ((_selected, _thread) case (
                      final destination?,
                      final thread?,
                    ))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          '${destination.name} › ${thread.title}',
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    _primary(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return PopScope(canPop: _phase != _Phase.sending, child: page);
  }

  Widget _destinationTile(
    _Destination destination,
    Connection connection, {
    required bool enabled,
  }) {
    final colors = Theme.of(context).colorScheme;
    final thread = identical(destination, _selected) ? _thread : null;
    final details = [
      if (thread != null) thread.title,
      if (thread == null && destination.room) ShareCopy.group,
      if (thread == null && destination.key == _last) ShareCopy.lastUsed,
    ];
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      leading: _avatar(destination, connection),
      title: Text(
        destination.name,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      titleTextStyle: Theme.of(
        context,
      ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
      subtitle: details.isEmpty
          ? null
          : Text(
              details.join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
      trailing: Icon(thread != null ? Icons.check_circle : Icons.chevron_right),
      selected: thread != null,
      selectedTileColor: colors.primary.withValues(alpha: .09),
      enabled: enabled,
      onTap: enabled ? () => _pickThread(destination, connection) : null,
    );
  }

  Widget _primary() {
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
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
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

class _ThreadPicker extends StatelessWidget {
  const _ThreadPicker({
    required this.name,
    required this.avatar,
    required this.threads,
    required this.selected,
  });

  final String name;
  final Widget avatar;
  final List<_ShareThread> threads;
  final _ShareThread? selected;

  @override
  Widget build(BuildContext context) {
    final archived = threads.where((thread) => thread.archived).toList();
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .72,
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 0, 14, 14),
              child: Row(
                children: [
                  avatar,
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ShareCopy.chooseThread,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        Text(
                          name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                children: [
                  for (final thread in threads)
                    if (!thread.archived) _tile(context, thread),
                  if (archived.isNotEmpty)
                    ExpansionTile(
                      initiallyExpanded: selected?.archived ?? false,
                      leading: const Icon(Icons.inventory_2_outlined),
                      title: Text(ShareCopy.archivedThreads),
                      children: [
                        for (final thread in archived) _tile(context, thread),
                      ],
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(BuildContext context, _ShareThread thread) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
    );
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      shape: shape,
      selected: thread == selected,
      selectedTileColor: colors.primary.withValues(alpha: .09),
      leading: Icon(
        thread.main ? Icons.home_outlined : Icons.chat_bubble_outline,
      ),
      title: Text(thread.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: thread.main && thread.title != ShareCopy.mainThread
          ? Text(ShareCopy.mainThread)
          : null,
      trailing: Icon(
        thread == selected ? Icons.check_circle : Icons.chevron_right,
      ),
      onTap: () => Navigator.of(context).pop(thread),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 18, 2, 8),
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
    borderRadius: BorderRadius.circular(18),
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
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      leading: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colors.primary.withValues(alpha: .10),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: colors.primary, size: 20),
      ),
      title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: detail == null
          ? null
          : Text(detail!, maxLines: 2, overflow: TextOverflow.ellipsis),
    );
  }
}
