import 'package:flutter/material.dart';

import '../app_language.dart';
import '../connection/pairing_diagnostics.dart';

import '../ui_common.dart';

class _Point {
  const _Point(this.icon, this.title, this.body);
  final IconData icon;
  final String title;
  final String body;
}

List<_Point> get _points => [
  _Point(
    Icons.smartphone_outlined,
    tr('봇을 주머니에', 'Your bots, on your phone'),
    tr(
      '컴퓨터에서 일하는 봇과 어디서든 대화해요.',
      'Chat from anywhere with the bots working on your computer.',
    ),
  ),
  _Point(
    Icons.notifications_active_outlined,
    tr('필요할 때 바로 답해요', 'Answer right when needed'),
    tr(
      '승인이나 질문이 오면 휴대폰에서 바로 답할 수 있어요.',
      'When an approval or question comes in, answer it right from your phone.',
    ),
  ),
  _Point(
    Icons.lock_outline,
    tr('내 컴퓨터에만 연결돼요', 'Connects only to your computer'),
    tr(
      '대화와 파일은 내 컴퓨터에 남고, 이 기기는 페어링한 컴퓨터와만 이야기해요.',
      'Chats and files stay on your computer, and this device talks only to the computer you paired.',
    ),
  ),
];

/// First launch: what MyMaus does, then pair a computer.
class WelcomePage extends StatelessWidget {
  const WelcomePage({
    super.key,
    required this.onConnect,
    required this.onLater,
  });
  final VoidCallback onConnect;
  final VoidCallback onLater;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(28, 48, 28, 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: CircleAvatar(
                      radius: 34,
                      backgroundColor: moss,
                      foregroundColor: Colors.white,
                      child: Icon(Icons.forum_outlined, size: 32),
                    ),
                  ),
                  const SizedBox(height: 26),
                  Text(
                    tr('MyMausApp에 오신 걸 환영해요', 'Welcome to MyMausApp'),
                    style: TextStyle(
                      fontSize: 29,
                      height: 1.2,
                      fontWeight: FontWeight.w800,
                      color: heading(context),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    tr(
                      '내 컴퓨터의 OpenMausBot 봇들과 휴대폰에서 이어서 대화해요.',
                      'Keep chatting with the OpenMausBot bots on your computer, from your phone.',
                    ),
                    style: TextStyle(fontSize: 16, height: 1.45, color: muted),
                  ),
                  const SizedBox(height: 30),
                  for (final point in _points)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 20),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(point.icon, color: moss),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  point.title,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  point.body,
                                  style: TextStyle(height: 1.4, color: muted),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 18),
                  FilledButton.icon(
                    onPressed: onConnect,
                    icon: const Icon(Icons.add_link),
                    label: Text(tr('컴퓨터 연결', 'Pair a computer')),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: onLater,
                    child: Text(tr('나중에 할게요', 'Maybe later')),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A full-page message with one main action, for unpaired and revoked links.
class LinkMessage extends StatelessWidget {
  const LinkMessage({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    required this.action,
    required this.onAction,
    this.error,
    this.secondary,
    this.onSecondary,
    this.tone,
  });
  final IconData icon;
  final String title;
  final String body;
  final String? error;
  final String action;
  final VoidCallback onAction;
  final String? secondary;
  final VoidCallback? onSecondary;
  final Color? tone;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = tone ?? moss;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(28),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: CircleAvatar(
                radius: 32,
                backgroundColor: color.withValues(alpha: 0.14),
                foregroundColor: color,
                child: Icon(icon, size: 30),
              ),
            ),
            const SizedBox(height: 22),
            Text(
              title,
              style: TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w800,
                color: heading(context),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              body,
              style: TextStyle(
                fontSize: 16,
                height: 1.45,
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (error case final message?)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(message, style: TextStyle(color: scheme.error)),
              ),
            const SizedBox(height: 24),
            FilledButton(onPressed: onAction, child: Text(action)),
            if (secondary case final label?) ...[
              const SizedBox(height: 8),
              OutlinedButton(onPressed: onSecondary, child: Text(label)),
            ],
          ],
        ),
      ),
    );
  }
}

/// No computer is saved on this device.
class UnpairedView extends StatelessWidget {
  const UnpairedView({
    super.key,
    required this.onConnect,
    this.onDiagnose,
    this.error,
  });
  final VoidCallback onConnect;
  final VoidCallback? onDiagnose;
  final String? error;

