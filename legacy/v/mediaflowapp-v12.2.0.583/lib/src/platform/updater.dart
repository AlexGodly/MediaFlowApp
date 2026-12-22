// 12.1.0: in-app updates (the same idea as VALOWISH's updater).
//
// MediaFlow checks GitHub for a newer release on launch, while open (on your
// schedule) and from Settings. A newer version shows the update popup (again
// on every launch and check until you update, unless you turn it off) and a
// notification once. "Update now" then:
//   Android  — downloads the APK inside MediaFlow and opens the installer;
//   Windows  — downloads Setup.exe, installs it silently and reopens MediaFlow
//              (the portable zip opens its download instead);
//   Linux    — the AppImage replaces itself and restarts (the .tar.gz opens
//              its download instead);
//   Mac      — downloads the .dmg and opens it (drag MediaFlow to Applications);
//   iPhone   — opens the release page (the .ipa is installed by sideloading).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:ota_update/ota_update.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';
import '../data/app_prefs.dart';
import 'notifications.dart';

/// How often MediaFlow looks for a new version (minutes; 0 = as soon as it's
/// out: on every launch and every 15 minutes while open).
const kUpdateEvery = [(0, 'As soon as it\'s out'), (60, 'Every hour'), (360, 'Every 6 hours'), (1440, 'Once a day'), (10080, 'Once a week')];

/// How "Update now" works on this device.
enum UpdateKind { android, windowsInstaller, linuxAppImage, macDmg, download, page }

/// Picks this device's file from a release's assets: (kind, url, name).
@visibleForTesting
(UpdateKind, String, String) pickUpdateAsset(List assets, String platform,
    {bool windowsInstalled = true, bool appImage = false}) {
  (String, String) pick(bool Function(String n) ok) {
    for (final a in assets.whereType<Map>()) {
      final n = '${a['name'] ?? ''}';
      if (ok(n)) return ('${a['browser_download_url'] ?? ''}', n);
    }
    return ('', '');
  }

  (UpdateKind, String, String) or(UpdateKind kind, (String, String) f, [(String, String)? fallback]) {
    if (f.$1.isNotEmpty) return (kind, f.$1, f.$2);
    if (fallback != null && fallback.$1.isNotEmpty) return (UpdateKind.download, fallback.$1, fallback.$2);
    return (UpdateKind.page, '', '');
  }

  switch (platform) {
    case 'android':
      return or(UpdateKind.android, pick((n) => n.endsWith('-Android.apk')));
    case 'windows':
      final setup = pick((n) => n.endsWith('-Setup.exe')), zip = pick((n) => n.endsWith('-portable.zip'));
      return windowsInstalled ? or(UpdateKind.windowsInstaller, setup, zip) : or(UpdateKind.download, zip, setup);
    case 'linux':
      final image = pick((n) => n.endsWith('.AppImage')), tar = pick((n) => n.endsWith('.tar.gz'));
      return appImage ? or(UpdateKind.linuxAppImage, image, tar) : or(UpdateKind.download, tar, image);
    case 'macos':
      return or(UpdateKind.macDmg, pick((n) => n.endsWith('.dmg')), pick((n) => n.endsWith('-macOS.zip')));
    default:
      return (UpdateKind.page, '', '');
  }
}

class Updater extends ChangeNotifier with WidgetsBindingObserver {
  Updater._();
  static final Updater instance = Updater._();

  String latestTag = '', latestName = '', url = '', notes = '';

  /// This device's download, if the release has one.
  String asset = '', assetName = '';
  UpdateKind kind = UpdateKind.page;
  String? message;
  bool checking = false;

  /// 0–100 while downloading, null when idle.
  int? progress;
  String status = '', installError = '';

  /// The popup shows on launch and after each check that finds the update,
  /// until you update. [popupOpen] keeps it from stacking.
  bool popupShown = false, popupOpen = false;
  bool get popupWanted => available && popupOn && !popupShown && !popupOpen && progress == null;
  Timer? _timer;
  bool _started = false, _autoStarted = false;

  AppPrefs get _prefs => AppPrefs.instance;
  bool get popupOn => _prefs.get<bool>('update.popup', true);
  bool get autoUpdate => _prefs.get<bool>('update.auto', false);
  int get every => _prefs.get<int>('update.every', 0);
  DateTime? get lastChecked {
    final v = _prefs.get<int>('update.checked', 0);
    return v == 0 ? null : DateTime.fromMillisecondsSinceEpoch(v);
  }

  bool get available => latestTag.isNotEmpty && isNewerVersion(latestTag, kAppVersionLabel);

