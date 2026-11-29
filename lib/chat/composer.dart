import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:image_picker/image_picker.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../settings/app_settings.dart';
import '../ui_common.dart';
import '../voice/dictation.dart';
import '../voice/live_call.dart' show CallCopy;
import '../voice/walkie.dart' show WalkieCopy;
import '../workspace.dart';
import 'draft.dart';
import 'message_row.dart';
import 'quick_replies.dart';
import 'transcript.dart';

/// The message box: attachments, quick replies, @mentions, voice tools,
/// a reply quote, held (queued) sends, and send / stop.
class Composer extends StatefulWidget {
  const Composer({
    super.key,
    required this.store,
    required this.chat,
    this.onCall,
    this.onWalkie,
  });
  final Workspace store;
  final Conversation chat;
  final VoidCallback? onCall;
  final VoidCallback? onWalkie;

  @override
  State<Composer> createState() => ComposerState();
}

class ComposerState extends State<Composer> {
  static const _clipboard = MethodChannel('mymaus/clipboardImages');
  late final _input = store.draftFor(chat);
  late final draft = TextEditingController(text: _input.text);
  final focus = FocusNode();
  List<QuickReply> quickReplies = const [];
  bool listening = false;
  bool _pastingImage = false;
  Json? _replying;

  Workspace get store => widget.store;
  Conversation get chat => widget.chat;
  List<PendingAttachment> get attachments => _input.attachments;
  bool get sending => _input.sending;

  @override
  void initState() {
    super.initState();
    _replying = _input.replyTo;
    _input.addListener(_syncInput);
    draft.addListener(() {
      _input.text = draft.text;
      setState(() {});
    });
    focus.addListener(() => setState(() {}));
    unawaited(
      loadQuickReplies().then((value) {
        if (mounted) setState(() => quickReplies = value);
      }, onError: (Object _) {}),
    );
  }

  void _syncInput() {
    if (draft.text != _input.text) draft.text = _input.text;
    // Choosing a message to reply to opens the keyboard for the reply.
    final reply = _input.replyTo;
    if (reply != null && !identical(reply, _replying)) focus.requestFocus();
    _replying = reply;
    setState(() {});
  }

  @override
  void dispose() {
    _input.removeListener(_syncInput);
    draft.dispose();
    focus.dispose();
    super.dispose();
  }

  /// Puts text in the box, e.g. when editing or from another screen.
  void fill(String text) {
    draft.text = text;
    draft.selection = TextSelection.collapsed(offset: text.length);
    focus.requestFocus();
  }

  void _add(List<({String name, Uint8List bytes})> picked) {
    final next = [...attachments];
    for (final file in picked) {
      final type = classify(file.name);
      if (type == null) {
        notice(
          context,
          tr(
            '${file.name}은(는) 보낼 수 없는 형식이에요. 사진, PDF, 문서 파일을 골라 주세요.',
            "${file.name} can't be sent. Choose a photo, PDF or document.",
          ),
        );
        continue;
      }
      next.add(PendingAttachment(file.name, type.mime, type.kind, file.bytes));
    }
    final problem = attachmentProblem([
      for (final item in next)
        (kind: item.kind, name: item.name, bytes: item.bytes.length),
    ]);
    if (problem != null) {
      notice(context, problem);
      return;
    }
    setState(
      () => attachments
        ..clear()
        ..addAll(next),
    );
  }

  Future<void> _pickPhotos(ImageSource source) async {
    try {
      final picker = ImagePicker();
      final files = source == ImageSource.camera
          ? [
              ?await picker.pickImage(
                source: ImageSource.camera,
                maxWidth: 2560,
                imageQuality: 88,
              ),
            ]
          : await picker.pickMultiImage(limit: maxAttachments);
      final picked = [
        for (final file in files)
          (name: file.name, bytes: await file.readAsBytes()),
      ];
      if (mounted && picked.isNotEmpty) _add(picked);
    } catch (_) {
      if (mounted) {
        notice(context, tr('사진을 가져오지 못했어요.', "Couldn't get the photos."));
      }
    }
  }

