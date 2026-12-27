import 'package:offline_hn/data/model/article_key.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/page_enums.dart';
import 'package:offline_hn/data/model/site.dart';

const maxPageBytes = 25 * 1024 * 1024;
const maxLinkPageBytes = 8 * 1024 * 1024;
bool exceedsPageLimit(int bytes, {int limit = maxPageBytes}) => bytes > limit;

const failedCaptureRetryAfter = Duration(hours: 6);

const _captureDepth = <FeedKind, int>{
  HnFeed.top: 60,
  HnFeed.best: 60,
  HnFeed.ask: 30,
  HnFeed.show: 30,
  LobstersFeed.hottest: 50,
};

class RankedStory {
  const RankedStory(this.id, this.url);

  final StoryId id;
  final String? url;
}

class ExistingPage {
  const ExistingPage(this.status, this.capturedAt);

  final PageStatus status;
  final DateTime capturedAt;
}

/// Feeds are interleaved by rank so the front pages of all of them are
/// captured before the tail of any one. A failed capture is retried, but not
/// on every run. An article posted on both sites is captured for one of them.
List<StoryId> selectCaptureTargets({
  required Map<FeedKind, List<RankedStory>> rankings,
  required Map<StoryId, ExistingPage> existing,
  required DateTime now,
}) {
  final chosen = <StoryId>{};
  final savedFor = <String, Site>{
    for (final list in rankings.values)
      for (final story in list)
        if (existing[story.id]?.status == PageStatus.ok)
          ?articleKey(story.url): story.id.site,
  };
  final deepest = _captureDepth.values.reduce((a, b) => a > b ? a : b);
  for (var rank = 0; rank < deepest; rank++) {
    for (final kind in FeedKind.values) {
      final list = rankings[kind];
      if (list == null || rank >= list.length || rank >= _captureDepth[kind]!) {
        continue;
      }
      final story = list[rank];
      final key = articleKey(story.url);
      if (key == null || !_needsCapture(existing[story.id], now)) continue;
      final site = story.id.site;
      if (savedFor.putIfAbsent(key, () => site) == site) chosen.add(story.id);
    }
  }
  return chosen.toList();
}

bool _needsCapture(ExistingPage? page, DateTime now) => switch (page?.status) {
  null => true,
  PageStatus.ok || PageStatus.tooLarge => false,
  PageStatus.failed =>
    now.difference(page!.capturedAt) >= failedCaptureRetryAfter,
};
