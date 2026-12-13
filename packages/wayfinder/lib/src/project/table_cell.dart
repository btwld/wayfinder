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
  final markdown = md.Document(
    extensionSet: md.ExtensionSet([
      for (final syntax in md.ExtensionSet.gitHubFlavored.blockSyntaxes)
        syntax is md.TableSyntax ? tables : syntax,
    ], const []),
  );
  md.BlockParser(lines, markdown).parseLines();
  return tables.matches;
}

final class _TableCells extends md.TableSyntax {
  _TableCells(this.lines, this.startLine, this.literal);

  final List<md.Line> lines;
  final int startLine;
  final String literal;
  final matches = <({int line, String text})>[];

  int _cursor = 0;

  // GFM tables run before standard blocks. Give these starters precedence
  // so a list item or heading containing a pipe cannot become a table header.
  static const _blockStarters = [
    md.CodeBlockSyntax(),
    md.HeaderSyntax(),
    md.BlockquoteSyntax(),
    md.UnorderedListSyntax(),
    md.OrderedListSyntax(),
  ];

  @override
  bool canParse(md.BlockParser parser) =>
      super.canParse(parser) &&
      !_blockStarters.any((syntax) => syntax.canParse(parser));

  @override
  md.Node? parse(md.BlockParser parser) {
    final header = parser.current;
    final table = super.parse(parser);
    // Nested blocks parse a separate, rewritten line list. Only cite rows
    // from the original lines. Find the header by identity in one forward
    // pass, then skip it and the delimiter, one line each.
    if (!identical(parser.lines, lines) || table is! md.Element) return table;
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
