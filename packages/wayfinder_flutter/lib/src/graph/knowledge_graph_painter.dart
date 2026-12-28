import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../model/knowledge_graph_scene.dart';
import '../model/knowledge_severity.dart';
import '../theme/wayfinder_reader_theme.dart';
import 'knowledge_graph_labels.dart';
import 'knowledge_graph_names.dart';
import 'knowledge_type_palette.dart';

/// Pan and zoom of the canvas: screen = scene × [shape] × [scale] + [pan].
final class KnowledgeGraphViewport extends ChangeNotifier {
  double scale = 1;
  Offset pan = Offset.zero;

  /// How a new layout is stretched to the shape of the view.
  Offset shape = const Offset(1, 1);

  void set(double scale, Offset pan, {bool notify = true}) {
    this.scale = scale;
    this.pan = pan;
    if (notify) notifyListeners();
  }

  /// Where [node] is at [scale], before the pan.
  Offset unpanned(KnowledgeGraphScene scene, int node, double scale) => Offset(
    scene.x(node) * shape.dx * scale,
    scene.y(node) * shape.dy * scale,
  );

  /// Where [node] is on the canvas.
  Offset at(KnowledgeGraphScene scene, int node) =>
      unpanned(scene, node, scale) + pan;
}

/// What the pointer is over: a node or a link, and where.
@immutable
final class KnowledgeGraphHover {
  const KnowledgeGraphHover({this.node, this.link, required this.at});

  final int? node;
  final int? link;
  final Offset at;

  @override
  bool operator ==(Object other) =>
      other is KnowledgeGraphHover && other.node == node && other.link == link;

  @override
  int get hashCode => Object.hash(node, link);
}

/// A concept's dot is 8 px across, and up to 16 px for the one that most
/// others link to. Below half the zoom they shrink, so a large graph stays
/// open.
double knowledgeGraphNodeRadius(
  KnowledgeGraphScene scene,
  int node,
  double scale,
) {
  final zoom = (scale * 2).clamp(0.5, 1.0);
  if (!scene.nodes[node].isConcept) return 3.5 * zoom;
  final most = scene.mostIncoming;
  final share = most == 0 ? 0.0 : scene.incoming[node] / most;
  return (4 + 4 * math.sqrt(share)) * zoom;
}

/// From a dot's edge to the middle of the ring around it.
const knowledgeGraphRingGap = 4.0;

/// The width of the ring around the open document.
const knowledgeGraphRingWidth = 1.5;

/// The width of the ring around the node with keyboard focus.
const knowledgeGraphFocusRingWidth = 2.0;

/// The style of a node's name, colour aside.
TextStyle knowledgeGraphLabelStyle(
  WayfinderReaderThemeData theme, {
  required bool emphasis,
}) => theme.caption.copyWith(
  fontWeight: emphasis ? FontWeight.w500 : FontWeight.w400,
);

/// How wide a name gets before it wraps, at the default text size.
const knowledgeGraphLabelMaxWidth = 150.0;

TextPainter _layOutLabel(
  String text,
  TextStyle style,
  TextAlign align,
  TextScaler textScaler,
  TextDirection textDirection,
) => TextPainter(
  text: TextSpan(text: text, style: style),
  textDirection: textDirection,
  textScaler: textScaler,
  textAlign: align,
  textWidthBasis: TextWidthBasis.longestLine,
  maxLines: 2,
  ellipsis: '…',
)..layout(maxWidth: textScaler.scale(knowledgeGraphLabelMaxWidth));

/// The room each node's name needs. Every name is measured as the active
/// one, the widest, so that selecting it moves nothing.
List<Size> knowledgeGraphLabelSizes(
  KnowledgeGraphScene scene,
  WayfinderReaderThemeData theme,
  TextScaler textScaler,
  TextDirection textDirection,
) {
  final style = knowledgeGraphLabelStyle(theme, emphasis: true);
  return [
    for (final node in scene.nodes)
      () {
        final painter = _layOutLabel(
          node.title,
          style,
          TextAlign.left,
          textScaler,
          textDirection,
        );
        final size = painter.size;
        painter.dispose();
        return size;
      }(),
  ];
}

/// How a name is drawn. The active node's is emphasised, and so are those at
/// the other end of its lines, in a lighter weight.
enum KnowledgeGraphLabelTone { quiet, linked, active }

