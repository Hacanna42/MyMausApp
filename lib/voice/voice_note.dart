import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import '../app_language.dart';
import '../protocol.dart';
import '../workspace.dart';
import 'voice_http.dart';
import 'voice_output.dart';

/// User-facing voice note copy (`attachments.voice.*`).
class VoiceNoteCopy {
  VoiceNoteCopy._();
  static String get failed =>
      tr('음성 메시지를 재생할 수 없어요.', 'Can\'t play this voice message.');
  static String get play => tr('음성 메시지 재생', 'Play voice message');
  static String get pause => tr('음성 메시지 일시정지', 'Pause voice message');
  static String get rate => tr('재생 속도', 'Playback speed');
  static String get retry => tr('다시 시도', 'Retry');
  static String get seek => tr('재생 위치', 'Playback position');
  static String speed(double rate) => tr(
    '${rate == rate.roundToDouble() ? rate.toStringAsFixed(0) : rate.toString()}배속',
    '${rate == rate.roundToDouble() ? rate.toStringAsFixed(0) : rate.toString()}x speed',
  );
  static String get transcript => tr('받아쓴 내용 보기', 'Show transcript');
  static String get hideTranscript => tr('받아쓴 내용 숨기기', 'Hide transcript');
}

/// One playable voice note on a message (`attachments[]` with
/// `kind: "audio"`).
class VoiceNoteAttachment {
  const VoiceNoteAttachment(this.path, this.durationMs);
  final String path;

  /// The wire's length estimate, shown until the clip is loaded.
  final int? durationMs;
}

final _parkedClip = RegExp(r'^[A-Za-z0-9-]+\.mp3$');

/// Voice notes on [message], following OpenMausBot's rule that only a bare
/// generated `.mp3` basename is rendered (other audio paths stay hidden).
List<VoiceNoteAttachment> voiceNotesOf(Json message) {
  final seen = <String>{};
  return [
    for (final row in objects(message['attachments']))
      if (row['kind'] == 'audio')
        if (field(row, 'path') case final path?
            when path.isNotEmpty &&
                _parkedClip.hasMatch(path.split(RegExp(r'[/\\]')).last) &&
                seen.add(path))
          VoiceNoteAttachment(path, switch (row['durationMs']) {
            final num value when value > 0 => value.round(),
            _ => null,
          }),
  ];
}

/// Downloads a message's audio through the message-scoped file route
/// (`POST /api/threads/:thread/messages/:message/file` with `{path}`).
Future<Uint8List> loadVoiceNote(
  MausApi api, {
  required String threadId,
  required String messageId,
  required String path,
}) => RawRequest.bytes(
  api,
  'POST',
  '/api/threads/${routeId(threadId)}/messages/${routeId(messageId)}/file',
  body: {'path': path},
);

/// `m:ss` (or `h:mm:ss`) for the player's clock.
String voiceClock(Duration value) {
  final total = value.inSeconds < 0 ? 0 : value.inSeconds;
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = (total % 60).toString().padLeft(2, '0');
  return hours > 0
      ? '$hours:${minutes.toString().padLeft(2, '0')}:$seconds'
      : '$minutes:$seconds';
}

/// A voice note / audio attachment player: play and pause, seek, speed,
/// clock, optional transcript, and a retry row when loading or playback
/// fails. Give it the clip's [bytes], or a [load] callback that fetches them
/// the first time play is tapped. Only one voice plays at a time: starting
/// this pauses read-aloud and other notes, and vice versa.
class VoiceNotePlayer extends StatefulWidget {
  const VoiceNotePlayer({
    super.key,
    this.bytes,
    this.load,
    this.durationMs,
    this.transcript,
    this.foreground,
  }) : assert(bytes != null || load != null);

