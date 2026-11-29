import 'dart:async';

import '../app_language.dart';
import '../protocol.dart';
import 'desktop_socket.dart';
import 'rfb.dart';

enum DesktopSurface {
  localVm('local-computer'),
  remote('computer');

  const DesktopSurface(this.route);
  final String route;

  String get label => switch (this) {
    localVm => tr('로컬 VM', 'local VM'),
    remote => tr('원격 컴퓨터', 'remote computer'),
  };

  String get title => switch (this) {
    localVm => tr('로컬 VM', 'Local VM'),
    remote => tr('원격 컴퓨터', 'Remote computer'),
  };
}

/// One explicit grant from the paired computer, scoped to a conversation.
class LocalVmControl {
  LocalVmControl(
    this._api,
    this.botId,
    this.threadId, {
    this.surface = DesktopSurface.localVm,
  });

  final MausApi _api;
  final String botId;
  final String threadId;
  final DesktopSurface surface;
  final String _lease = requestId();
  Future<Json>? _take;
  Future<void>? _closing;
  RfbClient? _viewer;
  Timer? _heartbeat;
  bool _closed = false;

  String get _base => '/api/bots/${routeId(botId)}';

  Future<({RfbClient viewer, String? password})> connect() async {
    if (_closed || _take != null) throw StateError('Control already used');
    try {
      final result = await (_take = _action('take'));
      if (_closed || result['owned'] != true) throw const ApiError(409);
      if (surface == DesktopSurface.remote) {
        await _checkRemoteLease();
        if (_closed) throw const ApiError(409);
        _scheduleHeartbeat();
      }
      final join = await _api.call(
        'POST',
        '$_base/${surface.route}/join',
        body: const {},
        query: {'threadId': threadId, 'controlLeaseId': _lease},
        timeout: surface == DesktopSurface.remote
            ? const Duration(seconds: 40)
            : const Duration(seconds: 20),
      );
      if (_closed) throw const ApiError(409);
      final target = switch (surface) {
        DesktopSurface.localVm => localVmSocketTarget(
          join,
          botId: botId,
          threadId: threadId,
          lease: _lease,
        ),
        DesktopSurface.remote => relayDesktopSocketTarget(join),
      };
      final viewer = RfbClient(await openLocalVmSocket(_api, target));
      if (_closed) {
        unawaited(viewer.close().catchError((Object _) {}));
        throw const ApiError(409);
      }
      _viewer = viewer;
      return (viewer: viewer, password: target.password);
    } catch (_) {
      unawaited(close());
      rethrow;
    }
  }

  Future<void> _checkRemoteLease() async {
    final check = await _action('check');
    if (_closed || check['owned'] != true) throw const ApiError(409);
  }

  void _scheduleHeartbeat() {
    _heartbeat = Timer(const Duration(seconds: 20), () async {
      if (_closed) return;
      try {
        await _checkRemoteLease();
        if (!_closed) _scheduleHeartbeat();
      } catch (_) {
        unawaited(close());
      }
    });
  }

  Future<Json> _action(String action) => _api
      .call(
        'POST',
        '$_base/computer/control',
        body: {'action': action, 'controlLeaseId': _lease},
        query: {'threadId': threadId},
      )
      .timeout(const Duration(seconds: 15));

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    _heartbeat?.cancel();
    if (_viewer case final viewer?) {
      unawaited(viewer.close().catchError((Object _) {}));
    }
    final take = _take;
    if (take == null) return;
    try {
      if ((await take)['owned'] != true) return;
    } on ApiError {
      return;
    } catch (_) {
      // A lost response can still leave our lease held at the server.
    }
    try {
      await _action('release');
    } catch (_) {
      // The server closes an inactive phone lease even if release cannot reach it.
    }
  }
}
