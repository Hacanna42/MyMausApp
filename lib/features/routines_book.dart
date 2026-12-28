import 'dart:async';

import 'package:flutter/foundation.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../workspace.dart';
import 'routines_rules.dart';

typedef RoutineCall =
    Future<Json> Function(String method, String path, {Json? body});

/// Routines, their runs and webhook triggers for the selected computer, kept
/// current from GET /api/routines and the `routine`, `routine.deleted`,
/// `routine.run`, `webhook` and `webhook.deleted` live frames. One book is
/// shared by the list, detail, editor and calendar screens.
class RoutineBook extends ChangeNotifier {
  RoutineBook(this.store, {RoutineCall? call, Stream<Json>? frames})
    : _call = call {
    _frames = (frames ?? store.frames).listen(_apply);
    _api = store.api;
    _online = store.connected;
    store.addListener(_watch);
  }

  final Workspace store;
  final RoutineCall? _call;
  late final StreamSubscription<Json> _frames;
  MausApi? _api;
  bool _online = false;
  bool _disposed = false;
  int _generation = 0;

  List<Json> routines = [];
  List<Json> runs = [];
  List<Json> webhooks = [];

  /// Minutes a run may work when its routine sets no limit, for a bot's run
  /// and a room goal's. Older computers don't say and let it run on.
  Json? runLimits;

  /// An older computer does not list its webhooks to a paired phone.
  bool webhooksListed = false;
  bool loading = true;
  bool loaded = false;
  String? error;

  /// The computer answered 403/404: no routines here, not a failure to retry.
  bool unavailable = false;

  Future<Json> send(String method, String path, {Json? body}) {
    if (_call case final call?) return call(method, path, body: body);
    final api = store.api;
    if (api == null) return Future.error(const ApiError(401));
    return api.call(method, path, body: body);
  }

  void _watch() {
    final api = store.api;
    final online = store.connected;
    final switched = !identical(api, _api);
    final returned = online && !_online;
    _api = api;
    _online = online;
    if (switched) {
      _generation++;
      routines = [];
      runs = [];
      webhooks = [];
      webhooksListed = false;
      loading = false;
      loaded = false;
      unavailable = false;
      error = null;
      _changed();
    }
    if ((switched || (returned && !loading)) &&
        (api != null || _call != null)) {
      unawaited(load());
    }
  }

  Future<void> load() async {
    final generation = ++_generation;
    loading = true;
    _changed();
    try {
      final result = await send('GET', '/api/routines');
      if (_disposed || generation != _generation) return;
      routines = objects(result['routines']);
      runs = objects(result['runs']);
      runLimits = object(result['runLimits']);
      error = null;
      unavailable = false;
      loaded = true;
      if (result['webhooks'] is List) {
        webhooks = objects(result['webhooks']);
        webhooksListed = true;
      } else {
        webhooks = [];
        webhooksListed = false;
        unawaited(_loadWebhooks(generation));
      }
    } catch (failure) {
      if (_disposed || generation != _generation) return;
      unavailable =
          failure is ApiError &&
          (failure.status == 403 || failure.status == 404);
      error = unavailable
          ? failure is ApiError && failure.status == 403
                ? tr(
                    '현재 연결에는 루틴을 볼 권한이 없어요.',
                    "This connection doesn't have access to routines.",
                  )
                : tr(
                    '루틴을 쓰려면 컴퓨터의 OpenMausBot을 업데이트해 주세요.',
                    "Update OpenMausBot on your computer to use routines.",
                  )
          : tr(
              '루틴을 불러오지 못했어요. ${routineError(failure)}',
              "Couldn't load routines. ${routineError(failure)}",
            );
    } finally {
      if (!_disposed && generation == _generation) {
        loading = false;
        _changed();
      }
    }
  }

  Future<void> _loadWebhooks(int generation) async {
    try {
      final result = await send('GET', '/api/webhooks');
      if (_disposed || generation != _generation) return;
      webhooks = objects(result['webhooks']);
      webhooksListed = true;
      _changed();
    } catch (_) {
      // Not on the paired allowlist of every computer: the note stays.
    }
  }