/// Laid-out label text, kept across frames.
final class KnowledgeGraphLabelCache {
  final _painters =
      <(int, KnowledgeGraphLabelTone, KnowledgeGraphNameSide), TextPainter>{};

  TextPainter get(
    int node,
    String text,
    KnowledgeGraphLabelTone tone,
    KnowledgeGraphNameSide side,
    WayfinderReaderThemeData theme,
    TextScaler textScaler,
    TextDirection textDirection,
  ) => _painters.putIfAbsent(
    (node, tone, side),
    () => _layOutLabel(
      text,
      knowledgeGraphLabelStyle(
        theme,
        emphasis: tone == KnowledgeGraphLabelTone.active,
      ).copyWith(
        color: tone == KnowledgeGraphLabelTone.quiet
            ? theme.mutedForeground
            : theme.foreground,
      ),
      switch (side) {
        KnowledgeGraphNameSide.left => TextAlign.right,
        KnowledgeGraphNameSide.right => TextAlign.left,
        _ => TextAlign.center,
      },
      textScaler,
      textDirection,
    ),
  );

  void clear() {
    for (final painter in _painters.values) {
      painter.dispose();
    }
    _painters.clear();
  }
}

final class KnowledgeGraphPainter extends CustomPainter {
  KnowledgeGraphPainter({
    required this.scene,
    required this.viewport,
    required this.hover,
    required this.labels,
    required this.names,
    required this.showLegend,
    required this.palette,
    required this.theme,
    required this.textScaler,
    required this.textDirection,
    required this.activeIndex,
    required this.openIndex,
    required this.showsFocus,
    required this.attention,
    required this.brokenLinks,
    required this.words,
    required this.onSelect,
    required this.onOpen,
  }) : super(repaint: Listenable.merge([viewport, hover]));

  final KnowledgeGraphScene scene;
  final KnowledgeGraphViewport viewport;
  final ValueNotifier<KnowledgeGraphHover?> hover;
  final KnowledgeGraphLabelCache labels;

  /// The side of each name at the zoom last settled on.
  final KnowledgeGraphNames names;

  /// Whether links in text are dashed, as the legend explains.
  final bool showLegend;
  final KnowledgeTypePalette palette;
  final WayfinderReaderThemeData theme;
  final TextScaler textScaler;
  final TextDirection textDirection;

  /// The selected node.
  final int? activeIndex;

  /// The node of the open document, ringed.
  final int? openIndex;

  /// Whether the selected node shows keyboard focus.
  final bool showsFocus;

  /// What each node's attention dot stands for, or null for no dot.
  final List<KnowledgeSeverity?> attention;

  /// How many broken links each node has.
  final List<int> brokenLinks;

  /// What the semantics announce.
  final KnowledgeGraphLabels words;
  final ValueChanged<String> onSelect;
  final ValueChanged<String> onOpen;

  Offset _at(int node) => viewport.at(scene, node);

  /// How far lines and names stay from the middle of [node]: its dot, or the
  /// ring around it.
  double _edge(int node, double radius) => node == activeIndex && showsFocus
      ? radius + knowledgeGraphRingGap + knowledgeGraphFocusRingWidth / 2
      : node == openIndex
      ? radius + knowledgeGraphRingGap + knowledgeGraphRingWidth / 2
      : radius;

