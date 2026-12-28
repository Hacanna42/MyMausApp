import 'protocol.dart';

/// What the connected computer lets this phone change. OpenMausBot's phone
/// gateway lists it with its endpoints; an older gateway sends no list and
/// refuses these changes. A computer reached without the gateway decides by
/// the phone's own permission, so nothing is ruled out in advance there.
class ComputerAbilities {
  const ComputerAbilities._(this._listed, {required this.direct});

  /// Before the computer has answered, and for gateways that list nothing.
  static const none = ComputerAbilities._({}, direct: false);

  /// A server reached without the phone gateway.
  static const server = ComputerAbilities._({}, direct: true);

  factory ComputerAbilities.read(Json? listed) => listed == null
      ? none
      : ComputerAbilities._(Map.unmodifiable(listed), direct: false);

  final Json _listed;
  final bool direct;

  /// Whether the computer has feature [name] at [level] or newer.
  bool has(String name, [int level = 1]) {
    if (direct) return true;
    final value = _listed[name];
    return value is num && value >= level;
  }

  /// Whether the phone may set [name] with `PATCH /api/bots/:id`.
  bool botField(String name) {
    if (direct) return true;
    final fields = _listed['botFields'];
    return fields is List && fields.contains(name);
  }

  /// The gateway has no way to take back a change that applied on its own.
  bool get undo => direct;
}
