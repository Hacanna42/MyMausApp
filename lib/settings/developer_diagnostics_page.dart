import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../home/home_kit.dart';
import '../notifications.dart';
import '../ui_common.dart';

List<String> get _sampleLabels => [
  tr('작업 중이에요', 'Working'),
  tr('승인이 필요해요', 'Needs approval'),
  tr('질문에 답해 주세요', 'Asked you something'),
  tr('로그인이 필요해요', 'Needs sign-in'),
  tr('작업이 끝났어요', 'Done'),
];
const _probeText = 'MyMaus 연결 진단 ✓';

bool _runtimeProbe() {
  final bytes = utf8.encode(jsonEncode({'status': _probeText}));
  final restored = jsonDecode(utf8.decode(bytes));
  return restored is Map<String, dynamic> && restored['status'] == _probeText;
}

class DeveloperDiagnosticsPage extends StatefulWidget {
  const DeveloperDiagnosticsPage({super.key});

  @override
  State<DeveloperDiagnosticsPage> createState() =>
      _DeveloperDiagnosticsPageState();
}

class _DeveloperDiagnosticsPageState extends State<DeveloperDiagnosticsPage> {
  late final _runtime = Isolate.run(
    _runtimeProbe,
  ).timeout(const Duration(seconds: 4));
  bool _showingSample = false;
  bool _changingSample = false;

  Future<void> _samples(List<String> statuses) async {
    setState(() => _changingSample = true);
    final ok = await LiveNotifications.showWorkSamples(statuses);
    if (!mounted) return;
    setState(() {
      _changingSample = false;
      if (ok) _showingSample = statuses.isNotEmpty;
    });
    if (!ok && statuses.isNotEmpty) {
      notice(
        context,
        tr(
          '알림 권한을 확인하고 다시 시도해 주세요.',
          'Check notification permission and try again.',
        ),
      );
    }
  }

  @override
  void dispose() {
    if (_showingSample || _changingSample) {
      unawaited(LiveNotifications.showWorkSamples([]));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('개발 빌드 진단', 'Dev build diagnostics'))),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SectionLabel(tr('런타임', 'Runtime')),
          FutureBuilder<bool>(
            future: _runtime,
            builder: (context, snapshot) => ListTile(
              title: Text(
                tr(
                  'Dart 격리 실행과 UTF-8 데이터 처리',
                  'Dart isolates and UTF-8 data handling',
                ),
              ),
              subtitle: Text(switch ((
                snapshot.connectionState,
                snapshot.data,
              )) {
                (ConnectionState.done, true) => tr('정상', 'OK'),
                (ConnectionState.done, _) => tr('확인 실패', 'Check failed'),
                _ => tr('확인 중', 'Checking'),
              }),
            ),
          ),
          SectionLabel(tr('작업 알림 샘플', 'Work notification samples')),
          for (final text in _sampleLabels)
            ListTile(
              title: Text(text),
              trailing: const Icon(Icons.notifications_outlined),
              onTap: _changingSample ? null : () => _samples([text]),
            ),
          ListTile(
            title: Text(tr('여러 상태 동시에 표시', 'Show several at once')),
            onTap: _changingSample ? null : () => _samples(_sampleLabels),
          ),
          if (_showingSample)
            TextButton(
              onPressed: _changingSample ? null : () => _samples([]),
              child: Text(tr('샘플 지우기', 'Clear samples')),
            ),
        ],
      ),
    ),
  );
}