  @override
  void paint(Canvas canvas, Size size) {
    final screen = (Offset.zero & size).inflate(40);
    final positions = [for (var i = 0; i < scene.nodes.length; i++) _at(i)];
    final radii = [
      for (var i = 0; i < scene.nodes.length; i++)
        knowledgeGraphNodeRadius(scene, i, viewport.scale),
    ];
    final edges = [for (final (i, r) in radii.indexed) _edge(i, r)];
    // One node stands out at a time, with its lines and the nodes at their
    // other end: the one under the pointer, else the selected one. Pointing at
    // a line makes that line and its two ends stand out instead.
    final hoveredLink = hover.value?.link;
    final hoveredNode = hover.value?.node;
    final active = hoveredLink == null ? hoveredNode ?? activeIndex : null;
    final standing = {
      if (hoveredLink != null) ...[
        scene.links[hoveredLink].source,
        scene.links[hoveredLink].target,
      ],
      if (active != null) ...[active, ...scene.neighbours(active)],
    };

    final quietSolid = Path(), quietDashed = Path();
    final strongSolid = Path(), strongDashed = Path(), arrows = Path();
    for (final (l, link) in scene.links.indexed) {
      final a = positions[link.source], b = positions[link.target];
      if (!Rect.fromPoints(a, b).inflate(1).overlaps(screen)) continue;
      final strong =
          l == hoveredLink ||
          (active != null && (link.source == active || link.target == active));
      final delta = b - a;
      final length = delta.distance;
      if (length < 1) continue;
      final unit = delta / length;
      var start = edges[link.source], end = length - edges[link.target];
      if (strong) {
        const reach = knowledgeGraphArrowGap + knowledgeGraphArrowLength;
        if (end - start > reach) {
          _arrow(arrows, a + unit * (end - knowledgeGraphArrowGap), unit);
          end -= reach;
        }
        if (link.backward && end - start > reach) {
          _arrow(arrows, a + unit * (start + knowledgeGraphArrowGap), -unit);
          start += reach;
        }
      }
      if (end <= start) continue;
      if (link.typed || !showLegend) {
        (strong ? strongSolid : quietSolid)
          ..moveTo(a.dx + unit.dx * start, a.dy + unit.dy * start)
          ..lineTo(a.dx + unit.dx * end, a.dy + unit.dy * end);
      } else {
        final path = strong ? strongDashed : quietDashed;
        for (var d = start; d < end; d += 7) {
          final to = math.min(d + 3.5, end);
          path
            ..moveTo(a.dx + unit.dx * d, a.dy + unit.dy * d)
            ..lineTo(a.dx + unit.dx * to, a.dy + unit.dy * to);
        }
      }
    }
    final quietLine = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = theme.mutedForeground.withValues(
        alpha: theme.mutedForeground.a * 0.7,
      );
    final strongLine = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = theme.foreground;
    canvas
      ..drawPath(quietSolid, quietLine)
      ..drawPath(quietDashed, quietLine)
      ..drawPath(strongSolid, strongLine)
      ..drawPath(strongDashed, strongLine);

    // The selected name last: it shows even where no side was free. The card
    // of the node under the pointer has its title instead.
    final shown = [
      for (var i = 0; i < scene.nodes.length; i++)
        if (i != activeIndex) i,
      ?activeIndex,
    ].where((i) => screen.contains(positions[i]) && i != hoveredNode);
    final background = Paint()..color = theme.background;
    final named = <(TextPainter, Rect)>[];
    for (final i in shown) {
      final side = i == activeIndex ? names.forcedSideOf(i) : names.sideOf(i);
      if (side == null) continue;
      final text = labels.get(
        i,
        scene.nodes[i].title,
        i == active
            ? KnowledgeGraphLabelTone.active
            : standing.contains(i)
            ? KnowledgeGraphLabelTone.linked
            : KnowledgeGraphLabelTone.quiet,
        side,
        theme,
        textScaler,
        textDirection,
      );
      final box = knowledgeGraphNameBox(
        positions[i],
        edges[i],
        text.size,
        side,
        gap: names.gapAt(i, side),
      );
      named.add((text, box));
      // A line that goes under the name stops at the dot, so no piece of it
      // shows between them. All of these come before the first name, since
      // one may reach under the name of another dot.
      final Rect(:topLeft, :topRight, :bottomLeft, :bottomRight) = box;
      final corners = switch (side) {
        KnowledgeGraphNameSide.below => [
          topRight,
          bottomRight,
          bottomLeft,
          topLeft,
        ],
        KnowledgeGraphNameSide.above => [
          bottomLeft,
          topLeft,
          topRight,
          bottomRight,
        ],
        KnowledgeGraphNameSide.right => [
          topLeft,
          topRight,
          bottomRight,
          bottomLeft,
        ],
        KnowledgeGraphNameSide.left => [
          bottomRight,
          bottomLeft,
          topLeft,
          topRight,
        ],
      };
      canvas.drawPath(
        Path()..addPolygon([positions[i], ...corners], true),
        background,
      );
    }
    for (final (text, box) in named) {
      canvas.drawRect(box, background);
      text.paint(canvas, box.topLeft.translate(knowledgeGraphNamePadding, 0));
    }

    canvas.drawPath(arrows, Paint()..color = theme.foreground);

    for (var i = 0; i < scene.nodes.length; i++) {
      if (!screen.contains(positions[i])) continue;
      _dot(
        canvas,
        i,
        positions[i],
        radii[i],
        stands: standing.contains(i),
        active: i == active,
      );
    }
  }

