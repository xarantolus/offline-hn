import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:offline_hn/app_services.dart';
import 'package:offline_hn/app_services_scope.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/feed_tab.dart';
import 'package:offline_hn/data/model/local_day.dart';
import 'package:offline_hn/data/model/settings.dart';
import 'package:offline_hn/data/model/sync_enums.dart';
import 'package:offline_hn/data/policy/day_grouping.dart';
import 'package:offline_hn/data/policy/story_hiding.dart';
import 'package:offline_hn/data/policy/keep_window.dart';
import 'package:offline_hn/data/repository/sync_repository.dart';
import 'package:offline_hn/pages/feed/feed_list.dart';
import 'package:offline_hn/pages/feed/search_page.dart';
import 'package:offline_hn/pages/feed/sync_status.dart';
import 'package:offline_hn/pages/overview/overview_page.dart';
import 'package:offline_hn/pages/settings/settings_page.dart';
import 'package:offline_hn/sync/sync_controller.dart';
import 'package:offline_hn/ui/day_menu.dart';
import 'package:offline_hn/ui/feed_switcher.dart';
import 'package:offline_hn/ui/hacker_news_title.dart';

class FeedPage extends StatefulWidget {
  const FeedPage({super.key});

  @override
  State<FeedPage> createState() => _FeedPageState();
}

class _FeedPageState extends State<FeedPage> {
  late final AppServices _services = AppServicesScope.of(context);
  final _days = <FeedTab, (List<FeedKind>, Stream<List<LocalDay>>)>{};
  late final Stream<Set<FeedKind>> _enabled = _services.settings
      .watch()
      .map((s) => s.feeds)
      .distinct(setEquals);
  late final Stream<SyncProgress?> _progress = _services.sync.progress;
  final _subscriptions = <StreamSubscription<Object?>>[];
  final _pages = PageController();
  List<FeedTab> _shownTabs = FeedTab.values;

  FeedTab _tab = FeedTab.top;
  LocalDay? _picked;
  bool _askedForNotifications = false;
  int _keepDays = defaultKeepDays;

  /// Null until the settings have been read, so a list is never built with the
  /// wrong answer and then animated into the right one.
  StoryFilter? _filter;
  bool _showSite = false;

  @override
  void initState() {
    super.initState();
    _subscriptions
      ..add(_services.settings.watch().listen(_onSettings))
      ..add(_services.sync.progress.listen(_askForNotificationsOnce))
      ..add(_services.sync.connection.skip(1).listen(_onConnection));
  }

  void _onSettings(AppSettings settings) {
    final filter = StoryFilter(
      hideRead: settings.hideReadStories,
      onlyOffline: settings.onlyOfflineStories,
    );
    if (settings.keepDays == _keepDays &&
        filter == _filter &&
        settings.mixesSites == _showSite) {
      return;
    }
    setState(() {
      _keepDays = settings.keepDays;
      _filter = filter;
      _showSite = settings.mixesSites;
    });
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _pages.dispose();
    super.dispose();
  }

  void _askForNotificationsOnce(Object? progress) {
    if (progress == null || _askedForNotifications) return;
    _askedForNotifications = true;
    unawaited(_services.askForNotificationsOnce());
  }

  void _onConnection(ConnectionKind kind) {
    if (kind != ConnectionKind.none) {
      unawaited(_services.sync.catchUpIfStale());
    }
  }

  void _select(FeedTab tab) {
    if (tab == _tab) return;
    final from = _shownTabs.indexOf(_tab);
    final to = _shownTabs.indexOf(tab);
    setState(() => _tab = tab);
    if ((from - to).abs() == 1) {
      unawaited(
        _pages.animateToPage(
          to,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        ),
      );
    } else {
      _pages.jumpToPage(to);
    }
  }

  void _pageChanged(int index) {
    final tab = _shownTabs[index];
    if (tab != _tab) setState(() => _tab = tab);
  }

