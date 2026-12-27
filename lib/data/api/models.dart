import 'package:offline_hn/data/model/item_ids.dart';

enum ItemType { story, job, poll, comment, pollopt }

class RemoteStory {
  const RemoteStory({
    required this.id,
    this.title,
    this.url,
    this.by,
    this.points,
    this.commentCount,
    this.time,
    this.type = ItemType.story,
    this.text,
    this.kids = const [],
  });

  final StoryId id;
  final String? title;
  final Uri? url;
  final String? by;
  final int? points;
  final int? commentCount;
  final DateTime? time;
  final ItemType type;
  final String? text;

  /// Top-level comment ids in HN's ranked order. Only Firebase carries them.
  final List<HnCommentId> kids;
}

class RemoteComment {
  const RemoteComment({
    required this.id,
    this.by,
    this.text,
    this.time,
    this.dead = false,
    this.deleted = false,
    this.children = const [],
  });

  final CommentId id;
  final String? by;
  final String? text;
  final DateTime? time;
  final bool dead;
  final bool deleted;
  final List<RemoteComment> children;
}

class RemoteThread extends HnItem {
  const RemoteThread({required this.story, required this.comments});

  final RemoteStory story;
  final List<RemoteComment> comments;
}

/// What an HN item number turns out to be.
sealed class HnItem {
  const HnItem();
}

class CommentOfStory extends HnItem {
  const CommentOfStory(this.storyId);

  final HnStoryId? storyId;
}
