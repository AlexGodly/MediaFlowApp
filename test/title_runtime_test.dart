// 12.0.0 (website v582): Edit title saves a runtime without an own unit (or a
// unit without a runtime), and Logging uses the title's runtime for minutes.

import 'package:flutter_test/flutter_test.dart';
import 'package:mediaflow/src/logic/log_draft.dart';
import 'package:mediaflow/src/logic/title_names.dart';
import 'package:mediaflow/src/logic/title_units.dart';

void main() {
  test('runtime alone and unit alone are saved', () {
    final item = <String, dynamic>{'id': 't', 'title': 'Short show'};
    expect(TitleExtras(seconds: 720).writeTo(item, const [], 1), isTrue);
    expect(item['mf565SecondsPerUnit'], 720);
    expect(item.containsKey('mf565Unit'), isFalse);
    final other = <String, dynamic>{'id': 'u'};
    TitleExtras(unit: 'chapters').writeTo(other, const [], 1);
    expect(other['mf565Unit'], 'chapters');
    expect(other.containsKey('mf565SecondsPerUnit'), isFalse);
  });

  test('the runtime is used for minutes; amounts still count 1 for 1', () {
    final cat = {'id': 'tv', 'unit': 'episodes', 'minutesPerUnit': 24};
    final item = {'id': 't', 'categoryId': 'tv', 'mf565SecondsPerUnit': 720};
    expect(titleSecondsPerUnit(item, cat), 720);
    expect(ownRuntimeSeconds(item), 720);
    expect(unitFactor(item, cat), 1);
    final ed = LogDraftEditor(
      state: {
        'categories': [cat],
        'library': [
          {...item, 'title': 'Short show', 'status': 'active', 'progress': 0},
        ],
        'sessions': <dynamic>[],
        'settings': <String, dynamic>{},
      },
      task: {'categoryId': 'tv', 'targetMid': 3},
      logDraft: {'v369Interface': 'quick', 'v179Mode': 'amount', 'entries': <dynamic>[]},
      entryDraft: {},
    );
    ed.quickAdd('t');
    ed.setEntryQty(0, 3);
    expect(ed.logDraft['minutes'], 36);
    expect(ed.defaultSeconds(item), 720);
  });
}
