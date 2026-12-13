import 'package:markdown/markdown.dart' as md;
import 'package:okf/okf.dart';

/// Complete source rows containing [literal] in a top-level GFM table body.
/// Block parsing handles escaped pipes but preserves inline Markdown.
Iterable<({int line, String text})> matchingTableCells(
  OkfDocument document,
  String literal,
) {
  if (!document.body.contains('|')) return const [];
  final lines = document.body.split('\n').map(md.Line.new).toList();
  final tables = _TableCells(lines, document.bodyStartLine!, literal);
  final parser = md.BlockParser(
    lines,
    md.Document(extensionSet: md.ExtensionSet.gitHubFlavored),
  );
  // Only intercept tables at the top level. Give other block starters
  // (lists, code, HTML, headings, etc.) precedence over a possible header.
  final rules = parser.blockSyntaxes..removeWhere((s) => s is md.TableSyntax);
  rules.insert(rules.indexWhere((s) => s is md.ParagraphSyntax), tables);
  parser.parseLines();
  return tables.matches;
}

final class _TableCells extends md.TableSyntax {
  _TableCells(this.lines, this.startLine, this.literal);

  final List<md.Line> lines;
  final int startLine;
  final String literal;
  final matches = <({int line, String text})>[];

  int _cursor = 0;

  @override
  md.Node? parse(md.BlockParser parser) {
    final header = parser.current;
    final table = super.parse(parser);
    if (table is! md.Element) return table;
    // Locate headers by identity in one forward pass, then skip the
    // header and delimiter to cite the original body lines.
    _cursor = lines.indexOf(header, _cursor) + 2;
    for (final section in table.children!.whereType<md.Element>()) {
      if (section.tag != 'tbody') continue;
      for (final row in section.children!) {
        final index = _cursor++;
        if (row is md.Element &&
            row.children!.any((cell) => cell.textContent.trim() == literal)) {
          matches.add((line: startLine + index, text: lines[index].content));
        }
      }
    }
    return table;
  }
}
