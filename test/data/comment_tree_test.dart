import 'package:flutter_test/flutter_test.dart';
import 'package:offline_hn/data/api/algolia_json.dart';
import 'package:offline_hn/data/api/models.dart';
import 'package:offline_hn/data/model/comment_tree.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/thread_view.dart';

import '../ids.dart';
import 'fixtures.dart';

RemoteComment _c(int id, [List<RemoteComment> children = const []]) =>
    RemoteComment(id: HnCommentId(id), children: children);

void main() {
  group('flattenComments', () {
    test('is depth-first with the depth of each node', () {
      final flat = flattenComments([
        _c(1, [
          _c(2, [_c(3)]),
          _c(4),
        ]),
        _c(5),
      ]);
      expect(flat.map((f) => f.comment.id.number), [1, 2, 3, 4, 5]);
      expect(flat.map((f) => f.depth), [0, 1, 2, 1, 0]);
      expect(flat.map((f) => f.position), [0, 1, 2, 3, 4]);
    });

    test('flattening the recorded tree keeps every comment once', () {
      final thread = parseItem(fixture('algolia_item.json'))! as RemoteThread;
      final flat = flattenComments(thread.comments);
      expect(flat.length, thread.story.commentCount);
      expect(flat.map((f) => f.comment.id).toSet().length, flat.length);
      for (final entry in flat.where((f) => f.depth > 0)) {
        final parent = flat[entry.position - 1];
        expect(entry.depth, lessThanOrEqualTo(parent.depth + 1));
      }
    });
  });

  group('visibleEntries', () {
    final flat = flattenComments([
      _c(1, [
        _c(2, [_c(3)]),
        _c(4),
      ]),
      _c(5, [_c(6)]),
    ]);

    List<int> visible(Set<int> collapsed) => visibleEntries(
      flat,
      collapsed: hnComments(collapsed),
      idOf: (f) => f.comment.id,
      depthOf: (f) => f.depth,
    ).map((f) => f.comment.id.number).toList();

    test('nothing collapsed shows everything', () {
      expect(visible({}), [1, 2, 3, 4, 5, 6]);
    });

    test('collapsing hides the subtree but not the node or its siblings', () {
      expect(visible({2}), [1, 2, 4, 5, 6]);
      expect(visible({1}), [1, 5, 6]);
    });

    test('collapsed inside a collapsed subtree changes nothing extra', () {
      expect(visible({1, 2}), [1, 5, 6]);
    });

    test('collapsing the last top-level comment hides only its children', () {
      expect(visible({5}), [1, 2, 3, 4, 5]);
    });
  });

  group('collapsedAbove', () {
    const parents = {1: null, 2: 1, 3: 2, 4: 1};
    Set<int> above(int id, Set<int> collapsed) => collapsedAbove(
      HnCommentId(id),
      hnComments(collapsed),
      parentOf: (id) => switch (parents[id.number]) {
        final parent? => HnCommentId(parent),
        null => null,
      },
    ).map((id) => id.number).toSet();

    test('names every collapsed ancestor, not the comment itself', () {
      expect(above(3, {1, 2, 3}), {1, 2});
      expect(above(3, {1}), {1});
    });

    test('collapsed comments off the path do not count', () {
      expect(above(3, {4}), isEmpty);
      expect(above(1, {1}), isEmpty);
    });

    test('opening what it names makes the comment visible', () {
      final flat = flattenComments([
        _c(1, [
          _c(2, [_c(3)]),
        ]),
      ]);
      final collapsed = {1, 2};
      collapsed.removeAll(above(3, collapsed));
      expect(
        visibleEntries(
          flat,
          collapsed: hnComments(collapsed),
          idOf: (f) => f.comment.id,
          depthOf: (f) => f.depth,
        ).map((f) => f.comment.id.number),
        contains(3),
      );
    });
  });

  group('countNewComments', () {
    final seen = DateTime.utc(2026, 10, 10, 12);

    test('counts comments strictly after the marker', () {
      expect(
        countNewComments([
          seen.subtract(const Duration(minutes: 1)),
          seen,
          seen.add(const Duration(minutes: 1)),
          null,
        ], seen),
        1,
      );
    });

    test('a thread never opened has no new comments to flag', () {
      expect(countNewComments([seen], null), 0);
    });
  });

  group('orderTopLevel', () {
    RemoteComment root(int id) => RemoteComment(id: HnCommentId(id));

    test('follows HN order and keeps replies with their comment', () {
      final ordered = orderTopLevel(
        [
          RemoteComment(id: const HnCommentId(1), children: [root(10)]),
          root(2),
          root(3),
        ],
        [const HnCommentId(3), const HnCommentId(1), const HnCommentId(2)],
      );
      expect([for (final c in ordered) c.id.number], [3, 1, 2]);
      expect(ordered[1].children.single.id.number, 10);
    });

    test('comments HN does not list follow in their own order', () {
      final ordered = orderTopLevel(
        [root(1), root(2), root(3), root(4)],
        [const HnCommentId(3), const HnCommentId(1)],
      );
      expect([for (final c in ordered) c.id.number], [3, 1, 2, 4]);
    });

    test('without a ranking the order is untouched', () {
      final ordered = orderTopLevel([root(5), root(4)], const []);
      expect([for (final c in ordered) c.id.number], [5, 4]);
    });

    test('ids HN lists that are gone are ignored', () {
      final ordered = orderTopLevel(
        [root(1), root(2)],
        [
          const HnCommentId(9),
          const HnCommentId(2),
          const HnCommentId(8),
          const HnCommentId(1),
        ],
      );
      expect([for (final c in ordered) c.id.number], [2, 1]);
    });

    test('the flattened position is the HN rank', () {
      final flat = flattenComments(
        orderTopLevel(
          [
            RemoteComment(id: const HnCommentId(1), children: [root(10)]),
            root(2),
          ],
          [const HnCommentId(2), const HnCommentId(1)],
        ),
      );
      expect([for (final f in flat) f.comment.id.number], [2, 1, 10]);
      expect([for (final f in flat) f.position], [0, 1, 2]);
    });
  });
}
