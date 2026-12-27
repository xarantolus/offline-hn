import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_hn/data/api/algolia_json.dart';
import 'package:offline_hn/data/api/models.dart';
import 'package:offline_hn/data/db/database.dart';
import 'package:offline_hn/data/model/daily_time.dart';
import 'package:offline_hn/data/model/discussion_link.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/filter_list_status.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/local_day.dart';
import 'package:offline_hn/data/model/page_enums.dart';
import 'package:offline_hn/data/model/settings.dart';
import 'package:offline_hn/data/model/sync_enums.dart';
import 'package:offline_hn/data/model/sync_target.dart';
import 'package:offline_hn/data/model/viewer_kind.dart';
import 'package:offline_hn/data/policy/day_grouping.dart';
import 'package:offline_hn/data/prune_service.dart';
import 'package:offline_hn/data/repository/link_repository.dart';
import 'package:offline_hn/data/repository/overview_repository.dart';
import 'package:offline_hn/data/repository/page_repository.dart';
import 'package:offline_hn/data/repository/retention_repository.dart';
import 'package:offline_hn/data/repository/settings_store.dart';
import 'package:offline_hn/data/repository/story_repository.dart';
import 'package:offline_hn/data/repository/sync_repository.dart';
import 'package:offline_hn/data/repository/thread_state_repository.dart';
import 'package:page_capture/filters.dart';

import '../ids.dart';
import 'fixtures.dart';

Duration _utc(DateTime utc) => Duration.zero;

RemoteStory _story(int id, {String? title, int? points, Uri? url}) =>
    RemoteStory(
      id: HnStoryId(id),
      title: title ?? 'Story $id',
      points: points,
      url: url ?? Uri.parse('https://www.example.com/$id'),
    );

