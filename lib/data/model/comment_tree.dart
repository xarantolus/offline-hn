import 'package:offline_hn/data/api/models.dart';
import 'package:offline_hn/data/model/item_ids.dart';

class FlatComment {
  const FlatComment({
    required this.comment,
    required this.parent,
    required this.depth,
    required this.position,
  });

  final RemoteComment comment;

  /// Null at the top of the thread.
  final CommentId? parent;
  final int depth;
  final int position;
}

List<FlatComment> flattenComments(List<RemoteComment> roots) {
  final out = <FlatComment>[];
  void visit(RemoteComment comment, CommentId? parent, int depth) {
    out.add(
      FlatComment(
        comment: comment,
        parent: parent,
        depth: depth,
        position: out.length,
      ),
    );
    for (final child in comment.children) {
      visit(child, comment.id, depth + 1);
    }
  }

  for (final root in roots) {
    visit(root, null, 0);
  }
  return out;
}

/// [roots] in the order of [ranked]; comments it does not list keep their
/// relative order after the listed ones.
List<RemoteComment> orderTopLevel(
  List<RemoteComment> roots,
  List<CommentId> ranked,
) {
  final place = {for (var i = 0; i < ranked.length; i++) ranked[i]: i};
  final indexed = [for (var i = 0; i < roots.length; i++) (i, roots[i])];
  indexed.sort((a, b) {
    final left = place[a.$2.id];
    final right = place[b.$2.id];
    if (left != null && right != null) return left.compareTo(right);
    if (left != null) return -1;
    if (right != null) return 1;
    return a.$1.compareTo(b.$1);
  });
  return [for (final entry in indexed) entry.$2];
}
