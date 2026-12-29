import 'package:flutter_test/flutter_test.dart';
import 'package:offline_hn/data/db/database.dart';
import 'package:offline_hn/data/model/feed_entry.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/page_enums.dart';
import 'package:offline_hn/data/policy/story_hiding.dart';

import '../ids.dart';

const _unread = StoryFilter(hideRead: true);
const _offline = StoryFilter(onlyOffline: true);

FeedEntry _entry(
  int id, {
  bool read = false,
  PageStatus? page,
  bool textPost = false,
}) => FeedEntry(
  bestRank: id,
  page: page == null
      ? null
      : PageCopyRow(
          storyId: HnStoryId(id),
          kind: PageKind.mhtml,
          relativePath: page == PageStatus.ok ? '$id.mhtml' : null,
          bytes: 1,
          capturedAt: DateTime.utc(2026, 10, 1),
          status: page,
        ),
  story: StoryRow(
    searchKey: id,
    id: HnStoryId(id),
    title: 'Story $id',
    url: textPost ? null : 'https://example.com/$id',
    commentCount: 0,
    type: 'story',
    firstSeen: DateTime.utc(2026, 10, 1),
    lastSeen: DateTime.utc(2026, 10, 1),
    read: read,
    saved: false,
    hidden: false,
  ),
);

List<int> _ids(List<FeedEntry> entries) => [
  for (final e in entries) e.story.id.number,
];

void main() {
  final list = [_entry(1, read: true), _entry(2), _entry(3, read: true)];

  test('turning the option on hides what is read and says which', () {
    final hiding = StoryHiding();
    hiding.update(list, filter: StoryFilter.none);
    final changed = hiding.update(list, filter: _unread);
    expect(numbersOf(changed.hidden), {1, 3});
    expect(_ids(hiding.visible(list)), [2]);
  });

  test('turning it off shows everything again and says which came back', () {
    final hiding = StoryHiding(_unread)..update(list, filter: _unread);
    final changed = hiding.update(list, filter: StoryFilter.none);
    expect(numbersOf(changed.shown), {1, 3});
    expect(_ids(hiding.visible(list)), [1, 2, 3]);
  });

  test('a list built with the option on starts without the read ones', () {
    final hiding = StoryHiding(_unread);
    final changed = hiding.update(list, filter: _unread);
    expect(_ids(hiding.visible(list)), [2]);
    expect(changed.hidden, isEmpty);
  });

  test('a story read while the list is open stays until the next build', () {
    final hiding = StoryHiding(_unread)..update(list, filter: _unread);
    final after = [
      _entry(1, read: true),
      _entry(2, read: true),
      _entry(3, read: true),
    ];
    hiding.update(after, filter: _unread);
    expect(_ids(hiding.visible(after)), [2]);
    final rebuilt = StoryHiding(_unread)..update(after, filter: _unread);
    expect(_ids(rebuilt.visible(after)), isEmpty);
  });

  test('a new story that is already read is hidden at once', () {
    final hiding = StoryHiding(_unread)..update(list, filter: _unread);
    final more = [...list, _entry(4, read: true), _entry(5)];
    hiding.update(more, filter: _unread);
    expect(_ids(hiding.visible(more)), [2, 5]);
  });

  test('says when everything is hidden', () {
    final allRead = [_entry(1, read: true), _entry(2, read: true)];
    final hiding = StoryHiding(_unread)..update(allRead, filter: _unread);
    expect(hiding.hidesAll(allRead), isTrue);
    expect(hiding.hidesAll(list), isFalse);
    expect(hiding.hidesAll(const []), isFalse);
  });

  group('only available offline', () {
    final saved = _entry(1, page: PageStatus.ok);
    final failed = _entry(2, page: PageStatus.failed);
    final notSaved = _entry(3);
    final textPost = _entry(4, textPost: true);
    final stories = [saved, failed, notSaved, textPost];

    test('keeps saved pages and posts that have no page', () {
      final hiding = StoryHiding(_offline)..update(stories, filter: _offline);
      expect(_ids(hiding.visible(stories)), [1, 4]);
    });

    test('a story appears once its page has been saved', () {
      final hiding = StoryHiding(_offline)..update(stories, filter: _offline);
      final later = [saved, failed, _entry(3, page: PageStatus.ok), textPost];
      hiding.update(later, filter: _offline);
      expect(_ids(hiding.visible(later)), [1, 3, 4]);
    });

    test('turning it on with read stories hidden only hides more', () {
      final both = [_entry(1, read: true, page: PageStatus.ok), notSaved];
      const filter = StoryFilter(hideRead: true, onlyOffline: true);
      final hiding = StoryHiding(_unread)..update(both, filter: _unread);
      final changed = hiding.update(both, filter: filter);
      expect(numbersOf(changed.hidden), {3});
      expect(hiding.hidesAll(both), isTrue);
    });

    test('turning it off keeps read stories hidden', () {
      final both = [_entry(1, read: true), notSaved];
      const filter = StoryFilter(hideRead: true, onlyOffline: true);
      final hiding = StoryHiding(filter)..update(both, filter: filter);
      final changed = hiding.update(both, filter: _unread);
      expect(numbersOf(changed.shown), {3});
      expect(_ids(hiding.visible(both)), [3]);
    });
  });
}
