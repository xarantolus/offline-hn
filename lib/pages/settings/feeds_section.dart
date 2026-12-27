import 'package:flutter/material.dart';
import 'package:offline_hn/data/model/feed_kind.dart';
import 'package:offline_hn/data/model/settings.dart';
import 'package:offline_hn/data/model/site.dart';
import 'package:offline_hn/data/repository/settings_store.dart';
import 'package:offline_hn/ui/settings_section.dart';
import 'package:offline_hn/ui/tokens.dart';

class FeedsSection extends StatelessWidget {
  const FeedsSection({
    super.key,
    required this.store,
    required this.sites,
    required this.feeds,
  });

  final SettingsStore store;
  final Set<Site> sites;
  final Set<HnFeed> feeds;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return SettingsSection(
      title: 'Feeds',
      children: [
        ListTile(
          title: Text('Sites', style: t.label),
          subtitle: Text(
            sites.length > 1 ? 'Mixed in Top' : 'Turn both on to mix them',
            style: t.hint,
          ),
        ),
        _Choices(
          all: Site.values,
          chosen: sites,
          label: (site) => site.label,
          onChanged: (next) => store.set(Settings.enabledSites, next),
        ),
        if (sites.contains(Site.hackerNews)) ...[
          ListTile(title: Text('Hacker News feeds', style: t.label)),
          _Choices(
            all: HnFeed.values,
            chosen: feeds,
            label: (feed) => feed.label,
            onChanged: (next) => store.set(Settings.enabledFeeds, next),
          ),
        ],
      ],
    );
  }
}

/// Chips to turn on and off. The last one on stays on.
class _Choices<T> extends StatelessWidget {
  const _Choices({
    required this.all,
    required this.chosen,
    required this.label,
    required this.onChanged,
  });

  final List<T> all;
  final Set<T> chosen;
  final String Function(T) label;
  final ValueChanged<Set<T>> onChanged;

  void _toggle(T value, bool on) {
    if (on) {
      onChanged({...chosen, value});
    } else if (chosen.length > 1) {
      onChanged({...chosen}..remove(value));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        Spacing.gutter,
        0,
        Spacing.gutter,
        Spacing.lg,
      ),
      child: Wrap(
        spacing: Spacing.sm,
        runSpacing: Spacing.sm,
        children: [
          for (final value in all)
            FilterChip(
              label: Text(label(value)),
              selected: chosen.contains(value),
              onSelected: (on) => _toggle(value, on),
            ),
        ],
      ),
    );
  }
}