  void _apply(Json frame) {
    switch (frame['kind']) {
      case 'routine':
        _put(routines, object(frame['routine']));
      case 'routine.deleted':
        routines = [
          for (final row in routines)
            if (row['id'] != frame['routineId']) row,
        ];
      case 'routine.run':
        _put(runs, object(frame['run']));
      case 'webhook':
        _put(webhooks, object(frame['webhook']));
      case 'webhook.deleted':
        webhooks = [
          for (final row in webhooks)
            if (row['id'] != frame['webhookId']) row,
        ];
      default:
        return;
    }
    _changed();
  }

  void _put(List<Json> rows, Json? value) {
    final id = field(value, 'id');
    if (value == null || id == null) return;
    final index = rows.indexWhere((row) => row['id'] == id);
    if (index < 0) {
      rows.add(value);
    } else {
      rows[index] = {...rows[index], ...value};
    }
  }

  Json? routine(String id) =>
      routines.where((row) => row['id'] == id).firstOrNull;

  List<Json> runsOf(String routineId) =>
      newestFirst(runs.where((run) => run['routineId'] == routineId));

  String _path(String id) => '/api/routines/${routeId(id)}';

  void _checkConnection(MausApi? api) {
    if (_disposed || !identical(api, store.api)) throw const ApiError(409);
  }

  Future<Json?> runNow(String id) async {
    final api = store.api;
    final result = await send('POST', '${_path(id)}/run');
    _checkConnection(api);
    final run = object(result['run']);
    // A live frame may report progress before the initial HTTP receipt.
    final live = runs.where((row) => row['id'] == run?['id']).firstOrNull;
    if (run != null) _put(runs, {...run, ...?live});
    _changed();
    return run;
  }

  Future<void> setEnabled(String id, bool enabled) async {
    final api = store.api;
    final result = await send('PATCH', _path(id), body: {'enabled': enabled});
    _checkConnection(api);
    _put(routines, object(result['routine']) ?? {'id': id, 'enabled': enabled});
    _changed();
  }

  Future<void> delete(String id) async {
    final api = store.api;
    await send('DELETE', _path(id));
    _checkConnection(api);
    routines = [
      for (final row in routines)
        if (row['id'] != id) row,
    ];
    _changed();
  }

  /// Creates when [id] is null, otherwise updates. Returns the saved routine.
  Future<Json?> save(Json body, {String? id}) async {
    final api = store.api;
    final result = id == null
        ? await send('POST', '/api/routines', body: body)
        : await send('PATCH', _path(id), body: body);
    _checkConnection(api);
    final saved = object(result['routine']);
    _put(routines, saved);
    _changed();
    return saved;
  }

  String _hookPath(String id) => '/api/webhooks/${routeId(id)}';

  /// Creates when [id] is null, otherwise updates. A new webhook's answer
  /// carries its address under `credential`.
  Future<Json> saveWebhook(Json body, {String? id}) async {
    final api = store.api;
    final result = id == null
        ? await send('POST', '/api/webhooks', body: body)
        : await send('PATCH', _hookPath(id), body: body);
    _checkConnection(api);
    _put(webhooks, object(result['webhook']));
    _changed();
    return result;
  }

  Future<Json> rotateWebhook(String id) async {
    final api = store.api;
    final result = await send('POST', '${_hookPath(id)}/rotate');
    _checkConnection(api);
    _put(webhooks, object(result['webhook']));
    _changed();
    return result;
  }

  Future<void> testWebhook(String id) => send('POST', '${_hookPath(id)}/test');

  Future<void> deleteWebhook(String id) async {
    final api = store.api;
    await send('DELETE', _hookPath(id));
    _checkConnection(api);
    webhooks = [
      for (final row in webhooks)
        if (row['id'] != id) row,
    ];
    _changed();
  }

  /// GET /api/config and /api/instances, for [cloudReady]; null when the
  /// computer would not say.
  Future<(Json, Json)?> cloudStatus() async {
    final api = store.api;
    try {
      final [config, instances] = await Future.wait([
        send('GET', '/api/config'),
        send('GET', '/api/instances'),
      ]);
      _checkConnection(api);
      return (config, instances);
    } catch (_) {
      return null;
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(_watch);
    unawaited(_frames.cancel());
    super.dispose();
  }
}
