import 'dart:async';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'app_language.dart';
import 'protocol.dart';
import 'ui_common.dart';
import 'workspace.dart';

class PairPage extends StatefulWidget {
  const PairPage({super.key, required this.store, this.incoming});
  final Workspace store;
  final String? incoming;

  @override
  State<PairPage> createState() => _PairPageState();
}

class _PairPageState extends State<PairPage> {
  final _host = TextEditingController();
  final _code = TextEditingController();
  PairInvite? pending;
  bool working = false;
  bool readingPhoto = false;
  bool editEncryptedAddress = false;
  String? error;

  @override
  void initState() {
    super.initState();
    if (widget.incoming case final link?) _parse(link);
  }

  void _parse(String input) {
    try {
      _select(PairInvite.read(input, _host.text));
    } on FormatException catch (e) {
      pending = null;
      error = e.message;
    } catch (_) {
      pending = null;
      error = tr('페어링 링크를 읽을 수 없어요.', "Can't read this pairing link.");
    }
  }

  void _select(PairInvite invite) {
    pending = invite;
    error = null;
    editEncryptedAddress = false;
    _code.clear();
  }

  Future<void> _scanPhoto() async {
    if (readingPhoto) return;
    setState(() => readingPhoto = true);
    try {
      final photo = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (!mounted || photo == null) return;
      final capture = await MobileScannerPlatform.instance.analyzeImage(
        photo.path,
        formats: const [BarcodeFormat.qrCode],
      );
      if (!mounted) return;
      final values =
          capture?.barcodes
              .map((barcode) => barcode.rawValue)
              .nonNulls
              .where((value) => value.trim().isNotEmpty)
              .toSet() ??
          const <String>{};
      setState(() {
        if (values.isEmpty) {
          error = tr(
            '사진에서 QR을 찾지 못했어요. QR이 선명한 사진을 골라 주세요.',
            "Couldn't find a QR code in the photo. Choose a photo where the QR code is clear.",
          );
        } else if (values.length == 1) {
          _parse(values.single);
        } else {
          final invites = <PairInvite>[];
          for (final value in values) {
            try {
              invites.add(PairInvite.read(value, _host.text));
            } on FormatException {
              // Ignore unrelated QR codes in the same photo.
            }
          }
          if (invites.length == 1) {
            _select(invites.single);
          } else {
            error = invites.isEmpty
                ? tr(
                    '사진에서 OpenMausBot 페어링 QR을 찾지 못했어요.',
                    "Couldn't find an OpenMausBot pairing QR code in the photo.",
                  )
                : tr(
                    '페어링 QR이 여러 개 있어요. 하나만 들어 있는 사진을 골라 주세요.',
                    'This photo has more than one pairing QR code. Choose a photo with just one.',
                  );
          }
        }
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => error = tr(
            '사진을 읽지 못했어요. 다른 사진을 골라 주세요.',
            "Couldn't read the photo. Choose another one.",
          ),
        );
      }
    } finally {
      if (mounted) setState(() => readingPhoto = false);
    }
  }

