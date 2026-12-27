// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'lobsters_json.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

LobstersStory _$LobstersStoryFromJson(Map<String, dynamic> json) =>
    LobstersStory(
      shortId: _shortId(json['short_id']),
      createdAt: lenientTime(json['created_at']),
      title: lenientString(json['title']),
      url: lenientUri(json['url']),
      score: lenientInt(json['score']),
      commentCount: lenientInt(json['comment_count']),
      description: lenientString(json['description']),
      submitterUser: lenientString(json['submitter_user']),
      comments: json['comments'] == null
          ? const []
          : _readComments(json['comments']),
    );

LobstersComment _$LobstersCommentFromJson(Map<String, dynamic> json) =>
    LobstersComment(
      shortId: _shortId(json['short_id']),
      createdAt: lenientTime(json['created_at']),
      isDeleted: json['is_deleted'] == null
          ? false
          : lenientBool(json['is_deleted']),
      isModerated: json['is_moderated'] == null
          ? false
          : lenientBool(json['is_moderated']),
      parentComment: _shortId(json['parent_comment']),
      comment: lenientString(json['comment']),
      commentingUser: lenientString(json['commenting_user']),
    );
