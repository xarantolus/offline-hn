import 'dart:async';

import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:offline_hn/app_services.dart';
import 'package:offline_hn/app_services_scope.dart';
import 'package:offline_hn/data/model/item_ids.dart';
import 'package:offline_hn/pages/thread/thread_page.dart';

/// The stories to page through and where to start, for a story that is open
/// from a list. A story that is not in the list opens alone.
({List<StoryId> ids, int index}) pagerFor(List<StoryId> ids, StoryId storyId) {
  final index = ids.indexOf(storyId);
  return index < 0 ? (ids: [storyId], index: 0) : (ids: ids, index: index);
}

void openThread(
  BuildContext context,
  AppServices services, {
  required StoryId storyId,
  required List<StoryId> storyIds,
  bool openArticle = false,
  ValueChanged<StoryId>? onStoryChanged,
}) {
  unawaited(services.stories.setRead(storyId, value: true));
  unawaited(
    Navigator.of(context).push(
      _threadRoute(
        ThreadPager(
          storyIds: storyIds,
          storyId: storyId,
          openArticle: openArticle,
          onStoryChanged: onStoryChanged,
        ),
        instant: openArticle,
      ),
    ),
  );
}

/// The article opens on top of the comments straight away, so the comments
/// arrive without a transition and only the article's own animation plays.
/// Going back still slides.
Route<void> _threadRoute(Widget page, {required bool instant}) {
  if (!instant) return MaterialPageRoute<void>(builder: (_) => page);
  return PageRouteBuilder<void>(
    transitionDuration: Duration.zero,
    reverseTransitionDuration: const Duration(milliseconds: 300),
    pageBuilder: (_, _, _) => page,
    transitionsBuilder: (context, animation, secondary, child) =>
        SharedAxisTransition(
          animation: animation,
          secondaryAnimation: secondary,
          transitionType: SharedAxisTransitionType.horizontal,
          fillColor: Theme.of(context).colorScheme.surface,
          child: child,
        ),
  );
}

/// Swipes between the threads of the list a story was opened from. Only the
/// settled page counts as opened.
class ThreadPager extends StatefulWidget {
  ThreadPager({
    super.key,
    required List<StoryId> storyIds,
    required StoryId storyId,
    this.openArticle = false,
    this.focusCommentId,
    this.onStoryChanged,
  }) : _start = pagerFor(storyIds, storyId);

  final ({List<StoryId> ids, int index}) _start;
  final bool openArticle;
  final CommentId? focusCommentId;

  /// Told the story the pager has settled on, each time it changes.
  final ValueChanged<StoryId>? onStoryChanged;

  @override
  State<ThreadPager> createState() => _ThreadPagerState();
}

class _ThreadPagerState extends State<ThreadPager> {
  late final PageController _controller = PageController(
    initialPage: widget._start.index,
  );
  late int _current = widget._start.index;
  late bool _articlePending = widget.openArticle;
  // By place as well: a story and its other discussion can both be in the
  // list a thread was opened from.
  final _pages = <(int, StoryId), GlobalKey<ThreadPageState>>{};
  final _refreshing = <StoryId>{};

  /// The discussion on the other site, for the places switched over to it.
  final _switched = <int, StoryId>{};

  StoryId _shownAt(int index) => _switched[index] ?? widget._start.ids[index];

  void _switch(int index, StoryId other) {
    unawaited(AppServicesScope.of(context).stories.setRead(other, value: true));
    setState(() => _switched[index] = other);
  }

  Future<void> _refresh(StoryId storyId) async {
    final page = _pages[(_current, storyId)]?.currentState;
    if (page == null || !_refreshing.add(storyId)) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() {});
    final said = await page.refresh();
    if (!mounted) return;
    setState(() => _refreshing.remove(storyId));
    if (said.isEmpty) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(said)));
  }

  Widget _refreshButton(StoryId storyId) {
    if (_refreshing.contains(storyId)) {
      // Built inside the app bar, so it takes the bar's icon colour.
      return Builder(
        builder: (context) => SizedBox.square(
          dimension: 48,
          child: Center(
            child: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: IconTheme.of(context).color,
              ),
            ),
          ),
        ),
      );
    }
    return IconButton(
      tooltip: 'Refresh comments',
      icon: const Icon(Icons.refresh),
      onPressed: () => unawaited(_refresh(storyId)),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _settled(ScrollEndNotification notification) {
    final metrics = notification.metrics;
    if (notification.depth != 0 || metrics is! PageMetrics) return false;
    final page = metrics.page?.round();
    if (page == null || page == _current) return false;
    setState(() => _current = page);
    widget.onStoryChanged?.call(widget._start.ids[page]);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final ids = widget._start.ids;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Comments'),
        actions: [_refreshButton(_shownAt(_current))],
      ),
      body: NotificationListener<ScrollEndNotification>(
        onNotification: _settled,
        child: PageView.builder(
          controller: _controller,
          physics: const BouncingScrollPhysics(),
          itemCount: ids.length,
          itemBuilder: (context, index) => ThreadPage(
            key: _pages.putIfAbsent((index, _shownAt(index)), GlobalKey.new),
            storyId: _shownAt(index),
            onSwitch: (other) => _switch(index, other),
            focusCommentId:
                index == widget._start.index && !_switched.containsKey(index)
                ? widget.focusCommentId
                : null,
            active: index == _current,
            openArticle: _articlePending && index == widget._start.index,
            onArticleOpened: () => _articlePending = false,
          ),
        ),
      ),
    );
  }
}
