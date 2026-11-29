import 'package:flutter/foundation.dart';

import '../protocol.dart';
import 'transcript.dart';

/// Unsent input kept in memory while this workspace is open.
class ChatDraft extends ChangeNotifier {
  String text = '';
  Json? replyTo;
  final attachments = <PendingAttachment>[];
  bool sending = false;
  ({String body, String? replyToId, String id})? attempt;

  /// Why the last send failed, shown above the input until the next try.
  String? sendFailure;

  void setReply(Json? message) {
    replyTo = message;
    changed();
  }

  void changed() => notifyListeners();
}

/// The bytes and upload ID are retained so a failed upload can be retried.
class PendingAttachment {
  PendingAttachment(this.name, this.mime, this.kind, this.bytes);

  final String name;
  final String mime;
  final String kind;
  final Uint8List bytes;
  final uploadId = requestId();
  String? path;
  bool uploading = false;
  bool failed = false;

  String get tag => attachmentTag(kind, path!, name);
}
