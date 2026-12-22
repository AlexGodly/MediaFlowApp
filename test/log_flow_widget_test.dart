// Drives the real screens: Library → title → "Full log form" → Save, then checks
// the log reached the (fake) cloud row exactly once.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediaflow/src/data/account_controller.dart';
import 'package:mediaflow/src/data/sync_engine.dart';
import 'package:mediaflow/src/state/state_codec.dart';
import 'package:mediaflow/src/ui/home_shell.dart';
import 'package:mediaflow/src/ui/log_screen.dart';
import 'package:mediaflow/src/ui/theme.dart';

import 'support/fakes.dart';

Map<String, dynamic> _account() {
  final fx = jsonDecode(File('test/fixtures/log-mixed-batch.json').readAsStringSync()) as Map;
  return deepCopyState((fx['before'] as Map).cast<String, dynamic>());
}

Future<void> _settle(WidgetTester tester) async {
  // Let real async work (cache/cloud futures) finish, then rebuild.
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('log progress for a Library title and sync it', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final cloud = FakeCloud(_account());
    final account = AccountController(
      userId: 'u',
      email: 'tester@example.com',
      cloud: cloud,
      cache: MemoryCache(),
      background: runInline,
    );
    await tester.runAsync(account.start);
    expect(account.hasData, isTrue);

    await tester.pumpWidget(MaterialApp(theme: MF.theme(), home: HomeShell(account: account)));
    await _settle(tester);

    // The Log tab opens first; the Library is the next tab.
    await tester.tap(find.text('Library'));
    await _settle(tester);
    expect(find.text('Test Anime Alpha'), findsOneWidget);
    await tester.tap(find.text('Test Anime Alpha'));
    await _settle(tester);

    // 12.0.0: the title's page logs inline; the full form is one tap away.
    expect(find.text('Full log form'), findsOneWidget);
    await tester.ensureVisible(find.text('Full log form'));
    await tester.tap(find.text('Full log form'));
    await _settle(tester);

    // Defaults to "Episode reached" = current progress + 1 (3 → 4).
    final reached = find.widgetWithText(TextField, 'Episode reached');
    expect(reached, findsOneWidget);
    expect(tester.widget<TextField>(reached).controller!.text, '4');

    await tester.enterText(reached, '6');
    await tester.pump();
    final save = find.textContaining('Log 3 episodes');
    expect(save, findsOneWidget);
    await tester.tap(save);
    await _settle(tester);

    // Wait for the background upload.
    for (var i = 0; i < 40 && (account.pendingCount > 0 || account.status == SyncState.syncing); i++) {
      await _settle(tester);
    }
    expect(account.pendingCount, 0);
    expect(account.status, SyncState.synced);

    final cloudItem = (cloud.state['library'] as List).cast<Map>().firstWhere((i) => i['id'] == 'lib_alpha');
    expect(cloudItem['progress'], 6);
    final sessions = (cloud.state['sessions'] as List).cast<Map>();
    expect(sessions.where((s) => s['source'] == 'batch').length, 1);
    expect(sessions.last['actualAmount'], 3);
    expect(sessions.last['minutes'], 72);

    // The new log shows in History.
    await tester.tap(find.text('History'));
    await _settle(tester);
    expect(find.textContaining('3 episodes'), findsWidgets);
  });

  testWidgets('log a MediaFlow Recommends task per unit and sync it', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final fx = jsonDecode(File('test/fixtures/rec-quick-progress.json').readAsStringSync()) as Map;
    final start = deepCopyState((fx['before'] as Map).cast<String, dynamic>());
    final cloud = FakeCloud(start);
    final account = AccountController(
      userId: 'u',
      email: 'tester@example.com',
      cloud: cloud,
      cache: MemoryCache(),
      background: runInline,
      draftSyncDelay: Duration.zero,
    );
    await tester.runAsync(account.start);
    await tester.pumpWidget(MaterialApp(theme: MF.theme(), home: HomeShell(account: account)));
    await _settle(tester);

    // The recommended task is on the Log tab.
    expect(find.text('Log & Complete'), findsOneWidget);
    await tester.ensureVisible(find.text('Log & Complete'));
    await tester.pump();
    await tester.tap(find.text('Log & Complete'));
    await _settle(tester);

    // Advanced is this account's default; add the recommended title (one tap,
    // like the website's "Add recommended title" shortcut).
    expect(find.text('Add recommended title'), findsOneWidget);
    await tester.tap(find.text('Add recommended title'));
    await _settle(tester);
    expect(find.text('Added · show it'), findsOneWidget);
    // "Log another episode": the number box shows the next episode (4), and
    // Log Episode logs exactly that number.
    final next = find.widgetWithText(TextField, 'Episode number');
    // The entry sits below the task on a phone ("Added · show it" scrolls there).
    await tester.scrollUntilVisible(next, 200,
        scrollable: find.descendant(of: find.byType(LogScreen), matching: find.byType(Scrollable)).first);
    await tester.pump();
    expect(next, findsOneWidget);
    expect(tester.widget<TextField>(next).controller!.text, '4');
    // Press it directly: depending on layout the "+" button can sit on top of it.
    tester.widget<ButtonStyleButton>(find.ancestor(of: find.text('Log Episode'), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton))).onPressed!();
    await _settle(tester);
    expect(find.text('Episode 4'), findsOneWidget);
    expect(tester.widget<TextField>(find.widgetWithText(TextField, 'Episode number')).controller!.text, '5');

    final save = find.text('Save & get next task');
    await tester.scrollUntilVisible(save, 300,
        scrollable: find.descendant(of: find.byType(LogScreen), matching: find.byType(Scrollable)).first);
    await tester.pump(); // lay out the scrolled list before tapping
    await tester.tap(save);
    await _settle(tester);

    for (var i = 0; i < 40 && (account.pendingCount > 0 || account.status == SyncState.syncing); i++) {
      await _settle(tester);
    }
    expect(account.pendingCount, 0);

    final sessions = (cloud.state['sessions'] as List).cast<Map>();
    final rec = sessions.where((s) => s['source'] == 'recommendation' && s['v369Itemized'] == true).toList();
    final screen = [
      for (final t in tester.widgetList<Text>(find.byType(Text))) if ((t.data ?? '').isNotEmpty) t.data!,
    ];
    expect(rec.length, 1, reason: 'status ${account.status} ${account.message}; screen: ${screen.join(' | ')}');
    expect(rec.single['v369Itemized'], isTrue);
    expect(rec.single['actualAmount'], 1);
    final item = (cloud.state['library'] as List).cast<Map>().firstWhere((i) => i['id'] == 'lib_alpha');
    expect(item['progress'], 4);
    expect(cloud.state['resumeStateV285']['logging']['active'], isFalse);
    expect(cloud.state['currentTask']['id'], isNot('task_fixed'));
  });
}
