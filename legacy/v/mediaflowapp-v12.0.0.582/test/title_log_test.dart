// 12.0.0 (website v582): logging from a title's page — Log now entries, Add to
// Logging (the open form, else Log any title's draft), seasons and parts.

import 'package:flutter_test/flutter_test.dart';
import 'package:mediaflow/src/logic/log_draft.dart';
import 'package:mediaflow/src/logic/resume.dart';
import 'package:mediaflow/src/logic/title_log.dart';
import 'package:mediaflow/src/state/models.dart';
import 'package:mediaflow/src/util/js.dart';

const now = 1800000000000;

Map<String, dynamic> account({bool logging = false}) => {
      'categories': [
        {'id': 'tv', 'name': 'TV', 'unit': 'episodes', 'enabled': true, 'minutesPerUnit': 45, 'target': 2},
      ],
      'library': [
        {'id': 'plain', 'title': 'Plain', 'categoryId': 'tv', 'status': 'active', 'progress': 3, 'total': 12},
        {
          'id': 'seas', 'title': 'Seasonal', 'categoryId': 'tv', 'status': 'active', 'progress': 25, 'total': 44,
          'seasons': [
            {'id': 's1', 'number': 1, 'name': 'Season 1', 'total': 22, 'progress': 22},
            {'id': 's2', 'number': 2, 'name': 'Season 2', 'total': 22, 'progress': 3},
          ],
        },
        {
          'id': 'game', 'title': 'Game', 'categoryId': 'tv', 'status': 'active', 'progress': 4, 'mf577LogMode': 'parts',
          'seasons': [
            {'id': 'p1', 'number': 1, 'name': 'Ranked', 'total': 0, 'progress': 4},
          ],
        },
      ],
      'sessions': <dynamic>[],
      'settings': <String, dynamic>{},
      if (logging)
        'resumeStateV285': {
          'logging': activeLogging(
            task: {'id': 't1', 'categoryId': 'tv', 'low': 1, 'high': 2, 'targetMid': 2, 'unit': 'episodes'},
            logDraft: {'categoryId': 'tv', 'entries': <dynamic>[], 'v179Mode': 'amount', 'v369Interface': 'quick'},
            entryDraft: {'title': '', 'qty': 1},
            modifiedAt: now - 5,
          ),
        },
    };

Map<String, dynamic> item(Map<String, dynamic> s, String id) =>
    asList(s['library']).map(asMap).whereType<Map<String, dynamic>>().firstWhere((x) => x['id'] == id);

void main() {
  test('the next season is the first unfinished one', () {
    expect(currentSeason(item(account(), 'seas'))!['id'], 's2');
  });

  test('Log now entries: amount, season (reached) and part', () {
    final s = account();
    final plain = titleLogEntry(item(s, 'plain'), const TitleLogChoice(amount: 2));
    expect(plain.amount, 2);
    final seas = titleLogEntry(item(s, 'seas'), const TitleLogChoice(amount: 2, seasonId: 's2'));
    expect(seas.reached, 27, reason: '22 (season 1) + 3 + 2');
    final game = titleLogEntry(item(s, 'game'), const TitleLogChoice(amount: 3));
    expect(game.parts.single.id, 'p1');
    expect(game.parts.single.qty, 3);
  });

  test('Add to Logging: into the open form', () {
    final s = account(logging: true);
    final out = addToLoggingForm(s, item(s, 'plain'), const TitleLogChoice(amount: 2), now) as Map<String, dynamic>;
    final entries = asList(asMap(out['logDraft'])!['entries']);
    expect(entries.length, 1);
    expect(asMap(entries.single)!['libraryId'], 'plain');
    expect(asMap(entries.single)!['qty'], 2);
    expect(out['modifiedAt'], now);
    // Twice: the form says it is already there.
    s['resumeStateV285'] = {'logging': out};
    expect(addToLoggingForm(s, item(s, 'plain'), const TitleLogChoice(amount: 1), now + 1), isA<String>());
  });

  test('Add to Logging without a form: Log any title draft', () {
    final s = account();
    expect(addToLoggingForm(s, item(s, 'plain'), const TitleLogChoice(), now), isNull);
    final view = AccountView(s);
    final t = view.library.firstWhere((x) => x.id == 'plain');
    final entry = titleLogEntry(t.raw, const TitleLogChoice(amount: 2));
    final section = addToBatchDraft(null, t, view.category('tv'), entry, now);
    final rows = asList(asMap(section['draft'])!['rows']);
    expect(rows.length, 1);
    expect(asMap(rows.single)!['qty'], 2);
    expect(asMap(rows.single)!['minutes'], 90);
    expect(asMap(rows.single)!['v179EndProgress'], 5);
    // Again: the row is replaced, not doubled.
    final again = addToBatchDraft(section, t, view.category('tv'), titleLogEntry(t.raw, const TitleLogChoice(amount: 3)), now + 1);
    expect(asList(asMap(again['draft'])!['rows']).length, 1);
    expect(LogDraftEditor.startProgress(t.raw), 3);
  });

  test('Add to Logging in Advanced (per unit): the next units of the season', () {
    final s = account(logging: true);
    final logging = asMap(asMap(s['resumeStateV285'])!['logging'])!;
    asMap(logging['logDraft'])!['v369Interface'] = 'itemized';
    final out = addToLoggingForm(s, item(s, 'seas'), const TitleLogChoice(amount: 2, seasonId: 's2'), now) as Map<String, dynamic>;
    final e = asMap(asList(asMap(out['logDraft'])!['entries']).single)!;
    final units = asList(e['v369Units']).map(asMap).toList();
    expect(units.length, 2);
    expect([for (final u in units) u!['number']], [4, 5]);
    expect(units.first!['seasonId'], 's2');
  });
}