  Future<void> _scan() async {
    final result = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const ScannerPage()),
    );
    if (!mounted || result == null) return;
    setState(() => _parse(result));
  }

  Future<void> _link() async {
    var invite = pending;
    if (invite == null || working) return;
    if (editEncryptedAddress) {
      try {
        invite = invite.withDirectAddress(_host.text);
      } on FormatException catch (failure) {
        setState(() => error = failure.message);
        return;
      }
    }
    setState(() {
      working = true;
      error = null;
    });
    try {
      await widget.store.pair(invite);
      if (mounted) Navigator.pop(context);
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        working = false;
        error = readable(failure);
      });
    }
  }

  @override
  void dispose() {
    _host.dispose();
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('컴퓨터 연결', 'Pair a computer'))),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              if (pending case final invite?) ...[
                ConnectionPanel(
                  name: invite.label,
                  online: false,
                  error: invite.encrypted == null
                      ? invite.origin.toString()
                      : tr('암호화 연결', 'Encrypted connection'),
                ),
                const SizedBox(height: 14),
                if (invite.encrypted == null && invite.origin.scheme == 'http')
                  Text(
                    tr(
                      '이 주소는 같은 네트워크나 테일넷을 통해 연결해요.',
                      'This address connects over the same network or your tailnet.',
                    ),
                  ),
                if (editEncryptedAddress)
                  TextField(
                    controller: _host,
                    enabled: !working,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: tr('컴퓨터 IP', 'Computer IP'),
                      hintText: tr(
                        '테일스케일 또는 같은 Wi-Fi의 IP',
                        'Tailscale or same Wi-Fi IP',
                      ),
                    ),
                    onSubmitted: (_) => _link(),
                  ),
                const SizedBox(height: 15),
                FilledButton(
                  onPressed: working ? null : _link,
                  child: Text(
                    working
                        ? tr('연결 중…', 'Connecting…')
                        : tr('이 컴퓨터 연결', 'Connect this computer'),
                  ),
                ),
                if (invite.encrypted != null && !editEncryptedAddress)
                  TextButton(
                    onPressed: working
                        ? null
                        : () => setState(() {
                            editEncryptedAddress = true;
                            error = null;
                          }),
                    child: Text(
                      tr(
                        '테일스케일 또는 Wi-Fi IP 입력',
                        'Enter a Tailscale or Wi-Fi IP',
                      ),
                    ),
                  ),
                TextButton(
                  onPressed: working
                      ? null
                      : () => setState(() {
                          pending = null;
                          error = null;
                          editEncryptedAddress = false;
                        }),
                  child: Text(tr('주소 다시 입력', 'Enter the address again')),
                ),
              ] else ...[
                FilledButton.tonalIcon(
                  onPressed: readingPhoto ? null : _scan,
                  icon: const Icon(Icons.qr_code_scanner),
                  label: Text(tr('QR 스캔', 'Scan QR code')),
                ),
                OutlinedButton.icon(
                  onPressed: readingPhoto ? null : _scanPhoto,
                  icon: const Icon(Icons.photo_library_outlined),
                  label: Text(
                    readingPhoto
                        ? tr('QR 읽는 중…', 'Reading QR code…')
                        : tr('앨범에서 QR 선택', 'Choose QR from photos'),
                  ),
                ),
                const SizedBox(height: 22),
                TextField(
                  controller: _host,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: tr('컴퓨터 주소', 'Computer address'),
                    hintText: tr(
                      'https:// 또는 IP 주소와 포트',
                      'https:// or IP address and port',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _code,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: tr('페어링 코드 또는 링크', 'Pairing code or link'),
                  ),
                  onSubmitted: (value) {
                    if (!readingPhoto) setState(() => _parse(value));
                  },
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: readingPhoto
                      ? null
                      : () => setState(() => _parse(_code.text)),
                  child: Text(tr('확인', 'OK')),
                ),
              ],
              if (error case final message?)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    message,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

class ScannerPage extends StatefulWidget {
  const ScannerPage({super.key});

  @override
  State<ScannerPage> createState() => _ScannerPageState();
}

class _ScannerPageState extends State<ScannerPage> {
  bool captured = false;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('페어링 QR 스캔', 'Scan pairing QR code'))),
    body: MobileScanner(
      onDetect: (capture) {
        final value = capture.barcodes.firstOrNull?.rawValue;
        if (value == null || captured) return;
        captured = true;
        Navigator.pop(context, value);
      },
      errorBuilder: (_, _) => Center(
        child: Text(
          tr(
            '카메라를 열 수 없어요. 권한을 확인하거나 링크를 입력해 주세요.',
            "Can't open the camera. Check the permission or enter the link.",
          ),
        ),
      ),
    ),
  );
}
