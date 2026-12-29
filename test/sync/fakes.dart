import 'dart:io';

import 'package:offline_hn/data/api/models.dart';
import 'package:offline_hn/data/api/story_reader.dart';
import 'package:offline_hn/data/db/database.dart';
import 'package:offline_hn/data/model/discussion_link.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/page_enums.dart';
import 'package:offline_hn/data/model/settings.dart';
import 'package:offline_hn/data/model/sync_enums.dart';
import 'package:offline_hn/data/repository/link_repository.dart';
import 'package:offline_hn/data/repository/page_repository.dart';
import 'package:offline_hn/sync/connection_probe.dart';
import 'package:offline_hn/sync/filter_list_sync.dart';
import 'package:offline_hn/sync/page_files.dart';
import 'package:offline_hn/sync/page_saver.dart';
import 'package:offline_hn/sync/power_saver.dart';
import 'package:offline_hn/sync/schedule_policy.dart';
import 'package:offline_hn/sync/sync_notifier.dart';
import 'package:offline_hn/sync/work_queue.dart';

import '../ids.dart';

class FakeHn implements StoryReader {
  final rankings = <FeedKind, List<int>>{};
  final failingFeeds = <FeedKind>{};
  final failingThreads = <int>{};
  final unindexedThreads = <int>{};
  final kids = <int, List<int>>{};

  /// Replaces the text of the story's first comment in HN order.
  final firstCommentHtml = <int, String>{};
  var failStories = false;
  final rankingCalls = <FeedKind>[];

  /// Lobsters' front page; every story there has one comment.
  final lobsters = <LobstersStoryId>[];
  final lobstersUrls = <LobstersStoryId, Uri>{};
  final lobstersCounts = <LobstersStoryId, int>{};
  final lobstersThreadCalls = <LobstersStoryId>[];
  final threadCalls = <int>[];
  void Function(int id)? onThread;
  var latency = Duration.zero;
  var _threadsInFlight = 0;
  var maxThreadsInFlight = 0;

  @override
  Future<List<StoryId>> ranking(FeedKind kind) async {
    rankingCalls.add(kind);
    if (failingFeeds.contains(kind)) throw Exception('feed down');
    if (kind is LobstersFeed) return [...lobsters];
    return hnStories(rankings[kind] ?? const []);
  }

  @override
  Future<List<RemoteStory>> stories(List<StoryId> ids) async {
    if (failStories) throw Exception('search down');
    return [
      for (final id in ids.whereType<LobstersStoryId>()) _lobstersStory(id),
      for (final id in numbersOf(ids.whereType<HnStoryId>()))
        RemoteStory(
          id: HnStoryId(id),
          title: 'Story $id',
          url: id % 5 == 0 ? null : Uri.parse('https://example.com/$id'),
          points: id,
        ),
    ];
  }

  @override
  Future<RemoteThread?> linkedThread(HnItemLink link) =>
      thread(HnStoryId(link.number));

  @override
  Future<RemoteThread?> thread(StoryId story) async => switch (story) {
    HnStoryId(:final number) => await _thread(number),
    LobstersStoryId() => _lobstersThread(story),
  };

  RemoteStory _lobstersStory(LobstersStoryId id) => RemoteStory(
    id: id,
    title: 'Lobsters ${id.shortId}',
    url: lobstersUrls[id],
    commentCount: lobstersCounts[id] ?? 1,
  );

  RemoteThread _lobstersThread(LobstersStoryId id) {
    lobstersThreadCalls.add(id);
    return RemoteThread(
      story: _lobstersStory(id),
      comments: [
        RemoteComment(id: LobstersCommentId('${id.shortId}c'), text: 'hi'),
      ],
    );
  }

  Future<RemoteThread?> _thread(int id) async {
    threadCalls.add(id);
    onThread?.call(id);
    _threadsInFlight++;
    if (_threadsInFlight > maxThreadsInFlight) {
      maxThreadsInFlight = _threadsInFlight;
    }
    try {
      await Future<void>.delayed(latency);
    } finally {
      _threadsInFlight--;
    }
    if (failingThreads.contains(id)) throw Exception('thread down');
    final story = RemoteStory(
      id: HnStoryId(id),
      title: 'Story $id',
      url: id % 5 == 0 ? null : Uri.parse('https://example.com/$id'),
      commentCount: 2,
    );
    if (unindexedThreads.contains(id)) {
      return RemoteThread(story: story, comments: const []);
    }
    return RemoteThread(
      story: story,
      comments: [
        RemoteComment(id: HnCommentId(id * 100 + 1), text: 'older'),
        RemoteComment(
          id: HnCommentId(id * 100 + 2),
          text: firstCommentHtml[id] ?? 'newer',
        ),
      ],
    );
  }

