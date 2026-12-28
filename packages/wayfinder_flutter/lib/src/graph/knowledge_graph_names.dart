import 'dart:math' as math;

import 'package:flutter/painting.dart';

/// The side of its dot a name sits on, in the order equal sides are taken.
enum KnowledgeGraphNameSide { below, above, right, left }

/// The room between a dot, or its ring, and its name.
const knowledgeGraphNameGap = 4.0;

/// The same room where an arrowhead can stand in it: the arrowhead, with the
/// room before its tip at both ends.
const knowledgeGraphNameArrowGap =
    knowledgeGraphArrowLength + 2 * knowledgeGraphArrowGap;

/// The room between a dot, or its ring, and the tip of an arrowhead.
const knowledgeGraphArrowGap = 3.0;
const knowledgeGraphArrowLength = 8.0;
const knowledgeGraphArrowWidth = 7.0;

/// The background at either end of a name's text.
const knowledgeGraphNamePadding = 3.0;

/// Where the name of each dot goes.
///
/// A name takes the side with the least line under it. It never covers a dot
/// or another name, and never leaves [frame]; with no such side it hides. The
/// sides follow from the layout and the zoom alone, so names hold still while
/// the highlight moves.
final class KnowledgeGraphNames {
  /// Places the names in [order]: an earlier one takes its side first. Each
  /// of [arrows] is a dot that links and the dot it links to.
  KnowledgeGraphNames({
    required this.dots,
    required this.radii,
    required this.sizes,
    required this.lines,
    required Iterable<(int, int)> arrows,
    required this.frame,
    required Iterable<int> order,
  }) : _sides = List.filled(dots.length, null),
       _arrowsFrom = [for (final _ in dots) []] {
    for (final (from, to) in arrows) {
      _arrowsFrom[to].add(from);
    }
    final taken = <Rect>[];
    for (final i in order) {
      final side = _best(i, taken);
      if (side == null) continue;
      _sides[i] = side;
      taken.add(boxAt(i, side));
    }
  }

  /// The centre of each dot.
  final List<Offset> dots;

  /// The radius of each dot, its ring included.
  final List<double> radii;

  /// The size of each name's text.
  final List<Size> sizes;

  /// The dots each line joins.
  final List<(int, int)> lines;

  /// What every name stays inside.
  final Rect frame;

  final List<KnowledgeGraphNameSide?> _sides;

  /// The dots that link to each dot.
  final List<List<int>> _arrowsFrom;

  /// The side of name [i], or null when it hides.
  KnowledgeGraphNameSide? sideOf(int i) => _sides[i];

  /// The side of name [i] when it must show: a hidden name may cover other
  /// names, but still no dot unless every side has one.
  KnowledgeGraphNameSide forcedSideOf(int i) =>
      _sides[i] ?? _best(i, const []) ?? KnowledgeGraphNameSide.below;

  /// The background of name [i] on [side].
  Rect boxAt(int i, KnowledgeGraphNameSide side) => knowledgeGraphNameBox(
    dots[i],
    radii[i],
    sizes[i],
    side,
    gap: gapAt(i, side),
  );

  /// The room between dot [i] and its name on [side]. A name makes way for
  /// every arrowhead that can stand there, whether or not its line is
  /// highlighted now, so that it holds still.
  double gapAt(int i, KnowledgeGraphNameSide side) {
    final box = knowledgeGraphNameBox(
      dots[i],
      radii[i],
      sizes[i],
      side,
      gap: knowledgeGraphNameGap,
    );
    final text = Rect.fromLTRB(
      box.left + knowledgeGraphNamePadding,
      box.top,
      box.right - knowledgeGraphNamePadding,
      box.bottom,
    );
    return _arrowsFrom[i].any((from) => _arrowMeets(text, i, from))
        ? knowledgeGraphNameArrowGap
        : knowledgeGraphNameGap;
  }

  /// Whether the arrowhead at dot [i] of a line from dot [from] meets [text].
  bool _arrowMeets(Rect text, int i, int from) {
    final delta = dots[from] - dots[i];
    if (delta == Offset.zero) return false;
    final unit = delta / delta.distance;
    final tip = dots[i] + unit * (radii[i] + knowledgeGraphArrowGap);
    return _lengthInside(
          text.inflate(knowledgeGraphArrowWidth / 2),
          tip,
          tip + unit * knowledgeGraphArrowLength,
        ) >
        0;
  }

  KnowledgeGraphNameSide? _best(int i, List<Rect> taken) {
    KnowledgeGraphNameSide? best;
    var least = double.infinity;
    for (final side in KnowledgeGraphNameSide.values) {
      final box = boxAt(i, side);
      if (box.left < frame.left ||
          box.top < frame.top ||
          box.right > frame.right ||
          box.bottom > frame.bottom ||
          taken.any(box.overlaps) ||
          _coversDot(i, box)) {
        continue;
      }
      var covered = 0.0;
      for (final (a, b) in lines) {
        covered += _lengthInside(box, dots[a], dots[b]);
        if (covered >= least) break;
      }
      if (covered < least) {
        least = covered;
        best = side;
      }
    }
    return best;
  }

  bool _coversDot(int i, Rect box) {
    for (var j = 0; j < dots.length; j++) {
      if (j == i) continue;
      final dot = dots[j];
      final nearest = Offset(
        dot.dx.clamp(box.left, box.right),
        dot.dy.clamp(box.top, box.bottom),
      );
      if ((dot - nearest).distanceSquared < radii[j] * radii[j]) return true;
    }
    return false;
  }

  /// How much of the line from [a] to [b] lies inside [box].
  static double _lengthInside(Rect box, Offset a, Offset b) {
    if (math.max(a.dx, b.dx) <= box.left ||
        math.min(a.dx, b.dx) >= box.right ||
        math.max(a.dy, b.dy) <= box.top ||
        math.min(a.dy, b.dy) >= box.bottom) {
      return 0;
    }
    final delta = b - a;
    var from = 0.0, to = 1.0;
    for (final (start, step, low, high) in [
      (a.dx, delta.dx, box.left, box.right),
      (a.dy, delta.dy, box.top, box.bottom),
    ]) {
      if (step == 0) continue;
      final first = (low - start) / step, second = (high - start) / step;
      from = math.max(from, math.min(first, second));
      to = math.min(to, math.max(first, second));
    }
    return to <= from ? 0 : delta.distance * (to - from);
  }
}

/// The background of a name with text of [size], on [side] of a dot.
Rect knowledgeGraphNameBox(
  Offset dot,
  double radius,
  Size size,
  KnowledgeGraphNameSide side, {
  required double gap,
}) {
  final width = size.width + 2 * knowledgeGraphNamePadding;
  final height = size.height;
  final away = radius + gap;
  return switch (side) {
    KnowledgeGraphNameSide.below => Rect.fromLTWH(
      dot.dx - width / 2,
      dot.dy + away,
      width,
      height,
    ),
    KnowledgeGraphNameSide.above => Rect.fromLTWH(
      dot.dx - width / 2,
      dot.dy - away - height,
      width,
      height,
    ),
    KnowledgeGraphNameSide.right => Rect.fromLTWH(
      dot.dx + away,
      dot.dy - height / 2,
      width,
      height,
    ),
    KnowledgeGraphNameSide.left => Rect.fromLTWH(
      dot.dx - away - width,
      dot.dy - height / 2,
      width,
      height,
    ),
  };
}
