import 'package:okf/okf.dart';
import 'package:test/test.dart';
import 'package:wayfinder/src/project/table_cell.dart';

void main() {
  test('the six oversized dispatch rows keep both the stop and bay', () {
    // Reproduce the long rows and original line numbers from the synthetic
    // retrieval comparison. The handling instructions exceed one model input.
    final handling =
        '${'Confirm receipt with the clerk. ' * 130}Close the ledger.';
    for (final (stop, bay, line) in [
      ('Cedar Park', 33, 17),
      ('Dune Grove', 25, 13),
      ('Gold Bay', 17, 18),
      ('Lilac Park', 40, 14),
      ('Pearl Grove', 32, 19),
      ('Silver Bay', 24, 15),
    ]) {
      final row = '| $stop | $handling | $bay |';
      final document = OkfDocument.parse(
        [
          '---',
          'type: Guide',
          'title: Dispatch schedule',
          'description: Operating instructions',
          'status: stable',
          '---',
          '',
          '# Delivery routes',
          '',
          '| Stop | Handling | Bay |',
          '| --- | --- | --- |',
          for (var i = 12; i < line; i++) '| Stop $i | Delivery only. | 70 |',
          row,
          '| Next stop | Delivery only. | 71 |',
        ].join('\n'),
      );
      expect(matchingTableCells(document, stop), [(line: line, text: row)]);
      expect(matchingTableCells(document, '$bay'), [(line: line, text: row)]);
    }
  });

  test('matches complete cells and cites each original row once in order', () {
    const row = '  | Cedar Park  | Cedar Park | 33 |  ';
    final document = OkfDocument.parse(
      [
        '---',
        'type: Guide',
        '---',
        '',
        '| Stop | Name | Bay |',
        '| :--- | ---: | :---: |',
        '| Cedar Park North | Other | 331 |',
        row,
        row,
        '',
        'Stop | Bay',
        '--- | ---',
        'Cedar Park | 35',
      ].join('\r\n'),
    );
    expect(matchingTableCells(document, 'Cedar Park'), [
      (line: 8, text: row),
      (line: 9, text: row),
      (line: 13, text: 'Cedar Park | 35'),
    ]);
    for (final absent in ['Park', 'cedar park', 'Stop', '---:', '3310']) {
      expect(matchingTableCells(document, absent), isEmpty, reason: absent);
    }
  });

  test('escaped pipes are cell content and inline markup stays literal', () {
    const row = r'| A\|B | **North** | 東京 |';
    final document = OkfDocument.parse('Key | Area | City\r---|---|---\r$row');
    for (final cell in ['A|B', '**North**', '東京']) {
      expect(matchingTableCells(document, cell), [(line: 3, text: row)]);
    }
    for (final absent in ['A', 'B', 'North']) {
      expect(matchingTableCells(document, absent), isEmpty, reason: absent);
    }
  });

  test('block starters cannot become table headers without outer pipes', () {
    for (final source in [
      '- Name | Value\n  --- | ---\n  A3 | 5',
      '1. Name | Value\n   --- | ---\n   A3 | 5',
      '# Name | Value\n--- | ---\nA3 | 5',
      '<div> header | Value\n--- | ---\nA3 | 5\n</div>',
      '[^note]: Name | Value\n   --- | ---\n   A3 | 5',
      '> Name | Value\n--- | ---\nA3 | 5',
    ]) {
      final document = OkfDocument.parse(source);
      expect(matchingTableCells(document, 'A3'), isEmpty, reason: source);
    }
  });

  test('only top-level table body rows supply citations', () {
    const row = '| Cedar Park | 33 |';
    const table = 'Stop | Bay\n---- | ---\n$row';
    final document = OkfDocument.parse(
      [
        '---',
        'description: "$row"',
        '---',
        '',
        row,
        '',
        '~~~markdown',
        table,
        '~~~',
        '',
        '    Stop | Bay',
        '    ---- | ---',
        '    $row',
        '',
        '> Stop | Bay',
        '> ---- | ---',
        '> $row',
        '',
        '| Bad | header | width |',
        '| --- | --- |',
        row,
        '',
        table,
      ].join('\n'),
    );
    final actualLine = document.sourceText!.split('\n').length;
    expect(matchingTableCells(document, 'Cedar Park'), [
      (line: actualLine, text: row),
    ]);
  });
}
