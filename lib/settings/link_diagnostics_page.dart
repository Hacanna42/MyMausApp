import 'package:flutter/material.dart';

import '../app_language.dart';
import '../connection/link_path.dart';
import '../home/home_kit.dart';
import '../protocol.dart';
import '../workspace.dart';

class LinkDiagnosticsPage extends StatefulWidget {
  const LinkDiagnosticsPage({super.key, required this.store});
  final Workspace store;

  @override
  State<LinkDiagnosticsPage> createState() => _LinkDiagnosticsPageState();
}

class _LinkDiagnosticsPageState extends State<LinkDiagnosticsPage> {
  MausApi? _source;
  Future<LinkPath>? _check;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('암호화 연결 진단', 'Check encrypted connection'))),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) {
          final connection = widget.store.current;
          final api = widget.store.api;
          if (connection == null ||
              connection.encrypted == null ||
              api == null) {
            return Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                tr(
                  '진단할 암호화 연결이 없어요.',
                  'There\'s no encrypted connection to check.',
                ),
              ),
            );
          }
          return FutureBuilder<LinkPath>(
            key: ObjectKey(api),
            future: identical(api, _source) ? _check : null,
            builder: (context, snapshot) {
              final running =
                  snapshot.connectionState == ConnectionState.waiting;
              final path = linkPathLabel(snapshot.data);
              final status = running
                  ? tr('연결을 확인하고 있어요.', 'Checking the connection.')
                  : snapshot.hasError
                  ? tr(
                      '암호화 연결을 확인할 수 없어요.',
                      'Couldn\'t check the encrypted connection.',
                    )
                  : path == null
                  ? tr(
                      '컴퓨터가 암호화 연결로 응답하는지 검사해요.',
                      'Check whether your computer responds over the encrypted connection.',
                    )
                  : tr('연결 확인 완료 · $path', 'Connection OK · $path');
              return ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  Text(
                    connection.name,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(status),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: running
                        ? null
                        : () => setState(() {
                            _source = api;
                            _check = api.checkEncryptedLink();
                          }),
                    icon: const Icon(Icons.fact_check_outlined),
                    label: Text(
                      _check == null || !identical(api, _source)
                          ? tr('연결 확인', 'Check connection')
                          : tr('다시 확인', 'Check again'),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    ),
  );
}