void main() {
  late AppDatabase db;
  late StoryRepository stories;
  late PageRepository pages;
  final t0 = DateTime.utc(2026, 10, 10, 6);

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    stories = StoryRepository(db);
    pages = PageRepository(db);
  });
  tearDown(() => db.close());

  group('stories', () {
    test('an update keeps the user flags and first sighting', () async {
      await stories.upsertStories([_story(1, points: 10)], t0);
      await stories.setSaved(const HnStoryId(1), value: true);
      await stories.setRead(const HnStoryId(1), value: true);
      final later = t0.add(const Duration(hours: 5));
      await stories.upsertStories([_story(1, points: 99)], later);

      final row = (await stories.watchStory(const HnStoryId(1)).first)!;
      expect(row.points, 99);
      expect(row.saved, isTrue);
      expect(row.read, isTrue);
      expect(row.firstSeen.toUtc(), t0);
      expect(row.lastSeen.toUtc(), later);
      expect(row.domain, 'example.com');
    });

    test(
      'saved stories list the latest bookmark first and drop removed ones',
      () async {
        await stories.upsertStories([_story(1), _story(2), _story(3)], t0);
        await stories.setSaved(
          const HnStoryId(2),
          value: true,
          now: t0.add(const Duration(hours: 1)),
        );
        await stories.setSaved(
          const HnStoryId(1),
          value: true,
          now: t0.add(const Duration(hours: 2)),
        );
        await stories.setSaved(
          const HnStoryId(3),
          value: true,
          now: t0.add(const Duration(hours: 3)),
        );
        await stories.setSaved(const HnStoryId(3), value: false);

        final saved = await stories.watchSaved().first;
        expect([for (final e in saved) e.story.id.number], [1, 2]);
      },
    );

    test(
      'a bookmark without a time sorts by when the story was first seen',
      () async {
        await stories.upsertStories([_story(1)], t0);
        await stories.upsertStories([
          _story(2),
        ], t0.add(const Duration(days: 1)));
        await stories.setSaved(const HnStoryId(1), value: true);
        await stories.setSaved(const HnStoryId(2), value: true);
        await (db.update(db.stories)
              ..where((s) => s.id.equalsValue(const HnStoryId(1))))
            .write(const StoriesCompanion(savedAt: Value(null)));
        await (db.update(db.stories)
              ..where((s) => s.id.equalsValue(const HnStoryId(2))))
            .write(const StoriesCompanion(savedAt: Value(null)));

        final saved = await stories.watchSaved().first;
        expect([for (final e in saved) e.story.id.number], [2, 1]);
      },
    );

    test('a hidden story is not listed as saved', () async {
      await stories.upsertStories([_story(1)], t0);
      await stories.setSaved(const HnStoryId(1), value: true);
      await stories.setHidden(const HnStoryId(1), value: true);
      expect(await stories.watchSaved().first, isEmpty);
    });

    test('a story without a title is not stored', () async {
      await stories.upsertStories([const RemoteStory(id: HnStoryId(5))], t0);
      expect(await stories.watchStory(const HnStoryId(5)).first, isNull);
    });

    test('missing counts in a later fetch do not erase known ones', () async {
      await stories.upsertStories([
        const RemoteStory(
          id: HnStoryId(1),
          title: 't',
          points: 5,
          commentCount: 7,
        ),
      ], t0);
      await stories.upsertStories([
        const RemoteStory(id: HnStoryId(1), title: 't'),
      ], t0);
      final row = (await stories.watchStory(const HnStoryId(1)).first)!;
      expect(row.points, 5);
      expect(row.commentCount, 7);
    });
  });

  group('feed by day', () {
    final day = dayBoundsUtc(const LocalDay(2026, 10, 10), offsetAt: _utc);

    test('orders by the best rank reached that day', () async {
      await stories.upsertStories([_story(1), _story(2), _story(3)], t0);
      await stories.recordSnapshot(HnFeed.top, [
        const HnStoryId(1),
        const HnStoryId(2),
        const HnStoryId(3),
      ], t0);
      await stories.recordSnapshot(HnFeed.top, [
        const HnStoryId(3),
        const HnStoryId(1),
        const HnStoryId(2),
      ], t0.add(const Duration(hours: 2)));

      final feed = await stories.watchFeeds([HnFeed.top], day).first;
      expect(feed.map((e) => e.story.id.number), [1, 3, 2]);
      expect(feed.map((e) => e.bestRank), [1, 1, 2]);
    });

    test('only the asked feed and the asked day show', () async {
      await stories.upsertStories([_story(1), _story(2), _story(3)], t0);
      await stories.recordSnapshot(HnFeed.top, [const HnStoryId(1)], t0);
      await stories.recordSnapshot(HnFeed.ask, [const HnStoryId(2)], t0);
      await stories.recordSnapshot(HnFeed.top, [
        const HnStoryId(3),
      ], t0.subtract(const Duration(days: 1)));

      final feed = await stories.watchFeeds([HnFeed.top], day).first;
      expect(feed.map((e) => e.story.id.number), [1]);
    });

    test('hidden stories are left out and pages ride along', () async {
      await stories.upsertStories([_story(1), _story(2)], t0);
      await stories.recordSnapshot(HnFeed.top, [
        const HnStoryId(1),
        const HnStoryId(2),
      ], t0);
      await stories.setHidden(const HnStoryId(2), value: true);
      await pages.recordCaptured(
        storyId: const HnStoryId(1),
        kind: PageKind.mhtml,
        relativePath: 'p/1.mhtml',
        bytes: 10,
        now: t0,
      );

      final feed = await stories.watchFeeds([HnFeed.top], day).first;
      expect(feed.map((e) => e.story.id.number), [1]);
      expect(feed.single.page!.bytes, 10);
    });

    test('the stream updates when a snapshot lands', () async {
      await stories.upsertStories([_story(1)], t0);
      final emissions = stories
          .watchFeeds([HnFeed.top], day)
          .map((f) => f.length);
      final expectation = expectLater(emissions, emitsInOrder([0, 1]));
      await Future<void>.delayed(Duration.zero);
      await stories.recordSnapshot(HnFeed.top, [const HnStoryId(1)], t0);
      await expectation;
    });

    test('a rewrite that changes nothing shown is not emitted', () async {
      await stories.upsertStories([_story(1, points: 1)], t0);
      await stories.recordSnapshot(HnFeed.top, [const HnStoryId(1)], t0);
      final points = stories
          .watchFeeds([HnFeed.top], day)
          .map((f) => f.single.story.points);
      final expectation = expectLater(points, emitsInOrder([1, 2]));
      await Future<void>.delayed(Duration.zero);
      await stories.upsertStories([
        _story(1, points: 1),
      ], t0.add(const Duration(minutes: 1)));
      await Future<void>.delayed(const Duration(seconds: 1));
      await stories.upsertStories([
        _story(1, points: 2),
      ], t0.add(const Duration(minutes: 2)));
      await expectation;
    });

    test('the newest fetch is the latest snapshot, null for none', () async {
      expect(await stories.watchNewestFetch().first, isNull);
      await stories.upsertStories([_story(1)], t0);
      await stories.recordSnapshot(HnFeed.top, [
        const HnStoryId(1),
      ], DateTime.utc(2026, 10, 8));
      await stories.recordSnapshot(HnFeed.ask, [
        const HnStoryId(1),
      ], DateTime.utc(2026, 10, 9));
      expect(
        (await stories.watchNewestFetch().first)!.toUtc(),
        DateTime.utc(2026, 10, 9),
      );
    });

    test('stored days come from snapshots in the given offset', () async {
      await stories.upsertStories([_story(1)], t0);
      await stories.recordSnapshot(HnFeed.top, [
        const HnStoryId(1),
      ], DateTime.utc(2026, 10, 10, 23));
      await stories.recordSnapshot(HnFeed.top, [
        const HnStoryId(1),
      ], DateTime.utc(2026, 10, 8, 12));
      await stories.recordSnapshot(HnFeed.ask, [
        const HnStoryId(1),
      ], DateTime.utc(2026, 10, 1, 12));

      expect(
        await stories.watchStoredDays([HnFeed.top], offsetAt: _utc).first,
        [const LocalDay(2026, 10, 10), const LocalDay(2026, 10, 8)],
      );
      expect(
        await stories.watchStoredDays([
          HnFeed.top,
        ], offsetAt: (_) => const Duration(hours: 9)).first,
        [const LocalDay(2026, 10, 11), const LocalDay(2026, 10, 8)],
      );
    });
  });

  group('a ranking waiting for its comments', () {
    final day = dayBoundsUtc(const LocalDay(2026, 10, 10), offsetAt: _utc);

    Future<List<int>> shown(FeedKind kind) async => [
      for (final e in await stories.watchFeeds([kind], day).first)
        e.story.id.number,
    ];

    setUp(() async {
      await stories.upsertStories([_story(1), _story(2), _story(3)], t0);
      await stories.recordSnapshot(HnFeed.top, [const HnStoryId(1)], t0);
    });

    test('is not in the feed, the days or the newest fetch', () async {
      await stories.recordSnapshot(
        HnFeed.top,
        [const HnStoryId(2), const HnStoryId(3)],
        t0.add(const Duration(days: 1)),
        staged: true,
      );

      expect(await shown(HnFeed.top), [1]);
      expect(
        await stories.watchStoredDays([HnFeed.top], offsetAt: _utc).first,
        [const LocalDay(2026, 10, 10)],
      );
      expect((await stories.watchNewestFetch().first)!.toUtc(), t0);
    });

    test('publishing shows all of it at once, for that feed only', () async {
      await stories.recordSnapshot(
        HnFeed.top,
        [const HnStoryId(2), const HnStoryId(3)],
        t0,
        staged: true,
      );
      await stories.recordSnapshot(
        HnFeed.ask,
        [const HnStoryId(3)],
        t0,
        staged: true,
      );

      await stories.publishRanking(HnFeed.top);

      expect(await shown(HnFeed.top), [1, 2, 3]);
      expect(await shown(HnFeed.ask), isEmpty);
    });

    test('a run reads it back only when asked for the staged one', () async {
      await stories.recordSnapshot(
        HnFeed.top,
        [const HnStoryId(3), const HnStoryId(2)],
        t0,
        staged: true,
      );

      Future<List<int>> ids({required bool staged}) async => [
        for (final s in (await stories.latestRankings([
          HnFeed.top,
        ], staged: staged))[HnFeed.top]!)
          s.id.number,
      ];
      expect(await ids(staged: false), [1]);
      expect(await ids(staged: true), [3, 2]);
    });

    test('discarding removes staged rankings and keeps published', () async {
      await stories.recordSnapshot(
        HnFeed.top,
        [const HnStoryId(2)],
        t0,
        staged: true,
      );
      await stories.discardStaged();
      await stories.publishRanking(HnFeed.top);

      expect(await shown(HnFeed.top), [1]);
    });

    test('its stories stay out of search until published', () async {
      await stories.upsertStories([
        _story(4, title: 'Zebra crossing'),
        _story(5, title: 'Zebra herd'),
      ], t0);
      await stories.recordSnapshot(
        HnFeed.top,
        [const HnStoryId(4), const HnStoryId(5)],
        t0,
        staged: true,
      );
      await stories.setSaved(const HnStoryId(5), value: true);

      Future<List<int>> found() async => [
        for (final e in await stories.watchSearch('zebra').first)
          e.story.id.number,
      ];
      expect(await found(), [5], reason: 'a bookmark is never hidden');

      await stories.publishRanking(HnFeed.top);
      expect((await found())..sort(), [4, 5]);
    });

    test('a story that was already published stays searchable', () async {
      await stories.recordSnapshot(
        HnFeed.top,
        [const HnStoryId(1)],
        t0,
        staged: true,
      );
      final found = await stories.watchSearch('Story 1').first;
      expect([for (final e in found) e.story.id.number], contains(1));
    });

    test('the overview counts only what is published', () async {
      await stories.recordSnapshot(
        HnFeed.top,
        [const HnStoryId(2), const HnStoryId(3)],
        t0,
        staged: true,
      );
      final overview = OverviewRepository(db);

      var store = await overview.watchStore().first;
      expect(store.stories, 1);
      expect(store.waitingStories, 2);
      expect(store.perFeed[HnFeed.top], 1);

      await stories.publishRanking(HnFeed.top);
      store = await overview.watchStore().first;
      expect(store.stories, 3);
      expect(store.waitingStories, 0);
      expect(store.perFeed[HnFeed.top], 3);
    });
  });

  group('threads', () {
    test('the stored comments come back in display order with depth', () async {
      final thread = parseItem(fixture('algolia_item.json'))! as RemoteThread;
      await stories.replaceThread(thread, t0);

      final comments = await stories.watchComments(thread.story.id).first;
      expect(comments.length, thread.story.commentCount);
      expect(comments.first.depth, 0);
      expect(
        comments.map((c) => c.position),
        List.generate(comments.length, (i) => i),
      );
      expect(comments.any((c) => c.depth > 0), isTrue);
      final story = (await stories.watchStory(thread.story.id).first)!;
      expect(story.commentsFetchedAt!.toUtc(), t0);
    });

    test('a refresh replaces the old tree', () async {
      RemoteThread tree(List<int> ids) => RemoteThread(
        story: _story(1),
        comments: [
          for (final id in ids) RemoteComment(id: HnCommentId(id), text: 'x'),
        ],
      );
      await stories.replaceThread(tree([10, 11, 12]), t0);
      await stories.replaceThread(tree([11, 13]), t0);
      final comments = await stories.watchComments(const HnStoryId(1)).first;
      expect(comments.map((c) => c.id.number), [11, 13]);
    });

    test('an item id is found as a story or as a comment of one', () async {
      await stories.replaceThread(
        RemoteThread(
          story: _story(1),
          comments: [const RemoteComment(id: HnCommentId(10), text: 'x')],
        ),
        t0,
      );
      const story = HnStoryId(1);
      expect(await stories.locate(const HnItemLink(1)), (
        storyId: story,
        commentId: null,
      ));
      expect(await stories.locate(const HnItemLink(10)), (
        storyId: story,
        commentId: const HnCommentId(10),
      ));
      expect(
        await stories.locate(const HnItemLink(1, comment: HnCommentId(10))),
        (storyId: story, commentId: const HnCommentId(10)),
      );
      expect(await stories.locate(const HnItemLink(77)), isNull);
    });

    test(
      'thread state: opening advances the marker, never backwards',
      () async {
        final states = ThreadStateRepository(db);
        final seen = DateTime.utc(2026, 10, 9, 10);
        await stories.upsertStories([_story(1)], t0);
        await states.markOpened(
          const HnStoryId(1),
          t0,
          seenUpToCommentTime: seen,
        );
        await states.markOpened(
          const HnStoryId(1),
          t0.add(const Duration(hours: 1)),
          seenUpToCommentTime: seen.subtract(const Duration(hours: 5)),
        );
        final row = (await states.watch(const HnStoryId(1)).first)!;
        expect(row.seenUpToCommentTime!.toUtc(), seen);
        expect(row.lastOpenedAt.toUtc(), t0.add(const Duration(hours: 1)));
      },
    );

    test('collapsing keeps the marker and does not count as opening', () async {
      final states = ThreadStateRepository(db);
      final seen = DateTime.utc(2026, 10, 9, 10);
      await stories.upsertStories([_story(1)], t0);
      await states.markOpened(
        const HnStoryId(1),
        t0,
        seenUpToCommentTime: seen,
      );
      await states.setCollapsed(const HnStoryId(1), {
        const HnCommentId(4),
        const HnCommentId(9),
      }, t0.add(const Duration(days: 1)));
      final row = (await states.watch(const HnStoryId(1)).first)!;
      expect(row.collapsed, hnComments([4, 9]));
      expect(row.seenUpToCommentTime!.toUtc(), seen);
      expect(row.lastOpenedAt.toUtc(), t0);

      await states.markOpened(
        const HnStoryId(1),
        t0.add(const Duration(days: 2)),
      );
      expect(
        (await states.watch(const HnStoryId(1)).first)!.collapsed,
        hnComments([4, 9]),
      );
    });
  });

  group('deleting', () {
    test('a story takes everything that belongs to it', () async {
      await stories.replaceThread(
        RemoteThread(
          story: _story(1),
          comments: [const RemoteComment(id: HnCommentId(10), text: 'x')],
        ),
        t0,
      );
      await stories.upsertStories([_story(2)], t0);
      await pages.recordCaptured(
        storyId: const HnStoryId(1),
        kind: PageKind.mhtml,
        relativePath: 'a',
        bytes: 1,
        now: t0,
      );
      final links = LinkRepository(db);
      final ids = await links.prepare([Uri.parse('https://example.com/')]);
      await links.replaceReferences({
        const HnStoryId(1): ids.values.toSet(),
        const HnStoryId(2): ids.values.toSet(),
      });
      await ThreadStateRepository(db).markOpened(const HnStoryId(1), t0);

      await RetentionRepository(db).deleteStories([const HnStoryId(1)]);

      expect(await stories.watchComments(const HnStoryId(1)).first, isEmpty);
      expect(await pages.watch(const HnStoryId(1)).first, isNull);
      expect(
        await ThreadStateRepository(db).watch(const HnStoryId(1)).first,
        isNull,
      );
      final references = await db.select(db.linkReferences).get();
      expect([for (final r in references) r.storyId.number], [2]);
    });

    test('a link takes the references to it', () async {
      await stories.upsertStories([_story(1)], t0);
      final links = LinkRepository(db);
      final ids = await links.prepare([Uri.parse('https://example.com/')]);
      await links.replaceReferences({const HnStoryId(1): ids.values.toSet()});

      await RetentionRepository(db).deleteLinks(ids.values.toList());

      expect(await db.select(db.linkReferences).get(), isEmpty);
    });
  });

  group('page copies', () {
    setUp(
      () => stories.upsertStories([
        for (var id = 1; id <= 4; id++) _story(id),
      ], t0),
    );

    test('total counts only stored pages', () async {
      await pages.recordCaptured(
        storyId: const HnStoryId(1),
        kind: PageKind.mhtml,
        relativePath: 'a',
        bytes: 100,
        now: t0,
      );
      await pages.recordCaptured(
        storyId: const HnStoryId(2),
        kind: PageKind.pdf,
        relativePath: 'b',
        bytes: 50,
        now: t0,
      );
      await pages.recordTooLarge(
        storyId: const HnStoryId(3),
        kind: PageKind.mhtml,
        now: t0,
      );
      await pages.recordFailed(
        storyId: const HnStoryId(4),
        kind: PageKind.mhtml,
        error: 'timeout',
        now: t0,
      );
      final usage = await pages.watchUsage().first;
      expect((usage.bytes, usage.count), (150, 2));
      expect((await pages.watch(const HnStoryId(4)).first)!.error, 'timeout');
      expect(
        (await pages.watch(const HnStoryId(3)).first)!.status,
        PageStatus.tooLarge,
      );
    });

    test('with nothing stored the total is zero', () async {
      final usage = await pages.watchUsage().first;
      expect((usage.bytes, usage.count), (0, 0));
    });

    test('a retry after a failure replaces the failed record', () async {
      await pages.recordFailed(
        storyId: const HnStoryId(1),
        kind: PageKind.mhtml,
        error: 'x',
        now: t0,
      );
      await pages.recordCaptured(
        storyId: const HnStoryId(1),
        kind: PageKind.mhtml,
        relativePath: 'a',
        bytes: 5,
        now: t0,
      );
      final row = (await pages.watch(const HnStoryId(1)).first)!;
      expect(row.status, PageStatus.ok);
      expect(row.error, isNull);
    });
  });

  group('settings', () {
    test('an empty database yields the documented defaults', () async {
      final settings = await SettingsStore(db).load();
      expect(settings.dailyTime, const DailyTime(5, 0));
      expect(settings.intervalHours, 2);
      expect(settings.wifiOnly, isTrue);
      expect(settings.pagesOnMobile, isFalse);
      expect(settings.pageBudgetBytes, 1024 * 1024 * 1024);
      expect(settings.enabledFeeds, HnFeed.values.toSet());
      expect(settings.viewer, ViewerKind.customTab);
      expect(settings.adBlocking, isTrue);
      expect(settings.rejectCookiePopups, isTrue);
      expect(settings.filterListUrls, FilterSources.defaultLists);
      expect(settings.filterListStatus, isEmpty);
      expect(settings.keepDays, 2);
    });

    test(
      'values round trip, including interval off and a feed subset',
      () async {
        final store = SettingsStore(db);
        await store.set(Settings.intervalHours, null);
        await store.set(Settings.dailyTime, const DailyTime(7, 5));
        await store.set(Settings.enabledFeeds, {HnFeed.ask, HnFeed.show});
        await store.set(Settings.viewer, ViewerKind.inApp);
        await store.set(Settings.commentTextScale, 1.25);
        final updated = DateTime.utc(2026, 10, 10, 12, 30);
        await store.set(Settings.filterListUrls, ['https://x.example/l.txt']);
        await store.set(Settings.filterListStatus, {
          'https://x.example/l.txt': FilterListStatus(
            updatedAt: updated,
            networkRules: 7,
            error: 'late',
          ),
        });
        final loaded = await store.load();
        expect(loaded.filterListUrls, ['https://x.example/l.txt']);
        final status = loaded.filterListStatus['https://x.example/l.txt']!;
        expect(status.updatedAt, updated);
        expect(status.networkRules, 7);
        expect(status.error, 'late');
        expect(loaded.intervalHours, isNull);
        expect(loaded.dailyTime, const DailyTime(7, 5));
        expect(loaded.enabledFeeds, {HnFeed.ask, HnFeed.show});
        expect(loaded.viewer, ViewerKind.inApp);
        expect(loaded.commentTextScale, 1.25);
      },
    );

    test('an unreadable stored value throws instead of hiding', () async {
      final bad = {
        Settings.dailyTime.key: '99:99',
        Settings.wifiOnly.key: 'maybe',
        Settings.enabledFeeds.key: 'top,nope',
        Settings.filterListUrls.key: '[1]',
        Settings.filterListStatus.key: '{"u":{"networkRules":"7"}}',
      };
      for (final entry in bad.entries) {
        await db.delete(db.settingEntries).go();
        await db
            .into(db.settingEntries)
            .insert(
              SettingEntriesCompanion.insert(
                key: entry.key,
                value: entry.value,
              ),
            );
        await expectLater(SettingsStore(db).load(), throwsA(anything));
      }
    });

    test('a missing value is the default', () async {
      await db
          .into(db.settingEntries)
          .insert(
            SettingEntriesCompanion.insert(
              key: Settings.wifiOnly.key,
              value: 'false',
            ),
          );
      final loaded = await SettingsStore(db).load();
      expect(loaded.wifiOnly, isFalse);
      expect(loaded.dailyTime, const DailyTime(5, 0));
    });

    test('watch reports a change', () async {
      final store = SettingsStore(db);
      final seen = store.watch().map((s) => s.wifiOnly);
      final expectation = expectLater(seen, emitsInOrder([true, false]));
      await Future<void>.delayed(Duration.zero);
      await store.set(Settings.wifiOnly, false);
      await expectation;
    });
  });

  group('sync runs', () {
    late SyncRepository sync;
    setUp(() => sync = SyncRepository(db));

    test('an unfinished recent run is resumed with its queue', () async {
      final run = await sync.beginOrResume(SyncTrigger.scheduled, t0);
      await sync.enqueue(run.id, [
        const ThreadTarget(HnStoryId(1)),
        const ThreadTarget(HnStoryId(2)),
        const ThreadTarget(HnStoryId(3)),
      ]);
      await sync.markItem(
        run.id,
        const ThreadTarget(HnStoryId(1)),
        SyncItemStatus.done,
        t0,
      );

      final again = await sync.beginOrResume(
        SyncTrigger.manual,
        t0.add(const Duration(minutes: 10)),
      );
      expect(again.id, run.id);
      expect(again.trigger, SyncTrigger.scheduled);
      expect(await sync.pendingThreads(run.id), hnStories([2, 3]));
    });

    test('a stale unfinished run is abandoned for a new one', () async {
      final old = await sync.beginOrResume(SyncTrigger.scheduled, t0);
      final fresh = await sync.beginOrResume(
        SyncTrigger.periodic,
        t0.add(const Duration(hours: 8)),
      );
      expect(fresh.id, isNot(old.id));
      expect(fresh.trigger, SyncTrigger.periodic);
      final abandoned = await (db.select(
        db.syncRuns,
      )..where((r) => r.id.equals(old.id))).getSingle();
      expect(abandoned.outcome, SyncOutcome.abandoned);
      expect(await sync.lastSuccessfulSync(), isNull);
    });

    test('enqueueing the same item twice keeps one entry', () async {
      final run = await sync.beginOrResume(SyncTrigger.manual, t0);
      await sync.enqueue(run.id, [const PageTarget(HnStoryId(7))]);
      await sync.markItem(
        run.id,
        const PageTarget(HnStoryId(7)),
        SyncItemStatus.failed,
        t0,
        error: 'x',
      );
      await sync.enqueue(run.id, [const PageTarget(HnStoryId(7))]);
      expect(await sync.pendingPages(run.id), isEmpty);
    });

    test('last successful sync ignores failed and abandoned runs', () async {
      final ok = await sync.beginOrResume(SyncTrigger.manual, t0);
      await sync.finish(
        ok.id,
        SyncOutcome.succeeded,
        t0.add(const Duration(minutes: 3)),
      );
      final bad = await sync.beginOrResume(
        SyncTrigger.manual,
        t0.add(const Duration(hours: 1)),
      );
      await sync.finish(
        bad.id,
        SyncOutcome.failed,
        t0.add(const Duration(hours: 1, minutes: 1)),
        error: 'offline',
      );
      expect(
        (await sync.lastSuccessfulSync())!.toUtc(),
        t0.add(const Duration(minutes: 3)),
      );
    });

    test('progress follows the queue and ends with the run', () async {
      final progress = sync.watchProgress();
      final values = <String>[];
      final sub = progress.listen(
        (p) => values.add(
          p == null ? 'idle' : '${p.phase.name} ${p.done}/${p.total}',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final run = await sync.beginOrResume(SyncTrigger.manual, t0);
      await sync.setPhase(run.id, SyncPhase.comments, t0);
      await sync.enqueue(run.id, [
        const ThreadTarget(HnStoryId(1)),
        const ThreadTarget(HnStoryId(2)),
      ]);
      await sync.markItem(
        run.id,
        const ThreadTarget(HnStoryId(1)),
        SyncItemStatus.done,
        t0,
      );
      await sync.finish(run.id, SyncOutcome.succeeded, t0);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await sub.cancel();

      expect(values.first, 'idle');
      expect(values, contains('comments 0/2'));
      expect(values, contains('comments 1/2'));
      expect(values.last, 'idle');
    });
  });

  group('what a run reads back', () {
    test(
      'the newest snapshot of each feed, in rank order, with urls',
      () async {
        await stories.upsertStories([
          _story(1),
          _story(2, url: Uri.parse('https://b.example')),
          const RemoteStory(id: HnStoryId(3), title: 'Ask'),
        ], t0);
        await stories.recordSnapshot(HnFeed.top, [
          const HnStoryId(9),
          const HnStoryId(10),
        ], t0);
        await stories.recordSnapshot(HnFeed.top, [
          const HnStoryId(2),
          const HnStoryId(1),
          const HnStoryId(3),
          const HnStoryId(77),
        ], t0.add(const Duration(hours: 1)));
        await stories.setHidden(const HnStoryId(1), value: true);

        final rankings = await stories.latestRankings([HnFeed.top, HnFeed.ask]);

        expect(rankings.keys, [HnFeed.top]);
        final top = rankings[HnFeed.top]!;
        expect([for (final s in top) s.id.number], [2, 1, 3, 77]);
        expect(top[0].url, 'https://b.example');
        expect(top[1].url, isNull, reason: 'hidden');
        expect(top[2].url, isNull, reason: 'no link');
        expect(top[3].url, isNull, reason: 'not fetched yet');
      },
    );

    test('thread candidates carry fetch time, opening and saving', () async {
      await stories.upsertStories([_story(1), _story(2)], t0);
      await stories.replaceThread(
        RemoteThread(story: _story(1), comments: const []),
        t0,
      );
      await stories.setSaved(const HnStoryId(2), value: true);
      await ThreadStateRepository(db)
          .markOpened(const HnStoryId(1), t0.add(const Duration(hours: 2)));

      final byId = {
        for (final c in await stories.threadCandidates()) c.storyId: c,
      };
      expect(byId[const HnStoryId(1)]!.commentsFetchedAt!.toUtc(), t0);
      expect(
        byId[const HnStoryId(1)]!.lastOpenedAt!.toUtc(),
        t0.add(const Duration(hours: 2)),
      );
      expect(byId[const HnStoryId(2)]!.saved, isTrue);
      expect(byId[const HnStoryId(2)]!.commentsFetchedAt, isNull);
    });

    test('every checkpoint is a sign of life', () async {
      final sync = SyncRepository(db);
      final run = await sync.beginOrResume(SyncTrigger.manual, t0);
      await sync.enqueue(run.id, [const PageTarget(HnStoryId(1))]);
      final later = t0.add(const Duration(minutes: 7));
      await sync.markItem(
        run.id,
        const PageTarget(HnStoryId(1)),
        SyncItemStatus.done,
        later,
      );

      final progress = (await sync.watchProgress().first)!;
      expect(progress.heartbeatAt.toUtc(), later);
      expect(progress.pagesDone, 1);
    });
  });

  group('progress counts', () {
    test(
      'the pages phase counts pages, not the comments already fetched',
      () async {
        final sync = SyncRepository(db);
        final run = await sync.beginOrResume(SyncTrigger.manual, t0);
        await sync.enqueue(run.id, [
          const ThreadTarget(HnStoryId(1)),
          const ThreadTarget(HnStoryId(2)),
          const ThreadTarget(HnStoryId(3)),
        ]);
        await sync.enqueue(run.id, [
          const PageTarget(HnStoryId(1)),
          const PageTarget(HnStoryId(2)),
        ]);
        for (final id in [1, 2, 3]) {
          await sync.markItem(
            run.id,
            ThreadTarget(HnStoryId(id)),
            SyncItemStatus.done,
            t0,
          );
        }
        await sync.markItem(
          run.id,
          const PageTarget(HnStoryId(1)),
          SyncItemStatus.done,
          t0,
        );
        await sync.setPhase(run.id, SyncPhase.pages, t0);

        final progress = (await sync.watchProgress().first)!;
        expect((progress.done, progress.total), (1, 2));
        expect((progress.commentsDone, progress.commentsTotal), (3, 3));
      },
    );
  });

  group('linked pages', () {
    test('live as long as any story links to them, and go first', () async {
      final links = LinkRepository(db);
      final now = DateTime.utc(2026, 10, 20, 12);
      await stories.upsertStories([_story(1), _story(2)], now);
      await stories.setSaved(const HnStoryId(2), value: true);
      final ids = await links.prepare([
        Uri.parse('https://a.example/shared'),
        Uri.parse('https://a.example/only-one'),
      ]);
      final shared = ids['https://a.example/shared']!;
      final onlyOne = ids['https://a.example/only-one']!;
      for (final (id, name) in [(shared, 'shared'), (onlyOne, 'one')]) {
        await links.recordCaptured(
          id: id,
          kind: PageKind.mhtml,
          relativePath: 'pages/links/$name.mhtml',
          bytes: 300,
          now: now,
        );
      }
      await links.replaceReferences({
        const HnStoryId(1): {shared, onlyOne},
        const HnStoryId(2): {shared},
      });
      await pages.recordCaptured(
        storyId: const HnStoryId(1),
        kind: PageKind.mhtml,
        relativePath: 'one.mhtml',
        bytes: 600,
        now: now,
      );

      final deleted = <String>[];
      final result = await PruneService(RetentionRepository(db)).run(
        settings: AppSettings.fromRaw({
          Settings.pageBudgetBytes.key: '900',
          Settings.keepDays.key: '7',
        }),
        now: now,
        files: FakeFiles(deleted),
      );

      expect(deleted, ['pages/links/one.mhtml']);
      expect(result.links, 1);
      expect(
        await links.copyFor(Uri.parse('https://a.example/shared')),
        isNotNull,
      );
      expect(
        (await pages.forStories([const HnStoryId(1)])).keys,
        hnStories([1]),
      );

      await stories.setSaved(const HnStoryId(2), value: false);
      await RetentionRepository(db)
          .deleteStories([const HnStoryId(1), const HnStoryId(2)]);
      final removed = await RetentionRepository(db).deleteUnreferencedLinks();
      expect(removed.paths, ['pages/links/shared.mhtml']);
    });

    test('the top comments are the first three live ones in order', () async {
      final links = LinkRepository(db);
      await stories.upsertStories([_story(1)], t0);
      await stories.replaceThread(
        RemoteThread(
          story: _story(1),
          comments: [
            const RemoteComment(
              id: HnCommentId(10),
              text: 'gone',
              deleted: true,
            ),
            const RemoteComment(id: HnCommentId(11), text: 'dead', dead: true),
            for (var i = 12; i < 17; i++)
              RemoteComment(
                id: HnCommentId(i),
                text: 'c$i',
                children: [
                  RemoteComment(id: HnCommentId(i * 10), text: 'reply'),
                ],
              ),
          ],
        ),
        t0,
      );
      expect(
        (await links.topComments([const HnStoryId(1)]))[const HnStoryId(1)],
        ['c12', 'c13', 'c14'],
      );
    });
  });

  group('pruning end to end', () {
    test('applies the policies and reports the files to delete', () async {
      final now = DateTime.utc(2026, 10, 20, 12);
      final old = now.subtract(const Duration(days: 10));
      await stories.upsertStories([_story(1), _story(3), _story(4)], old);
      await stories.upsertStories([
        _story(2),
      ], now.subtract(const Duration(hours: 3)));
      await stories.setSaved(const HnStoryId(3), value: true);
      await stories.recordSnapshot(HnFeed.top, [const HnStoryId(4)], old);
      await pages.recordCaptured(
        storyId: const HnStoryId(1),
        kind: PageKind.mhtml,
        relativePath: 'one.mhtml',
        bytes: 600,
        now: old,
      );
      await pages.recordCaptured(
        storyId: const HnStoryId(2),
        kind: PageKind.mhtml,
        relativePath: 'two.mhtml',
        bytes: 600,
        now: old.add(const Duration(days: 1)),
      );
      await ThreadStateRepository(db).markOpened(const HnStoryId(2), old);

      final settings = AppSettings.fromRaw({Settings.keepDays.key: '2'});
      final deleted = <String>[];
      final result = await PruneService(RetentionRepository(db))
          .run(settings: settings, now: now, files: FakeFiles(deleted));

      expect(deleted, ['one.mhtml']);
      expect(result.pages, 1);
      expect(await stories.watchStory(const HnStoryId(1)).first, isNull);
      expect(await stories.watchStory(const HnStoryId(2)).first, isNotNull);
      expect(await stories.watchStory(const HnStoryId(3)).first, isNotNull);
      expect(await stories.watchStory(const HnStoryId(4)).first, isNotNull);
      expect(
        await ThreadStateRepository(db).watch(const HnStoryId(2)).first,
        isNotNull,
      );
    });

    final now = DateTime.utc(2026, 10, 20, 12);
    final old = now.subtract(const Duration(days: 10));
    Future<PruneResult> prune(FakeFiles files) =>
        PruneService(RetentionRepository(db)).run(
          settings: AppSettings.fromRaw({Settings.keepDays.key: '2'}),
          now: now,
          files: files,
        );

    test('a bookmarked story keeps the discussion it links to', () async {
      await stories.upsertStories([_story(1)], old);
      await stories.setSaved(const HnStoryId(1), value: true);
      await stories.replaceThread(
        RemoteThread(
          story: _story(50),
          comments: [const RemoteComment(id: HnCommentId(51), text: 'x')],
        ),
        old,
      );
      final links = LinkRepository(db);
      final address = Uri.parse('https://news.ycombinator.com/item?id=51');
      final ids = await links.prepare([address]);
      await links.replaceReferences({const HnStoryId(1): ids.values.toSet()});
      await links.recordThread(id: ids.values.single, now: old);

      await prune(FakeFiles([]));

      expect(await stories.watchStory(const HnStoryId(50)).first, isNotNull);
      expect((await links.copyFor(address))!.status, LinkStatus.ok);
    });

    test('files no row names go once they are not new', () async {
      await stories.upsertStories([_story(1)], now);
      await pages.recordCaptured(
        storyId: const HnStoryId(1),
        kind: PageKind.mhtml,
        relativePath: 'pages/1.mhtml',
        bytes: 5,
        now: now,
      );
      final deleted = <String>[];
      final stale = now.subtract(const Duration(days: 1));
      final result = await prune(
        FakeFiles(
          deleted,
          stored: [
            (path: 'pages/1.mhtml', modified: stale, bytes: 5),
            (path: 'pages/1.pdf', modified: stale, bytes: 7),
            (path: 'pages/links/9.mhtml', modified: now, bytes: 3),
          ],
        ),
      );
      expect(deleted, ['pages/1.pdf']);
      expect((result.strayFiles, result.bytes), (1, 7));
    });

    test('a copy whose file is gone is owed again', () async {
      await stories.upsertStories([_story(1)], now);
      await pages.recordCaptured(
        storyId: const HnStoryId(1),
        kind: PageKind.mhtml,
        relativePath: 'pages/1.mhtml',
        bytes: 5,
        now: now,
      );
      final links = LinkRepository(db);
      final address = Uri.parse('https://example.com/');
      final ids = await links.prepare([address]);
      await links.replaceReferences({const HnStoryId(1): ids.values.toSet()});
      await links.recordCaptured(
        id: ids.values.single,
        kind: PageKind.mhtml,
        relativePath: 'pages/links/1.mhtml',
        bytes: 5,
        now: now,
      );

      final result = await prune(
        FakeFiles([], missing: {'pages/1.mhtml', 'pages/links/1.mhtml'}),
      );

      expect(result.lostCopies, 2);
      expect(await pages.watch(const HnStoryId(1)).first, isNull);
      expect((await links.copyFor(address))!.status, LinkStatus.pending);
    });

    test('a discussion saved as a link that is gone is owed again', () async {
      await stories.upsertStories([_story(1)], now);
      final links = LinkRepository(db);
      final address = Uri.parse('https://news.ycombinator.com/item?id=77');
      final ids = await links.prepare([address]);
      await links.replaceReferences({const HnStoryId(1): ids.values.toSet()});
      await links.recordThread(id: ids.values.single, now: now);

      await prune(FakeFiles([]));

      expect((await links.copyFor(address))!.status, LinkStatus.pending);
    });
  });
}
