import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:offline_hn/app_services.dart';
import 'package:offline_hn/data/model/feed_entry.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/data/model/local_day.dart';
import 'package:offline_hn/data/policy/day_grouping.dart';
import 'package:offline_hn/data/policy/read_hiding.dart';
import 'package:offline_hn/pages/feed/empty_feed.dart';
import 'package:offline_hn/pages/feed/story_entry_tile.dart';
import 'package:offline_hn/ui/reveal.dart';
import 'package:offline_hn/ui/small_caps.dart';
import 'package:offline_hn/ui/story_list_place.dart';
import 'package:offline_hn/ui/tokens.dart';

class FeedList extends StatefulWidget {
  const FeedList({
    super.key,
    required this.services,
    required this.kinds,
    required this.day,
    required this.storeEmpty,
    required this.hideRead,
    required this.showSite,
    required this.onRefresh,
    required this.onShowRead,
  });

  final AppServices services;

  /// The feeds to mix. None lists the bookmarked stories, whatever the day.
  final List<FeedKind> kinds;
  final LocalDay? day;
  final bool storeEmpty;

  /// Leaves out the stories already read. The saved list ignores it.
  final bool hideRead;
  final bool showSite;
  final Future<void> Function() onRefresh;
  final VoidCallback onShowRead;

  @override
  State<FeedList> createState() => _FeedListState();
}

class _FeedListState extends State<FeedList> {
  late Stream<List<FeedEntry>> _entries = _watch();
  late ReadHiding _hiding = ReadHiding(_hides);
  final _place = StoryListPlace();
  final _closing = <StoryId>{};
  final _opening = <StoryId>{};
  Timer? _settle;

  bool get _hides => widget.hideRead && widget.kinds.isNotEmpty;

  Stream<List<FeedEntry>> _watch() {
    final day = widget.day;
    return widget.kinds.isEmpty || day == null
        ? widget.services.stories.watchSaved()
        : widget.services.stories.watchFeeds(widget.kinds, dayBoundsUtc(day));
  }

  @override
  void didUpdateWidget(FeedList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.kinds, widget.kinds) ||
        oldWidget.day != widget.day) {
      _entries = _watch();
      _hiding = ReadHiding(_hides);
      _closing.clear();
      _opening.clear();
    }
  }

  @override
  void dispose() {
    _settle?.cancel();
    _place.dispose();
    super.dispose();
  }

  /// Applies the option to a list that is on screen, and keeps the tiles that
  /// are changing in the tree until their animation has run.
  void _applyHiding(List<FeedEntry> entries) {
    final changed = _hiding.update(entries, enabled: _hides);
    if (changed.hidden.isEmpty && changed.shown.isEmpty) return;
    _closing
      ..clear()
      ..addAll(changed.hidden);
    _opening
      ..clear()
      ..addAll(changed.shown);
    _settle?.cancel();
    _settle = Timer(revealDuration + const Duration(milliseconds: 60), () {
      if (!mounted) return;
      setState(() {
        _closing.clear();
        _opening.clear();
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<FeedEntry>>(
      stream: _entries,
      builder: (context, snapshot) {
        final entries = snapshot.data;
        if (entries == null) return const SizedBox.shrink();
        _applyHiding(entries);
        return entries.isEmpty
            ? LayoutBuilder(
                builder: (context, box) => SingleChildScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  child: SizedBox(
                    height: box.maxHeight,
                    child: widget.kinds.isEmpty
                        ? EmptyMessage(
                            title: 'Nothing saved',
                            hint:
                                'Bookmark a story to keep it here, even '
                                'after it leaves the feeds.',
                            tokens: context.tokens,
                          )
                        : EmptyFeed(
                            services: widget.services,
                            storeEmpty: widget.storeEmpty,
                            onFetch: () => unawaited(widget.onRefresh()),
                          ),
                  ),
                ),
              )
            : _stories(entries);
      },
    );
  }

  Widget _stories(List<FeedEntry> entries) {
    final now = DateTime.now();
    final shown = _hiding.visible(entries);
    final allRead = _hiding.hidesAll(entries);
    return LayoutBuilder(
      builder: (context, box) => ListView.builder(
        key: PageStorageKey<(FeedKind?, LocalDay?)>((
          widget.kinds.firstOrNull,
          widget.day,
        )),
        controller: _place.controller,
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewPaddingOf(context).bottom,
        ),
        itemCount: entries.length + 1,
        itemBuilder: (context, index) {
          if (index == entries.length) {
            return Reveal(
              key: const ValueKey('all-read'),
              open: allRead,
              animateIn: allRead && _closing.isNotEmpty,
              child: allRead
                  ? SizedBox(height: box.maxHeight, child: _allRead())
                  : const SizedBox.shrink(),
            );
          }
          final entry = entries[index];
          final id = entry.story.id;
          final hidden = _hiding.isHidden(id);
          if (hidden && !_closing.contains(id)) {
            return SizedBox.shrink(key: _place.keyFor(id));
          }
          return Reveal(
            key: _place.keyFor(id),
            open: !hidden,
            animateIn: _opening.contains(id),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                StoryEntryTile(
                  services: widget.services,
                  entry: entry,
                  entries: shown,
                  now: now,
                  showSite: widget.showSite,
                  onOpen: () => _place.remember(id),
                  onViewed: (viewed) => _place.show(
                    viewed,
                    index: entries.indexWhere((e) => e.story.id == viewed),
                    count: entries.length,
                  ),
                ),
                const Hairline(inset: 22),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _allRead() => EmptyMessage(
    title: 'All stories here are read',
    hint: 'Hide read stories is on.',
    tokens: context.tokens,
    action: FilledButton.tonal(
      onPressed: widget.onShowRead,
      child: const Text('Show read stories'),
    ),
  );
}
