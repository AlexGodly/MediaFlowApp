// 12.0.0 (website v582): switchable MediaFlow systems and categories that count
// as one — the same cases as the website's tests/test-v582-systems.cjs.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:mediaflow/src/logic/recommend.dart';
import 'package:mediaflow/src/logic/task_progress.dart';
import 'package:mediaflow/src/util/js.dart';

const now = 1800000000000;

Map<String, dynamic> log(String cat, num min, num daysAgo) =>
    {'id': 's$cat$min', 'categoryId': cat, 'minutes': min, 'actualAmount': 1, 'timestamp': now - daysAgo * 86400000};

Map<String, dynamic> state(Map<String, dynamic> settings, List<Map<String, dynamic>> sessions) => {
      'categories': [
        {'id': 'a', 'name': 'Anime', 'unit': 'episodes', 'target': 3, 'weight': 1, 'enabled': true, 'minutesPerUnit': 24},
        {'id': 'b', 'name': 'Shows', 'unit': 'episodes', 'target': 2, 'weight': 1, 'enabled': true, 'minutesPerUnit': 45},
        {'id': 'c', 'name': 'Books', 'unit': 'pages', 'target': 30, 'weight': 1, 'enabled': true, 'minutesPerUnit': 2},
        {'id': 'd', 'name': 'Films', 'unit': 'movies', 'target': 1, 'weight': 1, 'enabled': true, 'minutesPerUnit': 110},
      ],
      'library': <dynamic>[],
      'sessions': sessions,
      'settings': settings,
    };

final base = [log('a', 300, 1), log('b', 20, 2), log('c', 100, 3), log('d', 150, 4)];

Map<String, dynamic> gen(Map<String, dynamic> settings, [List<Map<String, dynamic>>? sessions, int seed = 1]) {
  final rng = math.Random(seed);
  return Recommender(state(settings, sessions ?? base), now: now, random: rng.nextDouble).generateTask(const [])!;
}