  void _dot(
    Canvas canvas,
    int i,
    Offset at,
    double r, {
    required bool stands,
    required bool active,
  }) {
    final node = scene.nodes[i];
    final plain = stands ? theme.foreground : theme.mutedForeground;
    final fill = Paint()
      ..color = node.isConcept
          ? palette.colorOf(node.type, theme.brightness, plain)
          : plain;
    switch (node.kind) {
      case KnowledgeGraphNodeKind.concept:
        canvas.drawCircle(at, r, fill);
      case KnowledgeGraphNodeKind.attachment:
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCircle(center: at, radius: r),
            Radius.circular(r * 0.4),
          ),
          fill,
        );
      case KnowledgeGraphNodeKind.external:
      case KnowledgeGraphNodeKind.unresolved:
        canvas
          ..drawCircle(at, r, Paint()..color = theme.background)
          ..drawCircle(
            at,
            r,
            fill
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.2,
          );
    }
    final focused = i == activeIndex && showsFocus;
    if (focused || i == openIndex) {
      canvas.drawCircle(
        at,
        r + knowledgeGraphRingGap,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = focused
              ? knowledgeGraphFocusRingWidth
              : knowledgeGraphRingWidth
          ..color = focused
              ? theme.focusRing
              : active
              ? theme.foreground
              : theme.mutedForeground,
      );
    }
    final severity = brokenLinks[i] > 0
        ? KnowledgeSeverity.error
        : attention[i];
    if (severity != null) {
      final corner = r * math.sqrt1_2 + 1.5;
      final mark = at + Offset(corner, -corner);
      canvas
        ..drawCircle(mark, 4.5, Paint()..color = theme.background)
        ..drawCircle(mark, 3, Paint()..color = theme.severityColor(severity));
    }
  }

  static void _arrow(Path path, Offset tip, Offset unit) {
    final back = tip - unit * knowledgeGraphArrowLength;
    final normal = Offset(-unit.dy, unit.dx) * (knowledgeGraphArrowWidth / 2);
    path
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(back.dx + normal.dx, back.dy + normal.dy)
      ..lineTo(back.dx - normal.dx, back.dy - normal.dy)
      ..close();
  }

  @override
  bool shouldRepaint(KnowledgeGraphPainter old) =>
      !identical(old.scene, scene) ||
      !identical(old.names, names) ||
      old.showLegend != showLegend ||
      old.theme != theme ||
      old.activeIndex != activeIndex ||
      old.openIndex != openIndex ||
      old.showsFocus != showsFocus ||
      old.palette != palette ||
      old.textScaler != textScaler ||
      old.textDirection != textDirection ||
      !listEquals(old.attention, attention) ||
      !listEquals(old.brokenLinks, brokenLinks);

  @override
  SemanticsBuilderCallback get semanticsBuilder => (size) {
    final screen = Offset.zero & size;
    return [
      for (var i = 0; i < scene.nodes.length; i++)
        if (screen.contains(_at(i)))
          CustomPainterSemantics(
            key: ValueKey('graph-node-${scene.nodes[i].id}'),
            rect: Rect.fromCircle(
              center: _at(i),
              radius: math.max(
                8,
                knowledgeGraphNodeRadius(scene, i, viewport.scale) + 4,
              ),
            ),
            properties: SemanticsProperties(
              label: [
                scene.nodes[i].title,
                if (scene.nodes[i].type.isNotEmpty) scene.nodes[i].type,
                if (i == scene.focus)
                  words.focus
                else if (i == openIndex)
                  words.isOpen,
                if (attention[i] case final severity?)
                  words.hasFindings(severity),
                if (brokenLinks[i] > 0) words.brokenLinks(brokenLinks[i]),
              ].join(', '),
              button: true,
              selected: i == activeIndex,
              textDirection: textDirection,
              onTap: () => onSelect(scene.nodes[i].id),
              // Painted semantics carry no custom actions, so opening is
              // the long press, as it is with a finger.
              onLongPress: () => onOpen(scene.nodes[i].id),
              hintOverrides: SemanticsHintOverrides(
                onLongPressHint: words.open,
              ),
            ),
          ),
    ];
  };

  @override
  bool shouldRebuildSemantics(KnowledgeGraphPainter oldDelegate) => true;
}
