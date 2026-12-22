// 12.0.0 (website v582): a Personal Order Collection keeps recommending its
// first unfinished title (in the Collection's order) even after it was logged
// once ("traversed"); only completed titles are passed over.

import 'package:flutter_test/flutter_test.dart';
import 'package:mediaflow/src/logic/recommend.dart';

Map<String, dynamic> state({List<String> traversed = const []}) => <String, dynamic>{
      'categories': [
        {'id': 'anime', 'name': 'Anime', 'unit': 'episodes', 'enabled': true},
      ],
      'library': [
        {'id': 'one', 'title': 'Part One', 'categoryId': 'anime', 'status': 'active', 'progress': 5, 'total': 24},
        {'id': 'two', 'title': 'Part Two', 'categoryId': 'anime', 'status': 'planned', 'progress': 0, 'total': 12},
        {'id': 'done', 'title': 'Done', 'categoryId': 'anime', 'status': 'completed', 'progress': 12, 'total': 12},
      ],
      'collections': [
        {'id': 'col', 'title': 'Franchise', 'titleIds': ['done', 'one', 'two'], 'order': ['done', 'one', 'two']},
      ],
      'sessions': <dynamic>[],
      'settings': <String, dynamic>{'prioritizePersonalOrder': true},
      'orderPlan': <String, dynamic>{
        'titleIds': <dynamic>[],
        'collectionAssignments': <dynamic>[
          <String, dynamic>{'id': 'a1', 'collectionId': 'col', 'categoryId': 'anime', 'categoryRule': 'match', 'completedRule': 'skip', 'traversedTitleIds': <dynamic>[...traversed], 'createdAt': 1},
        ],
      },
    };

void main() {
  test('the first unfinished title is recommended', () {
    final r = Recommender(state(), now: 0);
    expect(r.recommendationSequence('anime').map((i) => i['id']), ['one', 'two']);
  });

  test('logged once (traversed) but still in progress: it keeps its turn', () {
    final r = Recommender(state(traversed: ['one']), now: 0);
    expect(r.recommendationSequence('anime').first['id'], 'one');
    expect(r.pickLibraryTitle(r.categories.first)!['id'], 'one');
  });

  test('a completed traversed title is passed over, even with Include completed', () {
    final s = state(traversed: ['done']);
    ((s['orderPlan'] as Map)['collectionAssignments'] as List).first['completedRule'] = 'include';
    final r = Recommender(s, now: 0);
    expect(r.recommendationSequence('anime').map((i) => i['id']), ['one', 'two']);
  });
}