  /// A note on a chat message, fetched with the store's signed-in client.
  factory VoiceNotePlayer.message({
    Key? key,
    required Workspace store,
    required String threadId,
    required String messageId,
    required VoiceNoteAttachment note,
    String? transcript,
    Color? foreground,
  }) => VoiceNotePlayer(
    key: key ?? ValueKey('$messageId:${note.path}'),
    load: () => loadVoiceNote(
      store.api ?? (throw const ApiError(401)),
      threadId: threadId,
      messageId: messageId,
      path: note.path,
    ),
    durationMs: note.durationMs,
    transcript: transcript,
    foreground: foreground,
  );

  final Uint8List? bytes;
  final Future<Uint8List> Function()? load;
  final int? durationMs;
  final String? transcript;
  final Color? foreground;

  @override
  State<VoiceNotePlayer> createState() => _VoiceNotePlayerState();
}

class _VoiceNotePlayerState extends State<VoiceNotePlayer>
    with WidgetsBindingObserver {
  static const _speeds = [1.0, 1.25, 1.5, 2.0];

  AudioPlayer? _player;
  File? _file;
  final _subscriptions = <StreamSubscription<Object?>>[];
  bool _loading = false;
  bool _failed = false;
  bool _playing = false;
  bool _ended = false;
  bool _transcriptOpen = false;
  double _speed = 1;
  Duration _position = Duration.zero;
  Duration? _duration;
  double? _scrub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.durationMs case final ms?) {
      _duration = Duration(milliseconds: ms);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(_pause());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    VoiceOutput.release(this);
    unawaited(_release());
    super.dispose();
  }

  Future<void> _release() async {
    for (final s in _subscriptions) {
      await s.cancel();
    }
    _subscriptions.clear();
    final player = _player;
    _player = null;
    await player?.dispose().catchError((Object _) {});
    final file = _file;
    _file = null;
    await file?.delete().then((_) {}, onError: (Object _) {});
  }

  void _update(VoidCallback change) {
    if (mounted) setState(change);
  }

  Future<void> _fail() async {
    VoiceOutput.release(this);
    await _release();
    _update(() {
      _failed = true;
      _loading = false;
      _playing = false;
    });
  }

  Future<AudioPlayer?> _prepare() async {
    if (_player case final ready?) return ready;
    final data = widget.bytes ?? await widget.load!();
    if (!mounted) return null;
    if (data.isEmpty) {
      throw FormatException(tr('빈 음성 파일이에요.', 'The voice file is empty.'));
    }
    final folder = await getTemporaryDirectory();
    final file = File(
      '${folder.path}/mymaus-note-${identityHashCode(this)}-'
      '${DateTime.now().microsecondsSinceEpoch}.mp3',
    );
    await file.writeAsBytes(data, flush: true);
    _file = file;
    final player = AudioPlayer();
    _player = player;
    _subscriptions
      ..add(
        player.positionStream.listen((p) {
          if (_scrub == null && !_ended) _update(() => _position = p);
        }),
      )
      ..add(
        player.durationStream.listen((d) {
          if (d != null && d > Duration.zero) _update(() => _duration = d);
        }),
      )
      ..add(
        player.playerStateStream.listen((state) {
          if (state.processingState == ProcessingState.completed) {
            VoiceOutput.release(this);
            unawaited(player.pause().catchError((Object _) {}));
            _update(() {
              _playing = false;
              _ended = true;
              _position = _duration ?? _position;
            });
          } else {
            _update(() => _playing = state.playing);
          }
        }, onError: (Object _) => unawaited(_fail())),
      )
      ..add(
        player.playbackEventStream.listen(
          (_) {},
          onError: (Object _) => unawaited(_fail()),
        ),
      );
    final duration = await player.setFilePath(file.path);
    if (duration != null && duration > Duration.zero) _duration = duration;
    await player.setSpeed(_speed);
    return player;
  }

  Future<void> _play() async {
    if (_loading) return;
    _update(() {
      _failed = false;
      _loading = _player == null;
    });
    try {
      final player = await _prepare();
      if (player == null || !mounted) return;
      if (_ended) {
        _ended = false;
        await player.seek(Duration.zero);
        _update(() => _position = Duration.zero);
      }
      VoiceOutput.claim(this, _pause);
      _update(() => _loading = false);
      unawaited(player.play().catchError((Object _) => _fail()));
    } catch (_) {
      await _fail();
    }
  }

  Future<void> _pause() async {
    VoiceOutput.release(this);
    await _player?.pause().catchError((Object _) {});
  }

  Future<void> _seek(double ms) async {
    final player = _player;
    final target = Duration(milliseconds: ms.round());
    _update(() {
      _scrub = null;
      _position = target;
      _ended = false;
    });
    await player?.seek(target).catchError((Object _) {});
  }

  Future<void> _cycleSpeed() async {
    final next = _speeds[(_speeds.indexOf(_speed) + 1) % _speeds.length];
    _update(() => _speed = next);
    await _player?.setSpeed(next).catchError((Object _) {});
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground = widget.foreground ?? colors.onSurface;
    final small = TextStyle(
      fontSize: 12,
      color: foreground.withValues(alpha: .8),
    );
    if (_failed) {
      return Container(
        constraints: const BoxConstraints(maxWidth: 360),
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        decoration: BoxDecoration(
          color: foreground.withValues(alpha: .08),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 18, color: colors.error),
            const SizedBox(width: 8),
            Flexible(child: Text(VoiceNoteCopy.failed, style: small)),
            TextButton(onPressed: _play, child: Text(VoiceNoteCopy.retry)),
          ],
        ),
      );
    }
    final duration = _duration;
    final durationMs = duration?.inMilliseconds.toDouble() ?? 0;
    final positionMs = (_scrub ?? _position.inMilliseconds.toDouble()).clamp(
      0.0,
      durationMs > 0 ? durationMs : 1.0,
    );
    final transcript = widget.transcript?.trim() ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          constraints: const BoxConstraints(maxWidth: 360),
          padding: const EdgeInsets.fromLTRB(6, 4, 4, 4),
          decoration: BoxDecoration(
            color: foreground.withValues(alpha: .08),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(
            children: [
              IconButton.filled(
                onPressed: _loading ? null : (_playing ? _pause : _play),
                tooltip: _playing ? VoiceNoteCopy.pause : VoiceNoteCopy.play,
                iconSize: 20,
                visualDensity: VisualDensity.compact,
                icon: _loading
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(_playing ? Icons.pause : Icons.play_arrow),
              ),
              Expanded(
                child: Semantics(
                  label: VoiceNoteCopy.seek,
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      overlayShape: SliderComponentShape.noOverlay,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 6,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Slider(
                        value: positionMs,
                        max: durationMs > 0 ? durationMs : 1.0,
                        onChanged: _player != null && durationMs > 0
                            ? (v) => _update(() => _scrub = v)
                            : null,
                        onChangeEnd: _player != null && durationMs > 0
                            ? _seek
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
              Text(
                '${voiceClock(Duration(milliseconds: positionMs.round()))} / '
                '${duration == null ? '--:--' : voiceClock(duration)}',
                style: small,
              ),
              Tooltip(
                message: VoiceNoteCopy.rate,
                child: TextButton(
                  onPressed: _cycleSpeed,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(44, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    visualDensity: VisualDensity.compact,
                  ),
                  child: Text(
                    '${_speed == _speed.roundToDouble() ? _speed.toStringAsFixed(0) : _speed}×',
                    semanticsLabel: VoiceNoteCopy.speed(_speed),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (transcript.isNotEmpty) ...[
          TextButton.icon(
            onPressed: () => _update(() => _transcriptOpen = !_transcriptOpen),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            icon: Icon(
              _transcriptOpen ? Icons.expand_less : Icons.subject,
              size: 18,
            ),
            label: Text(
              _transcriptOpen
                  ? VoiceNoteCopy.hideTranscript
                  : VoiceNoteCopy.transcript,
            ),
          ),
          if (_transcriptOpen)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
              child: SelectableText(
                transcript,
                style: TextStyle(color: foreground),
              ),
            ),
        ],
      ],
    );
  }
}
