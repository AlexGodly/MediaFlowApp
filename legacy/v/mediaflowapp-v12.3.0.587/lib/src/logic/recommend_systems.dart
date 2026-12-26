// Website v582 (`438-v582-systems.js`), ported: switchable MediaFlow systems
// and categories that count as one.
//
// Categories that count as one (`settings.mf582CategoryGroups`): two or more
// categories share one turn; the group is balanced on its pooled minutes, then
// one member is picked.
//
// Systems (`settings.mf582System`):
//   current  — the MediaFlow you know.
//   balanced — strictly balanced: equal time, furthest behind first, for the
//              duration goal (`mf582BalancedMinutes`).
//   linkedA  — current picks, balanced amounts.
//   linkedB  — balanced picks, current amounts.
//   linkedC  — blend: `mf582Blend` % of picks are balanced; amounts sit that
//              far between current and balanced.
//   catchup  — everything catches up to the most-consumed (all time): any unit
//              behind can come (the further behind, the likelier) with the
//              amount that closes the gap, at most `mf582CatchupMaxMinutes`.
// All work with Category Classes. Defaults (current, no groups) change nothing.

part of 'recommend.dart';

const mf582Systems = ['current', 'balanced', 'linkedA', 'linkedB', 'linkedC', 'catchup'];

class Mf582Group {
  Mf582Group(this.id, this.name, this.categoryIds);
  final String id;
  final String name;
  final List<String> categoryIds;
}

class _Mf582Unit {
  _Mf582Unit(this.key, this.group, this.members);
  final String key;
  final Mf582Group? group;
  final List<String> members;
  final List<ScoredCategory> rows = [];
}

class _Mf582Ledger {
  _Mf582Ledger(this.minutes, this.last);
  final Map<String, double> minutes;
  final Map<String, double> last;
  double sum(Iterable<String> ids) => ids.fold(0.0, (a, id) => a + (minutes[id] ?? 0));
  double latest(Iterable<String> ids) => ids.fold(0.0, (a, id) => math.max(a, last[id] ?? 0));
}

class _Mf582Class {
  _Mf582Class(this.cls, this.ids);
  final _V480Class? cls;
  final List<String> ids;
  final List<_Mf582Unit> units = [];
}

/// The system's name as shown in Settings.
const mf582SystemNames = {
  'current': 'Current MediaFlow',
  'balanced': 'Strictly balanced',
  'linkedA': 'Linked: current picks, balanced amounts',
  'linkedB': 'Linked: balanced picks, current amounts',
  'linkedC': 'Linked: blend',
  'catchup': 'Catch everything up',
};

const mf582SystemHelp = {
  'current': 'Weights, neglect, repetition and balance choose what is next and how much.',
  'balanced': 'Equal time for everything, whatever the quantity. Whatever is furthest behind in minutes goes next, for the duration goal.',
  'linkedA': 'The current system picks the category; the amount is the duration goal.',
  'linkedB': 'The furthest behind goes next; the amount follows the current system.',
  'linkedC': 'Blend the two: the slider sets how much of each.',
  'catchup': 'Everything catches up to what you have consumed the most (all time). Anything behind can come next, with the right amount to close the gap; what you keep watching raises the bar.',
};

/// "45 min", "2 h 30 min", and from 10 hours whole hours with thousands
/// separators ("2,779 h") — website v584 `mf582Hours`.
String mf582Hours(double min) {
  final total = jsRound(min).toInt();
  final h = total ~/ 60, m = total % 60;
  if (h >= 10) return '${mf584Group(jsRound(min / 60).toInt())} h';
  return h > 0 ? '$h h${m > 0 ? ' $m min' : ''}' : '$m min';
}

