import 'dart:math' show min;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../settings/app_settings.dart';
import '../ui_common.dart';
import '../voice/read_aloud.dart';
import '../voice/voice_note.dart';
import '../workspace.dart';
import 'image_gallery.dart';
import 'link_preview.dart';
import 'media.dart';
import 'transcript.dart';

/// Bubble colours come from the theme. With "colour my messages" off in
/// settings, my bubbles take a neutral surface instead of the accent.
({Color fill, Color text}) bubbleColors(
  BuildContext context,
  bool mine, {
  ColorScheme? palette,
}) {
  final scheme = palette ?? Theme.of(context).colorScheme;
  final accent = AppSettings.maybeOf(context)?.colorMyMessages ?? true;
  return !mine
      ? (
          fill: Color.alphaBlend(
            scheme.onSurface.withValues(alpha: 0.055),
            scheme.surface,
          ),
          text: scheme.onSurface,
        )
      : accent
      ? (fill: scheme.primary, text: scheme.onPrimary)
      : (fill: scheme.surfaceContainerHigh, text: scheme.onSurface);
}

/// Bubble padding for the list density setting.
EdgeInsets bubblePadding(BuildContext context) =>
    switch (AppSettings.maybeOf(context)?.density) {
      ListDensity.compact => const EdgeInsets.fromLTRB(12, 7, 12, 7),
      ListDensity.comfortable => const EdgeInsets.fromLTRB(16, 13, 16, 13),
      _ => const EdgeInsets.fromLTRB(14, 10, 14, 10),
    };

/// The gap between transcript rows for the list density setting.
double rowGap(BuildContext context) =>
    switch (AppSettings.maybeOf(context)?.density) {
      ListDensity.compact => 4,
      ListDensity.comfortable => 14,
      _ => 8,
    };

/// The widest a bubble or card gets, so lines stay readable on a tablet or
/// an unfolded phone.
const maxRowWidth = 560.0;

/// The width of the transcript the rows sit in. Beside the home list it is
/// narrower than the screen, so bubbles size to it rather than the screen.
class TranscriptWidth extends InheritedWidget {
  const TranscriptWidth({super.key, required this.width, required super.child});

  final double width;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TranscriptWidth>()?.width ??
      MediaQuery.sizeOf(context).width;

  @override
  bool updateShouldNotify(TranscriptWidth old) => old.width != width;
}

/// How wide a bubble may grow: most of the transcript, up to [maxRowWidth].
double bubbleWidth(BuildContext context, {bool mine = false}) =>
    min(TranscriptWidth.of(context) * (mine ? .78 : .87), maxRowWidth);

Color? _hex(String? value) {
  final hex = value?.replaceFirst('#', '');
  if (hex == null || hex.length != 6) return null;
  final parsed = int.tryParse(hex, radix: 16);
  return parsed == null ? null : Color(0xff000000 | parsed);
}

/// The bot whose voice reads [message] aloud: the room member who said it,
/// else the chat's bot.
String? voiceFor(Workspace store, Conversation chat, Json message) {
  final member = field(object(message['from']), 'botId');
  final bot = member != null
      ? store.bots[member]
      : chat.room
      ? null
      : store.entryFor(chat);
  return field(bot, 'voice');
}

/// Who wrote [message]. A bot chat's title can be a thread's title, so an
/// unnamed bot message takes the bot's own name.
String senderName(Json message, Conversation chat, Workspace store) =>
    message['role'] == 'user'
    ? tr('나', 'You')
    : field(object(message['from']), 'name') ??
          (chat.room ? null : field(store.entryFor(chat), 'name')) ??
          chat.title;

/// One transcript message: a text bubble with its quote, attachments,
/// reactions and edit versions. Long-press opens the message menu.
class MessageRow extends StatelessWidget {
  const MessageRow({
    super.key,
    required this.store,
    required this.chat,
    required this.message,
    required this.index,
    this.showName = false,
    this.showTime = false,
    this.joinsPrevious = false,
    this.joinsNext = false,
    this.onReply,
    this.onEdit,
  });
  final Workspace store;
  final Conversation chat;
  final Json message;

  final TranscriptIndex index;
  final bool showName;
  final bool showTime;
  final bool joinsPrevious;
  final bool joinsNext;
  final void Function(Json message)? onReply;
  final void Function(Json message)? onEdit;

