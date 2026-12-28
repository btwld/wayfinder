import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wayfinder_flutter/src/graph/knowledge_graph_names.dart';

const _side = KnowledgeGraphNameSide.values;

/// Names of 100 × 16 on dots of radius 4, inside 400 × 400.
KnowledgeGraphNames _place(
  List<Offset> dots, {
  List<(int, int)> lines = const [],
  List<(int, int)> arrows = const [],
  Rect frame = const Rect.fromLTWH(0, 0, 400, 400),
}) => KnowledgeGraphNames(
  dots: dots,
  radii: [for (final _ in dots) 4],
  sizes: [for (final _ in dots) const Size(100, 16)],
  lines: lines,
  arrows: arrows,
  frame: frame,
  order: [for (var i = 0; i < dots.length; i++) i],
);

void main() {
  const middle = Offset(200, 200);

  test('a name with no line near it goes below', () {
    expect(_place([middle]).sideOf(0), KnowledgeGraphNameSide.below);
  });

  test('a name takes the first side with the least line under it', () {
    const down = Offset(200, 390), up = Offset(200, 10);
    const right = Offset(390, 200), left = Offset(10, 200);
    expect(
      _place([middle, down], lines: [(0, 1)]).sideOf(0),
      KnowledgeGraphNameSide.above,
    );
    expect(
      _place([middle, down, up], lines: [(0, 1), (2, 0)]).sideOf(0),
      KnowledgeGraphNameSide.right,
    );
    expect(
      _place(
        [middle, down, up, right],
        lines: [(0, 1), (0, 2), (0, 3)],
      ).sideOf(0),
      KnowledgeGraphNameSide.left,
    );
    // A line on every side: the shortest piece is above or below.
    expect(
      _place(
        [middle, down, up, right, left],
        lines: [(0, 1), (0, 2), (0, 3), (0, 4)],
      ).sideOf(0),
      KnowledgeGraphNameSide.below,
    );
  });

  test('a name covers no dot, no other name and never leaves the frame', () {
    // A dot sits under the first name, and the second name would meet it.
    final names = _place(const [
      Offset(200, 200),
      Offset(230, 216),
      Offset(390, 60),
      Offset(10, 390),
    ]);
    for (var i = 0; i < names.dots.length; i++) {
      final box = names.boxAt(i, names.sideOf(i)!);
      expect(names.frame.contains(box.topLeft), isTrue, reason: '$i');
      expect(names.frame.contains(box.bottomRight), isTrue, reason: '$i');
      for (var j = 0; j < names.dots.length; j++) {
        if (j == i) continue;
        final dot = Rect.fromCircle(center: names.dots[j], radius: 3);
        expect(box.overlaps(dot), isFalse, reason: '$i over dot $j');
        expect(
          box.overlaps(names.boxAt(j, names.sideOf(j)!)),
          isFalse,
          reason: '$i over name $j',
        );
      }
    }
  });

  test('a name makes room for an arrowhead that can stand under it', () {
    const down = Offset(200, 390), right = Offset(390, 200);
    const below = KnowledgeGraphNameSide.below;
    final names = _place(
      [middle, down, right],
      lines: [(1, 0), (0, 2)],
      arrows: [(1, 0), (0, 2)],
    );
    // 3 px to the tip, 8 px of arrowhead and 3 px free.
    expect(names.gapAt(0, below), 14);
    expect(names.boxAt(0, below).top, middle.dy + 4 + 14);
    // The other line ends here without an arrowhead, and one from the right
    // stays clear of a name below.
    expect(names.gapAt(0, KnowledgeGraphNameSide.right), 4);
    expect(names.gapAt(2, below), 4);
    expect(names.gapAt(2, KnowledgeGraphNameSide.left), 14);
  });

  test('a name tries each side with the room it needs there', () {
    // The dot at the lower right is clear of a name 4 px below, not 14 px.
    const near = Offset(230, 230), down = Offset(200, 390);
    KnowledgeGraphNameSide? side(List<(int, int)> arrows) =>
        _place([middle, near, down], arrows: arrows).sideOf(0);
    expect(side(const []), KnowledgeGraphNameSide.below);
    expect(side(const [(2, 0)]), KnowledgeGraphNameSide.above);
  });

  test('a name with no free side hides until it must show', () {
    // Dots all around, and one side taken by the name of another dot.
    final crowded = _place(const [
      Offset(200, 236),
      Offset(200, 216),
      Offset(230, 200),
      Offset(170, 200),
      middle,
    ]);
    expect(crowded.sideOf(4), isNull);
    expect(crowded.forcedSideOf(4), KnowledgeGraphNameSide.above);
    // No side at all: it still has one to show on.
    final boxed = _place([
      middle,
    ], frame: const Rect.fromLTWH(190, 190, 20, 20));
    expect(boxed.sideOf(0), isNull);
    expect(boxed.forcedSideOf(0), _side.first);
  });
}