void main() {
  test('defaults change nothing (current system, no groups)', () {
    final r = Recommender(state({}, base), now: now);
    expect(r.mf582System, 'current');
    expect(r.mf582Active, isFalse);
  });

  test('strictly balanced: furthest behind first, for the duration goal', () {
    final t = gen({'mf582System': 'balanced', 'mf582BalancedMinutes': 45});
    expect(t['categoryId'], 'b');
    expect([t['low'], t['high']], [1, 1]);
    expect((t['reasons'] as List).any((x) => '$x'.contains('Strictly balanced')), isTrue);
  });

  test('categories that count as one pool their minutes', () {
    final t = gen({
      'mf582System': 'balanced',
      'mf582CategoryGroups': [
        {'id': 'g', 'name': 'Screens', 'categoryIds': ['b', 'd']}
      ]
    });
    expect(t['categoryId'], 'c');
    expect(t['low'], 23);
  });

  test('linked B: balanced picks, current amounts; linked A: duration goal', () {
    final groups = [
      {'id': 'g', 'name': 'Screens', 'categoryIds': ['b', 'd']}
    ];
    final b = gen({'mf582System': 'linkedB', 'mf582CategoryGroups': groups});
    expect(b['categoryId'], 'c');
    expect(b['low'] != 23 || b['high'] != 23, isTrue);
    final a = gen({'mf582System': 'linkedA', 'mf582BalancedMinutes': 60, 'mf582CategoryGroups': groups});
    expect(a['low'], a['high']);
  });

  test('linked blend at 100% is strictly balanced', () {
    final t = gen({'mf582System': 'linkedC', 'mf582Blend': 100});
    expect(t['categoryId'], 'b');
  });

  test('current system with a group still picks real categories', () {
    final settings = {
      'mf582CategoryGroups': [
        {'id': 'g', 'name': 'Screens', 'categoryIds': ['b', 'd']}
      ]
    };
    for (var i = 0; i < 100; i++) {
      expect(['a', 'b', 'c', 'd'], contains(gen(settings, null, i)['categoryId']));
    }
  });

  test('works with Category Classes: class first', () {
    final t = gen({
      'mf582System': 'balanced',
      'v480CategoryClasses': {
        'enabled': true,
        'classes': [
          {'id': 'x', 'name': 'X', 'categoryIds': ['b', 'd'], 'enabled': true, 'weight': 1}
        ]
      }
    });
    expect(t['categoryId'], 'c');
  });

  test('catch everything up: never the leader, the right amount to close the gap', () {
    final sessions = [log('a', 2640, 40), log('c', 1800, 50), log('d', 600, 60)];
    final settings = {'mf582System': 'catchup', 'mf582CatchupMaxMinutes': 120};
    final seen = <String>{};
    Map<String, dynamic>? shows;
    for (var i = 0; i < 200; i++) {
      final t = gen(settings, sessions, i);
      seen.add(t['categoryId'] as String);
      if (t['categoryId'] == 'b') shows = t;
    }
    expect(seen, {'b', 'c', 'd'});
    expect(shows!['low'], 3);
    expect((shows['reasons'] as List).any((x) => '$x'.contains('Catching up: 44 h')), isTrue);
    final r = Recommender(state(settings, sessions), now: now);
    expect(r.mf582CatchupGap('d'), 2040);
    expect(r.mf582Standings().first.name, 'Anime');
  });

  test('v583: the system goal — to catch up, to even out, none for current', () {
    final sessions = [log('a', 2640, 40), log('b', 1800, 50), log('d', 600, 60)];
    // Without Books (c) in History it still counts as 0 min: use three categories.
    Map<String, dynamic> st(Map<String, dynamic> settings) {
      final s = state(settings, sessions);
      (s['categories'] as List).removeWhere((c) => (c as Map)['id'] == 'c');
      return s;
    }

    final r = Recommender(st({'mf582System': 'catchup'}), now: now);
    final film = r.mf583Goal({'categoryId': 'd'})!;
    expect(film.kind, 'catchup');
    expect(film.minutes, 2040);
    expect(film.units, 19);
    expect(r.mf583Goal({'categoryId': 'b'})!.units, 19);
    expect(r.mf583Goal({'categoryId': 'a'})!.minutes, 0);
    final even = Recommender(st({'mf582System': 'balanced', 'mf582BalanceWindow': 'all'}), now: now).mf583Goal({'categoryId': 'd'})!;
    expect(even.kind, 'even');
    expect(even.minutes.round(), 1080);
    expect(Recommender(st({}), now: now).mf583Goal({'categoryId': 'd'}), isNull);
    final t = Recommender(st({'mf582System': 'catchup'}), now: now, random: math.Random(3).nextDouble).generateTask(const [])!;
    expect(asMap(t['mf583Goal'])?['units'], greaterThan(0));
    expect((t['reasons'] as List).any((x) => '$x'.startsWith('To catch up: ')), isTrue);
  });

  test('v583: task progress can finish at the system goal; the bar moves with the log', () {
    const sys = SystemProgress(catchup: true, name: 'Films', units: 19, have: 820, target: 2640, minutes: 2040, draftMinutes: 220);
    final p = taskProgress(
      task: {'categoryId': 'd', 'low': 1, 'high': 2},
      logDraft: {
        'entries': [
          {'libraryId': 'x', 'qty': 2}
        ]
      },
      libraryItem: (_) => {'id': 'x', 'categoryId': 'd'},
      categoryName: 'Films',
      categoryType: '',
      unit: 'movies',
      finish: 'system',
      system: sys,
    )!;
    expect(p.finish, 'system');
    expect(p.denominator, 19);
    expect(p.pct.toStringAsFixed(2), (2 / 19 * 100).toStringAsFixed(2));
    expect(sys.left, 1820);
    expect(sys.pct, closeTo(820 / 2640, 1e-9));
  });

  test('12.2.1: hours read short; long ones as whole hours with separators', () {
    expect(mf582Hours(45), '45 min');
    expect(mf582Hours(150), '2 h 30 min');
    expect(mf582Hours(166737), '2,779 h');
    expect(mf584Group(11116), '11,116');
  });

  test('12.2.2: the live bar adds the whole open log — the leader too', () {
    final g = Mf583Goal(kind: 'catchup', name: 'Films', members: ['d'], have: 600, target: 2640, minutes: 2040, units: 19, totals: [
      (members: ['a'], total: 2640),
      (members: ['b'], total: 1800),
      (members: ['d'], total: 600),
    ]);
    final films = Mf582Systems.mf586Live(g, {'d': 220});
    expect([films.have, films.target, films.own], [820, 2640, 220]);
    final leader = Mf582Systems.mf586Live(g, {'a': 60, 'd': 30});
    expect([leader.have, leader.target], [630, 2700], reason: 'logging the leader raises the bar');
    final even = Mf583Goal(kind: 'even', name: 'Films', members: ['d'], have: 600, target: 1680, minutes: 1080, units: 10, totals: g.totals);
    expect(Mf582Systems.mf586Live(even, {'d': 300}).target, 1780, reason: 'average of 2640, 1800, 900');
  });

  test('v587: every system counts from a start date', () {
    final day = 86400000;
    final sessions = [log('d', 5000, 400), log('a', 300, 10), log('b', 100, 12), log('d', 50, 15)];
    final dt = DateTime.fromMillisecondsSinceEpoch(now - 100 * day);
    final iso = '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
    Map<String, dynamic> st(Map<String, dynamic> settings) {
      final s = state(settings, sessions);
      (s['categories'] as List).removeWhere((c) => (c as Map)['id'] == 'c');
      return s;
    }

    expect(Recommender(st({'mf582System': 'catchup'}), now: now).mf583Goal({'categoryId': 'a'})!.minutes, 4750);
    final since = Recommender(st({'mf582System': 'catchup', 'mf587Since': {'catchup': iso}}), now: now);
    expect(since.mf583Goal({'categoryId': 'a'})!.minutes, 0);
    expect(since.mf587WindowText, startsWith('since '));
    final bal = Recommender(st({'mf582System': 'balanced', 'mf582BalanceWindow': 'since', 'mf587Since': {'balanced': iso}}), now: now,
            random: math.Random(1).nextDouble)
        .generateTask(const [])!;
    expect(bal['categoryId'], 'd');
    expect((bal['reasons'] as List).any((x) => '$x'.contains('since ')), isTrue);
    expect(Recommender(st({'mf587Since': {'current': iso}}), now: now).consumptionSessions().length, 3);
    expect(Recommender(st({}), now: now).consumptionSessions().length, 4);
    expect(Mf582Systems.mf587DateLabel('2026-09-16'), '16 Sep 2026');
  });
}
