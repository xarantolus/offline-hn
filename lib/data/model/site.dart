/// Where a story and its discussion come from.
enum Site {
  hackerNews('Hacker News', 'HN'),
  lobsters('Lobsters', 'Lobsters');

  const Site(this.label, this.shortLabel);

  final String label;
  final String shortLabel;
}
