import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../ui_common.dart';
import 'local_vm_control.dart';
import 'local_vm_control_page.dart';
import 'remote_controls.dart';

const _maxDesktopPicture = 16 * 1024 * 1024;
final _desktopPicturePrefix = RegExp(r'^data:image/(png|jpeg);base64,');

/// A still of [surface] as the bot's conversation sees it.
Future<Uint8List> captureDesktop(
  MausApi api,
  String botId,
  String threadId,
  DesktopSurface surface,
) async {
  final res = await api.call(
    'POST',
    '/api/bots/${routeId(botId)}/${surface.route}/screenshot',
    query: {'threadId': threadId},
    body: const {},
    timeout: surface == DesktopSurface.remote
        ? const Duration(seconds: 50)
        : const Duration(seconds: 35),
  );
  final image = field(res, 'image');
  final prefix = _desktopPicturePrefix.matchAsPrefix(image ?? '');
  final encoded = switch (surface) {
    DesktopSurface.localVm =>
      prefix == null ? null : image!.substring(prefix.end),
    DesktopSurface.remote =>
      const {'png', 'jpeg', 'jpg'}.contains(res['format']) ||
              res['format'] == null
          ? field(res, 'png')
          : null,
  };
  if (encoded == null || encoded.length > _maxDesktopPicture) {
    throw const FormatException('Invalid desktop picture');
  }
  final bytes = base64Decode(encoded);
  if (bytes.isEmpty) throw const FormatException('Empty desktop picture');
  return bytes;
}

/// A still from the desktop assigned to this conversation.
class LocalVmViewPage extends StatefulWidget {
  const LocalVmViewPage({
    super.key,
    required this.api,
    required this.botId,
    required this.threadId,
    this.surface = DesktopSurface.localVm,
  });

  final MausApi api;
  final String botId;
  final String threadId;
  final DesktopSurface surface;

  @override
  State<LocalVmViewPage> createState() => _LocalVmViewPageState();
}

class _LocalVmViewPageState extends State<LocalVmViewPage> {
  late Future<Uint8List> _frame = _capture();
  bool _openingControl = false;

  Future<Uint8List> _capture() =>
      captureDesktop(widget.api, widget.botId, widget.threadId, widget.surface);

  Future<void> _control() async {
    if (_openingControl) return;
    _openingControl = true;
    try {
      final confirmed = await confirm(
        context,
        title: tr(
          '${widget.surface.label}을 직접 제어할까요?',
          'Take control of the ${widget.surface.label}?',
        ),
        body: tr(
          '제어하는 동안 봇이 이 컴퓨터에서 하던 화면 조작이 일시 정지돼요.',
          "While you're in control, the bot's screen actions on this computer are paused.",
        ),
        action: tr('제어 시작', 'Take over'),
      );
      if (!mounted || !confirmed) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => LocalVmControlPage(
            control: LocalVmControl(
              widget.api,
              widget.botId,
              widget.threadId,
              surface: widget.surface,
            ),
          ),
        ),
      );
      if (!mounted) return;
      setState(() {
        _frame = _capture();
      });
    } finally {
      _openingControl = false;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: _frame,
    builder: (context, snapshot) {
      final loading = snapshot.connectionState == ConnectionState.waiting;
      final available = !loading && snapshot.hasData;
      void refresh() => setState(() {
        _frame = _capture();
      });
      return Scaffold(
        backgroundColor: softSurface(context, strength: .035),
        appBar: AppBar(
          centerTitle: true,
          backgroundColor: softSurface(context, strength: .035),
          title: Text(
            tr('${widget.surface.label} 화면', '${widget.surface.title} screen'),
          ),
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              Expanded(
                child: RemoteViewport(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: loading
                          ? CircularProgressIndicator(
                              semanticsLabel: tr(
                                '화면을 불러오는 중',
                                'Loading the screen',
                              ),
                            )
                          : snapshot.hasError
                          ? Text(
                              _failure(snapshot.error),
                              textAlign: TextAlign.center,
                            )
                          : InteractiveViewer(
                              maxScale: 4,
                              child: Image.memory(
                                snapshot.requireData,
                                fit: BoxFit.contain,
                                semanticLabel: tr(
                                  '${widget.surface.label} 화면 캡처',
                                  'Screenshot of the ${widget.surface.label}',
                                ),
                                errorBuilder: (_, _, _) => Text(
                                  tr(
                                    '화면 이미지를 읽을 수 없어요.',
                                    "Can't read the screen image.",
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ),
                ),
              ),
              RemoteDock(
                status: loading
                    ? tr('화면 불러오는 중', 'Loading the screen')
                    : available
                    ? tr('화면 미리보기', 'Screen preview')
                    : tr('화면을 확인할 수 없어요', "Can't show the screen"),
                alert: !loading && !available,
                primary: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: tr('화면 새로고침', 'Refresh screen'),
                      onPressed: loading ? null : refresh,
                      icon: const Icon(Icons.refresh),
                    ),
                    if (available)
                      FilledButton.icon(
                        onPressed: _control,
                        icon: const Icon(Icons.touch_app_outlined),
                        label: Text(tr('직접 제어', 'Take over')),
                      ),
                  ],
                ),
                actions: const [],
              ),
            ],
          ),
        ),
      );
    },
  );

  String _failure(Object? error) => switch (error) {
    ApiError(status: 401) => tr(
      '컴퓨터 연결이 만료됐어요. 다시 페어링해 주세요.',
      'The connection to your computer expired. Pair again.',
    ),
    ApiError(status: 403) => tr(
      '컴퓨터에서 이 휴대폰에 접근 권한을 허용해 주세요.',
      'Allow computer access for this phone on your computer.',
    ),
    ApiError(status: 404) => tr(
      '대화나 ${widget.surface.label} 화면을 찾을 수 없어요.',
      "Couldn't find the chat or the ${widget.surface.label} screen.",
    ),
    ApiError(status: 409) => tr(
      '이 대화에서 ${widget.surface.label} 화면을 사용할 수 없어요.',
      "The ${widget.surface.label} screen isn't available in this chat.",
    ),
    _ => tr(
      '${widget.surface.label} 화면을 불러오지 못했어요.',
      "Couldn't load the ${widget.surface.label} screen.",
    ),
  };
}