  void _followTabs(List<FeedTab> tabs) {
    if (listEquals(tabs, _shownTabs)) return;
    _shownTabs = tabs;
    final index = tabs.indexOf(_tab);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pages.hasClients) _pages.jumpToPage(index);
    });
  }

  Future<void> _refresh() async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await _services.sync.requestSync(SyncTrigger.refresh);
    if (result == SyncRequest.noConnection) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('No connection. Nothing to fetch.')),
        );
    }
  }

  Future<void> _showAll() async {
    await _services.settings.set(Settings.hideReadStories, false);
    await _services.settings.set(Settings.onlyOfflineStories, false);
  }

  PopupMenuItem<void> _switchItem(
    String label,
    Setting<bool> setting, {
    required bool value,
  }) => PopupMenuItem<void>(
    onTap: () => unawaited(_services.settings.set(setting, !value)),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        IgnorePointer(
          child: Checkbox(value: value, onChanged: (_) {}),
        ),
      ],
    ),
  );

  void _openSearch() {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SearchPage(services: _services),
        ),
      ),
    );
  }

  void _openSettings() {
    unawaited(
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => const SettingsPage())),
    );
  }

  /// Null for the bookmarks, which have no days.
  Stream<List<LocalDay>>? _daysOf(FeedTab tab, List<FeedKind> kinds) {
    if (!tab.isFeed) return null;
    final known = _days[tab];
    if (known != null && listEquals(known.$1, kinds)) return known.$2;
    final days = _services.stories.watchStoredDays(kinds);
    _days[tab] = (kinds, days);
    return days;
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Set<FeedKind>>(
      stream: _enabled,
      builder: (context, enabled) {
        final feeds = enabled.data ?? FeedKind.values.toSet();
        final tabs = _tabsFor(feeds);
        _followTabs(tabs);
        return StreamBuilder<List<LocalDay>>(
          stream: _daysOf(_tab, _tab.kindsIn(feeds)),
          initialData: const <LocalDay>[],
          builder: (context, snapshot) =>
              _scaffold(tabs, feeds, snapshot.data ?? const <LocalDay>[]),
        );
      },
    );
  }

  Widget _scaffold(
    List<FeedTab> tabs,
    Set<FeedKind> feeds,
    List<LocalDay> stored,
  ) {
    final today = localDayOf(DateTime.now());
    final days = daysInWindow(stored, today, _keepDays);
    final day = shownDay(days, _picked, today);
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        title: const HackerNewsTitle(),
        actions: [
          IconButton(
            tooltip: 'Search',
            icon: const Icon(Icons.search),
            onPressed: _openSearch,
          ),
          if (_tab.isFeed)
            DayMenu(
              days: days,
              selected: day,
              today: today,
              onSelected: (d) => setState(() => _picked = d),
            ),
          StreamBuilder<SyncProgress?>(
            stream: _progress,
            builder: (context, progress) => progress.data == null
                ? IconButton(
                    tooltip: 'Refresh',
                    icon: const Icon(Icons.refresh),
                    onPressed: () => unawaited(_refresh()),
                  )
                : IconButton(
                    tooltip: 'Stop updating',
                    icon: const Icon(Icons.stop_circle_outlined),
                    onPressed: () => unawaited(_services.sync.stop()),
                  ),
          ),
          PopupMenuButton<void>(
            itemBuilder: (_) => [
              _switchItem(
                'Hide read stories',
                Settings.hideReadStories,
                value: _filter?.hideRead ?? false,
              ),
              _switchItem(
                'Only available offline',
                Settings.onlyOfflineStories,
                value: _filter?.onlyOffline ?? false,
              ),
              PopupMenuItem<void>(
                onTap: () => openOverview(context),
                child: const Text('Overview'),
              ),
              PopupMenuItem<void>(
                onTap: _openSettings,
                child: const Text('Settings'),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          FeedSwitcher(
            selected: _tab,
            tabs: tabs,
            onSelected: _select,
            status: SyncStatusLine(services: _services),
          ),
          SyncBar(services: _services),
          Expanded(
            child: PageView.builder(
              controller: _pages,
              physics: const BouncingScrollPhysics(),
              itemCount: tabs.length,
              onPageChanged: _pageChanged,
              itemBuilder: (context, index) {
                final kinds = tabs[index].kindsIn(feeds);
                final filter = _filter;
                return filter == null
                    ? const SizedBox.shrink()
                    : _FeedPane(
                        services: _services,
                        kinds: kinds,
                        days: _daysOf(tabs[index], kinds),
                        showSite: _showSite,
                        picked: _picked,
                        keepDays: _keepDays,
                        filter: filter,
                        onRefresh: _refresh,
                        onShowAll: () => unawaited(_showAll()),
                      );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// The open tab stays while its feed is being turned off.
  List<FeedTab> _tabsFor(Set<FeedKind> feeds) => [
    for (final tab in FeedTab.values)
      if (!tab.isFeed || tab == _tab || tab.kinds.any(feeds.contains)) tab,
  ];
}

class _FeedPane extends StatelessWidget {
  const _FeedPane({
    required this.services,
    required this.kinds,
    required this.days,
    required this.showSite,
    required this.picked,
    required this.keepDays,
    required this.filter,
    required this.onRefresh,
    required this.onShowAll,
  });

  final AppServices services;
  final List<FeedKind> kinds;
  final bool showSite;
  final Stream<List<LocalDay>>? days;
  final LocalDay? picked;
  final int keepDays;
  final StoryFilter filter;
  final Future<void> Function() onRefresh;
  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    final days = this.days;
    if (days == null) {
      return FeedList(
        services: services,
        kinds: const [],
        showSite: showSite,
        day: null,
        storeEmpty: false,
        filter: StoryFilter.none,
        onRefresh: onRefresh,
        onShowAll: onShowAll,
      );
    }
    return StreamBuilder<List<LocalDay>>(
      stream: days,
      builder: (context, snapshot) {
        final stored = snapshot.data ?? const <LocalDay>[];
        final today = localDayOf(DateTime.now());
        return FeedList(
          services: services,
          kinds: kinds,
          showSite: showSite,
          day: shownDay(daysInWindow(stored, today, keepDays), picked, today),
          storeEmpty: stored.isEmpty,
          filter: filter,
          onRefresh: onRefresh,
          onShowAll: onShowAll,
        );
      },
    );
  }
}
