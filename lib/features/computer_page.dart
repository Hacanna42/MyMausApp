import 'dart:async';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'profile_ui.dart';

/// A page that shows one answer of the computer it was opened on: it loads
/// once, refreshes on a pull, and says so when the computer changes.
class ComputerPage<T> extends StatefulWidget {
  const ComputerPage({
    super.key,
    required this.store,
    required this.title,
    required this.load,
    required this.builder,
  });
  final Workspace store;
  final String title;
  final Future<T> Function(MausApi api) load;
  final List<Widget> Function(
    BuildContext context,
    T value,
    ComputerPageState<T> page,
  )
  builder;

  @override
  State<ComputerPage<T>> createState() => ComputerPageState<T>();
}

class ComputerPageState<T> extends State<ComputerPage<T>> {
  late final MausApi? _api = widget.store.api;
  T? value;
  Object? _failure;
  bool working = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    unawaited(reload());
  }

  Future<void> reload() async {
    if (working) return;
    final revision = ++_revision;
    final api = _api;
    try {
      if (api == null) throw const ApiError(401);
      final next = await widget.load(api);
      if (mounted && revision == _revision) {
        setState(() {
          value = next;
          _failure = null;
        });
      }
    } catch (failure) {
      if (!mounted || revision != _revision) return;
      if (value != null) {
        notice(context, featureFailure(failure));
      } else {
        setState(() => _failure = failure);
      }
    }
  }

  /// Runs one change and shows what the computer answered with.
  Future<bool> change(Future<T> Function(MausApi api) action) async {
    final api = _api;
    if (!mounted ||
        working ||
        api == null ||
        !identical(api, widget.store.api)) {
      return false;
    }
    // A pull-to-refresh started before this write may still be in flight.
    _revision++;
    setState(() => working = true);
    try {
      final next = await action(api);
      if (!mounted || !identical(api, widget.store.api)) return false;
      setState(() => value = next);
      return true;
    } catch (failure) {
      if (mounted && identical(api, widget.store.api)) {
        notice(context, featureFailure(failure));
      }
      return false;
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final moved = !identical(_api, widget.store.api);
      final shown = moved ? null : value;
      final background = softSurface(context, strength: .042);
      return Scaffold(
        backgroundColor: background,
        appBar: AppBar(
          backgroundColor: background,
          toolbarHeight: MediaQuery.textScalerOf(context).scale(22) > 23
              ? 84
              : kToolbarHeight,
          title: Text(
            widget.title,
            maxLines: 2,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: moved
                  ? SingleChildScrollView(
                      child: StateMessage(
                        icon: Icons.link_off,
                        text: tr(
                          '연결된 컴퓨터가 바뀌었어요. 화면을 다시 열어 주세요.',
                          'You switched computers. Open this page again.',
                        ),
                      ),
                    )
                  : shown != null
                  ? RefreshIndicator(
                      onRefresh: reload,
                      child: ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 36),
                        children: widget.builder(context, shown, this),
                      ),
                    )
                  : _failure != null
                  ? SingleChildScrollView(
                      child: StateMessage(
                        icon: Icons.cloud_off_outlined,
                        text: featureFailure(_failure!),
                        action: tr('다시 시도', 'Retry'),
                        onAction: reload,
                      ),
                    )
                  : const Center(child: CircularProgressIndicator()),
            ),
          ),
        ),
      );
    },
  );
}
