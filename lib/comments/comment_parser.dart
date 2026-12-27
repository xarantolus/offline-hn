import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:offline_hn/comments/bare_links.dart';
import 'package:offline_hn/comments/comment_block.dart';
import 'package:offline_hn/data/model/discussion_link.dart';

const _maxLinkLabel = 44;
final _quoteMark = RegExp(r'^(>(?!=)\s*)+');
final _whitespace = RegExp(r'\s+');

/// HN comment markup is `<p>`, `<i>`, `<a>` and `<pre><code>`; quoting is the
/// convention of starting a paragraph with ">". Lobsters sends rendered
/// Markdown, which adds real quotes, lists and headings.
List<CommentBlock> parseCommentHtml(String? source) =>
    source == null || source.trim().isEmpty
    ? const []
    : _blocksOf(html_parser.parseFragment(source).nodes);

const _paragraphTags = {'p', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};

List<CommentBlock> _blocksOf(List<Node> source) {
  final blocks = <CommentBlock>[];
  var inlines = <Inline>[];

  // Waits for the first paragraph of its list item.
  String? bullet;

  void flush() {
    var line = _trimmed(inlines);
    inlines = [];
    if (line.isEmpty) return;
    if (bullet != null) {
      line = _trimmed([TextRun(bullet!), ...line]);
      bullet = null;
    }
    final quoted = _unquoted(line);
    if (quoted == null) {
      blocks.add(Paragraph(line));
    } else if (quoted.isNotEmpty) {
      if (blocks.isNotEmpty && blocks.last is Quote) {
        final last = blocks.removeLast() as Quote;
        blocks.add(Quote([...last.paragraphs, quoted]));
      } else {
        blocks.add(Quote([quoted]));
      }
    }
  }

  void visit(List<Node> nodes) {
    for (final node in nodes) {
      final tag = node is Element ? node.localName : null;
      if (tag == 'pre') {
        flush();
        final code = dedent(node.text ?? '');
        if (code.isNotEmpty) blocks.add(CodeBlock(code));
      } else if (_paragraphTags.contains(tag)) {
        flush();
        _collect(node, inlines, italic: false);
        flush();
      } else if (tag == 'blockquote') {
        flush();
        blocks.addAll(_quoted(_blocksOf(node.nodes)));
      } else if (tag == 'ul' || tag == 'ol') {
        flush();
        var number = 1;
        for (final item in node.children.where((e) => e.localName == 'li')) {
          bullet = tag == 'ol' ? '${number++}. ' : '• ';
          visit(item.nodes);
          flush();
          bullet = null;
        }
      } else {
        _collect(node, inlines, italic: false);
      }
    }
  }

  visit(source);
  flush();
  return blocks;
}

/// [blocks] as one quote, broken only by code, which is shown as it is.
List<CommentBlock> _quoted(List<CommentBlock> blocks) {
  final out = <CommentBlock>[];
  var paragraphs = <List<Inline>>[];
  void close() {
    if (paragraphs.isNotEmpty) out.add(Quote(paragraphs));
    paragraphs = [];
  }

  for (final block in blocks) {
    switch (block) {
      case Paragraph(:final inlines):
        paragraphs.add(inlines);
      case Quote(paragraphs: final inner):
        paragraphs.addAll(inner);
      case CodeBlock():
        close();
        out.add(block);
    }
  }
  close();
  return out;
}

