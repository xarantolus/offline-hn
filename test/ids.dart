import 'package:offline_hn/data/model/item_ids.dart';

/// Lets expectations about Hacker News items be written as plain numbers.
extension StoryNumber on StoryId {
  int get number => (this as HnStoryId).number;
}

extension CommentNumber on CommentId {
  int get number => (this as HnCommentId).number;
}

List<int> numbersOf(Iterable<StoryId> ids) => [for (final id in ids) id.number];

List<StoryId> hnStories(Iterable<int> numbers) => [
  for (final number in numbers) HnStoryId(number),
];

Set<CommentId> hnComments(Iterable<int> numbers) => {
  for (final number in numbers) HnCommentId(number),
};