  bool get mine => message['role'] == 'user';

  Future<void> _react(BuildContext context, String emoji) async {
    try {
      await store.react(chat, field(message, 'id')!, emoji);
    } catch (failure) {
      if (context.mounted) notice(context, readable(failure));
    }
  }

  Future<void> _branch(BuildContext context, Json version) async {
    try {
      await store.showBranch(chat, field(version, 'id')!);
    } catch (failure) {
      if (context.mounted) notice(context, readable(failure));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = bubbleColors(context, mine);
    final split = splitAttachments(field(message, 'text') ?? '');
    final notes = voiceNotesOf(message);
    final heard = {for (final note in notes) note.path};
    final attachments = [
      for (final item in messageAttachments(
        message,
        textAttachments: split.attachments,
      ))
        if (!heard.contains(item['path'])) item,
    ];
    final images = [
      for (final item in attachments)
        if (item['kind'] == 'image') item,
    ];
    final files = [
      for (final item in attachments)
        if (item['kind'] != 'image') item,
    ];
    final card = object(message['card']);
    final text = split.text.isNotEmpty
        ? split.text
        : [
            field(card, 'title'),
            field(card, 'subtitle'),
          ].whereType<String>().join('\n\n');
    final screen = message['kind'] == 'screen';
    final link = previewLink(split.text);
    if (text.isEmpty && attachments.isEmpty && notes.isEmpty && !screen) {
      return const SizedBox.shrink();
    }
    final reactions = reactionGroups(message);
    final versions = chat.room ? const <Json>[] : index.versions(message);
    final at = versions.indexWhere((v) => v['id'] == message['id']);
    final quote = field(message, 'replyToId');
    final quoted = index.message(quote);
    final from = object(message['from']);
    final small = theme.textTheme.bodySmall;
    final padding = bubblePadding(context);
    const corner = Radius.circular(20);
    const joined = Radius.circular(6);
    final shape = BorderRadius.only(
      topLeft: joinsPrevious && !mine ? joined : corner,
      topRight: joinsPrevious && mine ? joined : corner,
      bottomLeft: joinsNext && !mine ? joined : corner,
      bottomRight: joinsNext && mine ? joined : corner,
    );
    return Column(
      crossAxisAlignment: mine
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        if (showTime)
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                clock(message['at']),
                style: small?.copyWith(
                  fontSize: 12,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        if (showName && !mine)
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 3),
            child: Text(
              senderName(message, chat, store),
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: _hex(field(from, 'color')) ?? theme.colorScheme.primary,
              ),
            ),
          ),
        GestureDetector(
          onLongPress: () => _menu(context),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: bubbleWidth(context, mine: mine),
            ),
            child: SpotlightHalo(
              radius: shape,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.fill,
                  borderRadius: shape,
                ),
                child: Padding(
                  padding: padding,
                  child: DefaultTextStyle.merge(
                    style: TextStyle(color: colors.text),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (quote != null)
                          _Quote(
                            title: quoted == null
                                ? tr(
                                    '이전 메시지에 답장',
                                    'Reply to an earlier message',
                                  )
                                : quoted['role'] == 'user'
                                ? tr('내 메시지에 답장', 'Reply to your message')
                                : tr(
                                    '${senderName(quoted, chat, store)}에게 답장',
                                    'Reply to ${senderName(quoted, chat, store)}',
                                  ),
                            text: quoted == null
                                ? tr(
                                    '불러오지 않은 메시지에 답장했어요.',
                                    "Replied to a message that isn't loaded.",
                                  )
                                : quoteLine(quoted),
                          ),
                        if (screen)
                          ScreenShot(
                            store: store,
                            chat: chat,
                            message: message,
                          ),
                        for (final note in notes)
                          VoiceNotePlayer.message(
                            store: store,
                            threadId: chat.thread,
                            messageId: field(message, 'id')!,
                            note: note,
                            foreground: colors.text,
                          ),
                        if (text.isNotEmpty)
                          MessageMarkdown(
                            text: text,
                            linkColor: mine ? colors.text : null,
                          ),
                        if (images.length > 1)
                          ImageStrip(
                            key: ValueKey(
                              images.map((item) => item['path']).join('\n'),
                            ),
                            store: store,
                            chat: chat,
                            messageId: field(message, 'id')!,
                            items: images,
                          ),
                        for (final item
                            in images.length > 1 ? files : attachments)
                          AttachmentView(
                            key: ValueKey(item['path']),
                            store: store,
                            chat: chat,
                            messageId: field(message, 'id')!,
                            item: item,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (link != null)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: SizedBox(
              width: bubbleWidth(context, mine: mine),
              child: ChatLinkPreview(url: link),
            ),
          ),
        if (reactions.isNotEmpty ||
            versions.length > 1 ||
            message['steered'] == true)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Wrap(
              spacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (message['steered'] == true)
                  Text(
                    tr('진행 중인 작업에 전달됨', 'Passed to the task in progress'),
                    style: small,
                  ),
                if (versions.length > 1 && at >= 0) ...[
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: tr('이전 버전', 'Previous version'),
                    onPressed: at > 0
                        ? () => _branch(context, versions[at - 1])
                        : null,
                    icon: const Icon(Icons.chevron_left, size: 20),
                  ),
                  Text(
                    tr(
                      '${versions.length}개 중 ${at + 1}번째 버전',
                      'Version ${at + 1}/${versions.length}',
                    ),
                    style: small,
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: tr('다음 버전', 'Next version'),
                    onPressed: at < versions.length - 1
                        ? () => _branch(context, versions[at + 1])
                        : null,
                    icon: const Icon(Icons.chevron_right, size: 20),
                  ),
                ],
                for (final group in reactions)
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    side: BorderSide(
                      color: group.mine
                          ? theme.colorScheme.primary
                          : theme.colorScheme.outlineVariant,
                    ),
                    label: Text('${group.emoji} ${group.count}'),
                    tooltip: group.mine
                        ? tr('내 반응 지우기', 'Remove your reaction')
                        : tr('같은 반응 남기기', 'Add the same reaction'),
                    onPressed: () => _react(context, group.emoji),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  bool _reading(String text) =>
      ReadAloud.speaking.value && ReadAloud.current == text;

  Future<void> _menu(BuildContext context) async {
    final copyable = copyableText(message);
    final editable = chat.room ? null : editableText(message);
    final id = field(message, 'id');
    // Android shows its own clipboard confirmation.
    void copy(String value) {
      Clipboard.setData(ClipboardData(text: value));
      HapticFeedback.selectionClick();
    }

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (id != null && message['queued'] != true)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      for (final emoji in reactionChoices)
                        IconButton(
                          tooltip: tr('$emoji 반응', 'React with $emoji'),
                          onPressed: () {
                            Navigator.pop(sheet);
                            _react(context, emoji);
                          },
                          icon: Text(
                            emoji,
                            style: const TextStyle(fontSize: 26),
                          ),
                        ),
                    ],
                  ),
                ),
              if (onReply != null && id != null)
                ListTile(
                  leading: const Icon(Icons.reply),
                  title: Text(tr('답장', 'Reply')),
                  onTap: () {
                    Navigator.pop(sheet);
                    onReply!(message);
                  },
                ),
              if (copyable.isNotEmpty) ...[
                ListTile(
                  leading: const Icon(Icons.copy),
                  title: Text(tr('복사', 'Copy')),
                  onTap: () {
                    Navigator.pop(sheet);
                    copy(plainText(copyable));
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.code),
                  title: Text(tr('마크다운으로 복사', 'Copy as Markdown')),
                  onTap: () {
                    Navigator.pop(sheet);
                    copy(copyable);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.text_fields),
                  title: Text(tr('텍스트 선택', 'Select text')),
                  onTap: () {
                    Navigator.pop(sheet);
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => _SelectText(text: copyable),
                      ),
                    );
                  },
                ),
              ],
              if (!mine && copyable.isNotEmpty)
                ListTile(
                  leading: Icon(
                    _reading(copyable)
                        ? Icons.stop_circle_outlined
                        : Icons.volume_up_outlined,
                  ),
                  title: Text(
                    _reading(copyable)
                        ? tr('읽기 멈추기', 'Stop reading')
                        : tr('소리 내어 읽기', 'Read aloud'),
                  ),
                  onTap: () {
                    Navigator.pop(sheet);
                    if (_reading(copyable)) {
                      ReadAloud.stop();
                    } else {
                      ReadAloud.speak(
                        copyable,
                        api: store.api,
                        voiceId: voiceFor(store, chat, message),
                      );
                    }
                  },
                ),
              if (editable != null && onEdit != null)
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: Text(tr('수정', 'Edit')),
                  subtitle: Text(
                    tr(
                      '수정하면 이 지점부터 새 버전으로 이어져요.',
                      'Editing starts a new version from this point.',
                    ),
                  ),
                  onTap: () {
                    Navigator.pop(sheet);
                    onEdit!(message);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The replied-to message at the top of a bubble, in the bubble's own
/// colours: who it answers, what they said, then a hairline.
class _Quote extends StatelessWidget {
  const _Quote({required this.title, required this.text});
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    final color = DefaultTextStyle.of(context).style.color;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
          const SizedBox(height: 2),
          Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: color?.withValues(alpha: .7)),
          ),
          const SizedBox(height: 8),
          Divider(height: 1, color: color?.withValues(alpha: .15)),
        ],
      ),
    );
  }
}

