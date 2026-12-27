import 'package:flutter/foundation.dart';
import 'package:offline_hn/data/model/item_ids.dart';

/// A link to a discussion on one of the sites, which can open in the app.
@immutable
sealed class DiscussionLink {
  const DiscussionLink();

  /// Null for a link to anything else.
  static DiscussionLink? of(Uri uri) {
    final host = uri.host.startsWith('www.') ? uri.host.substring(4) : uri.host;
    return switch (host) {
      'news.ycombinator.com' => _hackerNews(uri),
      'lobste.rs' => _lobsters(uri),
      _ => null,
    };
  }

  /// HN's "context" links name the thread and put the comment in the
  /// fragment: `item?id=<story>#<comment>`.
  static DiscussionLink? _hackerNews(Uri uri) {
    final number = uri.path == '/item'
        ? int.tryParse(uri.queryParameters['id'] ?? '')
        : null;
    if (number == null) return null;
    final comment = int.tryParse(uri.fragment);
    return HnItemLink(
      number,
      comment: comment == null ? null : HnCommentId(comment),
    );
  }

  /// `/s/<story>/<title>#c_<comment>`, or `/c/<comment>`.
  static DiscussionLink? _lobsters(Uri uri) {
    final path = uri.pathSegments;
    if (path.length < 2 || !isLobstersShortId(path[1])) return null;
    switch (path[0]) {
      case 's':
        final comment = uri.fragment.startsWith('c_')
            ? uri.fragment.substring(2)
            : '';
        return LobstersStoryLink(
          LobstersStoryId(path[1]),
          comment: isLobstersShortId(comment)
              ? LobstersCommentId(comment)
              : null,
        );
      case 'c':
        return LobstersCommentLink(LobstersCommentId(path[1]));
      default:
        return null;
    }
  }

  /// Whether this leads to [story] itself.
  bool leadsTo(StoryId story);
}

/// HN numbers stories and comments alike, so the link does not say which of
/// the two [number] is.
final class HnItemLink extends DiscussionLink {
  const HnItemLink(this.number, {this.comment});

  final int number;
  final HnCommentId? comment;

  @override
  bool leadsTo(StoryId story) => story == HnStoryId(number);
}

final class LobstersStoryLink extends DiscussionLink {
  const LobstersStoryLink(this.story, {this.comment});

  final LobstersStoryId story;
  final LobstersCommentId? comment;

  @override
  bool leadsTo(StoryId story) => story == this.story;
}

final class LobstersCommentLink extends DiscussionLink {
  const LobstersCommentLink(this.comment);

  final LobstersCommentId comment;

  @override
  bool leadsTo(StoryId story) => false;
}
