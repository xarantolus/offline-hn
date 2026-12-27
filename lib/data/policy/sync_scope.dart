import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';

/// How far down each feed a run goes. A feed's list has 500 ids; a thread
/// each for four of them would be most of a gigabyte a day.
const feedDepth = 100;

/// A thread fetched more recently than this is left alone, so a two-hour
/// schedule does not download every thread twelve times a day.
const commentsFreshFor = Duration(minutes: 30);

/// A bookmarked thread is only kept current while its story is this young or
/// it was opened this recently; older ones have stopped moving.
const savedRefreshWindow = Duration(days: 14);

/// Any stored thread is kept current while its story is this young, on a feed
/// or not; most discussions have settled by then.
const storedRefreshWindow = Duration(days: 2);

class ThreadCandidate {
  const ThreadCandidate({
    required this.storyId,
    required this.saved,
    this.commentsFetchedAt,
    this.lastOpenedAt,
    this.storyTime,
    this.commentCount,
    this.fetchedCount,
  });

  final StoryId storyId;
  final bool saved;
  final DateTime? commentsFetchedAt;
  final DateTime? lastOpenedAt;
  final DateTime? storyTime;
  final int? commentCount;

  /// What [commentCount] was when the comments were fetched.
  final int? fetchedCount;
}

/// One id list with the feeds merged by rank, so every feed's front page comes
/// before the tail of any one.
List<StoryId> interleavedByRank(Map<FeedKind, List<StoryId>> rankings) {
  final chosen = <StoryId>{};
  final deepest = rankings.values.fold(
    0,
    (m, l) => l.length > m ? l.length : m,
  );
  for (var rank = 0; rank < deepest; rank++) {
    for (final kind in FeedKind.values) {
      final list = rankings[kind];
      if (list != null && rank < list.length) chosen.add(list[rank]);
    }
  }
  return chosen.toList();
}

/// Threads the user opened since [keepFrom] come first, newest first, then
/// saved ones, then the feeds in rank order, then every other stored thread
/// younger than [storedRefreshWindow], newest first.
List<StoryId> selectCommentTargets({
  required List<StoryId> feedOrder,
  required List<ThreadCandidate> stored,
  required DateTime now,
  required DateTime keepFrom,
}) {
  final known = {for (final t in stored) t.storyId: t};
  final opened =
      stored.where((t) => t.lastOpenedAt?.isBefore(keepFrom) == false).toList()
        ..sort((a, b) => b.lastOpenedAt!.compareTo(a.lastOpenedAt!));
  final saved = stored.where(
    (t) => t.saved && t.commentsFetchedAt != null && _stillMoving(t, now),
  );

  final young =
      stored
          .where(
            (t) =>
                t.storyTime != null &&
                now.difference(t.storyTime!) < storedRefreshWindow,
          )
          .toList()
        ..sort((a, b) => b.storyTime!.compareTo(a.storyTime!));

  final ordered = <StoryId>{
    for (final t in opened) t.storyId,
    for (final t in saved) t.storyId,
    ...feedOrder,
    for (final t in young) t.storyId,
  };
  return [
    for (final id in ordered)
      if (!_fresh(known[id], now) && !_upToDate(id, known[id])) id,
  ];
}

/// What the light refresh fetches comments for: threads never fetched, and
/// threads whose comment count differs from what was stored before the
/// listing was refreshed. Feed order, minus anything fetched a moment ago.
List<StoryId> selectChangedThreads({
  required List<StoryId> feedOrder,
  required List<ThreadCandidate> before,
  required List<ThreadCandidate> after,
  required DateTime now,
}) {
  final was = {for (final t in before) t.storyId: t};
  final is_ = {for (final t in after) t.storyId: t};
  return [
    for (final id in feedOrder.toSet())
      if (is_[id] case final now_?
          when !_fresh(now_, now) && !_upToDate(id, now_))
        if (now_.commentsFetchedAt == null ||
            was[id] == null ||
            was[id]!.commentCount != now_.commentCount ||
            id is LobstersStoryId)
          id,
  ];
}

/// Lobsters is asked for a thread only when it is new or its comment count
/// has changed, in every kind of update.
bool _upToDate(StoryId id, ThreadCandidate? thread) =>
    id is LobstersStoryId &&
    thread?.commentsFetchedAt != null &&
    thread!.commentCount == thread.fetchedCount;

bool _stillMoving(ThreadCandidate thread, DateTime now) {
  bool recent(DateTime? at) =>
      at != null && now.difference(at) < savedRefreshWindow;
  return recent(thread.storyTime) || recent(thread.lastOpenedAt);
}

bool _fresh(ThreadCandidate? thread, DateTime now) {
  final fetched = thread?.commentsFetchedAt;
  if (fetched == null) return false;
  final age = now.difference(fetched);
  return !age.isNegative && age < commentsFreshFor;
}
