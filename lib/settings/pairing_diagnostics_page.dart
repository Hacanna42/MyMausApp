import 'package:flutter/material.dart';

import '../app_language.dart';
import '../connection/pairing_diagnostics.dart';
import '../workspace.dart';

class PairingDiagnosticsPage extends StatefulWidget {
  const PairingDiagnosticsPage({super.key, required this.store});
  final Workspace store;

  @override
  State<PairingDiagnosticsPage> createState() => _PairingDiagnosticsPageState();
}

class _PairingDiagnosticsPageState extends State<PairingDiagnosticsPage> {
  late Future<PairingStoreCheck> _check = widget.store.checkSavedPairings();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(tr('저장된 연결 진단', 'Check saved connections')),
      actions: [
        IconButton(
          tooltip: tr('다시 확인', 'Check again'),
          onPressed: () => setState(() {
            _check = widget.store.checkSavedPairings();
          }),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: SafeArea(
      child: FutureBuilder<PairingStoreCheck>(
        future: _check,
        builder: (context, snapshot) {
          final report = snapshot.connectionState == ConnectionState.done
              ? snapshot.data
              : null;
          if (report == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return ListView(
            children: [
              ListTile(
                leading: const Icon(Icons.lock_outline),
                title: Text(tr('기기 보안 저장소', 'Secure storage on this phone')),
                subtitle: Text(switch (report.status) {
                  PairingStoreStatus.empty => tr(
                    '저장된 연결이 없어요.',
                    'No saved connections.',
                  ),
                  PairingStoreStatus.readable => tr(
                    '${report.pairings.length}개 연결을 확인했어요.',
                    report.pairings.length == 1
                        ? 'Checked 1 connection.'
                        : 'Checked ${report.pairings.length} connections.',
                  ),
                  PairingStoreStatus.locked => tr(
                    '기기 잠금을 해제한 뒤 다시 확인해 주세요.',
                    'Unlock your phone and check again.',
                  ),
                  PairingStoreStatus.unavailable => tr(
                    '저장된 연결을 읽을 수 없어요.',
                    'Can\'t read the saved connections.',
                  ),
                }),
              ),
              for (final pairing in report.pairings)
                ListTile(
                  leading: const Icon(Icons.computer_outlined),
                  title: Text(pairing.name),
                  subtitle: Text(switch (pairing.status) {
                    SavedPairingStatus.ready => tr(
                      '인증 정보 저장됨',
                      'Sign-in saved',
                    ),
                    SavedPairingStatus.missingCredential => tr(
                      '인증 정보 없음',
                      'No sign-in saved',
                    ),
                    SavedPairingStatus.invalid => tr(
                      '저장된 연결 정보 읽기 실패',
                      'Couldn\'t read this connection',
                    ),
                  }),
                  trailing: pairing.selected
                      ? Text(tr('선택됨', 'Selected'))
                      : null,
                ),
            ],
          );
        },
      ),
    ),
  );
}
