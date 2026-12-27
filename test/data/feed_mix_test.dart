import 'package:flutter_test/flutter_test.dart';
import 'package:offline_hn/data/db/database.dart';
import 'package:offline_hn/data/model/article_key.dart';
import 'package:offline_hn/data/model/feed_entry.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/site.dart';
import 'package:offline_hn/data/policy/feed_mix.dart';

FeedEntry _entry(StoryId id, {String? url, int comments = 0}) => FeedEntry(
  bestRank: 1,
  story: StoryRow(
    searchKey: 1,
    id: id,
    title: '$id',
    url: url,
    commentCount: comments,
    type: 'story',
    firstSeen: DateTime.utc(2026),
    lastSeen: DateTime.utc(2026),
    read: false,
    saved: false,
    hidden: false,
  ),
);

FeedEntry _hn(int id, {String? url, int comments = 0}) =>
    _entry(HnStoryId(id), url: url, comments: comments);

FeedEntry _lobsters(String id, {String? url, int comments = 0}) =>
    _entry(LobstersStoryId(id), url: url, comments: comments);

List<String> _ids(List<FeedEntry> entries) => [
  for (final e in entries) e.ids.map((id) => id.stored).join('+'),
];

void main() {
  test('takes one from each in turn, then the rest of the longer one', () {
    final mixed = mixFeeds([
      [_hn(1), _hn(2), _hn(3)],
      [_lobsters('a')],
    ]);
    expect(_ids(mixed), ['hn-1', 'lobsters-a', 'hn-2', 'hn-3']);
  });

  test('the same article is one row, at the better of its places', () {
    final mixed = mixFeeds([
      [_hn(1), _hn(2), _hn(3, url: 'https://www.a.example/x/')],
      [_lobsters('a', url: 'https://a.example/x?utm_source=l')],
    ]);
    expect(_ids(mixed), ['hn-1', 'lobsters-a+hn-3', 'hn-2']);
    expect(mixed[1].sites, Site.values);
  });

  test('the discussion with more comments is the one opened', () {
    const url = 'https://a.example/x';
    expect(
      _ids(
        mixFeeds([
          [_hn(1, url: url, comments: 3)],
          [_lobsters('a', url: url, comments: 9)],
        ]),
      ),
      ['lobsters-a+hn-1'],
    );
  });

  test('two posts on one site stay two rows', () {
    const url = 'https://a.example/x';
    expect(
      _ids(
        mixFeeds([
          [_hn(1, url: url), _hn(2, url: url)],
          [_lobsters('a', url: url)],
        ]),
      ),
      ['hn-1+lobsters-a', 'hn-2'],
    );
  });

  test('posts without a link are never the same article', () {
    expect(
      _ids(
        mixFeeds([
          [_hn(1)],
          [_lobsters('a')],
        ]),
      ),
      ['hn-1', 'lobsters-a'],
    );
  });

  group('articleKey', () {
    test('ignores what does not change the article', () {
      final key = articleKey('https://a.example/x?b=2&a=1');
      for (final same in [
        'http://www.a.example/x/?a=1&b=2',
        'https://A.example/x?a=1&b=2&utm_medium=rss#top',
      ]) {
        expect(articleKey(same), key, reason: same);
      }
    });

    test('keeps what does', () {
      final key = articleKey('https://a.example/x?id=1');
      expect(articleKey('https://a.example/x?id=2'), isNot(key));
      expect(articleKey('https://a.example/y?id=1'), isNot(key));
      expect(articleKey(null), isNull);
    });
  });
}
