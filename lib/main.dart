import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'my_maus.dart';
import 'settings/app_settings.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    final license = await rootBundle.loadString(
      'assets/app-frame/LICENSE.openmausbot',
    );
    yield LicenseEntryWithLineBreaks(const [
      'MyMausApp',
    ], 'Copyright 2026 hacanna42\n\n$license');
    yield LicenseEntryWithLineBreaks(const [
      'OpenMausBot app host',
    ], 'Copyright 2026 Milind Soni and OpenMausBot contributors\n\n$license');
    for (final (name, path) in const [
      ('IBM Plex Sans', 'assets/fonts/OFL.IBMPlexSans.txt'),
      ('Noto Sans KR', 'assets/fonts/OFL.NotoSansKR.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks([
        name,
      ], await rootBundle.loadString(path));
    }
  });
  final settings = AppSettings();
  await settings.load();
  runApp(MyMaus(settings: settings));
}