  /// What the main button says.
  String get actionLabel => switch (kind) {
        UpdateKind.android || UpdateKind.windowsInstaller || UpdateKind.linuxAppImage => 'Update now',
        UpdateKind.macDmg => 'Download and open',
        UpdateKind.download => 'Download',
        UpdateKind.page => 'Open the download page',
      };

  /// One line on what happens.
  String get actionHelp => switch (kind) {
        UpdateKind.android => 'MediaFlow downloads the update and opens Android\'s installer.',
        UpdateKind.windowsInstaller => 'MediaFlow downloads the installer, updates itself and opens again.',
        UpdateKind.linuxAppImage => 'MediaFlow downloads the new AppImage, replaces itself and opens again.',
        UpdateKind.macDmg => 'MediaFlow downloads the update and opens it: drag MediaFlow into Applications.',
        UpdateKind.download => 'Opens the download for this device.',
        UpdateKind.page => 'Opens the release page.',
      };

  Future<void> setOptions({bool? popup, bool? auto, int? everyMinutes}) async {
    if (popup != null) await _prefs.set('update.popup', popup);
    if (auto != null) await _prefs.set('update.auto', auto);
    if (everyMinutes != null) await _prefs.set('update.every', everyMinutes);
    _schedule();
    if (auto == true) _maybeAuto();
    notifyListeners();
  }

  Duration get _interval => Duration(minutes: every == 0 ? 15 : every);
  bool get _due {
    final last = lastChecked;
    return every == 0 || last == null || DateTime.now().difference(last) >= _interval;
  }

