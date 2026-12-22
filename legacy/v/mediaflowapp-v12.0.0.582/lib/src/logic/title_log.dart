// 12.0.0 (website v582): logging from a title's page.
//
// A title's page logs it on the spot (the same save as Log any title), or adds
// it to Logging: to the open Logging form when there is one (the website's
// `v378QuickAdd`, then the amount, season or part), else to the Batch Log draft
// (Log any title) shared with the website. Seasons and parts are supported.

import 'dart:math' as math;

import '../state/models.dart';
import '../util/js.dart';
import 'log_draft.dart';
import 'log_engine.dart';
import 'resume.dart';
import 'title_parts.dart';

/// What was chosen on the title's page.
class TitleLogChoice {
  const TitleLogChoice({this.amount = 1, this.seasonId, this.partId, this.reached, this.minutes});

  /// Units to add (Quick), in the title's (or part's) unit.
  final double amount;

  /// A season to log in (titles with seasons): the amount is added to that
  /// season's progress.
  final String? seasonId;

  /// A part to log (titles logged by parts).
  final String? partId;

  /// Advanced: the progress reached instead of an amount.
  final double? reached;

  /// Advanced: minutes typed by hand.
  final double? minutes;
}

/// The season a title's next units belong to: the first not finished.
Map<String, dynamic>? currentSeason(Map<String, dynamic> item) {
  final seasons = LogDraftEditor.seasonsOf(item);
  for (final s in seasons) {
    if (!(jsNum(s['total']) > 0) || jsNum(s['progress']) < jsNum(s['total'])) return s;
  }
  return seasons.isEmpty ? null : seasons.last;
}

/// The log entry for [choice].
LogEntry titleLogEntry(Map<String, dynamic> item, TitleLogChoice choice) {
  final id = jsStr(item['id']);
  final minutes = choice.minutes != null && choice.minutes! > 0 ? choice.minutes : null;
  if (isByParts(item)) {
    final part = (choice.partId == null ? null : titlePart(item, choice.partId!)) ?? defaultPart(item);
    if (part != null) return LogEntry(libraryId: id, parts: [PartMove(jsStr(part['id']), math.max(0, choice.amount))], minutes: minutes);
  }
  if (choice.reached != null) return LogEntry(libraryId: id, reached: choice.reached, minutes: minutes);
  final repeat = jsStr(item['status']) == 'completed';
  final season = choice.seasonId == null || repeat
      ? null
      : LogDraftEditor.seasonsOf(item).where((s) => jsStr(s['id']) == choice.seasonId).firstOrNull;
  if (season != null) {
    final end = LogDraftEditor.seasonGlobalEnd(item, jsStr(season['id']), jsNum(season['progress']) + choice.amount);
    if (end > LogDraftEditor.startProgress(item)) return LogEntry(libraryId: id, reached: end, minutes: minutes);
  }
  return LogEntry(libraryId: id, amount: math.max(0, choice.amount), minutes: minutes);
}

/// Adds the title to the open Logging form. Returns the new logging section,
/// or an error message (as a String) — null when no form is open.
Object? addToLoggingForm(Map<String, dynamic> state, Map<String, dynamic> item, TitleLogChoice choice, int now) {
  final logging = readLogging(state);
  final task = asMap(logging?['currentTask']);
  if (logging == null || logging['active'] != true || task == null) return null;
  final ed = LogDraftEditor(
    state: state,
    task: jsonClone(task) as Map<String, dynamic>,
    logDraft: jsonClone(asMap(logging['logDraft']) ?? <String, dynamic>{}) as Map<String, dynamic>,
    entryDraft: jsonClone(asMap(logging['entryDraft']) ?? <String, dynamic>{'title': '', 'qty': 1}) as Map<String, dynamic>,
    clock: () => now,
  );
  final id = jsStr(item['id']);
  final err = ed.quickAdd(id);
  if (err != null) return err;
  final index = ed.entries.length - 1;
  final e = ed.entries[index];
  final repeat = e['isRepeat'] == true;
  final part = isByParts(item) ? ((choice.partId == null ? null : titlePart(item, choice.partId!)) ?? defaultPart(item)) : null;
  if (ed.itemized) {
    if (part != null && !repeat) {
      ed.setAdvPartUnits(index, jsStr(part['id']), math.max(0, choice.amount));
    } else if (part == null) {
      // Advanced (per unit): the next units, in the chosen season.
      if (choice.seasonId != null && LogDraftEditor.seasonsOf(item).any((x) => jsStr(x['id']) == choice.seasonId)) {
        ed.selectSeason(index, choice.seasonId!);
      }
      for (var n = 0; n < choice.amount.floor() && n < 2000; n++) {
        if (ed.addUnit(index) != null) break;
      }
    }
  } else if (part != null) {
    final reachedMode = ed.mode == 'progress' && !repeat;
    ed.setPartAt(index, jsStr(part['id']), reachedMode ? jsNum(part['progress']) + choice.amount : choice.amount);
  } else {
    final entry = titleLogEntry(item, choice);
    if (ed.mode == 'progress' && !repeat) {
      ed.setEntryEnd(index, entry.reached ?? LogDraftEditor.startProgress(item) + choice.amount);
    } else {
      final qty = entry.reached != null ? entry.reached! - LogDraftEditor.startProgress(item) : choice.amount;
      ed.setEntryQty(index, qty);
    }
  }
  if (choice.minutes != null && choice.minutes! > 0) e['minutes'] = jsOut(choice.minutes!);
  e['v379QuickCollapsed'] = false;
  e['v369Collapsed'] = false;
  ed.logDraft['v379HideAddedTitles'] = false;
  return activeLogging(
    task: ed.task,
    logDraft: ed.logDraft,
    entryDraft: ed.entryDraft,
    modifiedAt: math.max(now, jsNum(logging['modifiedAt']).toInt() + 1),
    ui: logging['ui'],
  );
}

/// Adds (or replaces) the title's row in the Batch Log draft (Log any title).
Map<String, dynamic> addToBatchDraft(Map<String, dynamic>? section, LibraryTitle title, Category cat, LogEntry entry, int now,
    {bool reachedMode = false}) {
  final draft = Map<String, dynamic>.of(asMap(section?['draft']) ?? const <String, dynamic>{});
  final p = previewEntry(title, cat, entry);
  final rows = [
    for (final r in asList(draft['rows']).map(asMap).whereType<Map<String, dynamic>>())
      if (jsStr(r['libraryId']) != title.id) r,
    {
      'libraryId': title.id,
      'query': title.mainTitle,
      'qty': jsOut(p.qty),
      'minutes': jsOut(p.minutes),
      'v179StartProgress': jsOut(p.start),
      'v179EndProgress': jsOut(p.end),
      if (entry.parts.isNotEmpty) 'mf577Parts': [for (final m in entry.parts) m.toJson()],
      if (entry.minutes != null) 'mf577MinutesManual': true,
    },
  ];
  final prev = jsNum(section?['modifiedAt']).toInt();
  return {
    'draft': {
      ...draft,
      'rows': rows,
      'note': jsStr(draft['note']),
      'date': jsStr(draft['date']).isEmpty ? _isoDay(DateTime.fromMillisecondsSinceEpoch(now)) : jsStr(draft['date']),
      'v179Mode': draft['v179Mode'] ?? (reachedMode || entry.reached != null ? 'progress' : 'amount'),
    },
    'modifiedAt': math.max(now, prev + 1),
  };
}

String _isoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
