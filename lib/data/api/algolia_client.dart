import 'package:offline_hn/data/api/algolia_json.dart';
import 'package:offline_hn/data/api/endpoints.dart';
import 'package:offline_hn/data/api/hn_http.dart';
import 'package:offline_hn/data/api/models.dart';
import 'package:offline_hn/data/model/item_ids.dart';

class AlgoliaClient {
  const AlgoliaClient(this._http);

  final HnHttp _http;

  /// Stories Algolia has not indexed yet are simply absent from the result.
  Future<List<RemoteStory>> stories(List<HnStoryId> ids) async {
    if (ids.isEmpty) return const [];
    return parseSearchHits(
      await _http.getJson(HnEndpoints.algoliaStories(ids)),
    );
  }

  /// Null when Algolia does not know the item (404).
  Future<HnItem?> item(int number) async {
    try {
      return parseItem(await _http.getJson(HnEndpoints.algoliaItem(number)));
    } on HnApiException catch (e) {
      if (e.isNotFound) return null;
      rethrow;
    }
  }
}