  void _schedule() {
    _timer?.cancel();
    if (_started) _timer = Timer.periodic(_interval, (_) => check(quiet: true));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _started && _due) check(quiet: true);
  }

  static String get _platform {
    if (kIsWeb) return 'web';
    if (Platform.isAndroid) return 'android';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isIOS) return 'ios';
    return 'other';
  }

  /// Installed with Setup.exe (not the portable zip): its uninstaller sits
  /// next to MediaFlow.exe.
  static bool get _windowsInstalled {
    try {
      final dir = File(Platform.resolvedExecutable).parent;
      return dir.listSync().any((e) => e.path.toLowerCase().contains('unins'));
    } catch (_) {
      return false;
    }
  }

  static String get _appImage => kIsWeb ? '' : (Platform.environment['APPIMAGE'] ?? '');

  void _setAssets(List assets) {
    final p = _platform;
    final r = pickUpdateAsset(assets, p,
        windowsInstalled: p == 'windows' && _windowsInstalled, appImage: p == 'linux' && _appImage.isNotEmpty);
    kind = r.$1;
    asset = r.$2;
    assetName = r.$3;
  }

  Future<void> startup() async {
    if (_started) return;
    _started = true;
    latestTag = _prefs.get<String>('update.tag', '');
    latestName = _prefs.get<String>('update.name', '');
    url = _prefs.get<String>('update.url', '');
    notes = _prefs.get<String>('update.notes', '');
    final cached = _prefs.get<String>('update.assets', '');
    if (cached.isNotEmpty) {
      try {
        _setAssets(jsonDecode(cached) as List);
      } catch (_) {}
    }
    notifyListeners();
    WidgetsBinding.instance.addObserver(this);
    _schedule();
    if (_due) {
      await check(quiet: true);
    } else {
      _maybeAuto();
    }
  }

  /// Auto update: Android downloads and opens the installer by itself, once per launch.
  void _maybeAuto() {
    if (!available || !autoUpdate || _autoStarted || kind != UpdateKind.android) return;
    _autoStarted = true;
    unawaited(update());
  }

  Future<void> check({bool quiet = false}) async {
    if (checking) return;
    checking = true;
    if (!quiet) message = null;
    notifyListeners();
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse('https://api.github.com/repos/AlexGodly/MediaFlowApp/releases/latest'));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      final res = await req.close().timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
      final j = jsonDecode(await res.transform(utf8.decoder).join()) as Map;
      latestTag = '${j['tag_name'] ?? ''}';
      latestName = '${j['name'] ?? latestTag}';
      url = '${j['html_url'] ?? 'https://github.com/AlexGodly/MediaFlowApp/releases/latest'}';
      notes = '${j['body'] ?? ''}';
      final assets = [
        for (final a in (j['assets'] is List ? j['assets'] as List : const []).whereType<Map>())
          {'name': '${a['name'] ?? ''}', 'browser_download_url': '${a['browser_download_url'] ?? ''}'}
      ];
      _setAssets(assets);
      await _prefs.set('update.tag', latestTag);
      await _prefs.set('update.name', latestName);
      await _prefs.set('update.url', url);
      await _prefs.set('update.notes', notes);
      await _prefs.set('update.assets', jsonEncode(assets));
      await _prefs.set('update.checked', DateTime.now().millisecondsSinceEpoch);
      // Older screens read this for "Open the download page".
      await _prefs.set('updateUrl', available ? url : '');
      message = available ? 'Newer version available: $latestName' : 'You have the latest version ($kAppVersionLabel).';
      // Still not updated: the popup comes back.
      if (available) popupShown = false;
      _maybeAuto();
      if (available && _prefs.get<String>('notif.update.tag', '') != latestTag) {
        await _prefs.set('notif.update.tag', latestTag);
        await AppNotifications.instance.show('update', 'MediaFlow update available', '$latestName is out. Open MediaFlow to update.');
      }
    } catch (_) {
      message = 'Could not check for updates (offline?).';
    } finally {
      client.close();
    }
    checking = false;
    notifyListeners();
  }

  /// "Update now".
  Future<void> update() async {
    if (progress != null) return;
    installError = '';
    status = '';
    try {
      switch (kind) {
        case UpdateKind.android:
          _android();
        case UpdateKind.windowsInstaller:
          final file = await _download();
          if (file == null) return;
          status = 'Installing… MediaFlow will open again.';
          notifyListeners();
          await Process.start(file.path, ['/SILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CLOSEAPPLICATIONS'],
              mode: ProcessStartMode.detached);
          await Future<void>.delayed(const Duration(milliseconds: 600));
          exit(0);
        case UpdateKind.linuxAppImage:
          final target = _appImage;
          final file = await _download(into: File(target).parent, name: '.mediaflow-update.AppImage');
          if (file == null) return;
          await Process.run('chmod', ['+x', file.path]);
          await file.rename(target);
          status = 'Updated. Opening the new version…';
          notifyListeners();
          await Process.start(target, const [], mode: ProcessStartMode.detached);
          await Future<void>.delayed(const Duration(milliseconds: 400));
          exit(0);
        case UpdateKind.macDmg:
          final file = await _download(into: await getDownloadsDirectory());
          if (file == null) return;
          await Process.run('open', [file.path]);
          status = 'Opened ${file.uri.pathSegments.last}: drag MediaFlow into Applications, then open it again.';
        case UpdateKind.download:
          await launchUrl(Uri.parse(asset), mode: LaunchMode.externalApplication);
        case UpdateKind.page:
          await launchUrl(Uri.parse(url.isNotEmpty ? url : 'https://github.com/AlexGodly/MediaFlowApp/releases/latest'),
              mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      progress = null;
      installError = 'Update failed: $e. Try the download page.';
    }
    notifyListeners();
  }

  void _android() {
    progress = 0;
    notifyListeners();
    OtaUpdate().execute(asset, destinationFilename: 'MediaFlow-update.apk').listen((e) {
      switch (e.status) {
        case OtaStatus.DOWNLOADING:
          progress = int.tryParse('${e.value}') ?? progress;
        case OtaStatus.INSTALLING:
        case OtaStatus.INSTALLATION_DONE:
          progress = null;
        default:
          progress = null;
          installError = 'Update failed (${e.status.name}${(e.value ?? '').isEmpty ? '' : ': ${e.value}'}). Try the download page.';
      }
      notifyListeners();
    }, onError: (Object err) {
      progress = null;
      installError = 'Update failed: $err';
      notifyListeners();
    });
  }

  /// Downloads this device's file with progress. Null when it failed.
  Future<File?> _download({Directory? into, String? name}) async {
    if (asset.isEmpty) return null;
    progress = 0;
    notifyListeners();
    final dir = into ?? await getTemporaryDirectory();
    final out = File('${dir.path}${Platform.pathSeparator}${name ?? (assetName.isEmpty ? 'MediaFlow-update' : assetName)}');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final res = await (await client.getUrl(Uri.parse(asset))).close();
      if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
      final total = res.contentLength;
      var got = 0;
      final sink = out.openWrite();
      await for (final chunk in res) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) {
          final p = (got * 100 / total).floor();
          if (p != progress) {
            progress = p;
            notifyListeners();
          }
        }
      }
      await sink.close();
      progress = null;
      notifyListeners();
      return out;
    } catch (e) {
      progress = null;
      installError = 'Download failed: $e. Try the download page.';
      notifyListeners();
      try {
        if (await out.exists()) await out.delete();
      } catch (_) {}
      return null;
    } finally {
      client.close();
    }
  }
}
