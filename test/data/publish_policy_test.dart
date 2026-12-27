import 'package:flutter_test/flutter_test.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/sync_enums.dart';
import 'package:offline_hn/data/policy/publish_policy.dart';

import '../ids.dart';

void main() {
  const done = SyncItemStatus.done;
  const failed = SyncItemStatus.failed;
  const pending = SyncItemStatus.pending;

  Set<FeedKind> ready(
    Map<FeedKind, List<int>> rankings,
    Map<int, SyncItemStatus> threads,
  ) => feedsReadyToPublish(
    rankings: {
      for (final MapEntry(:key, :value) in rankings.entries)
        key: hnStories(value),
    },
    threads: {
      for (final MapEntry(:key, :value) in threads.entries)
        HnStoryId(key): value,
    },
  );

  test('a feed waits while any of its threads is still pending', () {
    expect(
      ready(
        {
          HnFeed.top: [1, 2, 3],
        },
        {1: done, 2: pending, 3: done},
      ),
      isEmpty,
    );
  });

  test('each feed is judged on its own threads', () {
    expect(
      ready(
        {
          HnFeed.top: [1, 2],
          HnFeed.ask: [3],
        },
        {1: done, 2: pending, 3: done},
      ),
      {HnFeed.ask},
    );
  });

  test('a failed thread does not hold the feed back', () {
    expect(
      ready(
        {
          HnFeed.top: [1, 2, 3],
        },
        {1: done, 2: failed, 3: done},
      ),
      {HnFeed.top},
    );
  });

  test('every thread failing is an outage and keeps the old feed', () {
    expect(
      ready(
        {
          HnFeed.top: [1, 2],
        },
        {1: failed, 2: failed},
      ),
      isEmpty,
    );
  });

  test('stories with nothing to fetch count as ready', () {
    expect(
      ready({
        HnFeed.top: [1, 2],
        HnFeed.best: [],
      }, {}),
      {HnFeed.top, HnFeed.best},
    );
    expect(
      ready(
        {
          HnFeed.top: [1, 2],
        },
        {2: done},
      ),
      {HnFeed.top},
    );
  });
}