  Future<void> _pickFiles() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: [...documentTypes.keys, ...imageTypes.keys],
      );
      final picked = <({String name, Uint8List bytes})>[];
      for (final file in files) {
        final length = await file.length() ?? 0;
        if (length > maxFileBytes) {
          if (mounted) {
            notice(
              context,
              tr('${file.name} 파일이 25MB보다 커요.', '${file.name} is over 25 MB.'),
            );
          }
          continue;
        }
        picked.add((name: file.name, bytes: await file.readAsBytes()));
      }
      if (mounted && picked.isNotEmpty) _add(picked);
    } catch (_) {
      if (mounted) {
        notice(context, tr('파일을 가져오지 못했어요.', "Couldn't get the file."));
      }
    }
  }

  Future<void> _plus() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final (value, icon, label) in [
              (
                'camera',
                Icons.photo_camera_outlined,
                tr('사진 찍기', 'Take photo'),
              ),
              (
                'photos',
                Icons.photo_library_outlined,
                tr('사진 보관함', 'Photo library'),
              ),
              if (defaultTargetPlatform == TargetPlatform.android)
                (
                  'clipboard',
                  Icons.content_paste_outlined,
                  tr('복사한 이미지 첨부', 'Attach copied image'),
                ),
              ('files', Icons.attach_file, tr('파일 선택', 'Choose file')),
              if (quickReplies.isNotEmpty &&
                  draft.text.trim().isEmpty &&
                  attachments.isEmpty &&
                  _input.replyTo == null)
                ('useQuick', Icons.bolt_rounded, tr('빠른 답장', 'Quick reply')),
              (
                'quick',
                Icons.bolt_outlined,
                tr('빠른 답장 편집', 'Edit quick replies'),
              ),
            ])
              ListTile(
                leading: Icon(icon),
                title: Text(label),
                onTap: () => Navigator.pop(sheet, value),
              ),
            if (widget.onCall != null || widget.onWalkie != null)
              const Divider(),
            if (widget.onCall != null)
              ListTile(
                leading: const Icon(Icons.call_outlined),
                title: Text(CallCopy.button),
                onTap: () => Navigator.pop(sheet, 'call'),
              ),
            if (widget.onWalkie != null)
              ListTile(
                leading: const Icon(Icons.record_voice_over_outlined),
                title: Text(WalkieCopy.button),
                onTap: () => Navigator.pop(sheet, 'walkie'),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'camera':
        await _pickPhotos(ImageSource.camera);
      case 'photos':
        await _pickPhotos(ImageSource.gallery);
      case 'clipboard':
        await _pasteImage();
      case 'files':
        await _pickFiles();
      case 'call':
        widget.onCall?.call();
      case 'walkie':
        widget.onWalkie?.call();
      case 'useQuick':
        final prompt = await showModalBottomSheet<String>(
          context: context,
          showDragHandle: true,
          builder: (sheet) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final quick in quickReplies)
                  ListTile(
                    leading: Icon(quickReplyIcons[quick.icon]),
                    title: Text(quick.title),
                    subtitle: Text(
                      quick.prompt,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => Navigator.pop(sheet, quick.prompt),
                  ),
              ],
            ),
          ),
        );
        if (prompt != null && mounted) await send(prompt);
      case 'quick':
        final saved = await editQuickReplies(context, quickReplies);
        if (saved != null && mounted) setState(() => quickReplies = saved);
    }
  }

  Future<void> _pasteImage() async {
    if (_pastingImage) return;
    _pastingImage = true;
    try {
      final bytes = await _clipboard
          .invokeMethod<Uint8List>('readImage')
          .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      if (bytes == null) {
        notice(context, tr('복사한 이미지가 없어요.', "There's no copied image."));
        return;
      }
      final extension = _imageExtension(bytes);
      if (extension == null) {
        notice(
          context,
          tr(
            'PNG, JPEG, GIF, WebP 이미지를 복사해 주세요.',
            'Only PNG, JPEG, GIF and WebP images can be pasted.',
          ),
        );
        return;
      }
      _add([
        (
          name: tr('복사한 이미지.$extension', 'Copied image.$extension'),
          bytes: bytes,
        ),
      ]);
    } on PlatformException catch (error) {
      if (!mounted) return;
      notice(
        context,
        error.code == 'too_large'
            ? tr(
                '복사한 이미지는 10MB까지 첨부할 수 있어요.',
                'Copied images can be up to 10 MB.',
              )
            : tr('복사한 이미지를 읽을 수 없어요.', "Can't read the copied image."),
      );
    } catch (_) {
      if (mounted) {
        notice(
          context,
          tr('복사한 이미지를 읽을 수 없어요.', "Can't read the copied image."),
        );
      }
    } finally {
      _pastingImage = false;
    }
  }

  String? _imageExtension(Uint8List bytes) {
    final header = String.fromCharCodes(bytes.take(12));
    if (header.startsWith('\x89PNG\r\n\x1a\n')) return 'png';
    if (header.startsWith('\xff\xd8\xff')) return 'jpg';
    if (header.startsWith('GIF87a') || header.startsWith('GIF89a')) {
      return 'gif';
    }
    if (header.startsWith('RIFF') && header.endsWith('WEBP')) return 'webp';
    return null;
  }

  Future<bool> _upload(PendingAttachment item) async {
    if (item.uploading || !identical(_input, store.draftFor(chat))) {
      return false;
    }
    if (item.path != null) return true;
    item.uploading = true;
    item.failed = false;
    _input.changed();
    try {
      item.path = await store.uploadAttachment(
        kind: item.kind,
        name: item.name,
        mime: item.mime,
        bytes: item.bytes,
        uploadId: item.uploadId,
      );
      return true;
    } catch (failure) {
      item.failed = true;
      _input.sendFailure = tr(
        '${item.name} 업로드에 실패했어요. ${readable(failure)}',
        "Couldn't upload ${item.name}. ${readable(failure)}",
      );
      return false;
    } finally {
      item.uploading = false;
      _input.changed();
    }
  }

  Future<void> send([String? quick]) async {
    final text = (quick ?? draft.text).trim();
    final items = quick == null
        ? [...attachments]
        : const <PendingAttachment>[];
    if (sending ||
        (text.isEmpty && items.isEmpty) ||
        !identical(_input, store.draftFor(chat))) {
      return;
    }
    final workspace = store;
    final target = chat;
    final api = workspace.api;
    final replyToId = field(_input.replyTo, 'id');
    _input.sending = true;
    _input.sendFailure = null;
    _input.changed();
    try {
      for (final item in items) {
        if (!await _upload(item)) return;
        if (!mounted || !identical(api, workspace.api)) return;
      }
      final body = [
        if (text.isNotEmpty) text,
        for (final i in items) i.tag,
      ].join('\n\n');
      final previous = _input.attempt;
      final id = previous?.body == body && previous?.replyToId == replyToId
          ? previous!.id
          : requestId();
      _input.attempt = (body: body, replyToId: replyToId, id: id);
      await workspace.send(target, body, id, replyToId: replyToId);
      if (quick == null) {
        _input.text = '';
        attachments.clear();
      }
      _input.attempt = null;
      _input.replyTo = null;
    } catch (failure) {
      _input.sendFailure = tr(
        '보내지 못했어요. ${readable(failure)}',
        "Couldn't send. ${readable(failure)}",
      );
    } finally {
      _input.sending = false;
      _input.changed();
    }
  }

  Future<void> _stop() async {
    try {
      await store.stop(chat);
    } catch (failure) {
      if (mounted) notice(context, readable(failure));
    }
  }

  List<String> get _mentionPool {
    final hidden = {
      for (final bot in store.bots.values)
        if (bot['hidden'] == true) bot['id'],
    };
    if (chat.room) {
      final room = store.rooms[chat.id];
      final members = room?['memberIds'] is List
          ? (room!['memberIds'] as List).whereType<String>()
          : const <String>[];
      return [
        if (room?['dm'] != true) 'everyone',
        for (final id in members)
          if (!hidden.contains(id)) ?field(store.bots[id], 'name'),
      ];
    }
    return [
      for (final bot in store.bots.values)
        if (bot['id'] != chat.id && !hidden.contains(bot['id']))
          ?field(bot, 'name'),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final api = store.api;
    final inputStyle = theme.textTheme.bodyMedium?.apply(
      fontSizeFactor: AppSettings.maybeOf(context)?.chatFontSize.factor ?? 1,
    );
    final busy = store.busy(chat);
    final held = store.queued[chat.thread] ?? const [];
    final mentions = focus.hasFocus
        ? mentionChoices(draft.text, _mentionPool)
        : const <String>[];
    final empty = draft.text.trim().isEmpty && attachments.isEmpty;
    final reply = _input.replyTo;
    final name = field(store.entryFor(chat), 'name') ?? chat.title;
    final showCall =
        empty &&
        !busy &&
        !sending &&
        !listening &&
        !focus.hasFocus &&
        reply == null &&
        widget.onCall != null;
    final actionSize = IconButton.styleFrom(
      minimumSize: const Size.square(38),
      fixedSize: const Size.square(38),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.padded,
    );
    // An iPhone's side inset is its camera and status area, which sits near
    // the top (the iPhone Duo keeps a status column on the right), so the
    // composer spans the width like the messages above it. Android keeps
    // the side inset: the navigation bar can stand on that edge.
    final sides = defaultTargetPlatform != TargetPlatform.iOS;
    return SafeArea(
      top: false,
      left: sides,
      right: sides,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 3, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (held.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    useSafeArea: true,
                    isScrollControlled: true,
                    showDragHandle: true,
                    builder: (_) => _QueuedMessagesSheet(
                      store: store,
                      chat: chat,
                      api: api,
                    ),
                  ),
                  icon: const Icon(Icons.schedule_send_outlined, size: 18),
                  label: Text(
                    tr(
                      '대기 메시지 ${held.length}개',
                      held.length == 1
                          ? '1 message waiting'
                          : '${held.length} messages waiting',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            if (reply != null)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(12),
                  border: Border(
                    left: BorderSide(color: scheme.primary, width: 3),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            reply['role'] == 'user'
                                ? tr('내 메시지에 답장', 'Replying to your message')
                                : tr(
                                    '${senderName(reply, chat, store)}에게 답장',
                                    'Replying to ${senderName(reply, chat, store)}',
                                  ),
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: scheme.primary,
                              fontSize: 12,
                            ),
                          ),
                          Text(
                            quoteLine(reply),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: tr('답장 취소', 'Cancel reply'),
                      onPressed: sending ? null : () => _input.setReply(null),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
            if (mentions.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 176),
                child: Card(
                  margin: const EdgeInsets.only(bottom: 6),
                  child: ListView(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    children: [
                      for (final choice in mentions)
                        ListTile(
                          dense: true,
                          leading: Icon(
                            choice == 'everyone'
                                ? Icons.groups_outlined
                                : Icons.smart_toy_outlined,
                          ),
                          title: Text('@$choice'),
                          subtitle: choice == 'everyone'
                              ? Text(tr('모두에게', 'Everyone'))
                              : null,
                          onTap: () =>
                              fill(completeMention(draft.text, choice)),
                        ),
                    ],
                  ),
                ),
              ),
            if (attachments.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final item in attachments)
                      InputChip(
                        avatar: item.uploading
                            ? const SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : item.failed
                            ? Icon(Icons.refresh, color: scheme.error)
                            : item.kind == 'image'
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: Image.memory(
                                  item.bytes,
                                  width: 24,
                                  height: 24,
                                  fit: BoxFit.cover,
                                  cacheWidth: 64,
                                ),
                              )
                            : const Icon(Icons.description_outlined),
                        label: Text(
                          '${item.name} · ${fileSize(item.bytes.length)}',
                          overflow: TextOverflow.ellipsis,
                        ),
                        tooltip: item.failed
                            ? tr('눌러서 다시 업로드', 'Tap to upload again')
                            : null,
                        onPressed: item.failed && !sending
                            ? () => _upload(item)
                            : null,
                        onDeleted: sending
                            ? null
                            : () => setState(() => attachments.remove(item)),
                      ),
                  ],
                ),
              ),
            ListenableBuilder(
              listenable: store,
              builder: (context, _) {
                if (sending && !store.connected) {
                  return _SendStatus(
                    text: tr(
                      '연결을 기다리고 있어요. 다시 연결되면 바로 보낼게요.',
                      "Waiting for the connection. It sends as soon as you're back.",
                    ),
                    waiting: true,
                  );
                }
                if (_input.sendFailure case final failure? when !sending) {
                  return _SendStatus(
                    text: failure,
                    onRetry: empty ? null : send,
                    onDismiss: () {
                      _input.sendFailure = null;
                      _input.changed();
                    },
                  );
                }
                return const SizedBox.shrink();
              },
            ),
            Container(
              margin: const EdgeInsets.only(top: 4),
              padding: const EdgeInsets.symmetric(horizontal: 2),
              decoration: BoxDecoration(
                color: Color.alphaBlend(
                  scheme.onSurface.withValues(alpha: 0.09),
                  scheme.surface,
                ),
                borderRadius: BorderRadius.circular(26),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    onPressed: sending ? null : _plus,
                    icon: const Icon(Icons.add_rounded, size: 22),
                    tooltip: tr('첨부 및 더 보기', 'Attach and more'),
                  ),
                  Expanded(
                    child: TextField(
                      controller: draft,
                      focusNode: focus,
                      enabled: !sending,
                      readOnly: listening,
                      minLines: 1,
                      maxLines: 6,
                      style: inputStyle,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(
                        hintText: composerHint(
                          name,
                          busy: busy,
                          steers: store.steers(chat),
                        ),
                        // A long name or a narrow screen ends the hint in
                        // "…" instead of growing the composer.
                        hintMaxLines: 1,
                        hintStyle: inputStyle?.copyWith(
                          color: Color.alphaBlend(
                            scheme.onSurface.withValues(alpha: .62),
                            scheme.surface,
                          ),
                        ),
                        isDense: true,
                        filled: false,
                        border: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 1,
                          vertical: 13,
                        ),
                      ),
                    ),
                  ),
                  DictationButton(
                    controller: draft,
                    enabled: !sending,
                    onListeningChanged: (value) {
                      if (mounted) setState(() => listening = value);
                    },
                  ),
                  if (busy)
                    IconButton.filledTonal(
                      onPressed: _stop,
                      icon: const Icon(Icons.stop_rounded),
                      tooltip: tr('작업 중지', 'Stop task'),
                      style: actionSize,
                    ),
                  if (showCall)
                    IconButton.filled(
                      onPressed: widget.onCall,
                      tooltip: CallCopy.button,
                      style: actionSize.copyWith(
                        backgroundColor: WidgetStatePropertyAll(
                          scheme.onSurface,
                        ),
                        foregroundColor: WidgetStatePropertyAll(scheme.surface),
                      ),
                      icon: const Icon(Icons.call_outlined, size: 20),
                    )
                  else if (!busy || !empty || sending)
                    IconButton.filled(
                      onPressed: sending || empty || listening ? null : send,
                      icon: sending
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.arrow_upward),
                      tooltip: tr('보내기', 'Send'),
                      style: actionSize,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One quiet line above the input: a send waiting for the link, or the
