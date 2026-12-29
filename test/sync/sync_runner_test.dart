import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_hn/data/api/models.dart';
import 'package:offline_hn/data/db/database.dart';
import 'package:offline_hn/data/model/feed_entry.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/local_day.dart';
import 'package:offline_hn/data/model/page_enums.dart';
import 'package:offline_hn/data/model/settings.dart';
import 'package:offline_hn/data/model/site.dart';
import 'package:offline_hn/data/model/sync_enums.dart';
import 'package:offline_hn/data/policy/day_grouping.dart';
import 'package:offline_hn/data/prune_service.dart';
import 'package:offline_hn/data/repository/link_repository.dart';
import 'package:offline_hn/data/repository/page_repository.dart';
import 'package:offline_hn/data/repository/retention_repository.dart';
import 'package:offline_hn/data/repository/settings_store.dart';
import 'package:offline_hn/data/repository/story_repository.dart';
import 'package:offline_hn/data/repository/sync_repository.dart';
import 'package:offline_hn/sync/sync_runner.dart';

import '../ids.dart';
import 'fakes.dart';

int storyOf(SyncItemRow item) => StoryId.fromStored(item.target).number;

void main() {
  late AppDatabase db;
  late FakeHn hn;
  late FakeProbe probe;
  late FakePower power;
  late FakeNotifier notifier;
  late FakeLists lists;
  late FakeSaver saver;
  late SyncRunner runner;
  late StoryRepository stories;
  late SyncRepository syncs;
  late SettingsStore settings;
  late PageRepository pages;
  var now = DateTime.utc(2026, 10, 10, 5);
  var tick = Duration.zero;

  DateTime clock() => now = now.add(tick);

  setUp(() {
    now = DateTime.utc(2026, 10, 10, 5);
    tick = Duration.zero;
    db = AppDatabase(NativeDatabase.memory());
    stories = StoryRepository(db);
    syncs = SyncRepository(db);
    pages = PageRepository(db);
    settings = SettingsStore(db);
    hn = FakeHn()
      ..rankings[HnFeed.top] = [1, 2, 3]
      ..rankings[HnFeed.best] = [2, 4]
      ..rankings[HnFeed.ask] = [5]
      ..rankings[HnFeed.show] = [];
    probe = FakeProbe();
    power = FakePower();
    notifier = FakeNotifier();
    lists = FakeLists();
    final files = tempPageFiles();
    saver = FakeSaver(pages, clock, LinkRepository(db), files);
    runner = SyncRunner(
      syncs: syncs,
      stories: stories,
      pages: pages,
      links: LinkRepository(db),
      settings: settings,
      source: hn,
      probe: probe,
      power: power,
      saver: saver,
      lists: lists,
      prune: PruneService(RetentionRepository(db)),
      files: files,
      notifier: notifier,
      clock: clock,
    );
  });
  tearDown(() => db.close());

  Future<List<SyncItemRow>> items(SyncItemKind kind) =>
      (db.select(db.syncItems)..where((i) => i.kind.equalsValue(kind))).get();

  Future<List<SyncRunRow>> runs() => db.select(db.syncRuns).get();

  test('a run fills the store: rankings, stories, threads and pages', () async {
    expect(await runner.run(SyncTrigger.manual), SyncResult.completed);

    final rankings = await stories.latestRankings(FeedKind.values);
    expect([for (final s in rankings[HnFeed.top]!) s.id.number], [1, 2, 3]);
    expect([for (final s in rankings[HnFeed.best]!) s.id.number], [2, 4]);
    expect((await stories.story(const HnStoryId(3)))!.title, 'Story 3');
    for (final id in [1, 2, 3, 4, 5]) {
      expect(
        await stories.watchComments(HnStoryId(id)).first,
        hasLength(2),
        reason: '$id',
      );
    }
    expect(saver.saved.toSet(), {1, 2, 3, 4});
    expect(await syncs.lastFullUpdate(), isNotNull);
    expect(notifier.events, ['started', 'ended']);
    expect(lists.ensured, 1);
  });

  group('pages linked from comments', () {
    const article = 'https://a.example/post';

    setUp(() {
      hn.firstCommentHtml[1] =
          '<a href="$article">post</a> '
          '<a href="https://www.youtube.com/watch?v=1">video</a> '
          '<a href="https://news.ycombinator.com/item?id=777">talk</a>';
      hn.firstCommentHtml[2] = '<a href="$article">again</a>';
    });

    test(
      'are saved once, after the articles, and discussions as text',
      () async {
        expect(await runner.run(SyncTrigger.manual), SyncResult.completed);

        expect(saver.savedLinks, [article]);
        expect(hn.threadCalls, contains(777));
        expect((await stories.story(const HnStoryId(777)))!.title, 'Story 777');
        final links = LinkRepository(db);
        expect(
          (await links.copyFor(Uri.parse(article)))!.status,
          LinkStatus.ok,
        );
        expect(
          (await links.copyFor(
            Uri.parse('https://news.ycombinator.com/item?id=777'),
          ))!.kind,
          PageKind.thread,
        );
        final done = await items(SyncItemKind.link);
        expect(done, hasLength(2));
        expect(done.every((i) => i.status == SyncItemStatus.done), isTrue);
      },
    );

    test('a second run leaves what is saved alone', () async {
      await runner.run(SyncTrigger.manual);
      saver.savedLinks.clear();
      hn.threadCalls.clear();
      now = now.add(const Duration(days: 1));

      await runner.run(SyncTrigger.manual);

      expect(saver.savedLinks, isEmpty);
      expect(hn.threadCalls, isNot(contains(777)));
    });

    test('a failed one is recorded and retried only after a while', () async {
      saver.failingLinks.add(article);
      await runner.run(SyncTrigger.manual);
      expect(
        (await LinkRepository(db).copyFor(Uri.parse(article)))!.status,
        LinkStatus.failed,
      );

      saver.savedLinks.clear();
      now = now.add(const Duration(hours: 1));
      await runner.run(SyncTrigger.manual);
      expect(saver.savedLinks, isEmpty);

      saver.failingLinks.clear();
      now = now.add(const Duration(hours: 7));
      await runner.run(SyncTrigger.manual);
      expect(saver.savedLinks, [article]);
    });

    test('a light refresh saves none', () async {
      await runner.run(SyncTrigger.refresh);
      expect(saver.savedLinks, isEmpty);
    });
  });

  group('light refresh', () {
    test(
      'fetches text for new threads only and never captures a page',
      () async {
        expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
        hn.threadCalls.clear();
        saver.saved.clear();
        now = now.add(const Duration(hours: 2));

        expect(await runner.run(SyncTrigger.refresh), SyncResult.completed);

        expect(hn.threadCalls, isEmpty, reason: 'nothing changed');
        expect(saver.saved, isEmpty);
      },
    );

    test('a story with a new comment count is refetched', () async {
      expect(await runner.run(SyncTrigger.refresh), SyncResult.completed);
      expect(hn.threadCalls.toSet(), {1, 2, 3, 4, 5});
      expect(saver.saved, isEmpty);
      expect((await runs()).single.outcome, SyncOutcome.succeeded);
    });

    test('it leaves an unfinished full run to save its pages later', () async {
      final open = await syncs.beginOrResume(SyncTrigger.manual, now);
      await syncs.setPhase(open.id, SyncPhase.pages, now);

      expect(await runner.run(SyncTrigger.refresh), SyncResult.completed);

      final all = await runs();
      expect(all, hasLength(2));
      expect(all.first.outcome, isNull);
      expect(saver.saved, isEmpty);

      expect(await runner.run(SyncTrigger.catchUp), SyncResult.completed);
      expect(await runs(), hasLength(2));
      expect(saver.saved.toSet(), {1, 2, 3, 4});
    });
  });

  group('a new ranking appears only with its comments', () {
    final oldAt = DateTime.utc(2026, 10, 10, 4);

    Future<List<int>> shown(FeedKind kind, [DateTime? at]) async {
      final day = DateTime.utc(2026, 10, 10);
      final bounds = dayBoundsUtc(
        LocalDay(day.year, day.month, day.day),
        offsetAt: (_) => Duration.zero,
      );
      final entries = await stories.watchFeeds([kind], bounds).first;
      return [for (final e in entries) e.story.id.number]..sort();
    }

    Future<int> unpublishedRows() async => (await (db.select(
      db.feedSnapshots,
    )..where((s) => s.published.equals(false))).get()).length;

    setUp(() async {
      await stories.upsertStories([
        const RemoteStory(id: HnStoryId(90), title: 'Old 90'),
        const RemoteStory(id: HnStoryId(91), title: 'Old 91'),
      ], oldAt);
      await stories.recordSnapshot(HnFeed.top, [
        const HnStoryId(90),
        const HnStoryId(91),
      ], oldAt);
      await stories.recordSnapshot(HnFeed.ask, [const HnStoryId(91)], oldAt);
      hn.rankings[HnFeed.top] = [for (var i = 1; i <= 40; i++) i];
      hn.rankings[HnFeed.best] = [];
      hn.rankings[HnFeed.ask] = [50];
      hn.latency = const Duration(milliseconds: 5);
    });

    test('a cut-off run leaves the old feed alone and resumes', () async {
      hn.onThread = (id) {
        if (id == 3) runner.requestStop();
      };
      expect(await runner.run(SyncTrigger.manual), SyncResult.stopped);

      expect(await shown(HnFeed.top), [90, 91]);
      expect(await unpublishedRows(), greaterThan(0));
      expect(
        (await stories.watchSearch('Story 4').first).map(
          (e) => e.story.id.number,
        ),
        isEmpty,
        reason: 'search sees published rankings only',
      );

      hn.onThread = null;
      expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
      expect(
        await shown(HnFeed.top),
        [for (var i = 1; i <= 40; i++) i, 90, 91]..sort(),
      );
      expect(await unpublishedRows(), 0);
      expect(
        hn.threadCalls.toSet(),
        hn.threadCalls.toList().toSet(),
        reason: 'resuming does not fetch a thread twice',
      );
    });

    test('each feed appears when its own threads are in', () async {
      hn.onThread = (id) {
        if (id == 3) runner.requestStop();
      };
      await runner.run(SyncTrigger.manual);

      expect(await shown(HnFeed.ask), [50, 91], reason: 'ask was complete');
      expect(await shown(HnFeed.top), [90, 91], reason: 'top was not');
    });

    test('a thread that fails does not keep the feed back', () async {
      hn.failingThreads.add(2);
      expect(await runner.run(SyncTrigger.manual), SyncResult.completed);

      expect(await shown(HnFeed.top), contains(2));
      expect(await shown(HnFeed.top), contains(40));
    });

    test('every thread failing keeps the old feed', () async {
      hn.failingThreads.addAll([for (var i = 1; i <= 40; i++) i]);
      expect(await runner.run(SyncTrigger.manual), SyncResult.completed);

      expect(await shown(HnFeed.top), [90, 91]);
      expect(await shown(HnFeed.ask), [50, 91]);
      expect(await unpublishedRows(), 0, reason: 'nothing is left behind');
    });

    test('the light refresh publishes after its threads', () async {
      hn.onThread = (id) {
        if (id == 3) runner.requestStop();
      };
      expect(await runner.run(SyncTrigger.refresh), SyncResult.stopped);
      expect(await shown(HnFeed.top), [90, 91]);

      hn.onThread = null;
      expect(await runner.run(SyncTrigger.refresh), SyncResult.completed);
      expect(await shown(HnFeed.top), contains(40));
      expect(await unpublishedRows(), 0);
    });

    test('a light refresh with nothing to fetch publishes at once', () async {
      await runner.run(SyncTrigger.manual);
      hn.rankings[HnFeed.top] = [3, 1];
      hn.threadCalls.clear();
      now = now.add(const Duration(minutes: 10));

      expect(await runner.run(SyncTrigger.refresh), SyncResult.completed);

      expect(hn.threadCalls, isEmpty);
      expect(await unpublishedRows(), 0);
    });

    test('a staged ranking from an abandoned run is dropped', () async {
      hn.onThread = (id) {
        if (id == 3) runner.requestStop();
      };
      await runner.run(SyncTrigger.manual);
      expect(await unpublishedRows(), greaterThan(0));

      hn.onThread = null;
      hn.rankings[HnFeed.top] = [7, 8];
      hn.rankings[HnFeed.ask] = [];
      now = now.add(const Duration(days: 1));
      expect(await runner.run(SyncTrigger.manual), SyncResult.completed);

      final next = dayBoundsUtc(
        const LocalDay(2026, 10, 11),
        offsetAt: (_) => Duration.zero,
      );
      expect(
        [
          for (final e in await stories.watchFeeds([HnFeed.top], next).first)
            e.story.id.number,
        ],
        [7, 8],
      );
      expect(await unpublishedRows(), 0);
    });
  });

  group('concurrency', () {
    setUp(() {
      hn.rankings[HnFeed.top] = [for (var i = 1; i <= 40; i++) i];
      hn.rankings[HnFeed.best] = [];
      hn.rankings[HnFeed.ask] = [];
    });

    test('threads are fetched four at a time and all stored', () async {
      hn.latency = const Duration(milliseconds: 5);
      await runner.run(SyncTrigger.manual);

      expect(hn.maxThreadsInFlight, 4);
      expect(
        await items(SyncItemKind.comments),
        everyElement(
          isA<SyncItemRow>().having(
            (i) => i.status,
            'status',
            SyncItemStatus.done,
          ),
        ),
      );
      expect(hn.threadCalls.toSet(), hasLength(hn.threadCalls.length));
    });

    test('pages are captured two at a time, best-ranked first', () async {
      saver.latency = const Duration(milliseconds: 5);
      await runner.run(SyncTrigger.manual);

      expect(saver.maxInFlight, 2);
      final linked = [
        for (var i = 1; i <= 40; i++)
          if (i % 5 != 0) i,
      ];
      expect(saver.saved, linked.take(60).toList());
    });

    test('a stop in the middle leaves a clean cut and resumes', () async {
      saver.latency = const Duration(milliseconds: 5);
      saver.onSave = (id) {
        if (id == 9) runner.requestStop();
      };
      expect(await runner.run(SyncTrigger.manual), SyncResult.stopped);

      final done = {
        for (final item in await items(SyncItemKind.page))
          if (item.status == SyncItemStatus.done) storyOf(item),
      };
      expect(done, isNotEmpty);
      expect(done.length, lessThan(32));
      expect(
        done.every((id) => id <= 10),
        isTrue,
        reason: 'nothing past the cut was started',
      );

      saver.onSave = null;
      saver.cancelled = false;
      expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
      for (final id in done) {
        expect(saver.saved.where((s) => s == id), hasLength(1));
      }
      expect((await items(SyncItemKind.page)).map((i) => i.status).toSet(), {
        SyncItemStatus.done,
      });
    });
  });

  test('top-level comments are stored in HN order', () async {
    hn.kids[1] = [102, 101];
    await runner.run(SyncTrigger.manual);
    final comments = await stories.watchComments(const HnStoryId(1)).first;
    expect([for (final c in comments) c.id.number], [102, 101]);
    expect([for (final c in comments) c.position], [0, 1]);
  });

  test(
    'on mobile data with pages off a manual run fetches text only',
    () async {
      probe.kind = ConnectionKind.mobile;
      expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
      expect(await stories.watchComments(const HnStoryId(1)).first, isNotEmpty);
      expect(saver.saved, isEmpty);
      expect(lists.ensured, 0);
    },
  );

  test(
    'an automatic run on mobile data with Wi-Fi only does nothing',
    () async {
      probe.kind = ConnectionKind.mobile;
      expect(await runner.run(SyncTrigger.scheduled), SyncResult.skipped);
      expect(await runs(), isEmpty);
      expect(hn.rankingCalls, isEmpty);
      expect(notifier.events, isEmpty);
    },
  );

  test('battery saver holds back automatic runs, not requested ones', () async {
    power.on = true;
    for (final trigger in [
      SyncTrigger.scheduled,
      SyncTrigger.periodic,
      SyncTrigger.catchUp,
    ]) {
      expect(await runner.run(trigger), SyncResult.skipped);
    }
    expect(await runs(), isEmpty);
    expect(hn.rankingCalls, isEmpty);
    expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
  });

  test('offline does nothing', () async {
    probe.kind = ConnectionKind.none;
    expect(await runner.run(SyncTrigger.manual), SyncResult.skipped);
    expect(await runs(), isEmpty);
  });

  test('a failing thread or page is recorded and the run carries on', () async {
    hn.failingThreads.add(3);
    saver.failing.add(2);
    expect(await runner.run(SyncTrigger.manual), SyncResult.completed);

    final threads = await items(SyncItemKind.comments);
    expect(
      threads.where((i) => i.status == SyncItemStatus.failed).map(storyOf),
      [3],
    );
    final pageItems = await items(SyncItemKind.page);
    expect(
      pageItems.where((i) => i.status == SyncItemStatus.failed).map(storyOf),
      [2],
    );
    expect(pageItems.where((i) => i.status == SyncItemStatus.pending), isEmpty);
    expect((await runs()).single.outcome, SyncOutcome.succeeded);
  });

  test('a run records what it did', () async {
    hn.failingThreads.add(3);
    saver.failing.add(2);
    probe.kind = ConnectionKind.wifi;
    expect(await runner.run(SyncTrigger.manual), SyncResult.completed);

    final run = (await runs()).single;
    expect(run.connection, ConnectionKind.wifi);
    expect(run.storiesUpdated, 5);
    expect(run.listsRefreshed, isTrue);
    final failedPage = (await items(SyncItemKind.page))
        .singleWhere((i) => i.status == SyncItemStatus.failed);
    expect(failedPage.error, 'boom');
    final savedPages = (await items(SyncItemKind.page))
        .where((i) => i.status == SyncItemStatus.done);
    expect(savedPages.every((i) => i.bytes == 1000), isTrue);
  });

  test('a light refresh records no pruning', () async {
    await runner.run(SyncTrigger.refresh);
    final run = (await runs()).single;
    expect(run.prunedCopies, 0);
    expect(run.listsRefreshed, isFalse);
  });

  test(
    'a thread the index has not caught up with keeps its comments',
    () async {
      await runner.run(SyncTrigger.manual);
      now = now.add(const Duration(hours: 1));
      hn.unindexedThreads.add(1);
      await runner.run(SyncTrigger.manual);

      expect(
        await stories.watchComments(const HnStoryId(1)).first,
        hasLength(2),
      );
      final failed = (await items(SyncItemKind.comments))
          .where((i) => i.status == SyncItemStatus.failed);
      expect(failed.single.error, contains('not indexed'));
    },
  );

  test('one dead feed does not stop the others', () async {
    hn.failingFeeds.add(HnFeed.top);
    expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
    final rankings = await stories.latestRankings(FeedKind.values);
    expect(rankings.containsKey(HnFeed.top), isFalse);
    expect(rankings[HnFeed.best], isNotEmpty);
  });

  test('every feed failing fails the run and records why', () async {
    hn.failingFeeds.addAll(FeedKind.values);
    expect(await runner.run(SyncTrigger.manual), SyncResult.failed);
    final run = (await runs()).single;
    expect(run.outcome, SyncOutcome.failed);
    expect(run.error, 'no feed could be read');
    expect(await syncs.lastFullUpdate(), isNull);
    expect(notifier.events.last, 'ended');
  });

  test('story details failing everywhere fails the run', () async {
    hn.failStories = true;
    expect(await runner.run(SyncTrigger.manual), SyncResult.failed);
  });

  test('a run out of time pauses and a later one resumes it', () async {
    tick = const Duration(seconds: 30);
    final results = <SyncResult>[];
    do {
      results.add(await runner.run(SyncTrigger.manual));
    } while (results.last == SyncResult.paused && results.length < 40);

    expect(results, contains(SyncResult.paused));
    expect(results.last, SyncResult.completed);
    expect((await runs()).single.outcome, SyncOutcome.succeeded);
    expect(
      hn.rankingCalls,
      hasLength(FeedKind.values.length),
      reason: 'ranking is not repeated on resume',
    );
    expect(hn.threadCalls.toSet(), hn.threadCalls.toList().toSet());
    expect(saver.saved.toSet(), {1, 2, 3, 4});
    expect(saver.saved, hasLength(4));
  });

  test('a stop request leaves the run open for the next one', () async {
    saver.onSave = (_) => runner.requestStop();
    expect(await runner.run(SyncTrigger.manual), SyncResult.stopped);
    expect((await runs()).single.finishedAt, isNull);
    expect(saver.saved.length, inInclusiveRange(1, 2));
    expect(saver.cancelled, isTrue);

    saver.onSave = null;
    expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
    expect(saver.saved.toSet(), {1, 2, 3, 4});
    expect(saver.saved, hasLength(4));
  });

  test(
    'a start after the working process died does nothing but ask for a retry',
    () async {
      saver.onSave = (_) => runner.requestStop();
      await runner.run(SyncTrigger.manual);
      final run = (await runs()).single;
      await syncs.setExecuting(run.id, value: true);
      final fetched = saver.saved.length;
      final rankings = [...hn.rankingCalls];
      notifier.events.clear();

      saver.onSave = null;
      expect(await runner.run(SyncTrigger.manual), SyncResult.interrupted);
      expect(SyncResult.interrupted.wantsRetry, isTrue);
      expect(saver.saved, hasLength(fetched));
      expect(hn.rankingCalls, rankings);
      expect(
        notifier.events,
        isEmpty,
        reason: 'no notification flashes for it',
      );

      expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
      expect(saver.saved.toSet(), {1, 2, 3, 4});
      expect((await runs()).single.outcome, SyncOutcome.succeeded);
    },
  );

  test('stopping now hands the run back before the checkpoint', () async {
    late Future<void> stopped;
    saver.onSave = (_) => stopped = runner.stopNow();
    expect(await runner.run(SyncTrigger.manual), SyncResult.stopped);
    await stopped;
    final run = (await runs()).single;
    expect(run.executing, isFalse);
    expect(run.finishedAt, isNull);
  });

  test('stopping now clears the progress notification itself', () async {
    // The engine is torn down once stopNow returns, so the run's own cleanup
    // may never happen.
    late Future<bool> endedByStop;
    saver.onSave = (_) => endedByStop = runner.stopNow().then(
      (_) => notifier.events.contains('ended'),
    );
    await runner.run(SyncTrigger.manual);
    expect(await endedByStop, isTrue);
  });

  test('only a finished run is not retried', () {
    final retried = [
      for (final result in SyncResult.values)
        if (result.wantsRetry) result,
    ];
    expect(retried, [
      SyncResult.paused,
      SyncResult.stopped,
      SyncResult.interrupted,
    ]);
  });

  test('a run that pauses or stops is not left marked as running', () async {
    saver.onSave = (_) => runner.requestStop();
    await runner.run(SyncTrigger.manual);
    expect((await runs()).single.executing, isFalse);
  });

  test('losing Wi-Fi in the middle of the pages ends them early', () async {
    saver.onSave = (_) => probe.kind = ConnectionKind.mobile;
    expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
    expect(saver.saved.length, inInclusiveRange(1, 2));
    expect(
      (await items(SyncItemKind.page))
          .where((i) => i.status == SyncItemStatus.pending),
      isNotEmpty,
    );
  });

  test(
    'no connection at all in the pages phase pauses the run to be retried',
    () async {
      saver.onSave = (_) => probe.kind = ConnectionKind.none;
      expect(await runner.run(SyncTrigger.manual), SyncResult.paused);
      expect((await runs()).single.finishedAt, isNull);

      probe.kind = ConnectionKind.wifi;
      saver.onSave = null;
      expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
      expect(saver.saved.toSet(), {1, 2, 3, 4});
    },
  );

  test(
    'a page the saver could not attempt for want of a network pauses',
    () async {
      saver.unreachable.add(2);
      expect(await runner.run(SyncTrigger.manual), SyncResult.paused);
      expect(
        (await items(SyncItemKind.page))
            .where((i) => storyOf(i) == 2)
            .single
            .status,
        SyncItemStatus.pending,
      );
    },
  );

  group('the connection is checked before every item', () {
    Future<Iterable<SyncItemRow>> pendingComments() async =>
        (await items(SyncItemKind.comments))
            .where((i) => i.status == SyncItemStatus.pending);

    test(
      'a Wi-Fi only run that lands on mobile data pauses in the comments',
      () async {
        hn.onThread = (_) => probe.kind = ConnectionKind.mobile;
        expect(await runner.run(SyncTrigger.scheduled), SyncResult.paused);
        expect(await pendingComments(), isNotEmpty);
        expect(saver.saved, isEmpty);
        expect((await runs()).single.finishedAt, isNull);

        hn.onThread = null;
        probe.kind = ConnectionKind.wifi;
        expect(await runner.run(SyncTrigger.scheduled), SyncResult.completed);
        expect(await pendingComments(), isEmpty);
        expect(saver.saved.toSet(), {1, 2, 3, 4});
        expect(await runs(), hasLength(1));
      },
    );

    test(
      'a Wi-Fi only run that lands on mobile data pauses in the pages',
      () async {
        saver.onSave = (_) => probe.kind = ConnectionKind.mobile;
        expect(await runner.run(SyncTrigger.scheduled), SyncResult.paused);
        expect((await runs()).single.finishedAt, isNull);
        expect(saver.saved.length, inInclusiveRange(1, 2));

        saver.onSave = null;
        probe.kind = ConnectionKind.wifi;
        expect(await runner.run(SyncTrigger.scheduled), SyncResult.completed);
        expect(saver.saved.toSet(), {1, 2, 3, 4});
      },
    );

    test('a manual run keeps fetching text on mobile data', () async {
      hn.onThread = (_) => probe.kind = ConnectionKind.mobile;
      expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
      expect(await pendingComments(), isEmpty);
      expect(saver.saved, isEmpty);
    });

    test(
      'a manual run on mobile data saves pages once Wi-Fi is back',
      () async {
        probe.kind = ConnectionKind.mobile;
        hn.onThread = (_) => probe.kind = ConnectionKind.wifi;
        expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
        expect(saver.saved.toSet(), {1, 2, 3, 4});
      },
    );
  });

  test('a page that is already saved is not captured again', () async {
    await stories.upsertStories([
      const RemoteStory(id: HnStoryId(1), title: 's'),
    ], now);
    await pages.recordCaptured(
      storyId: const HnStoryId(1),
      kind: PageKind.mhtml,
      relativePath: 'pages/1.mhtml',
      bytes: 5,
      now: now,
    );
    await runner.run(SyncTrigger.manual);
    expect(saver.saved, isNot(contains(1)));
  });

  test(
    'threads the user opened are refreshed although off every feed',
    () async {
      await stories.replaceThread((await hn.thread(const HnStoryId(99)))!, now);
      await db
          .into(db.threadStates)
          .insert(
            ThreadStatesCompanion.insert(
              storyId: const HnStoryId(99),
              lastOpenedAt: now,
            ),
          );
      hn.threadCalls.clear();
      now = now.add(const Duration(hours: 5));
      await runner.run(SyncTrigger.manual);
      expect(hn.threadCalls, contains(99));
    },
  );

  test('turned-off feeds are not fetched', () async {
    await settings.set(Settings.enabledFeeds, {HnFeed.ask});
    await runner.run(SyncTrigger.manual);
    expect(hn.rankingCalls, [HnFeed.ask, LobstersFeed.hottest]);
    expect(await stories.story(const HnStoryId(1)), isNull);
    expect(await stories.story(const HnStoryId(5)), isNotNull);
  });

  group('with stories on both sites', () {
    const a = LobstersStoryId('aaaaaa');
    const b = LobstersStoryId('bbbbbb');
    final day = dayBoundsUtc(
      const LocalDay(2026, 10, 10),
      offsetAt: (_) => Duration.zero,
    );

    Future<List<FeedEntry>> top() =>
        stories.watchFeeds([HnFeed.top, LobstersFeed.hottest], day).first;

    setUp(() {
      hn.lobsters.addAll([a, b]);
      hn.lobstersUrls[a] = Uri.parse('https://a.example/');
      // Story 2 on Hacker News links here too.
      hn.lobstersUrls[b] = Uri.parse('https://www.example.com/2/');
    });

    test('Top takes turns and shows a shared article once', () async {
      expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
      final shown = await top();
      expect(
        [for (final e in shown) e.ids],
        [
          [const HnStoryId(1)],
          [a],
          [const HnStoryId(2), b],
          [const HnStoryId(3)],
        ],
      );
      final comments = await stories.watchComments(a).first;
      expect(comments.single.id, const LobstersCommentId('aaaaaac'));
    });

    test('a shared article is saved once and found from both posts', () async {
      await runner.run(SyncTrigger.manual);
      expect(saver.savedUrls.where((u) => u.contains('example.com/2')), [
        'https://example.com/2',
      ]);
      expect((await pages.watch(b).first)!.storyId, const HnStoryId(2));
      expect((await stories.watchElsewhere(b).first)!.id, const HnStoryId(2));
      expect((await stories.watchElsewhere(const HnStoryId(2)).first)!.id, b);
      expect(await stories.watchElsewhere(a).first, isNull);
    });

    test(
      'Lobsters being down keeps its stories and updates the rest',
      () async {
        await runner.run(SyncTrigger.manual);
        hn.failingFeeds.add(LobstersFeed.hottest);
        hn.rankings[HnFeed.top] = [7];
        now = now.add(const Duration(hours: 5));
        expect(await runner.run(SyncTrigger.manual), SyncResult.completed);
        final shown = {for (final e in await top()) ...e.ids};
        expect(shown, containsAll(<StoryId>[a, b, const HnStoryId(7)]));
      },
    );

    test('a Lobsters thread is read again only when its count moved', () async {
      await runner.run(SyncTrigger.manual);
      expect(hn.lobstersThreadCalls, unorderedEquals([a, b]));
      hn.lobstersThreadCalls.clear();
      hn.lobstersCounts[b] = 9;
      now = now.add(const Duration(days: 1));
      await runner.run(SyncTrigger.scheduled);
      expect(hn.lobstersThreadCalls, [b]);
    });

    test('turned off, Lobsters is neither asked nor shown', () async {
      await settings.set(Settings.enabledSites, {Site.hackerNews});
      await runner.run(SyncTrigger.manual);
      expect(hn.rankingCalls, isNot(contains(LobstersFeed.hottest)));
      expect(hn.lobstersThreadCalls, isEmpty);
    });
  });
}