/// 12345 → "12,345".
String mf584Group(int n) {
  final s = n.abs().toString();
  final b = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

/// The groups as saved (valid, enabled, each category in one group, 2+ each).
List<Mf582Group> mf582GroupsOf(Map<String, dynamic> settings, List<Map<String, dynamic>> categories) {
  final valid = categories.map((c) => jsStr(c['id'])).toSet();
  final used = <String>{};
  final out = <Mf582Group>[];
  for (final raw in asList(settings['mf582CategoryGroups'])) {
    final g = asMap(raw);
    if (g == null || g['enabled'] == false) continue;
    final id = jsStr(g['id']).trim();
    if (id.isEmpty || out.any((x) => x.id == id)) continue;
    final ids = <String>[];
    for (final v in asList(g['categoryIds'])) {
      final k = jsStr(v);
      if (valid.contains(k) && !used.contains(k)) {
        ids.add(k);
        used.add(k);
      }
    }
    if (ids.length < 2) {
      used.removeAll(ids);
      continue;
    }
    var name = jsStr(g['name']).trim();
    if (name.length > 80) name = name.substring(0, 80);
    out.add(Mf582Group(id, name.isEmpty ? 'Group' : name, ids));
  }
  return out;
}

/// Website v583: the MediaFlow system's own goal for a task — "to catch up"
/// (catch everything up: reach the most-consumed, all time) or "to even out"
/// (strictly balanced and linked: reach the average over the balance window).
class Mf583Goal {
  Mf583Goal({required this.kind, required this.name, required this.members, required this.have, required this.target, required this.minutes, required this.units, this.totals = const []});

  /// Website v586: every unit's members and minutes, so the live bar can add
  /// what is in the open log to all of them (your most-consumed included).
  final List<({List<String> members, double total})> totals;
  final String kind; // catchup | even
  final String name;
  final List<String> members;
  final double have, target, minutes;
  final int units;
  bool get catchup => kind == 'catchup';
  String get label => catchup ? 'To catch up' : 'To even out';
  String get verb => catchup ? 'Catching up' : 'Evening out';
}

extension Mf582Systems on Recommender {
  /// Website v583 `mf583GoalFor`: null for the current system.
  Mf583Goal? mf583Goal(Map<String, dynamic>? task) {
    if (task == null || mf582System == 'current') return null;
    final catId = jsStr(task['categoryId']);
    final cat = getCategory(catId);
    if (jsStr(cat['id']).isEmpty) return null;
    final scope = [...schedulerCategories()];
    if (!scope.any((c) => jsStr(c['id']) == jsStr(cat['id']))) scope.add(cat);
    final units = _mf582Units([for (final c in scope) ScoredCategory(c, 1, const [])]);
    _Mf582Unit? u;
    for (final x in units) {
      if (x.members.contains(jsStr(cat['id']))) u = x;
    }
    if (u == null || units.length < 2) return null;
    final ledger = _mf582Ledger();
    final totals = [for (final x in units) ledger.sum(x.members)];
    final have = ledger.sum(u.members);
    final catchup = mf582System == 'catchup';
    final target = catchup ? totals.fold<double>(0, math.max) : totals.fold<double>(0, (a, b) => a + b) / totals.length;
    final minutes = math.max(0.0, target - have);
    final item = jsTruthy(task['libraryId']) ? _libraryItem(jsStr(task['libraryId'])) : null;
    final amount = minutes >= 1 ? (mf582BalancedAmount(cat, item, minutes) ?? 0) : 0;
    return Mf583Goal(
      kind: catchup ? 'catchup' : 'even',
      name: u.group?.name ?? jsStr(cat['name']),
      members: List.of(u.members),
      have: have,
      target: target,
      minutes: minutes,
      units: amount,
      totals: [for (var i = 0; i < units.length; i++) (members: List.of(units[i].members), total: totals[i])],
    );
  }

  /// Website v586: the goal with the open log's minutes (by category) added
  /// to every unit — what the bar shows while you log, before you save.
  static ({double have, double target, double own}) mf586Live(Mf583Goal g, Map<String, double> draftByCategory) {
    double add(List<String> ids) => ids.fold(0.0, (a, id) => a + (draftByCategory[id] ?? 0));
    final own = add(g.members);
    if (g.totals.isEmpty) return (have: g.have + own, target: g.target, own: own);
    final live = [for (final u in g.totals) u.total + add(u.members)];
    final target = g.catchup ? live.fold<double>(0, math.max) : live.fold<double>(0, (a, b) => a + b) / live.length;
    return (have: g.have + own, target: target, own: own);
  }

  /// The v583 `generateTask` wrapper: the goal goes on the task and its reasons.
  void mf583AnnotateTask(Map<String, dynamic> task) {
    final g = mf583Goal(task);
    if (g == null || g.units <= 0) return;
    task['mf583Goal'] = {'kind': g.kind, 'units': g.units, 'minutes': jsRound(g.minutes).toInt()};
    final cat = getCategory(jsStr(task['categoryId']));
    final unit = unitLabel(jsStr(task['unit']).isEmpty ? jsStr(cat['unit']) : jsStr(task['unit']), g.units);
    final reasons = asList(task['reasons']).map(jsStr).where((r) => !RegExp(r'^(To catch up|To even out):').hasMatch(r)).take(3).toList();
    task['reasons'] = [...reasons, '${g.label}: ${g.units} $unit (${mf582Hours(g.minutes)})'];
  }

  String get mf582System {
    final s = jsStr(settings['mf582System']);
    return mf582Systems.contains(s) ? s : 'current';
  }

  int get mf582Blend {
    final n = jsNumOrNull(settings['mf582Blend']);
    return n == null || n.isNaN ? 50 : jsRound(n).clamp(0, 100).toInt();
  }

  int get mf582GoalMinutes {
    final n = jsNumOrNull(settings['mf582BalancedMinutes']);
    return n == null || n.isNaN || n <= 0 ? 45 : jsRound(n).clamp(5, 600).toInt();
  }

  int get mf582CatchupMax {
    final n = jsNumOrNull(settings['mf582CatchupMaxMinutes']);
    return n == null || n.isNaN || n <= 0 ? 120 : jsRound(n).clamp(15, 600).toInt();
  }

  /// Website v587: each system can count from a date (settings.mf587Since:
  /// current, balanced — shared by the linked systems — and catchup).
  String get mf587Group => mf582System == 'current' ? 'current' : (mf582System == 'catchup' ? 'catchup' : 'balanced');
  String mf587Since([String? group]) {
    final d = jsStr(asMap(settings['mf587Since'])?[group ?? mf587Group]);
    return RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(d) ? d : '';
  }

  static int mf587DateMs(String d) {
    final p = d.split('-').map(int.parse).toList();
    return DateTime(p[0], p[1], p[2]).millisecondsSinceEpoch;
  }

  static String mf587DateLabel(String d) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final p = d.split('-').map(int.parse).toList();
    return '${p[2]} ${months[p[1] - 1]} ${p[0]}';
  }

  String get _mf582Window => settings['mf582BalanceWindow'] == null ? '30' : jsStr(settings['mf582BalanceWindow']);

  /// The first moment that counts (0 = all time).
  int get mf587Cutoff {
    final g = mf587Group, d = mf587Since(g);
    if (g == 'balanced') {
      final w = _mf582Window;
      if (w == 'since') return d.isNotEmpty ? mf587DateMs(d) : 0;
      if (w == 'all') return 0;
      return now - (w == '7' ? 7 : 30) * 86400000;
    }
    return d.isNotEmpty ? mf587DateMs(d) : 0;
  }

  String get mf587WindowText {
    final g = mf587Group, d = mf587Since(g);
    if (g == 'balanced' && (_mf582Window == '7' || _mf582Window == '30')) return 'in the last $_mf582Window days';
    if ((g != 'balanced' || _mf582Window == 'since') && d.isNotEmpty) return 'since ${mf587DateLabel(d)}';
    return 'in total';
  }


  List<Mf582Group> get mf582Groups => mf582GroupsOf(settings, categories);

  bool get mf582Active => mf582System != 'current' || mf582Groups.isNotEmpty;

  _Mf582Ledger _mf582Ledger() {
    final cut = mf587Cutoff;
    final minutes = <String, double>{}, last = <String, double>{};
    for (final s in consumptionSessions()) {
      final id = jsStr(s['categoryId']);
      final t = jsNum(s['timestamp']);
      if (t >= cut) minutes[id] = (minutes[id] ?? 0) + math.max(0.0, jsNum(s['minutes']));
      if (t > (last[id] ?? 0)) last[id] = t;
    }
    return _Mf582Ledger(minutes, last);
  }

  List<_Mf582Unit> _mf582Units(List<ScoredCategory> scored) {
    final byCat = <String, Mf582Group>{};
    for (final g in mf582Groups) {
      for (final id in g.categoryIds) {
        byCat[id] = g;
      }
    }
    final units = <String, _Mf582Unit>{};
    for (final row in scored) {
      final id = row.id;
      if (id.isEmpty) continue;
      final g = byCat[id];
      final key = g != null ? 'group:${g.id}' : 'cat:$id';
      units.putIfAbsent(key, () => _Mf582Unit(key, g, g != null ? List.of(g.categoryIds) : [id])).rows.add(row);
    }
    return units.values.toList();
  }

  T _mf582Behind<T>(List<T> list, _Mf582Ledger ledger, Iterable<String> Function(T) idsOf) {
    T? best;
    var bm = 0.0, bl = 0.0;
    for (final x in list) {
      final ids = idsOf(x);
      final m = ledger.sum(ids), l = ledger.latest(ids);
      if (best == null || m < bm - 1e-9 || ((m - bm).abs() <= 1e-9 && l < bl)) {
        best = x;
        bm = m;
        bl = l;
      }
    }
    return best as T;
  }

  ({T pick, double gap}) _mf582WeightedBehind<T>(List<T> list, _Mf582Ledger ledger, Iterable<String> Function(T) idsOf) {
    final totals = [for (final x in list) ledger.sum(idsOf(x))];
    final lead = totals.fold<double>(0, math.max);
    final gaps = [for (final t in totals) lead - t];
    final sum = gaps.fold<double>(0, (a, b) => a + b);
    if (sum < 1) return (pick: _mf582Behind(list, ledger, idsOf), gap: 0);
    var r = random() * sum;
    for (var i = 0; i < list.length; i++) {
      r -= gaps[i];
      if (gaps[i] > 0 && r <= 0) return (pick: list[i], gap: gaps[i]);
    }
    final i = gaps.indexWhere((g) => g > 0);
    return (pick: list[i], gap: gaps[i]);
  }

  List<_Mf582Class>? _mf582Classes(List<_Mf582Unit> units) {
    final prefs = _v480Prefs();
    if (!prefs.enabled || prefs.classes.isEmpty) return null;
    final member = _v480Membership(prefs);
    final classes = <String, _Mf582Class>{};
    for (final u in units) {
      final c = member[u.members.first];
      final key = c != null ? 'class:${c.id}' : 'single:${u.key}';
      final e = classes.putIfAbsent(key, () => _Mf582Class(c, c != null ? List.of(c.categoryIds) : <String>[]));
      e.units.add(u);
      if (c == null) e.ids.addAll(u.members);
    }
    return classes.values.toList();
  }

  ScoredCategory? _mf582BalancedPick(List<ScoredCategory> scored) {
    final ledger = _mf582Ledger();
    final units = _mf582Units(scored);
    if (units.isEmpty) return null;
    var pool = units;
    var className = '';
    final classes = _mf582Classes(units);
    if (classes != null) {
      final chosen = _mf582Behind<_Mf582Class>(classes, ledger, (e) => e.ids);
      pool = chosen.units;
      className = chosen.cls?.name ?? '';
    }
    final unit = _mf582Behind<_Mf582Unit>(pool, ledger, (u) => u.members);
    final row = _mf582Behind<ScoredCategory>(unit.rows, ledger, (r) => [r.id]);
    final mins = jsRound(ledger.sum(unit.members)).toInt();
    final reasons = <({String t, double w})>[
      (t: 'Strictly balanced: furthest behind ($mins min $mf587WindowText)', w: 0),
      if (className.isNotEmpty) (t: 'Class $className is furthest behind', w: 0),
      if (unit.group != null) (t: 'Counts as one with ${unit.group!.name}', w: 0),
    ];
    return ScoredCategory(row.cat, row.score, [...reasons, ...row.reasons].take(3).toList());
  }

  /// Minutes the unit holding [catId] is behind the most-consumed (all time).
  double mf582CatchupGap(String catId) {
    final units = _mf582Units([for (final c in schedulerCategories()) ScoredCategory(c, 1, const [])]);
    final ledger = _mf582Ledger();
    _Mf582Unit? u;
    for (final x in units) {
      if (x.members.contains(catId)) u = x;
    }
    if (u == null) return 0;
    final lead = units.fold<double>(0, (a, x) => math.max(a, ledger.sum(x.members)));
    return math.max(0.0, lead - ledger.sum(u.members));
  }

  /// Catch-up standings for Settings: (name, minutes), most first.
  List<({String name, double minutes})> mf582Standings() {
    final units = _mf582Units([for (final c in schedulerCategories()) ScoredCategory(c, 1, const [])]);
    final ledger = _mf582Ledger();
    final rows = [
      for (final u in units) (name: u.group?.name ?? jsStr(u.rows.first.cat['name']), minutes: ledger.sum(u.members))
    ];
    rows.sort((a, b) => b.minutes.compareTo(a.minutes));
    return rows;
  }

  ScoredCategory? _mf582CatchupPick(List<ScoredCategory> scored) {
    final ledger = _mf582Ledger();
    final units = _mf582Units(scored);
    if (units.isEmpty) return null;
    var pool = units;
    var className = '';
    final classes = _mf582Classes(units);
    if (classes != null) {
      final chosen = _mf582WeightedBehind<_Mf582Class>(classes, ledger, (e) => e.ids).pick;
      pool = chosen.units;
      className = chosen.cls?.name ?? '';
    }
    final unit = _mf582WeightedBehind<_Mf582Unit>(pool, ledger, (u) => u.members).pick;
    final row = _mf582Behind<ScoredCategory>(unit.rows, ledger, (r) => [r.id]);
    final gap = jsRound(mf582CatchupGap(row.id));
    final reasons = <({String t, double w})>[
      (t: gap > 0 ? 'Catching up: ${mf582Hours(gap)} behind your most-consumed' : 'Everything is even: furthest behind goes next', w: 0),
      if (className.isNotEmpty) (t: 'Class $className is behind', w: 0),
      if (unit.group != null) (t: 'Counts as one with ${unit.group!.name}', w: 0),
    ];
    return ScoredCategory(row.cat, row.score, [...reasons, ...row.reasons].take(3).toList());
  }

  double _mf582GroupScore(_Mf582Unit u, List<_Mf582Unit> units) {
    final sessions = consumptionSessions();
    final members = u.members.toSet();
    double weightOf(_Mf582Unit x) {
      final ws = [
        for (final r in x.rows) math.max(.25, jsNum(r.cat['weight']) == 0 || jsNum(r.cat['weight']).isNaN ? 1.0 : jsNum(r.cat['weight']))
      ];
      return ws.fold<double>(0, (a, b) => a + b) / ws.length;
    }

    final weight = weightOf(u);
    var total = units.fold<double>(0, (a, x) => a + weightOf(x));
    if (total == 0) total = 1;
    final desired = math.max(.01, weight / total);
    var wr = 0.0, used = 0.0;
    for (final win in _balanceWindows) {
      final cut = win.days < 0 ? 0 : now - win.days * 86400000;
      var all = 0.0, mine = 0.0;
      for (final x in sessions) {
        if (jsNum(x['timestamp']) < cut) continue;
        final m = math.max(0.0, jsNum(x['minutes']));
        all += m;
        if (members.contains(jsStr(x['categoryId']))) mine += m;
      }
      if (all < win.min) continue;
      wr += math.min(6.0, mine / all / desired) * win.weight;
      used += win.weight;
    }
    final ratio = used > 0 ? wr / used : 1.0;
    final lastTime = sessions.fold<double>(
        0, (t, x) => members.contains(jsStr(x['categoryId'])) ? math.max(t, jsNum(x['timestamp'])) : t);
    final idle = lastTime > 0 ? math.max(0.0, (now - lastTime) / 86400000) : double.infinity;
    final cap = math.max(0.0, _st('neglectCap'));
    final neglect = lastTime == 0 ? cap : math.min(cap, idle * math.max(0.0, _st('neglectRate')));
    final events = logicalEvents();
    final seen = events.take(6).where((e) => u.members.any(e.categoryIds.contains)).length;
    var streak = 0;
    for (final e in events) {
      if (u.members.any(e.categoryIds.contains)) {
        streak++;
      } else {
        break;
      }
    }
    final repeat = seen * _st('repetitionPenalty') + streak * _st('consecutivePenalty');
    final saturation = math.min(70.0, math.max(0.0, ratio - 1) * _st('saturationWeight') * 2.2);
    final balance = math.min(28.0, math.max(0.0, 1 - ratio) * cap * .55);
    final fresh = u.rows.any((r) => jsTruthy(r.cat['seasonal'])) ? _st('seasonalBonus') + _st('seasonalFreshCount') * 4 : 0.0;
    final raw = weight * 8 + neglect + balance + fresh - repeat - saturation;
    final base = math.max(1.5, raw);
    final rnd = _st('randomness').clamp(0, 1).toDouble();
    return math.max(.5, base * (1 + (random() * 2 - 1) * rnd));
  }

  ScoredCategory? _mf582CurrentPick(List<ScoredCategory> scored) {
    if (mf582Groups.isEmpty) return _v480Pick(scored);
    final units = _mf582Units(scored);
    final rows = <ScoredCategory>[];
    final byFirst = <String, _Mf582Unit>{};
    for (final u in units) {
      if (u.group == null || u.rows.isEmpty) {
        rows.addAll(u.rows);
        continue;
      }
      final lead = u.rows.first;
      rows.add(ScoredCategory(lead.cat, _mf582GroupScore(u, units), []));
      byFirst[lead.id] = u;
    }
    final picked = _v480Pick(rows);
    if (picked == null) return null;
    final u = byFirst[picked.id];
    if (u == null) return picked;
    final member = _basePick(u.rows) ?? u.rows.first;
    return ScoredCategory(member.cat, member.score,
        [(t: 'Counts as one with ${u.group!.name}', w: 0.0), ...picked.reasons, ...member.reasons].take(3).toList());
  }

  /// `weightedPick` with v582 systems and groups (v480 classes inside).
  ScoredCategory? mf582Pick(List<ScoredCategory> scored) {
    if (scored.isEmpty || !mf582Active || !scored.every((x) => x.score.isFinite)) return _v480Pick(scored);
    final sys = mf582System;
    if (sys == 'catchup') return _mf582CatchupPick(scored);
    var balanced = sys == 'balanced' || sys == 'linkedB';
    if (sys == 'linkedC') balanced = random() * 100 < mf582Blend;
    return balanced ? _mf582BalancedPick(scored) : _mf582CurrentPick(scored);
  }

  /// The duration goal (or [minutes]) in this title's / category's units.
  int? mf582BalancedAmount(Map<String, dynamic> cat, Map<String, dynamic>? item, [double minutes = 0]) {
    final secs = item != null && titleSecondsPerUnit(item, cat) > 0 ? titleSecondsPerUnit(item, cat) : categorySecondsPerUnit(cat);
    final goal = minutes > 0 ? minutes : mf582GoalMinutes.toDouble();
    if (secs <= 0) return null;
    var n = goal * 60 / secs;
    if (item != null) n = n * unitFactor(item, cat);
    return math.max(1, jsRound(n).toInt());
  }

  /// The v582 `generateTask` wrapper: balanced / linked / catch-up amounts.
  void mf582AdjustTask(Map<String, dynamic> task) {
    final sys = mf582System;
    if (!(sys == 'balanced' || sys == 'linkedA' || sys == 'linkedC' || sys == 'catchup')) return;
    final cat = getCategory(jsStr(task['categoryId']));
    final item = jsTruthy(task['libraryId']) ? _libraryItem(jsStr(task['libraryId'])) : null;
    final gap = sys == 'catchup' ? mf582CatchupGap(jsStr(task['categoryId'])) : 0.0;
    final sessionMinutes = sys == 'catchup'
        ? (gap >= 1 ? math.max(math.min(15.0, gap), math.min(gap, mf582CatchupMax.toDouble())) : mf582GoalMinutes.toDouble())
        : 0.0;
    final amount = mf582BalancedAmount(cat, item, sessionMinutes);
    if (amount == null) return;
    final b = sys == 'linkedC' ? mf582Blend / 100 : 1.0;
    double num(Object? v) {
      final n = jsNum(v);
      return n == 0 || n.isNaN ? 1 : n;
    }

    final low = math.max(1, jsRound((1 - b) * num(task['low']) + b * amount).toInt());
    final high = math.max(low, jsRound((1 - b) * num(task['high']) + b * amount).toInt());
    task['low'] = low;
    task['high'] = high;
    final mid = jsRound((low + high) / 2).toInt();
    task['targetMid'] = mid != 0 ? mid : low;
    final why = sys == 'catchup'
        ? 'Session size: about ${mf582Hours(sessionMinutes)}${gap >= 1 ? ' toward catching up ${mf582Hours(jsRound(gap))}' : ' (everything is even)'}'
        : sys == 'linkedC'
            ? 'Session size blended ${jsRound(b * 100).toInt()}% toward about $mf582GoalMinutes min'
            : 'Session size: about $mf582GoalMinutes min (strictly balanced)';
    final reasons = asList(task['reasons']).map(jsStr).where((r) => !r.startsWith('Session size')).take(3).toList();
    task['reasons'] = [...reasons, why];
    task['mf582System'] = sys;
  }
}
