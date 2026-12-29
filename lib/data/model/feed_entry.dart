import 'package:drift/drift.dart' show Value;
import 'package:offline_hn/data/db/database.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/page_enums.dart';
import 'package:offline_hn/data/model/site.dart';

/// A row in a list of stories.
class FeedEntry {
  const FeedEntry({
    required this.story,
    required this.bestRank,
    this.page,
    this.other,
  });

  final StoryRow story;
  final int bestRank;
  final PageCopyRow? page;

  /// The same article on the other site, when a list shows both as one.
  final StoryRow? other;

  /// Both posts of the article, the one the row opens first.
  List<StoryId> get ids => [story.id, ?other?.id];

  bool get read => story.read || (other?.read ?? false);
  bool get saved => story.saved || (other?.saved ?? false);

  List<Site> get sites => [
    for (final site in Site.values)
      if (ids.any((id) => id.site == site)) site,
  ];

  bool get hasCopy => isUsable(page);

  /// A text post has no page to save: its text comes with the comments.
  bool get readableOffline => hasCopy || story.url == null;

  static bool isUsable(PageCopyRow? page) =>
      page != null && page.status == PageStatus.ok && page.relativePath != null;

  /// Whether a list would show this entry exactly like [other]. The times a
  /// sync stamps on every story it touches are not shown.
  bool showsSameAs(FeedEntry that) =>
      bestRank == that.bestRank &&
      hasCopy == that.hasCopy &&
      _sameStory(story, that.story) &&
      _sameStory(other, that.other);

  static bool _sameStory(StoryRow? a, StoryRow? b) {
    if (a == null || b == null) return a == b;
    return a.copyWith(
          lastSeen: b.lastSeen,
          commentsFetchedAt: Value(b.commentsFetchedAt),
          commentsFetchedCount: Value(b.commentsFetchedCount),
        ) ==
        b;
  }
}

bool showSameEntries(List<FeedEntry> a, List<FeedEntry> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!a[i].showsSameAs(b[i])) return false;
  }
  return true;
}
