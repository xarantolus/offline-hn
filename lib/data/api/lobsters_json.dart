import 'package:json_annotation/json_annotation.dart';
import 'package:offline_hn/data/api/lenient.dart';
import 'package:offline_hn/data/api/models.dart';
import 'package:offline_hn/data/model/item_ids.dart';

part 'lobsters_json.g.dart';

@JsonSerializable(createToJson: false, fieldRename: FieldRename.snake)
class LobstersStory {
  const LobstersStory({
    this.shortId,
    this.createdAt,
    this.title,
    this.url,
    this.score,
    this.commentCount,
    this.description,
    this.submitterUser,
    this.comments = const [],
  });

  factory LobstersStory.fromJson(Map<String, Object?> json) =>
      _$LobstersStoryFromJson(json);

  @JsonKey(fromJson: _shortId)
  final String? shortId;
  @JsonKey(fromJson: lenientTime)
  final DateTime? createdAt;
  @JsonKey(fromJson: lenientString)
  final String? title;
  @JsonKey(fromJson: lenientUri)
  final Uri? url;
  @JsonKey(fromJson: lenientInt)
  final int? score;
  @JsonKey(fromJson: lenientInt)
  final int? commentCount;
  @JsonKey(fromJson: lenientString)
  final String? description;
  @JsonKey(fromJson: lenientString)
  final String? submitterUser;
  @JsonKey(fromJson: _readComments)
  final List<LobstersComment> comments;

  LobstersStoryId? get id => shortId == null ? null : LobstersStoryId(shortId!);

  RemoteStory? toStory() {
    final id = this.id;
    if (id == null) return null;
    return RemoteStory(
      id: id,
      title: title,
      url: url,
      by: submitterUser,
      points: score,
      commentCount: commentCount,
      time: createdAt,
      text: description == null || description!.isEmpty ? null : description,
    );
  }
}

@JsonSerializable(createToJson: false, fieldRename: FieldRename.snake)
class LobstersComment {
  const LobstersComment({
    this.shortId,
    this.createdAt,
    this.isDeleted = false,
    this.isModerated = false,
    this.parentComment,
    this.comment,
    this.commentingUser,
  });

  factory LobstersComment.fromJson(Map<String, Object?> json) =>
      _$LobstersCommentFromJson(json);

  @JsonKey(fromJson: _shortId)
  final String? shortId;
  @JsonKey(fromJson: lenientTime)
  final DateTime? createdAt;
  @JsonKey(fromJson: lenientBool)
  final bool isDeleted;
  @JsonKey(fromJson: lenientBool)
  final bool isModerated;
  @JsonKey(fromJson: _shortId)
  final String? parentComment;
  @JsonKey(fromJson: lenientString)
  final String? comment;
  @JsonKey(fromJson: lenientString)
  final String? commentingUser;
}

String? _shortId(Object? value) =>
    value is String && isLobstersShortId(value) ? value : null;

List<LobstersComment> _readComments(Object? value) =>
    lenientObjects(value, LobstersComment.fromJson);

List<(LobstersStoryId, RemoteStory)> parseLobstersFrontPage(Object? json) => [
  for (final read in lenientObjects(json, LobstersStory.fromJson))
    if ((read.id, read.toStory()) case (final id?, final story?)) (id, story),
];

RemoteThread? parseLobstersThread(Object? json) {
  if (json is! Map<String, Object?>) return null;
  final read = LobstersStory.fromJson(json);
  final story = read.toStory();
  if (story == null) return null;
  return RemoteThread(story: story, comments: _tree(read.comments));
}

/// The list is flat, in the site's order, with each comment naming its
/// parent. One whose parent is missing starts a thread of its own.
List<RemoteComment> _tree(List<LobstersComment> flat) {
  final known = {for (final c in flat) c.shortId};
  final replies = <String?, List<LobstersComment>>{};
  for (final comment in flat) {
    if (comment.shortId == null) continue;
    final parent = comment.parentComment;
    (replies[known.contains(parent) ? parent : null] ??= []).add(comment);
  }
  List<RemoteComment> below(String? parent) => [
    for (final c in replies[parent] ?? const <LobstersComment>[])
      RemoteComment(
        id: LobstersCommentId(c.shortId!),
        by: c.commentingUser,
        text: c.isDeleted || c.isModerated ? null : c.comment,
        time: c.createdAt,
        deleted: c.isDeleted || c.isModerated,
        children: below(c.shortId),
      ),
  ];
  return below(null);
}
