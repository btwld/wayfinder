import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../model/knowledge_graph_scene.dart';
import '../model/knowledge_resource.dart';
import '../theme/wayfinder_reader_theme.dart';
import 'knowledge_graph_labels.dart';
import 'knowledge_graph_names.dart';
import 'knowledge_graph_painter.dart';

/// What a hovered node or link is.
final class KnowledgeGraphHoverCard extends StatelessWidget {
  const KnowledgeGraphHoverCard({
    super.key,
    required this.scene,
    required this.hover,
    required this.anchor,
    required this.side,
    required this.brokenLinks,
    required this.labels,
  });

  final KnowledgeGraphScene scene;
  final KnowledgeGraphHover hover;

  /// What the card points at: the hovered dot, or the pointer on a line.
  final Rect anchor;

  /// The side of [anchor] the card takes when it fits there.
  final KnowledgeGraphNameSide side;

  /// How many broken links the hovered node has.
  final int brokenLinks;
  final KnowledgeGraphLabels labels;

  @override
  Widget build(BuildContext context) {
    final theme = WayfinderReaderTheme.of(context);
    final small = theme.caption.copyWith(color: theme.popoverForeground);
    return Positioned.fill(
      child: IgnorePointer(
        child: CustomSingleChildLayout(
          delegate: _Beside(anchor: anchor, side: side),
          child: Container(
            key: const Key('graph-hover-card'),
            width: hover.node == null ? null : 200,
            decoration: BoxDecoration(
              color: theme.popover,
              border: Border.all(color: theme.border),
              borderRadius: BorderRadius.all(theme.smallRadius),
            ),
            padding: const EdgeInsets.all(12),
            // In a view too short for all of it, the card cuts its end off.
            child: SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              child: switch (hover.node) {
                final index? => _node(theme, small, scene.nodes[index]),
                null => _link(small, scene.links[hover.link!]),
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _node(
    WayfinderReaderThemeData theme,
    TextStyle small,
    KnowledgeGraphSceneNode node,
  ) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 2,
    children: [
      Text(
        node.title,
        style: theme.caption
            .merge(theme.bodyStyle)
            .copyWith(
              fontWeight: FontWeight.w500,
              color: theme.popoverForeground,
            ),
      ),
      Text(
        switch (node.kind) {
          KnowledgeGraphNodeKind.concept =>
            node.type.isEmpty ? labels.concept : node.type,
          KnowledgeGraphNodeKind.attachment => labels.attachment,
          KnowledgeGraphNodeKind.external => switch (node.target) {
            final target? => knowledgeResourceLabel(target),
            null => labels.external,
          },
          KnowledgeGraphNodeKind.unresolved => labels.unresolvedTarget(
            knowledgeResourceLabel(node.target ?? ''),
          ),
        },
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: theme.caption,
      ),
      if (brokenLinks > 0)
        Row(
          spacing: 6,
          children: [
            SizedBox.square(
              dimension: 6,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: theme.error,
                  shape: BoxShape.circle,
                ),
              ),
            ),
            Flexible(
              child: Text(labels.brokenLinks(brokenLinks), style: small),
            ),
          ],
        ),
    ],
  );

  /// One sentence for each link the line stands for.
  Widget _link(TextStyle small, KnowledgeGraphSceneLink link) {
    final source = scene.nodes[link.source].title;
    final target = scene.nodes[link.target].title;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        for (final edge in link.edges)
          Text(
            labels.link(
              edge.backward ? target : source,
              edge.backward ? source : target,
              edge.relationship ?? labels.linkOrigin(edge.origin),
            ),
            style: small,
          ),
      ],
    );
  }
}

/// Puts the card on [side] of [anchor], or on the next side where it fits,
/// always inside the view.
final class _Beside extends SingleChildLayoutDelegate {
  const _Beside({required this.anchor, required this.side});

  final Rect anchor;
  final KnowledgeGraphNameSide side;

  /// Between the anchor and the card.
  static const _gap = 12.0;

  /// Between the card and the edge of the view.
  static const _margin = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.deflate(const EdgeInsets.all(_margin)).loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final view = (Offset.zero & size).deflate(_margin);
    Offset on(KnowledgeGraphNameSide side) => switch (side) {
      KnowledgeGraphNameSide.below => Offset(
        anchor.center.dx - childSize.width / 2,
        anchor.bottom + _gap,
      ),
      KnowledgeGraphNameSide.above => Offset(
        anchor.center.dx - childSize.width / 2,
        anchor.top - _gap - childSize.height,
      ),
      KnowledgeGraphNameSide.right => Offset(
        anchor.right + _gap,
        anchor.center.dy - childSize.height / 2,
      ),
      KnowledgeGraphNameSide.left => Offset(
        anchor.left - _gap - childSize.width,
        anchor.center.dy - childSize.height / 2,
      ),
    };
    Offset inside(Offset at) => Offset(
      at.dx.clamp(view.left, math.max(view.left, view.right - childSize.width)),
      at.dy.clamp(view.top, math.max(view.top, view.bottom - childSize.height)),
    );
    for (final next in [side, ...KnowledgeGraphNameSide.values]) {
      final at = inside(on(next));
      if (!(at & childSize).overlaps(anchor)) return at;
    }
    return inside(on(side));
  }

  @override
  bool shouldRelayout(_Beside oldDelegate) =>
      oldDelegate.anchor != anchor || oldDelegate.side != side;
}
