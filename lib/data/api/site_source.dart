import 'package:offline_hn/data/api/hn_http.dart';
import 'package:offline_hn/data/api/hn_source.dart';
import 'package:offline_hn/data/api/lobsters_client.dart';
import 'package:offline_hn/data/api/lobsters_source.dart';
import 'package:offline_hn/data/api/models.dart';
import 'package:offline_hn/data/api/story_reader.dart';
import 'package:offline_hn/data/model/discussion_link.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';

/// Asks each site for its own stories.
class SiteSource implements StoryReader {
  const SiteSource({required this.hackerNews, required this.lobsters});

  factory SiteSource.create({required RequestHold lobstersHold}) {
    final http = HnHttp();
    return SiteSource(
      hackerNews: HnSource.create(http: http),
      lobsters: LobstersSource(LobstersClient(http, lobstersHold)),
    );
  }

  final HnSource hackerNews;
  final LobstersSource lobsters;

  @override
  Future<List<StoryId>> ranking(FeedKind kind) => switch (kind) {
    HnFeed() => hackerNews.ranking(kind),
    LobstersFeed.hottest => lobsters.hottest(),
  };

  @override
  Future<List<RemoteStory>> stories(List<StoryId> ids) async {
    final onHn = ids.whereType<HnStoryId>().toList();
    final onLobsters = ids.whereType<LobstersStoryId>().toList();
    return [
      if (onHn.isNotEmpty) ...await hackerNews.stories(onHn),
      if (onLobsters.isNotEmpty) ...await lobsters.stories(onLobsters),
    ];
  }

  @override
  Future<RemoteThread?> thread(StoryId id) => switch (id) {
    HnStoryId() => hackerNews.thread(id),
    LobstersStoryId() => lobsters.thread(id),
  };

  @override
  Future<RemoteThread?> linkedThread(HnItemLink link) =>
      hackerNews.linkedThread(link);

  @override
  Future<List<CommentId>> rankedTopLevel(StoryId id) async => switch (id) {
    HnStoryId() => await hackerNews.rankedTopLevel(id),
    LobstersStoryId() => const [],
  };
}
