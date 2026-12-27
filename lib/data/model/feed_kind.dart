import 'package:offline_hn/data/model/site.dart';

/// A ranking that is fetched. Which class it is says from where.
sealed class FeedKind {
  static const List<FeedKind> values = [
    ...HnFeed.values,
    ...LobstersFeed.values,
  ];

  static FeedKind fromStored(String stored) =>
      values.firstWhere((kind) => kind.stored == stored);

  Site get site;
  String get stored;
  String get label;
}

enum HnFeed implements FeedKind {
  top('Top'),
  best('Best'),
  ask('Ask'),
  show('Show');

  const HnFeed(this.label);

  @override
  final String label;

  @override
  Site get site => Site.hackerNews;

  @override
  String get stored => name;
}

enum LobstersFeed implements FeedKind {
  /// The front page.
  hottest;

  @override
  Site get site => Site.lobsters;

  @override
  String get stored => 'lobsters';

  @override
  String get label => 'Lobsters';
}
