import 'package:offline_hn/data/api/models.dart';
import 'package:offline_hn/data/model/discussion_link.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';

/// Where stories and their threads are read from, whatever the site.
abstract interface class StoryReader {
  Future<List<StoryId>> ranking(FeedKind kind);

  Future<List<RemoteStory>> stories(List<StoryId> ids);

  Future<RemoteThread?> thread(StoryId id);

  /// The whole thread an HN link leads into, also when it names a comment.
  Future<RemoteThread?> linkedThread(HnItemLink link);

  /// Top-level comment ids in the site's order; empty when [thread] already
  /// has that order, or the story is not known.
  Future<List<CommentId>> rankedTopLevel(StoryId id);
}
