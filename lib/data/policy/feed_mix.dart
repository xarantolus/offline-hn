import 'package:offline_hn/data/model/article_key.dart';
import 'package:offline_hn/data/model/feed_entry.dart';

/// One list out of several, taking a story from each in turn: points mean
/// different things on different sites, the order on each does not. The rest
/// of the longest follows once the others run out.
///
/// An article posted on both sites is one row, where the first of the two
/// would be, and opens the discussion with more comments.
List<FeedEntry> mixFeeds(List<List<FeedEntry>> feeds) {
  if (feeds.length == 1) return feeds.single;
  final out = <FeedEntry>[];
  final placeOf = <String, int>{};
  final longest = feeds.fold(0, (m, f) => f.length > m ? f.length : m);
  for (var i = 0; i < longest; i++) {
    for (final feed in feeds) {
      if (i >= feed.length) continue;
      final entry = feed[i];
      final key = articleKey(entry.story.url);
      final place = key == null ? null : placeOf[key];
      if (place != null && _canJoin(out[place], entry)) {
        out[place] = _joined(out[place], entry);
        continue;
      }
      if (key != null) placeOf.putIfAbsent(key, () => out.length);
      out.add(entry);
    }
  }
  return out;
}

bool _canJoin(FeedEntry a, FeedEntry b) =>
    a.other == null && a.story.id.site != b.story.id.site;

FeedEntry _joined(FeedEntry a, FeedEntry b) {
  final (first, second) = b.story.commentCount > a.story.commentCount
      ? (b, a)
      : (a, b);
  return FeedEntry(
    story: first.story,
    other: second.story,
    bestRank: a.bestRank,
    page: first.hasCopy || !second.hasCopy ? first.page : second.page,
  );
}
