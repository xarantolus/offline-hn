import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:offline_hn/data/api/hn_http.dart';
import 'package:offline_hn/data/api/lobsters_client.dart';
import 'package:offline_hn/data/api/lobsters_json.dart';
import 'package:offline_hn/data/api/lobsters_source.dart';
import 'package:offline_hn/data/model/comment_tree.dart';
import 'package:offline_hn/data/model/discussion_link.dart';
import 'package:offline_hn/data/model/item_ids.dart';

Map<String, Object?> _story(String id, {int comments = 1, String url = ''}) => {
  'short_id': id,
  'created_at': '2026-10-10T05:00:00.000-05:00',
  'title': 'Story $id',
  'url': url,
  'score': 12,
  'comment_count': comments,
  'description': '',
  'submitter_user': 'alice',
  'tags': ['web'],
};

Map<String, Object?> _comment(
  String id, {
  String? parent,
  bool deleted = false,
}) => {
  'short_id': id,
  'created_at': '2026-10-10T06:00:00.000-05:00',
  'is_deleted': deleted,
  'is_moderated': false,
  'parent_comment': parent,
  'comment': '<p>$id</p>',
  'commenting_user': 'bob',
};

class _Hold implements RequestHold {
  DateTime? time;

  @override
  Future<DateTime?> until() async => time;

  @override
  Future<void> holdUntil(DateTime until) async => time = until;
}

