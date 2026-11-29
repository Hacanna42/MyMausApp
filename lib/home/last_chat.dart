import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../protocol.dart';
import '../workspace.dart';

/// The chat the home screen showed last, per computer, so a wide screen
/// reopens it after a relaunch. Closing the chat forgets it.
abstract final class LastChat {
  static const _prefix = 'mymaus.home.lastChat.';

  static Future<({String id, String thread, bool room})?> read(
    Uri origin,
  ) async {
    try {
      final saved = object(
        jsonDecode(
          (await SharedPreferences.getInstance()).getString(
                '$_prefix$origin',
              ) ??
              'null',
        ),
      );
      final id = field(saved, 'id');
      final thread = field(saved, 'thread');
      if (id == null || thread == null) return null;
      return (id: id, thread: thread, room: saved?['room'] == true);
    } on Object {
      return null;
    }
  }

  static Future<void> write(Uri origin, Conversation? chat) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (chat == null) {
        await prefs.remove('$_prefix$origin');
        return;
      }
      await prefs.setString(
        '$_prefix$origin',
        jsonEncode({'id': chat.id, 'thread': chat.thread, 'room': chat.room}),
      );
    } on Object {
      // A device without storage simply starts on the list.
    }
  }
}
