import 'package:offline_hn/data/api/algolia_client.dart';
import 'package:offline_hn/data/api/endpoints.dart';
import 'package:offline_hn/data/api/firebase_client.dart';
import 'package:offline_hn/data/api/hn_http.dart';
import 'package:offline_hn/data/api/models.dart';
import 'package:offline_hn/data/model/discussion_link.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';

class HnSource {
  const HnSource({required this.algolia, required this.firebase});

  factory HnSource.create({HnHttp? http}) {
    final shared = http ?? HnHttp();
    return HnSource(
      algolia: AlgoliaClient(shared),
      firebase: FirebaseClient(shared),
    );
  }

  static const _fallbackConcurrency = 8;

  final AlgoliaClient algolia;
  final FirebaseClient firebase;

  Future<List<HnStoryId>> ranking(HnFeed feed) => firebase.ranking(feed);

  /// Metadata in the order of [ids]. Ids neither source knows are omitted;
  /// an Algolia failure propagates rather than costing one Firebase request
  /// per id.
  Future<List<RemoteStory>> stories(List<HnStoryId> ids) async {
    final found = <StoryId, RemoteStory>{};
    for (var i = 0; i < ids.length; i += HnEndpoints.maxIdsPerSearch) {
      final chunk = ids.sublist(
        i,
        (i + HnEndpoints.maxIdsPerSearch).clamp(0, ids.length),
      );
      for (final story in await algolia.stories(chunk)) {
        found[story.id] = story;
      }
    }

    final missing = ids.where((id) => !found.containsKey(id)).toList();
    for (var i = 0; i < missing.length; i += _fallbackConcurrency) {
      final batch = missing.skip(i).take(_fallbackConcurrency);
      final fetched = await Future.wait(batch.map(firebase.story));
      for (final story in fetched) {
        if (story != null) found[story.id] = story;
      }
    }

    return [for (final id in ids) ?found[id]];
  }

  /// A story Algolia has not indexed yet comes back from Firebase with no
  /// comments: its tree would take one request per comment.
  Future<RemoteThread?> thread(HnStoryId id) async {
    final indexed = await algolia.item(id.number);
    return indexed is RemoteThread ? indexed : await _bareThread(id);
  }

  Future<RemoteThread?> _bareThread(HnStoryId id) async {
    final story = await firebase.story(id);
    if (story == null) return null;
    return RemoteThread(story: story, comments: const []);
  }

  /// The whole thread, also when the link names one of its comments.
  Future<RemoteThread?> linkedThread(HnItemLink link) async =>
      switch (await algolia.item(link.number)) {
        final RemoteThread thread => thread,
        CommentOfStory(:final storyId?) => await thread(storyId),
        CommentOfStory() => null,
        null => await _bareThread(HnStoryId(link.number)),
      };

  Future<List<HnCommentId>> rankedTopLevel(HnStoryId id) async =>
      (await firebase.story(id))?.kids ?? const [];
}
