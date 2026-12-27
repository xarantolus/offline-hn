import 'package:flutter_test/flutter_test.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/pages/thread/thread_pager.dart';

import '../ids.dart';

void main() {
  test('starts on the opened story, keeping the list order', () {
    final start = pagerFor([
      const HnStoryId(5),
      const HnStoryId(9),
      const HnStoryId(2),
      const HnStoryId(7),
    ], const HnStoryId(2));
    expect(numbersOf(start.ids), [5, 9, 2, 7]);
    expect(start.index, 2);
  });

  test('a story missing from the list opens alone', () {
    final start = pagerFor([
      const HnStoryId(5),
      const HnStoryId(9),
    ], const HnStoryId(3));
    expect(numbersOf(start.ids), [3]);
    expect(start.index, 0);
  });
}
