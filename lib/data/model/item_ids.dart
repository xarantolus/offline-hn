import 'package:flutter/foundation.dart';
import 'package:offline_hn/data/model/site.dart';

final _shortId = RegExp(r'^[a-z0-9]+$');

/// Lobsters names its items with a few lowercase letters and digits. Checked
/// where one is read, since it ends up in addresses and file names.
bool isLobstersShortId(String? value) =>
    value != null && _shortId.hasMatch(value);

const _hn = 'hn-';
const _lobsters = 'lobsters-';

/// A story on one of the sites. Stored as [stored], "hn-8863" or
/// "lobsters-siyepb".
@immutable
sealed class StoryId {
  const StoryId();

  factory StoryId.fromStored(String stored) =>
      _read(stored, hn: HnStoryId.new, lobsters: LobstersStoryId.new);

  Site get site;
  String get stored;

  /// The page of the discussion on its own site.
  Uri get discussion;

  @override
  String toString() => stored;
}

final class HnStoryId extends StoryId {
  const HnStoryId(this.number);

  final int number;

  @override
  Site get site => Site.hackerNews;

  @override
  String get stored => '$_hn$number';

  @override
  Uri get discussion =>
      Uri.https('news.ycombinator.com', '/item', {'id': '$number'});

  @override
  bool operator ==(Object other) =>
      other is HnStoryId && other.number == number;

  @override
  int get hashCode => number.hashCode;
}

final class LobstersStoryId extends StoryId {
  const LobstersStoryId(this.shortId);

  final String shortId;

  @override
  Site get site => Site.lobsters;

  @override
  String get stored => '$_lobsters$shortId';

  @override
  Uri get discussion => Uri.https('lobste.rs', '/s/$shortId');

  @override
  bool operator ==(Object other) =>
      other is LobstersStoryId && other.shortId == shortId;

  @override
  int get hashCode => shortId.hashCode;
}

/// A comment on one of the sites, stored the way a [StoryId] is.
@immutable
sealed class CommentId {
  const CommentId();

  factory CommentId.fromStored(String stored) =>
      _read(stored, hn: HnCommentId.new, lobsters: LobstersCommentId.new);

  String get stored;

  @override
  String toString() => stored;
}

final class HnCommentId extends CommentId {
  const HnCommentId(this.number);

  final int number;

  @override
  String get stored => '$_hn$number';

  @override
  bool operator ==(Object other) =>
      other is HnCommentId && other.number == number;

  @override
  int get hashCode => number.hashCode;
}

final class LobstersCommentId extends CommentId {
  const LobstersCommentId(this.shortId);

  final String shortId;

  @override
  String get stored => '$_lobsters$shortId';

  @override
  bool operator ==(Object other) =>
      other is LobstersCommentId && other.shortId == shortId;

  @override
  int get hashCode => shortId.hashCode;
}

T _read<T>(
  String stored, {
  required T Function(int number) hn,
  required T Function(String shortId) lobsters,
}) {
  if (stored.startsWith(_hn)) {
    return hn(int.parse(stored.substring(_hn.length)));
  }
  if (stored.startsWith(_lobsters)) {
    return lobsters(stored.substring(_lobsters.length));
  }
  throw FormatException('item id', stored);
}
