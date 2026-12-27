import 'package:drift/drift.dart';
import 'package:offline_hn/data/db/database.dart';
import 'package:offline_hn/data/model/article_key.dart';

/// The post of [story]'s article on the other site, the one with the most
/// comments when there are several. Null when it is not stored.
Future<StoryRow?> sameArticleElsewhere(AppDatabase db, StoryRow story) async {
  final key = articleKey(story.url);
  final domain = story.domain;
  if (key == null || domain == null) return null;
  final candidates =
      await (db.select(db.stories)
            ..where((s) => s.domain.equals(domain) & s.hidden.equals(false))
            ..orderBy([(s) => OrderingTerm.desc(s.commentCount)]))
          .get();
  for (final candidate in candidates) {
    if (candidate.id.site != story.id.site &&
        articleKey(candidate.url) == key) {
      return candidate;
    }
  }
  return null;
}
