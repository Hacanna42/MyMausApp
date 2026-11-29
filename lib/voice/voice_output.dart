import 'dart:async';

/// The one-voice rule shared by read-aloud and voice notes: whoever starts
/// speaking takes the speaker, and the previous owner is asked to pause.
class VoiceOutput {
  VoiceOutput._();

  static Object? _owner;
  static FutureOr<void> Function()? _yield;

  /// Takes the speaker for [owner]. [onLost] runs when someone else claims it.
  static void claim(Object owner, FutureOr<void> Function() onLost) {
    if (!identical(_owner, owner)) {
      final previous = _yield;
      _owner = owner;
      _yield = onLost;
      if (previous != null) unawaited(Future.sync(previous).catchError((_) {}));
    } else {
      _yield = onLost;
    }
  }

  /// Gives the speaker back if [owner] still holds it.
  static void release(Object owner) {
    if (identical(_owner, owner)) {
      _owner = null;
      _yield = null;
    }
  }
}
