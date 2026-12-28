// Portable: search in the text of documents, as a person reads it. A document
// is parsed once into plain lines under its headings; a search reads those.
import 'package:flutter/foundation.dart' show immutable;
import 'package:markdown/markdown.dart' as md;

import 'knowledge_models.dart';
import 'knowledge_title_match.dart';

/// A heading of a document: its plain text and its [index] among the
/// top-level headings of the document's body, from 0. The index tells apart
/// two headings with the same text. It counts every top-level heading, also a
/// first one that repeats the document's title: a host that shows the body
/// without that heading takes one off.
typedef KnowledgeHeading = ({String text, int index});

/// The text of [concept] as a person reads it: no front matter, link
/// addresses or Markdown signs. Making one parses the document, so keep it for
/// as long as the concept's snapshot. It can be made in another isolate.
final class KnowledgeDocumentText {
  KnowledgeDocumentText(this.concept)
    : _sections = _sectionsOf(concept.body, concept.title);

  final KnowledgeConcept concept;
  final List<_Section> _sections;
}

/// A document with at least one section that has every word of a query.
@immutable
final class KnowledgeTextMatch {
  const KnowledgeTextMatch({required this.concept, required this.sections});

  final KnowledgeConcept concept;

  /// The sections that match, in the order of the document; never empty.
  final List<KnowledgeSectionMatch> sections;
}

/// A section that has every word of a query: a top-level heading and the text
/// up to the next one, at any level.
@immutable
final class KnowledgeSectionMatch {
  const KnowledgeSectionMatch({
    required this.heading,
    this.headingRanges = const [],
    required this.line,
    this.lineRanges = const [],
  });

  /// Null for text before the first heading. A first heading that repeats the
  /// title of the document counts as no heading.
  final KnowledgeHeading? heading;

  /// The words to mark in the text of [heading], sorted and disjoint.
  final List<KnowledgeTextRange> headingRanges;

  /// The line with the most of the words, cut around them with `…`. When only
  /// the heading has them, the first line of the section, or an empty string
  /// if it has none.
  final String line;

  /// The words to mark in [line], sorted and disjoint.
  final List<KnowledgeTextRange> lineRanges;
}

/// The [documents] with a section that has every word of [query], in any case.
/// Documents that have the whole query as one phrase come first, then those
/// with more matching sections, then by path.
List<KnowledgeTextMatch> knowledgeTextMatches(
  Iterable<KnowledgeDocumentText> documents,
  String query,
) {
  final words = {
    for (final word in query.trim().toLowerCase().split(RegExp(r'\s+')))
      if (word.isNotEmpty) word,
  };
  if (words.isEmpty) return const [];
  final search = _Search(words, query);
  final found = <({KnowledgeTextMatch match, bool phrase})>[];
  for (final document in documents) {
    var phrase = false;
    final sections = <KnowledgeSectionMatch>[];
    for (final section in document._sections) {
      if (search.match(section) case final result?) {
        sections.add(result.match);
        phrase |= result.phrase;
      }
    }
    if (sections.isEmpty) continue;
    found.add((
      match: KnowledgeTextMatch(
        concept: document.concept,
        sections: List.unmodifiable(sections),
      ),
      phrase: phrase,
    ));
  }
  found.sort((a, b) {
    if (a.phrase != b.phrase) return a.phrase ? -1 : 1;
    final bySections = b.match.sections.length.compareTo(
      a.match.sections.length,
    );
    if (bySections != 0) return bySections;
    return a.match.concept.path.compareTo(b.match.concept.path);
  });
  return [for (final (:match, phrase: _) in found) match];
}

typedef _Section = ({KnowledgeHeading? heading, List<String> lines});

/// One query, compiled. Regular expressions rather than lowercase copies:
/// some letters change length in lowercase, which would move the ranges.
final class _Search {
  _Search(Set<String> words, String query)
    : _words = [for (final word in words) _pattern(RegExp.escape(word))],
      _phrase = _pattern(
        RegExp.escape(query.trim().replaceAll(RegExp(r'\s+'), ' ')),
      ),
      // The longest first, so that "pay payment" marks all of "payment".
      _marks = _pattern(
        ([...words]..sort((a, b) => b.length.compareTo(a.length)))
            .map(RegExp.escape)
            .join('|'),
      );

  static RegExp _pattern(String source) =>
      RegExp(source, caseSensitive: false, unicode: true);

  final List<RegExp> _words;
  final RegExp _phrase;
  final RegExp _marks;

  /// About half of what the narrowest result row shows, so the words are in
  /// view, and more than the widest one shows.
  static const _before = 40, _length = 240;

