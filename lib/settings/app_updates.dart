import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../app_language.dart';
import '../chat/cards_kit.dart' show openLink;
import 'app_settings.dart';

/// The newest published MyMausApp release; GitHub leaves drafts and
/// pre-releases out of it.
final releaseFeed = Uri.parse(
  'https://api.github.com/repos/Hacanna42/MyMausApp/releases/latest',
);

/// Compares dotted version numbers such as 1.10.0 and 1.9.2. A leading v and
/// anything after `+` or `-` are ignored; null when either is not a version.
int? compareVersions(String a, String b) {
  List<int>? parts(String version) {
    final core = version.trim().replaceFirst(RegExp('^[vV]'), '');
    final numbers = core.split(RegExp('[+-]')).first.split('.');
    final parsed = [for (final n in numbers) int.tryParse(n)];
    return parsed.contains(null) ? null : parsed.cast<int>();
  }

  final left = parts(a);
  final right = parts(b);
  if (left == null || right == null) return null;
  for (var i = 0; i < left.length || i < right.length; i++) {
    final x = i < left.length ? left[i] : 0;
    final y = i < right.length ? right[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// One APK attached to a release.
class ReleaseApk {
  const ReleaseApk({
    required this.name,
    required this.url,
    required this.size,
    this.sha256,
  });

  final String name;
  final Uri url;
  final int size;

  /// The SHA-256 GitHub lists for the file, in hex, when it lists one.
  final String? sha256;
}

/// A GitHub release of MyMausApp with the APK this phone should install.
class AppRelease {
  const AppRelease({required this.version, required this.apk, this.page});

  final String version;
  final ReleaseApk apk;
  final Uri? page;

  /// The release in GitHub's release JSON, with the APK built for the first
  /// of [abis] the phone runs, else the universal one. Null without a version
  /// or a usable APK.
  static AppRelease? parse(Object? json, List<String> abis) {
    if (json is! Map) return null;
    final tag = json['tag_name'];
    if (tag is! String || compareVersions(tag, '0') == null) return null;
    final apks = <ReleaseApk>[];
    for (final asset in json['assets'] is List ? json['assets'] as List : []) {
      if (asset is! Map) continue;
      final name = asset['name'];
      final url = Uri.tryParse('${asset['browser_download_url']}');
      final size = asset['size'];
      if (name is! String || !name.toLowerCase().endsWith('.apk')) continue;
      if (url == null || !url.isScheme('https') || size is! int) continue;
      final digest = asset['digest'];
      apks.add(
        ReleaseApk(
          name: name,
          url: url,
          size: size,
          sha256: digest is String && digest.startsWith('sha256:')
              ? digest.substring(7).toLowerCase()
              : null,
        ),
      );
    }
    ReleaseApk? named(String part) =>
        apks.where((apk) => apk.name.contains('-$part.apk')).firstOrNull;
    final apk =
        abis.map(named).nonNulls.firstOrNull ??
        named('universal') ??
        (apks.length == 1 ? apks.single : null);
    if (apk == null) return null;
    final page = Uri.tryParse('${json['html_url']}');
    return AppRelease(
      version: tag.replaceFirst(RegExp('^[vV]'), ''),
      apk: apk,
      page: page != null && page.isScheme('https') ? page : null,
    );
  }
}

enum UpdateStage {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  ready,
  installing,
  failed,
}

/// Keeps MyMausApp on its newest GitHub release. With automatic updates on
/// it checks when the app opens and every few hours, downloads a new APK, and
/// installs it once the person has been away from the app for a minute, so an
/// update never closes the app in their hands. Android 12 and later let an app
/// update itself without asking; before that, or when Android still wants a
/// yes (the first update of a copy installed some other way), a notification
/// and the settings row offer Android's confirmation instead.
class AppUpdates extends ChangeNotifier {
  AppUpdates(this.settings);

  static const _phone = MethodChannel('mymaus/updates');
  static const recheckAfter = Duration(hours: 6);
  static const installAfterAway = Duration(minutes: 1);

  final AppSettings settings;
  UpdateStage stage = UpdateStage.idle;

  /// The version this phone runs, as Android reports it.
  String? installedVersion;
  AppRelease? release;

  /// How much of the APK has arrived, from 0 to 1, while downloading.
  double progress = 0;
  DateTime? checkedAt;
  String? problem;

  /// Android wants the person to confirm this update once.
  bool needsYes = false;

  List<String> _abis = const [];
  File? _apk;
  Future<void>? _checking;
  bool _started = false;
  bool _disposed = false;

  /// The person turned this release down, or Android refused it; it is not
  /// tried on its own again until the app starts over.
  bool _heldBack = false;

  bool get _auto => settings.autoUpdate;

  Future<void> start() async {
    if (_started || kIsWeb || !Platform.isAndroid) return;
    _started = true;
    _phone.setMethodCallHandler(_fromPhone);
    try {
      final info = await _phone.invokeMapMethod<String, Object?>('info');
      installedVersion = info?['version'] as String?;
      _abis = [...?(info?['abis'] as List?)?.whereType<String>()];
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    }
    _changed();
    if (_auto) await check();
  }

  /// Turns automatic updates on or off; turning them on checks at once.
  Future<void> setAuto(bool on) async {
    final saved = settings.setAutoUpdate(on);
    _changed();
    await saved;
    if (!on) {
      await _cancelLater();
    } else if (stage == UpdateStage.ready) {
      _installWhenAway();
    } else if (stage != UpdateStage.downloading) {
      await check();
    }
    _changed();
  }

  /// Asks GitHub for the newest release; with automatic updates on, a newer
  /// one is downloaded too.
  Future<void> check() =>
      _checking ??= _check().whenComplete(() => _checking = null);

  Future<void> _check() async {
    final current = installedVersion;
    if (current == null ||
        stage == UpdateStage.downloading ||
        stage == UpdateStage.installing) {
      return;
    }
    _set(UpdateStage.checking);
    try {
      final found = AppRelease.parse(await _fetchJson(releaseFeed), _abis);
      checkedAt = DateTime.now();
      if (found == null ||
          (compareVersions(found.version, current) ?? 0) <= 0) {
        release = null;
        _apk = null;
        unawaited(_clearDownloads());
        _set(UpdateStage.upToDate);
        return;
      }
      if (release?.version != found.version) {
        _heldBack = false;
        needsYes = false;
      }
      release = found;
      final kept = await _keptApk(found);
      if (kept != null) {
        _apk = kept;
        _set(UpdateStage.ready);
        _installWhenAway();
      } else if (_auto) {
        await download();
      } else {
        _set(UpdateStage.available);
      }
    } catch (_) {
      _fail(
        tr(
          'GitHub에서 새 버전을 확인하지 못했어요.',
          "Couldn't check GitHub for a new version.",
        ),
      );
    }
  }

  /// Downloads the new release's APK and checks it against GitHub's
  /// checksum. With [install] the system installer opens once it is in.
  Future<void> download({bool install = false}) async {
    final target = release;
    if (target == null || stage == UpdateStage.downloading) return;
    progress = 0;
    _set(UpdateStage.downloading);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final folder = await _folder();
      final apk = File('${folder.path}/${target.apk.name}');
      final part = File('${apk.path}.part');
      final request = await client.getUrl(target.apk.url);
      request.headers.set(HttpHeaders.userAgentHeader, 'MyMausApp');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('${response.statusCode}');
      }
      final sink = part.openWrite();
      final digest = _DigestSink();
      final hasher = sha256.startChunkedConversion(digest);
      var received = 0;
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          hasher.add(chunk);
          received += chunk.length;
          final next = (received / target.apk.size).clamp(0.0, 1.0);
          if (next - progress >= .01 || next == 1) {
            progress = next;
            _changed();
          }
        }
      } finally {
        await sink.close();
        hasher.close();
      }
      final expected = target.apk.sha256;
      if (received != target.apk.size ||
          (expected != null && '${digest.value}' != expected)) {
        await part.delete();
        _fail(
          tr(
            '다운로드한 파일이 GitHub에 게시된 파일과 일치하지 않아 삭제했어요.',
            "MyMausApp removed the download because it didn't match the file on GitHub.",
          ),
        );
        return;
      }
      _apk = await part.rename(apk.path);
      _set(UpdateStage.ready);
      if (install) {
        await this.install();
      } else if (_auto) {
        _installWhenAway();
      }
    } catch (_) {
      _fail(
        tr(
          '새 버전을 받지 못했어요. 인터넷 연결을 확인해 주세요.',
          "Couldn't download the new version. Check your internet connection.",
        ),
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Hands the downloaded APK to Android's installer. [quiet] installs it
  /// without a prompt where Android allows; otherwise Android asks first.
  Future<void> install({bool quiet = false}) async {
    final apk = _apk;
    if (apk == null) return;
    _set(UpdateStage.installing);
    try {
      await _phone.invokeMethod<void>('install', {
        'path': apk.path,
        'version': release?.version,
        'quiet': quiet,
      });
    } on PlatformException {
      _heldBack = true;
      _fail(tr('업데이트를 설치하지 못했어요.', "Couldn't install the update."));
    }
  }

  /// The step that failed, once more.
  Future<void> retry() {
    if (_apk != null) return install();
    if (release != null) return download(install: true);
    return check();
  }

  /// Called with the app's lifecycle: checks again after a long time away
  /// and installs a ready update once the person has left the app.
  void lifecycle(AppLifecycleState state) {
    if (!_started || installedVersion == null) return;
    if (state == AppLifecycleState.resumed) {
      final last = checkedAt;
      if (_auto &&
          (last == null || DateTime.now().difference(last) > recheckAfter)) {
        unawaited(check());
      }
    } else if (state == AppLifecycleState.paused) {
      _installWhenAway();
    }
  }

  /// Android sets an alarm for the quiet install, so it still happens when
  /// the app is frozen or closed in the background; coming back cancels it.
  void _installWhenAway() {
    final apk = _apk;
    if (apk == null || !_auto || _heldBack || stage != UpdateStage.ready) {
      return;
    }
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.paused) {
      return;
    }
    unawaited(
      _phone
          .invokeMethod<void>('installLater', {
            'path': apk.path,
            'version': release?.version,
            'delay': installAfterAway.inMilliseconds,
          })
          .catchError((Object _) {}),
    );
  }

  Future<void> _cancelLater() =>
      _phone.invokeMethod<void>('cancelLater').catchError((Object _) {});

  Future<Object?> _fromPhone(MethodCall call) async {
    if (call.method != 'status') return null;
    final state = (call.arguments as Map?)?['state'];
    switch (state) {
      case 'installing' || 'asking':
        _set(UpdateStage.installing);
      case 'waiting':
        _heldBack = true;
        needsYes = true;
        _set(UpdateStage.ready);
      case 'declined':
        _heldBack = true;
        _set(UpdateStage.ready);
      case 'failed':
        _heldBack = true;
        _fail(
          tr('Android가 업데이트를 설치하지 않았어요.', "Android didn't install the update."),
        );
    }
    return null;
  }

  Future<Object?> _fetchJson(Uri url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(url);
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
        ..set(HttpHeaders.userAgentHeader, 'MyMausApp');
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('${response.statusCode}');
      }
      return jsonDecode(body);
    } finally {
      client.close(force: true);
    }
  }

  Future<Directory> _folder() async {
    final folder = Directory(
      '${(await getApplicationSupportDirectory()).path}/updates',
    );
    return folder.create(recursive: true);
  }

  /// An APK for [target] downloaded earlier, when it is whole and unchanged.
  Future<File?> _keptApk(AppRelease target) async {
    final apk = File('${(await _folder()).path}/${target.apk.name}');
    if (!await apk.exists() || await apk.length() != target.apk.size) {
      return null;
    }
    final expected = target.apk.sha256;
    final path = apk.path;
    if (expected != null &&
        await Isolate.run(
              () async => '${await sha256.bind(File(path).openRead()).first}',
            ) !=
            expected) {
      return null;
    }
    return apk;
  }

  /// Once this phone runs the newest version, earlier downloads go.
  Future<void> _clearDownloads() async {
    try {
      final folder = await _folder();
      await for (final entry in folder.list()) {
        await entry.delete(recursive: true);
      }
    } catch (_) {
      // Left for the next check.
    }
  }

  void _fail(String reason) {
    problem = reason;
    _set(UpdateStage.failed);
  }

  void _set(UpdateStage next) {
    if (next != UpdateStage.failed) problem = null;
    stage = next;
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_started) _phone.setMethodCallHandler(null);
    super.dispose();
  }

  static AppUpdates? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppUpdatesScope>()?.notifier;
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Puts [AppUpdates] above the navigator so settings can show and drive it.
class AppUpdatesScope extends InheritedNotifier<AppUpdates> {
  const AppUpdatesScope({
    super.key,
    required AppUpdates updates,
    required super.child,
  }) : super(notifier: updates);
}

