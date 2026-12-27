import 'package:flutter/foundation.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/sync_enums.dart';

/// One thing an update fetches.
@immutable
sealed class SyncTarget {
  const SyncTarget();

  factory SyncTarget.fromStored(SyncItemKind kind, String stored) =>
      switch (kind) {
        SyncItemKind.comments => ThreadTarget(StoryId.fromStored(stored)),
        SyncItemKind.page => PageTarget(StoryId.fromStored(stored)),
        SyncItemKind.link => LinkTarget(int.parse(stored)),
      };

  SyncItemKind get kind;
  String get stored;

  @override
  bool operator ==(Object other) =>
      other is SyncTarget && other.kind == kind && other.stored == stored;

  @override
  int get hashCode => Object.hash(kind, stored);
}

/// The comments of a story.
final class ThreadTarget extends SyncTarget {
  const ThreadTarget(this.storyId);

  final StoryId storyId;

  @override
  SyncItemKind get kind => SyncItemKind.comments;

  @override
  String get stored => storyId.stored;
}

/// The article of a story.
final class PageTarget extends SyncTarget {
  const PageTarget(this.storyId);

  final StoryId storyId;

  @override
  SyncItemKind get kind => SyncItemKind.page;

  @override
  String get stored => storyId.stored;
}

/// A page linked from a comment or a text, by the number of its copy.
final class LinkTarget extends SyncTarget {
  const LinkTarget(this.linkId);

  final int linkId;

  @override
  SyncItemKind get kind => SyncItemKind.link;

  @override
  String get stored => '$linkId';
}
