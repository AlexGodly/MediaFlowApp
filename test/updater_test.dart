// 12.1.0: in-app updates pick this device's file from the release.

import 'package:flutter_test/flutter_test.dart';
import 'package:mediaflow/src/platform/updater.dart';

final assets = [
  for (final n in [
    'MediaFlow-12.1.0.582-Android-arm64-v8a.apk',
    'MediaFlow-12.1.0.582-Android.apk',
    'MediaFlow-12.1.0.582-iOS-unsigned.ipa',
    'MediaFlow-12.1.0.582-Linux-x86_64.AppImage',
    'MediaFlow-12.1.0.582-Linux-x86_64.tar.gz',
    'MediaFlow-12.1.0.582-macOS.dmg',
    'MediaFlow-12.1.0.582-macOS.zip',
    'MediaFlow-12.1.0.582-Windows-x64-portable.zip',
    'MediaFlow-12.1.0.582-Windows-x64-Setup.exe',
  ])
    {'name': n, 'browser_download_url': 'https://x/$n'}
];

void main() {
  test('Android: the universal APK, installed in the app', () {
    final r = pickUpdateAsset(assets, 'android');
    expect(r.$1, UpdateKind.android);
    expect(r.$3, 'MediaFlow-12.1.0.582-Android.apk');
  });

  test('Windows: Setup.exe when installed, the portable zip otherwise', () {
    expect(pickUpdateAsset(assets, 'windows').$3, endsWith('Setup.exe'));
    expect(pickUpdateAsset(assets, 'windows').$1, UpdateKind.windowsInstaller);
    final portable = pickUpdateAsset(assets, 'windows', windowsInstalled: false);
    expect(portable.$1, UpdateKind.download);
    expect(portable.$3, endsWith('portable.zip'));
  });

  test('Linux: the AppImage replaces itself; otherwise the .tar.gz download', () {
    expect(pickUpdateAsset(assets, 'linux', appImage: true).$1, UpdateKind.linuxAppImage);
    final tar = pickUpdateAsset(assets, 'linux');
    expect(tar.$1, UpdateKind.download);
    expect(tar.$3, endsWith('.tar.gz'));
  });

  test('Mac: the .dmg; iPhone: the release page', () {
    expect(pickUpdateAsset(assets, 'macos').$1, UpdateKind.macDmg);
    expect(pickUpdateAsset(assets, 'ios').$1, UpdateKind.page);
  });

  test('a release without the file falls back to the page', () {
    expect(pickUpdateAsset(const [], 'android').$1, UpdateKind.page);
    expect(pickUpdateAsset(const [], 'windows').$1, UpdateKind.page);
  });
}
