import 'package:offline_hn/data/api/lobsters_client.dart';
import 'package:offline_hn/data/api/lobsters_json.dart';
import 'package:offline_hn/data/api/models.dart';
import 'package:offline_hn/data/model/item_ids.dart';

/// Lobsters through the JSON it serves for its own pages. The front page
/// already carries the details of its stories, so they cost no request each.
class LobstersSource {
  LobstersSource(this._client);

  static const frontPages = 2;

  final LobstersClient _client;

  /// The front page as last read.
  Map<LobstersStoryId, RemoteStory> _listed = const {};

  Future<List<LobstersStoryId>> hottest() async {
    final listed = <LobstersStoryId, RemoteStory>{};
    for (var page = 1; page <= frontPages; page++) {
      final read = parseLobstersFrontPage(await _client.frontPage(page));
      for (final (id, story) in read) {
        listed.putIfAbsent(id, () => story);
      }
    }
    _listed = listed;
    return listed.keys.toList();
  }

  /// A run resumed by another process has the ranking but not the details, so
  /// the front page is read again. Stories that have left it are omitted.
  Future<List<RemoteStory>> stories(List<LobstersStoryId> ids) async {
    if (_listed.isEmpty) await hottest();
    return [for (final id in ids) ?_listed[id]];
  }

  Future<RemoteThread?> thread(LobstersStoryId id) async {
    final listed = _listed[id];
    if (listed != null && listed.commentCount == 0) {
      return RemoteThread(story: listed, comments: const []);
    }
    return parseLobstersThread(await _client.story(id));
  }
}
