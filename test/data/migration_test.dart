import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_hn/data/db/database.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/sync_target.dart';
import 'package:offline_hn/data/repository/story_repository.dart';
import 'package:offline_hn/data/repository/thread_state_repository.dart';

/// What the last release with numbers for ids left on a phone.
const _rows = [
  "INSERT INTO stories (id, title, url, domain, first_seen, last_seen, read, "
      "saved, saved_at, comments_fetched_at) VALUES "
      "(8863, 'My YC app: Dropbox', 'https://example.com/a', 'example.com', "
      "1000, 2000, 1, 1, 1500, 1600), "
      "(9000, 'Zebra crossing', NULL, NULL, 1000, 2000, 0, 0, NULL, NULL)",
  "INSERT INTO comments (id, story_id, parent_id, html, position, depth) "
      "VALUES (8900, 8863, 8863, 'top', 0, 0), (8901, 8863, 8900, 'reply', 1, 1)",
  "INSERT INTO feed_snapshots (fetch_id, feed_kind, story_id, rank, "
      "fetched_at) VALUES (1, 'top', 8863, 0, 1000)",
  "INSERT INTO page_copies (story_id, kind, relative_path, bytes, "
      "captured_at, status) VALUES (8863, 'mhtml', 'pages/8863.mhtml', 5, "
      "1000, 'ok')",
  "INSERT INTO link_copies (id, url) VALUES (4, 'https://example.com/b')",
  'INSERT INTO link_references (story_id, link_id) VALUES (8863, 4)',
  "INSERT INTO thread_states (story_id, last_opened_at, collapsed_ids) "
      "VALUES (8863, 1000, '8900,8901'), (9000, 1000, '')",
  "INSERT INTO sync_items (run_id, kind, story_id) VALUES "
      "(1, 'comments', 8863), (1, 'page', 8863), (1, 'link', 4)",
];

void main() {
  const dropbox = HnStoryId(8863);
  late AppDatabase db;
  late StoryRepository stories;

  setUp(() {
    final schema = File('test/fixtures/schema_v9.sql').readAsStringSync();
    db = AppDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          raw.execute(schema);
          for (final row in _rows) {
            raw.execute(row);
          }
          raw.userVersion = 9;
        },
      ),
    );
    stories = StoryRepository(db);
  });
  tearDown(() => db.close());

  test(
    'stories keep their bookmark, read mark and place in the feed',
    () async {
      final story = (await stories.story(dropbox))!;
      expect(story.title, 'My YC app: Dropbox');
      expect((story.read, story.saved), (true, true));
      expect(story.savedAt!.millisecondsSinceEpoch, 1500 * 1000);
      expect(story.commentsFetchedCount, isNull);
      final ranked = await stories.latestRankings([HnFeed.top]);
      expect(ranked[HnFeed.top]!.single.id, dropbox);
    },
  );

  test('comments keep their thread, and only replies have a parent', () async {
    final comments = await stories.watchComments(dropbox).first;
    expect(
      [for (final c in comments) c.id],
      const [HnCommentId(8900), HnCommentId(8901)],
    );
    expect(
      [for (final c in comments) c.parentId],
      const [null, HnCommentId(8900)],
    );
  });

  test('saved pages and links stay with their story', () async {
    final page = await db.select(db.pageCopies).getSingle();
    expect((page.storyId, page.relativePath), (dropbox, 'pages/8863.mhtml'));
    final link = await db.select(db.linkReferences).getSingle();
    expect((link.storyId, link.linkId), (dropbox, 4));
  });

  test('collapsed comments stay collapsed', () async {
    final states = await db.select(db.threadStates).get();
    expect(
      {for (final s in states) s.storyId: s.collapsed},
      {
        dropbox: {const HnCommentId(8900), const HnCommentId(8901)},
        const HnStoryId(9000): <CommentId>{},
      },
    );
  });

  test('an update that was cut off still knows what is left', () async {
    final items = await db.select(db.syncItems).get();
    expect(
      {for (final i in items) SyncTarget.fromStored(i.kind, i.target)},
      {
        const ThreadTarget(dropbox),
        const PageTarget(dropbox),
        const LinkTarget(4),
      },
    );
  });

  test('search finds old stories and follows changes', () async {
    Future<List<StoryId>> found(String query) async => [
      for (final e in await stories.watchSearch(query).first) e.story.id,
    ];
    expect(await found('dropbox'), [dropbox]);
    await (db.update(db.stories)..where((s) => s.id.equalsValue(dropbox)))
        .write(const StoriesCompanion(title: Value('Giraffe')));
    expect(await found('giraffe'), [dropbox]);
    expect(await found('dropbox'), isEmpty);
  });

  test('deleting a story still takes what belongs to it', () async {
    await (db.delete(db.stories)..where((s) => s.id.equalsValue(dropbox))).go();
    expect(await db.select(db.comments).get(), isEmpty);
    expect(await db.select(db.pageCopies).get(), isEmpty);
    expect(await db.select(db.linkReferences).get(), isEmpty);
  });
}