  ({KnowledgeSectionMatch match, bool phrase})? match(_Section section) {
    final heading = section.heading?.text ?? '';
    final missing = {
      for (final word in _words)
        if (!word.hasMatch(heading)) word,
    };
    var phrase = missing.isEmpty && _phrase.hasMatch(heading);
    String? best;
    KnowledgeTextRange? keep;
    var bestScore = 0;
    for (final line in section.lines) {
      var count = 0;
      for (final word in _words) {
        if (!word.hasMatch(line)) continue;
        count++;
        missing.remove(word);
      }
      if (count == 0) continue;
      final whole = count == _words.length ? _phrase.firstMatch(line) : null;
      if (whole != null) phrase = true;
      // Of two lines with as many words, the one with the phrase wins.
      final score = count * 2 + (whole == null ? 0 : 1);
      if (score <= bestScore) continue;
      bestScore = score;
      best = line;
      final first = whole ?? _marks.firstMatch(line)!;
      keep = (start: first.start, end: first.end);
    }
    if (missing.isNotEmpty) return null;
    final line = cutKnowledgeText(
      best ?? section.lines.firstOrNull ?? '',
      keep: keep,
      before: _before,
      length: _length,
    );
    return (
      match: KnowledgeSectionMatch(
        heading: section.heading,
        headingRanges: _ranges(heading),
        line: line,
        lineRanges: _ranges(line),
      ),
      phrase: phrase,
    );
  }

  List<KnowledgeTextRange> _ranges(String text) => [
    for (final match in _marks.allMatches(text))
      (start: match.start, end: match.end),
  ];
}

const _headings = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};
const _containers = {'ul', 'ol', 'li', 'blockquote', 'div', 'section'};

List<_Section> _sectionsOf(String body, String title) {
  final document = md.Document(
    encodeHtml: false,
    extensionSet: md.ExtensionSet.gitHubWeb,
  );
  final sections = <_Section>[(heading: null, lines: [])];
  var index = 0;
  for (final (at, node) in document.parse(body).indexed) {
    if (node is! md.Element || !_headings.contains(node.tag)) {
      _addLines([node], sections.last.lines);
      continue;
    }
    final text = _plain([node]);
    if (at > 0 || node.tag != 'h1' || text != title.trim()) {
      sections.add((heading: (text: text, index: index), lines: []));
    }
    index++;
  }
  return sections;
}

/// Adds the lines that [nodes] read as: one for each paragraph, list item,
/// table row and line of code.
void _addLines(List<md.Node> nodes, List<String> lines) {
  void add(String line) {
    if (line.isNotEmpty) lines.add(line);
  }

  final inline = <md.Node>[];
  void flush() {
    add(_plain(inline));
    inline.clear();
  }

  for (final node in nodes) {
    if (node is! md.Element) {
      inline.add(node);
    } else if (_containers.contains(node.tag)) {
      flush();
      _addLines(node.children ?? const [], lines);
    } else if (node.tag == 'p' || _headings.contains(node.tag)) {
      flush();
      add(_plain([node]));
    } else if (node.tag == 'pre') {
      flush();
      for (final line in node.textContent.split('\n')) {
        add(line.replaceAll(_gap, ' ').trim());
      }
    } else if (node.tag == 'table') {
      flush();
      for (final part in node.children!.cast<md.Element>()) {
        for (final row in part.children!.cast<md.Element>()) {
          add(
            [
              for (final cell in row.children!)
                if (_plain([cell]) case final text when text.isNotEmpty) text,
            ].join(' · '),
          );
        }
      }
    } else {
      inline.add(node);
    }
  }
  flush();
}

final _gap = RegExp(r'\s+');
final _break = RegExp(r'<br\s*/?>', caseSensitive: false);
final _footnote = RegExp(r'\[\^[^\]\s]+\]');

/// The text of inline [nodes] on one line.
String _plain(List<md.Node> nodes) {
  final text = StringBuffer();
  void write(md.Node node) {
    if (node is! md.Element) {
      // The parser leaves two signs as text: a break, which table cells use,
      // and a footnote reference with another one right after it.
      text.write(
        node.textContent.replaceAll(_break, ' ').replaceAll(_footnote, ''),
      );
      return;
    }
    switch (node.attributes['class']) {
      case 'footnote-ref' || 'footnote-backref':
        return;
    }
    switch (node.tag) {
      case 'br':
        text.write(' ');
      case 'code':
        text.write(node.textContent);
      case 'img':
        text.write(node.attributes['alt'] ?? '');
      default:
        node.children?.forEach(write);
    }
  }

  nodes.forEach(write);
  return text.toString().replaceAll(_gap, ' ').trim();
}
