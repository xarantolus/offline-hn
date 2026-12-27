import 'package:offline_hn/data/api/endpoints.dart';
import 'package:offline_hn/data/api/firebase_json.dart';
import 'package:offline_hn/data/api/hn_http.dart';
import 'package:offline_hn/data/api/models.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';

class FirebaseClient {
  const FirebaseClient(this._http);

  final HnHttp _http;

  Future<List<HnStoryId>> ranking(HnFeed feed) async =>
      parseRanking(await _http.getJson(HnEndpoints.feed(feed)));

  Future<RemoteStory?> story(HnStoryId id) async => parseFirebaseStory(
    await _http.getJson(HnEndpoints.firebaseItem(id.number)),
  );
}
