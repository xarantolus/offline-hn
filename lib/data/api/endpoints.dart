import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';

abstract final class HnEndpoints {
  static const lobstersHost = 'lobste.rs';
  static const firebaseHost = 'hacker-news.firebaseio.com';
  static const algoliaHost = 'hn.algolia.com';

  static const maxIdsPerSearch = 100;

  static Uri feed(HnFeed feed) => Uri.https(
    firebaseHost,
    '/v0/${switch (feed) {
      HnFeed.top => 'topstories',
      HnFeed.best => 'beststories',
      HnFeed.ask => 'askstories',
      HnFeed.show => 'showstories',
    }}.json',
  );

  /// 25 stories a page, from 1.
  static Uri lobstersFrontPage(int page) =>
      Uri.https(lobstersHost, page == 1 ? '/hottest.json' : '/page/$page.json');

  static Uri lobstersStory(LobstersStoryId id) =>
      Uri.https(lobstersHost, '/s/${id.shortId}.json');

  static Uri firebaseItem(int id) =>
      Uri.https(firebaseHost, '/v0/item/$id.json');

  static Uri algoliaItem(int id) => Uri.https(algoliaHost, '/api/v1/items/$id');

  static Uri algoliaStories(List<HnStoryId> ids) {
    assert(ids.length <= maxIdsPerSearch);
    return Uri.https(algoliaHost, '/api/v1/search', {
      'tags': 'story,(${ids.map((id) => 'story_${id.number}').join(',')})',
      'hitsPerPage': '${ids.length}',
    });
  }
}
