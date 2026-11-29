import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// The tests read MyMausApp's Korean wording, so each widget test runs on a
/// phone set to Korean unless it picks another language. Plain tests get no
/// binding here, because the test binding answers every real HTTP call with 400.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  setUp(() {
    if (BindingBase.debugBindingType() == null) return;
    final dispatcher = TestWidgetsFlutterBinding.instance.platformDispatcher;
    dispatcher.localesTestValue = const [Locale('ko', 'KR')];
    dispatcher.localeTestValue = const Locale('ko', 'KR');
  });
  await testMain();
}
