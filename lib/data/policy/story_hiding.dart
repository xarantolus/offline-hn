import 'package:offline_hn/data/model/feed_entry.dart';
import 'package:offline_hn/data/model/item_ids.dart';

/// Which stories a feed leaves out.
class StoryFilter {
  const StoryFilter({this.hideRead = false, this.onlyOffline = false});

  static const none = StoryFilter();

  final bool hideRead;
  final bool onlyOffline;

  bool leavesOut(FeedEntry entry) =>
      (hideRead && entry.read) || (onlyOffline && !entry.readableOffline);

  @override
  bool operator ==(Object other) =>
      other is StoryFilter &&
      other.hideRead == hideRead &&
      other.onlyOffline == onlyOffline;

  @override
  int get hashCode => Object.hash(hideRead, onlyOffline);
}

/// Which stories of a feed a [StoryFilter] keeps out of sight.
///
/// Changing the filter applies it to the whole list at that moment. After that
/// a story on screen stays where it is, even once it is read, so the list does
/// not shrink under someone scrolling it; it is hidden the next time a list is
/// built from scratch. Stories arriving later (a refresh) are filtered at
/// once, and a hidden story appears as soon as its page has been saved.
class StoryHiding {
  StoryHiding([this._filter = StoryFilter.none]);

  StoryFilter _filter;
  var _known = <StoryId>{};
  final _hidden = <StoryId>{};

  bool isHidden(StoryId id) => _hidden.contains(id);

  /// Takes the list as it is now and returns the ids whose visibility
  /// changed because of the filter itself, not because the stories did.
  ({Set<StoryId> hidden, Set<StoryId> shown}) update(
    List<FeedEntry> entries, {
    required StoryFilter filter,
  }) {
    final before = {..._hidden};
    final filterChanged = filter != _filter;
    _filter = filter;
    for (final e in entries) {
      final id = e.story.id;
      if (!filter.leavesOut(e)) {
        _hidden.remove(id);
      } else if (filterChanged || !_known.contains(id)) {
        _hidden.add(id);
      }
    }
    final ids = {for (final e in entries) e.story.id};
    _hidden.retainAll(ids);
    _known = ids;
    if (!filterChanged) return (hidden: const {}, shown: const {});
    return (
      hidden: _hidden.difference(before),
      shown: before.intersection(ids).difference(_hidden),
    );
  }

  List<FeedEntry> visible(List<FeedEntry> entries) => [
    for (final e in entries)
      if (!_hidden.contains(e.story.id)) e,
  ];

  /// Whether the filter hides everything there is to show.
  bool hidesAll(List<FeedEntry> entries) =>
      entries.isNotEmpty && _hidden.length == entries.length;
}