  @override
  Future<List<CommentId>> rankedTopLevel(StoryId story) async {
    if (story is LobstersStoryId) return const [];
    final id = story.number;
    final ranked = kids[id] ?? [id * 100 + 2, id * 100 + 1];
    return [for (final comment in ranked) HnCommentId(comment)];
  }
}

class FakeProbe implements ConnectionProbe {
  FakeProbe([this.kind = ConnectionKind.wifi]);

  ConnectionKind kind;

  @override
  Future<ConnectionKind> current() async => kind;

  @override
  Stream<ConnectionKind> get changes => const Stream.empty();
}

class FakePower implements PowerSaver {
  var on = false;

  @override
  Future<bool> isOn() async => on;
}

class FakeNotifier implements RunNotifier {
  final events = <String>[];

  @override
  Future<void> appLeft() async => events.add('left');

  @override
  Future<void> appOpened() async => events.add('opened');

  @override
  Future<void> runEnded() async => events.add('ended');

  @override
  Future<void> runStarted() async => events.add('started');
}

class FakeLists implements FilterListSync {
  var ensured = 0;

  @override
  String get directoryPath => '/lists';

  @override
  Future<bool> ensureFresh() async {
    ensured++;
    return true;
  }
}

/// Records pages the way the real saver does, without a WebView.
class FakeSaver implements StoryPageSaver {
  FakeSaver(this.pages, this.clock, this.links, this.files);

  final PageRepository pages;
  final LinkRepository links;
  final PageFiles files;
  final savedLinks = <String>[];
  final failingLinks = <String>{};
  final DateTime Function() clock;
  final saved = <int>[];
  final savedUrls = <String>[];
  final failing = <int>{};
  final unreachable = <int>{};
  void Function(int id)? onSave;
  var cancelled = false;
  var latency = Duration.zero;
  var _inFlight = 0;
  var maxInFlight = 0;

  @override
  void cancel() => cancelled = true;

  @override
  Future<PageStatus?> save(StoryRow story, AppSettings settings) async {
    savedUrls.add(story.url!);
    final id = switch (story.id) {
      HnStoryId(:final number) => number,
      LobstersStoryId() => 0,
    };
    if (id != 0) saved.add(id);
    onSave?.call(id);
    _inFlight++;
    if (_inFlight > maxInFlight) maxInFlight = _inFlight;
    try {
      await Future<void>.delayed(latency);
    } finally {
      _inFlight--;
    }
    if (cancelled && latency > Duration.zero) return null;
    if (unreachable.contains(id)) return null;
    if (failing.contains(id)) {
      await pages.recordFailed(
        storyId: story.id,
        kind: PageKind.mhtml,
        error: 'boom',
        now: clock(),
      );
      return PageStatus.failed;
    }
    await pages.recordCaptured(
      storyId: story.id,
      kind: PageKind.mhtml,
      relativePath: _write('pages/${story.id}.mhtml'),
      bytes: 1000,
      now: clock(),
    );
    return PageStatus.ok;
  }

  String _write(String path) {
    files.fileFor(path)
      ..createSync(recursive: true)
      ..writeAsStringSync('page');
    return path;
  }

  @override
  Future<PageStatus?> saveLink(LinkCopyRow link, AppSettings settings) async {
    savedLinks.add(link.url);
    if (failingLinks.contains(link.url)) {
      await links.recordFailed(
        id: link.id,
        kind: PageKind.mhtml,
        error: 'boom',
        now: clock(),
      );
      return PageStatus.failed;
    }
    await links.recordCaptured(
      id: link.id,
      kind: PageKind.mhtml,
      relativePath: _write('pages/links/${link.id}.mhtml'),
      bytes: 1000,
      now: clock(),
    );
    return PageStatus.ok;
  }
}

class FakeQueue implements WorkQueue {
  final syncs = <(SyncTrigger, WorkRequirements)>[];
  final daily = <(Duration, WorkRequirements)>[];
  final periodic = <(Duration, WorkRequirements)>[];
  final existing = <ExistingSync>[];
  var periodicCancelled = 0;
  var syncCancelled = 0;

  @override
  Future<void> cancelSync() async => syncCancelled++;

  @override
  Future<void> cancelPeriodic() async => periodicCancelled++;

  @override
  Future<void> enqueueSync(
    SyncTrigger trigger,
    WorkRequirements requirements, {
    ExistingSync existing = ExistingSync.join,
  }) async {
    syncs.add((trigger, requirements));
    this.existing.add(existing);
  }

  @override
  Future<void> scheduleDaily(
    Duration delay,
    WorkRequirements requirements, {
    bool afterRun = false,
  }) async => daily.add((delay, requirements));

  @override
  Future<void> schedulePeriodic(
    Duration every,
    WorkRequirements requirements,
  ) async => periodic.add((every, requirements));
}

PageFiles tempPageFiles() =>
    PageFiles(Directory.systemTemp.createTempSync('offline_hn_pages'));