void _collect(
  Node node,
  List<Inline> out, {
  required bool italic,
  bool linkify = true,
}) {
  if (node is Text) {
    final text = node.data.replaceAll(_whitespace, ' ');
    if (text.isEmpty) return;
    if (!linkify) {
      out.add(TextRun(text, italic: italic));
      return;
    }
    for (final part in splitBareLinks(text)) {
      final uri = part.isLink ? Uri.tryParse(part.text) : null;
      out.add(
        uri == null
            ? TextRun(part.text, italic: italic)
            : LinkRun(
                uri: uri,
                label: part.text,
                discussion: DiscussionLink.of(uri),
              ),
      );
    }
    return;
  }
  if (node is! Element) return;
  switch (node.localName) {
    case 'a':
      final uri = Uri.tryParse(node.attributes['href'] ?? '');
      final label = node.text.replaceAll(_whitespace, ' ');
      if (uri == null || !uri.hasScheme) {
        out.add(TextRun(label, italic: italic));
      } else {
        out.add(
          LinkRun(
            uri: uri,
            label: shortLinkLabel(uri, label),
            discussion: DiscussionLink.of(uri),
          ),
        );
      }
    case 'code':
      for (final child in node.nodes) {
        _collect(child, out, italic: italic, linkify: false);
      }
    case 'br':
      out.add(const TextRun('\n'));
    case 'i' || 'em':
      for (final child in node.nodes) {
        _collect(child, out, italic: true);
      }
    default:
      for (final child in node.nodes) {
        _collect(child, out, italic: italic);
      }
  }
}

/// Trimmed at both ends, with runs of the same style joined.
List<Inline> _trimmed(List<Inline> runs) {
  final joined = <Inline>[];
  for (final run in runs) {
    final last = joined.isEmpty ? null : joined.last;
    if (run is TextRun && last is TextRun && last.italic == run.italic) {
      joined[joined.length - 1] = TextRun(
        last.text + run.text,
        italic: run.italic,
      );
    } else {
      joined.add(run);
    }
  }
  if (joined.isNotEmpty && joined.first is TextRun) {
    final first = joined.first as TextRun;
    joined[0] = TextRun(first.text.trimLeft(), italic: first.italic);
  }
  if (joined.isNotEmpty && joined.last is TextRun) {
    final last = joined.last as TextRun;
    joined[joined.length - 1] = TextRun(
      last.text.trimRight(),
      italic: last.italic,
    );
  }
  return [
    for (final run in joined)
      if (run is! TextRun || run.text.isNotEmpty) run,
  ];
}

/// The paragraph without its ">" marks, or null when it is not a quote.
List<Inline>? _unquoted(List<Inline> line) {
  final first = line.first;
  if (first is! TextRun || !_quoteMark.hasMatch(first.text)) return null;
  final rest = first.text.replaceFirst(_quoteMark, '');
  return [
    if (rest.isNotEmpty) TextRun(rest, italic: first.italic),
    ...line.skip(1),
  ];
}

/// Removes the indentation every non-blank line shares, and blank lines at
/// both ends.
String dedent(String code) {
  final lines = code.replaceAll('\r', '').split('\n');
  while (lines.isNotEmpty && lines.last.trim().isEmpty) {
    lines.removeLast();
  }
  while (lines.isNotEmpty && lines.first.trim().isEmpty) {
    lines.removeAt(0);
  }
  var shared = -1;
  for (final line in lines.where((l) => l.trim().isNotEmpty)) {
    final indent = line.length - line.trimLeft().length;
    if (shared < 0 || indent < shared) shared = indent;
  }
  if (shared <= 0) return lines.join('\n');
  return lines
      .map((l) => l.trim().isEmpty ? '' : l.substring(shared))
      .join('\n');
}

/// Every address a reader can tap, in order: the links the markup carries and
/// the bare ones in its text.
List<Uri> linksInHtml(String? source) => [
  for (final block in parseCommentHtml(source))
    ...switch (block) {
      Paragraph(:final inlines) => _linksOf(inlines),
      Quote(:final paragraphs) => paragraphs.expand(_linksOf),
      CodeBlock() => const <Uri>[],
    },
];

Iterable<Uri> _linksOf(List<Inline> inlines) =>
    inlines.whereType<LinkRun>().map((run) => run.uri);

/// HN cuts long link text at 70 characters and adds "...", which can end
/// mid-word; the real address is shown instead, shortened to fit a line.
String shortLinkLabel(Uri uri, String label) {
  if (!label.endsWith('...') && !label.endsWith('…')) return label;
  final host = uri.host.startsWith('www.') ? uri.host.substring(4) : uri.host;
  var shown = '$host${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';
  if (shown.endsWith('/')) shown = shown.substring(0, shown.length - 1);
  if (shown.length <= _maxLinkLabel) return shown;
  return '${shown.substring(0, _maxLinkLabel - 1)}…';
}