/// reason the last one failed with a way to try again.
class _SendStatus extends StatelessWidget {
  const _SendStatus({
    required this.text,
    this.waiting = false,
    this.onRetry,
    this.onDismiss,
  });
  final String text;
  final bool waiting;
  final VoidCallback? onRetry;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = waiting ? scheme.onSurfaceVariant : scheme.error;
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 0, 0, 2),
        child: Row(
          children: [
            if (waiting)
              SizedBox.square(
                dimension: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: color),
              )
            else
              Icon(Icons.error_outline, size: 16, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: color),
              ),
            ),
            if (onRetry != null)
              TextButton(
                onPressed: onRetry,
                child: Text(tr('다시 보내기', 'Send again')),
              ),
            if (onDismiss != null)
              IconButton(
                tooltip: tr('닫기', 'Close'),
                visualDensity: VisualDensity.compact,
                onPressed: onDismiss,
                icon: const Icon(Icons.close, size: 16),
              ),
          ],
        ),
      ),
    );
  }
}

class _QueuedMessagesSheet extends StatefulWidget {
  const _QueuedMessagesSheet({
    required this.store,
    required this.chat,
    required this.api,
  });

  final Workspace store;
  final Conversation chat;
  final MausApi? api;

  @override
  State<_QueuedMessagesSheet> createState() => _QueuedMessagesSheetState();
}