class _SelectText extends StatelessWidget {
  const _SelectText({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('텍스트 선택', 'Select text'))),
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(18),
      child: SelectableText(text, style: const TextStyle(fontSize: 16)),
    ),
  );
}

Future<void> openLink(String? url) async {
  final uri = url == null ? null : Uri.tryParse(url);
  if (uri != null && const ['http', 'https'].contains(uri.scheme)) {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}

/// Message Markdown: code blocks get a copy button, web links open outside.
class MessageMarkdown extends StatelessWidget {
  const MessageMarkdown({super.key, required this.text, this.linkColor});
  final String text;
  final Color? linkColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = DefaultTextStyle.of(context).style.color;
    final factor = AppSettings.maybeOf(context)?.chatFontSize.factor ?? 1;
    final typography = theme.copyWith(
      textTheme: theme.textTheme.apply(
        bodyColor: color,
        displayColor: color,
        fontSizeFactor: factor,
      ),
    );
    return MarkdownBody(
      data: text,
      styleSheet: MarkdownStyleSheet.fromTheme(typography).copyWith(
        p: typography.textTheme.bodyMedium?.copyWith(color: color, height: 1.4),
        a: TextStyle(
          color: linkColor ?? theme.colorScheme.primary,
          decoration: TextDecoration.underline,
        ),
        code: TextStyle(
          fontFamily: 'monospace',
          fontSize: 13 * factor,
          color: theme.colorScheme.onSurface,
          backgroundColor: theme.colorScheme.surfaceContainerHigh,
        ),
        codeblockDecoration: const BoxDecoration(),
      ),
      builders: {'pre': _CodeBuilder()},
      imageBuilder: (uri, title, alt) => Text(alt ?? tr('이미지', 'Image')),
      onTapLink: (_, url, _) => openLink(url),
    );
  }
}