/// The settings switch for automatic updates.
class AutoUpdateTile extends StatelessWidget {
  const AutoUpdateTile({super.key, required this.updates});
  final AppUpdates updates;

  @override
  Widget build(BuildContext context) => SwitchListTile(
    value: updates.settings.autoUpdate,
    onChanged: updates.setAuto,
    title: Text(tr('자동 업데이트', 'Automatic updates')),
    secondary: const Icon(Icons.system_update_outlined),
    subtitle: Text(
      tr(
        'GitHub에서 새 버전을 받아 두고, MyMausApp이 백그라운드에 있을 때 설치해요.',
        'MyMausApp downloads updates from GitHub and installs them while the app is in the background.',
      ),
    ),
  );
}

/// Where the update stands, and the next step for the person to take.
class UpdateStatusTile extends StatelessWidget {
  const UpdateStatusTile({super.key, required this.updates});
  final AppUpdates updates;

  static String _size(int bytes) => '${(bytes / (1 << 20)).round()}MB';

  @override
  Widget build(BuildContext context) {
    final version = updates.release?.version ?? '';
    final installed = updates.installedVersion;
    final checked = updates.checkedAt;
    final page = updates.release?.page;
    final scheme = Theme.of(context).colorScheme;
    final (title, subtitle, onTap) = switch (updates.stage) {
      UpdateStage.idle => (
        tr('업데이트 확인', 'Check for updates'),
        installed == null ? null : tr('지금 버전 $installed', 'Version $installed'),
        () => updates.check(),
      ),
      UpdateStage.checking => (
        tr('새 버전 확인 중…', 'Checking for a new version…'),
        null,
        null,
      ),
      UpdateStage.upToDate => (
        tr('최신 버전이에요', "You're up to date"),
        [
          ?installed,
          if (checked != null)
            tr(
              '${TimeOfDay.fromDateTime(checked).format(context)} 확인',
              'checked ${TimeOfDay.fromDateTime(checked).format(context)}',
            ),
        ].join(' · '),
        () => updates.check(),
      ),
      UpdateStage.available => (
        tr('$version 받아서 설치', 'Download and install $version'),
        tr(
          '새 버전이 있어요 · ${_size(updates.release!.apk.size)}',
          'A new version is out · ${_size(updates.release!.apk.size)}',
        ),
        () => updates.download(install: true),
      ),
      UpdateStage.downloading => (
        tr(
          '$version 받는 중 · ${(updates.progress * 100).round()}%',
          'Downloading $version · ${(updates.progress * 100).round()}%',
        ),
        null,
        null,
      ),
      UpdateStage.ready => (
        tr('$version 설치하기', 'Install $version'),
        updates.needsYes
            ? tr(
                '이번 업데이트에는 Android의 설치 확인이 필요해요. 눌러서 설치를 시작하세요.',
                'Android needs you to confirm this update. Tap to start installation.',
              )
            : updates.settings.autoUpdate
            ? tr(
                '업데이트를 받았어요. MyMausApp을 백그라운드로 보내면 설치해요.',
                "The update is downloaded. Leave MyMausApp in the background to install it.",
              )
            : tr('업데이트를 받았어요.', "Update downloaded."),
        () => updates.install(),
      ),
      UpdateStage.installing => (
        tr('$version 설치 중', 'Installing $version'),
        tr(
          'Android 설치 화면이 뜨면 ‘업데이트’를 눌러 주세요.',
          'Tap Update if the Android installer opens.',
        ),
        () => updates.install(),
      ),
      UpdateStage.failed => (
        tr('다시 시도', 'Try again'),
        updates.problem,
        updates.retry,
      ),
    };
    return ListTile(
      leading: const Icon(Icons.update_rounded),
      title: Text(title),
      subtitle: updates.stage == UpdateStage.downloading
          ? Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(value: updates.progress),
            )
          : subtitle == null || subtitle.isEmpty
          ? null
          : Text(subtitle),
      trailing: updates.stage == UpdateStage.checking
          ? SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: scheme.onSurfaceVariant,
              ),
            )
          : page != null && updates.stage != UpdateStage.upToDate
          ? IconButton(
              tooltip: tr('바뀐 점 보기', "See what's new"),
              icon: const Icon(Icons.open_in_new_rounded, size: 20),
              onPressed: () => openLink(context, page),
            )
          : null,
      onTap: onTap,
    );
  }
}