  @override
  Widget build(BuildContext context) => LinkMessage(
    icon: Icons.computer_outlined,
    title: tr('컴퓨터에 연결해 주세요', 'Connect your computer'),
    body: tr(
      '컴퓨터의 OpenMausBot에서 설정 → 기기 → 휴대폰 연결을 열고, QR 코드나 페어링 코드를 받아요.',
      'In OpenMausBot on your computer, open Settings → Devices → Connect phone to get a QR code or pairing code.',
    ),
    error: error,
    action: tr('컴퓨터 연결', 'Pair a computer'),
    onAction: onConnect,
    secondary: onDiagnose == null
        ? null
        : tr('저장된 연결 진단', 'Check saved connections'),
    onSecondary: onDiagnose,
  );
}

class PairingRecoveryView extends StatelessWidget {
  const PairingRecoveryView({
    super.key,
    required this.issue,
    required this.onConnect,
    required this.onRetry,
    required this.onDiagnose,
    this.onOther,
  });

  final PairingLoadIssue issue;
  final VoidCallback onConnect;
  final VoidCallback onRetry;
  final VoidCallback onDiagnose;
  final VoidCallback? onOther;

  @override
  Widget build(BuildContext context) {
    final (title, body) = switch (issue) {
      PairingLoadIssue.locked => (
        tr('기기 잠금을 해제해 주세요', 'Unlock your device'),
        tr(
          '잠금 해제 뒤 저장된 연결을 다시 읽어요.',
          'Saved connections are read again once it is unlocked.',
        ),
      ),
      PairingLoadIssue.unreadable => (
        tr('저장된 연결을 읽을 수 없어요', "Can't read saved connections"),
        tr(
          '기기에서 읽을 수 있게 되면 저장된 연결을 다시 확인해 주세요.',
          'Check your saved connections again once the device can read them.',
        ),
      ),
      PairingLoadIssue.missingCredential => (
        tr('이 기기에 연결 인증 정보가 없어요', 'This device has no connection credentials'),
        tr(
          '컴퓨터에서 새 페어링 코드를 받아 다시 연결할 수 있어요.',
          'Get a new pairing code from your computer to connect again.',
        ),
      ),
      PairingLoadIssue.invalidRecord => (
        tr('저장된 연결 정보에 문제가 있어요', 'Something is wrong with a saved connection'),
        tr(
          '컴퓨터에서 새 페어링 코드를 받아 연결 정보를 다시 등록해 주세요.',
          'Get a new pairing code from your computer to set up the connection again.',
        ),
      ),
      PairingLoadIssue.chooseConnection => (
        tr('사용할 컴퓨터를 선택해 주세요', 'Choose a computer to use'),
        tr(
          '저장된 연결 목록에서 컴퓨터를 고를 수 있어요.',
          'You can pick one from your saved connections.',
        ),
      ),
    };
    final retry =
        issue == PairingLoadIssue.locked ||
        issue == PairingLoadIssue.unreadable;
    return LinkMessage(
      icon: retry ? Icons.lock_outline : Icons.link_off,
      title: title,
      body: body,
      action: retry
          ? tr('다시 확인', 'Check again')
          : onOther != null
          ? tr('저장된 컴퓨터 선택', 'Choose a saved computer')
          : tr('컴퓨터 다시 연결', 'Connect computer again'),
      onAction: retry ? onRetry : onOther ?? onConnect,
      secondary: tr('저장된 연결 진단', 'Check saved connections'),
      onSecondary: onDiagnose,
    );
  }
}

/// The computer no longer accepts this device's token.
class RevokedView extends StatelessWidget {
  const RevokedView({
    super.key,
    required this.name,
    required this.onPair,
    required this.onOther,
    this.unverified = false,
  });
  final String name;
  final VoidCallback onPair;
  final VoidCallback onOther;
  final bool unverified;

  @override
  Widget build(BuildContext context) => LinkMessage(
    icon: Icons.link_off,
    tone: Theme.of(context).colorScheme.error,
    title: tr('다시 페어링해 주세요', 'Re-pair'),
    body: unverified
        ? tr(
            '‘$name’의 암호화 연결을 확인할 수 없어요. 컴퓨터에서 새 페어링 QR을 열거나 다른 컴퓨터를 선택해 주세요.',
            "Can't verify the encrypted connection to ‘$name’. Open a new pairing QR code on the computer, or choose another computer.",
          )
        : tr(
            '‘$name’에서 이 기기의 연결이 해제됐어요. 컴퓨터에서 새 페어링 코드를 받아 다시 연결하거나, 다른 컴퓨터를 사용할 수 있어요.',
            '‘$name’ disconnected this device. Get a new pairing code from the computer to connect again, or use another computer.',
          ),
    action: tr('다시 페어링', 'Re-pair'),
    onAction: onPair,
    secondary: tr('다른 컴퓨터 사용', 'Use another computer'),
    onSecondary: onOther,
  );
}