class _CodeBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final code = element.textContent.replaceFirst(RegExp(r'\n$'), '');
    return CodeBlock(code: code);
  }
}

class CodeBlock extends StatelessWidget {
  const CodeBlock({super.key, required this.code});
  final String code;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final factor = AppSettings.maybeOf(context)?.chatFontSize.factor ?? 1;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  tr('코드', 'Code'),
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ),
              CopyButton(
                text: code,
                visualDensity: VisualDensity.compact,
                tooltip: tr('코드 복사', 'Copy code'),
                icon: Icons.copy,
                size: 17,
              ),
            ],
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: SelectableText(
              code,
              style: TextStyle(fontFamily: 'monospace', fontSize: 13 * factor),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shows received reply text, or a short waiting state before it arrives.
class LiveTail extends StatelessWidget {
  const LiveTail({super.key, required this.streaming, this.status});

  final String streaming;

  /// What the bot is doing, in place of the waiting words.
  final String? status;

  @override
  Widget build(BuildContext context) {
    final colors = bubbleColors(context, false);
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(maxWidth: bubbleWidth(context)),
        padding: bubblePadding(context),
        decoration: BoxDecoration(
          color: colors.fill,
          borderRadius: BorderRadius.circular(18),
        ),
        child: streaming.isNotEmpty
            ? DefaultTextStyle.merge(
                style: TextStyle(color: colors.text),
                child: MessageMarkdown(text: streaming),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 9,
                children: [
                  const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  Flexible(
                    child: Text(
                      status ?? tr('작업 중이에요…', 'Working…'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