class _QueuedMessagesSheetState extends State<_QueuedMessagesSheet> {
  bool _working = false;

  Future<void> _run(Future<String?> Function() action) async {
    if (_working || !identical(widget.api, widget.store.api)) return;
    setState(() => _working = true);
    try {
      final message = await action();
      if (mounted && message != null) notice(context, message);
    } catch (failure) {
      if (mounted) notice(context, readable(failure));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: .6,
    maxChildSize: .9,
    builder: (context, scroll) => SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) {
          final store = widget.store;
          final chat = widget.chat;
          final sameComputer = identical(widget.api, store.api);
          final held = sameComputer
              ? store.queued[chat.thread] ?? const <Json>[]
              : const <Json>[];
          final head = field(held.firstOrNull, 'queueId');
          final enabled = !_working && store.connected;
          return ListView.builder(
            controller: scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            itemCount: held.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr('대기 메시지', 'Waiting messages'),
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      if (held.isEmpty)
                        Text(tr('대기 중인 메시지가 없어요.', 'No messages are waiting.'))
                      else
                        Text(
                          tr(
                            '현재 작업이 끝나면 순서대로 보내요.',
                            'They send in order when the current task finishes.',
                          ),
                        ),
                      if (head != null && store.busy(chat) && store.connected)
                        TextButton.icon(
                          onPressed: enabled
                              ? () => _run(() async {
                                  final result = await store.steerQueued(
                                    chat,
                                    head,
                                  );
                                  return switch (result) {
                                    QueueDelivery.delivered => tr(
                                      '진행 중인 작업에 전달했어요.',
                                      'Passed to the task in progress.',
                                    ),
                                    QueueDelivery.waiting => tr(
                                      '현재 작업이 끝나면 대기 중인 메시지를 보내요.',
                                      'Waiting messages send when the current task finishes.',
                                    ),
                                    QueueDelivery.imagesWaiting => tr(
                                      '사진이 포함된 메시지는 현재 작업이 끝나면 보내요.',
                                      'Messages with photos send when the current task finishes.',
                                    ),
                                  };
                                })
                              : null,
                          icon: const Icon(Icons.fast_forward_outlined),
                          label: Text(
                            held.length == 1 || chat.room
                                ? tr('지금 전달', 'Send now')
                                : tr('모두 지금 전달', 'Send all now'),
                          ),
                        ),
                    ],
                  ),
                );
              }
              final row = held[index - 1];
              final queueId = field(row, 'queueId');
              return ListTile(
                leading: const Icon(Icons.schedule_send_outlined),
                title: Text(preview(field(row, 'text') ?? '')),
                trailing: IconButton(
                  tooltip: tr('보내지 않기', "Don't send"),
                  onPressed: !enabled || queueId == null
                      ? null
                      : () => _run(() async {
                          final cancelled = await store.cancelQueued(
                            chat,
                            queueId,
                          );
                          return cancelled
                              ? null
                              : tr(
                                  '이미 전달된 메시지예요.',
                                  'This message was already sent.',
                                );
                        }),
                  icon: const Icon(Icons.close),
                ),
              );
            },
          );
        },
      ),
    ),
  );
}