void main() {
  final now = DateTime.utc(2026, 10, 10, 12);
  const a = LobstersStoryId('aaaaaa');
  const b = LobstersStoryId('bbbbbb');
  late _Hold hold;
  late List<http.Request> requests;

  LobstersClient client(
    http.Response Function(Uri uri) answer, {
    Duration pause = Duration.zero,
  }) => LobstersClient(
    HnHttp(
      client: MockClient((request) async {
        requests.add(request);
        return answer(request.url);
      }),
    ),
    hold,
    pause: pause,
    clock: () => now,
  );

  http.Response json(Object? value) => http.Response(jsonEncode(value), 200);

  setUp(() {
    hold = _Hold();
    requests = [];
  });

  group('the JSON', () {
    test(
      'a text post has no address, and times are read with their offset',
      () {
        final (id, story) = parseLobstersFrontPage([_story('aaaaaa')]).single;
        expect(id, a);
        expect(story.url, isNull);
        expect(story.text, isNull);
        expect(story.by, 'alice');
        expect(story.time!.toUtc(), DateTime.utc(2026, 10, 10, 10));
      },
    );

    test('the flat list becomes a tree in the order of the site', () {
      final thread = parseLobstersThread({
        ..._story('aaaaaa'),
        'comments': [
          _comment('c1'),
          _comment('c2', parent: 'c1'),
          _comment('c3', parent: 'c2', deleted: true),
          _comment('c4'),
          _comment('c5', parent: 'gone'),
        ],
      })!;
      final flat = flattenComments(thread.comments);
      expect(
        [
          for (final f in flat)
            (f.comment.id.stored, f.depth, f.parent?.stored),
        ],
        [
          ('lobsters-c1', 0, null),
          ('lobsters-c2', 1, 'lobsters-c1'),
          ('lobsters-c3', 2, 'lobsters-c2'),
          ('lobsters-c4', 0, null),
          ('lobsters-c5', 0, null),
        ],
      );
      expect(flat[2].comment.deleted, isTrue);
      expect(flat[2].comment.text, isNull);
    });

    test('an id that could not be one is dropped, not used in a path', () {
      expect(parseLobstersFrontPage([_story('../../x'), _story('')]), isEmpty);
    });
  });

  group('requests', () {
    test('name the app', () async {
      await client((_) => json(<Object?>[])).frontPage(1);
      expect(requests.single.headers['User-Agent'], contains('OfflineHN'));
    });

    test('go out one at a time with a pause between them', () async {
      const pause = Duration(milliseconds: 60);
      final lobsters = client((_) => json(<Object?>[]), pause: pause);
      final watch = Stopwatch()..start();
      await Future.wait([for (var i = 1; i <= 3; i++) lobsters.frontPage(i)]);
      expect(watch.elapsed, greaterThanOrEqualTo(pause * 2));
    });

    test('stop when told so, until the time given', () async {
      final reset = now.add(const Duration(minutes: 5));
      final lobsters = client(
        (_) => http.Response(
          '',
          429,
          headers: {
            'ratelimit-reset': '${reset.millisecondsSinceEpoch ~/ 1000}',
          },
        ),
      );
      await expectLater(lobsters.story(a), throwsA(isA<HnApiException>()));
      expect(hold.time!.toUtc(), reset);
      await expectLater(lobsters.story(b), throwsA(isA<HnApiException>()));
      expect(requests, hasLength(1));

      hold.time = now.subtract(const Duration(seconds: 1));
      await expectLater(lobsters.story(b), throwsA(isA<HnApiException>()));
      expect(requests, hasLength(2));
    });

    test('the wait is read as seconds too, and is never endless', () {
      Duration wait(Map<String, String> headers) =>
          LobstersClient.holdEnd(headers, now).difference(now);
      expect(wait({'retry-after': '90'}), const Duration(seconds: 90));
      expect(wait({}), const Duration(minutes: 10));
      expect(wait({'ratelimit-reset': '1'}), const Duration(seconds: 1));
      expect(wait({'ratelimit-reset': '999999999'}), const Duration(days: 1));
    });
  });

  group('the source', () {
    LobstersSource source() => LobstersSource(
      client(
        (uri) => switch (uri.path) {
          '/hottest.json' => json([_story('aaaaaa'), _story('bbbbbb')]),
          '/page/2.json' => json([
            _story('bbbbbb'),
            _story('cccccc', comments: 0),
          ]),
          '/s/aaaaaa.json' => json({
            ..._story('aaaaaa'),
            'comments': [_comment('c1')],
          }),
          _ => http.Response('', 404),
        },
      ),
    );

    test(
      'the listing gives ranking and details without more requests',
      () async {
        final lobsters = source();
        final ids = await lobsters.hottest();
        expect(ids, [a, b, const LobstersStoryId('cccccc')]);
        expect(await lobsters.stories(ids), hasLength(3));
        expect(requests, hasLength(2));
      },
    );

    test('a story without comments needs no request for its thread', () async {
      final lobsters = source();
      await lobsters.hottest();
      requests.clear();
      final thread = await lobsters.thread(const LobstersStoryId('cccccc'));
      expect(thread!.comments, isEmpty);
      expect(requests, isEmpty);
      expect((await lobsters.thread(a))!.comments, hasLength(1));
      expect(await lobsters.thread(b), isNull);
    });
  });

  group('DiscussionLink', () {
    DiscussionLink? of(String url) => DiscussionLink.of(Uri.parse(url));

    test('reads the links Hacker News makes', () {
      final item = of('https://news.ycombinator.com/item?id=7&p=2')!;
      expect((item as HnItemLink).number, 7);
      expect(item.comment, isNull);
      final context = of('https://news.ycombinator.com/item?id=7#8')!;
      expect((context as HnItemLink).comment, const HnCommentId(8));
      expect(context.leadsTo(const HnStoryId(7)), isTrue);
      expect(context.leadsTo(const LobstersStoryId('7')), isFalse);
    });

    test('reads the links Lobsters makes', () {
      final story = of('https://lobste.rs/s/aaaaaa/some_title#c_ab12')!;
      expect((story as LobstersStoryLink).story, a);
      expect(story.comment, const LobstersCommentId('ab12'));
      final comment = of('https://lobste.rs/c/ab12')!;
      expect(
        (comment as LobstersCommentLink).comment,
        const LobstersCommentId('ab12'),
      );
    });

    test('anything else is an ordinary link', () {
      for (final url in [
        'https://news.ycombinator.com/newsguidelines.html',
        'https://news.ycombinator.com/item?id=abc',
        'https://example.com/item?id=5',
        'https://lobste.rs/t/web',
        'https://lobste.rs/s/',
      ]) {
        expect(of(url), isNull, reason: url);
      }
    });
  });
}
