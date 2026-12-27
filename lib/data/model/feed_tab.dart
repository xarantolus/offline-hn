import 'package:offline_hn/data/model/feed_kind.dart';

/// What the feed page switches between: the feeds, then the stories kept by
/// bookmark. Top mixes the front pages of both sites.
enum FeedTab {
  top([HnFeed.top, LobstersFeed.hottest]),
  best([HnFeed.best]),
  ask([HnFeed.ask]),
  show([HnFeed.show]),
  saved([]);

  const FeedTab(this.kinds);

  /// The rankings the tab is made of. Empty for the bookmarks.
  final List<FeedKind> kinds;

  bool get isFeed => kinds.isNotEmpty;

  /// The rankings shown while only [enabled] are fetched. A tab with none of
  /// them, still open because it was just turned off, keeps showing its own.
  List<FeedKind> kindsIn(Set<FeedKind> enabled) {
    final shown = [
      for (final kind in kinds)
        if (enabled.contains(kind)) kind,
    ];
    return shown.isEmpty ? kinds : shown;
  }

  String get label => name[0].toUpperCase() + name.substring(1);
}
