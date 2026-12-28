import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../model/knowledge.dart';
import '../theme/wayfinder_reader_theme.dart';
import 'knowledge_graph_hover_card.dart';
import 'knowledge_graph_labels.dart';
import 'knowledge_graph_legend.dart';
import 'knowledge_graph_names.dart';
import 'knowledge_graph_painter.dart';
import 'knowledge_type_palette.dart';

/// Wraps [child] in a host's tooltip that says [message].
typedef KnowledgeTooltipBuilder = Widget Function(
  BuildContext context,
  String message,
  Widget child,
);

/// The laid-out graph, drawn by one painter: nothing rebuilds per node or
/// per frame while panning, zooming or hovering.
///
/// One node stands out, with its links and the nodes at their other end: the
/// one under the pointer, else the one selected with [activeId].
///
/// The host owns [scene], [activeId] and what selecting and opening a node do.
///
/// The canvas takes keyboard focus on a click or Tab. Arrows navigate by
/// direction. Page Down and Page Up cycle through all nodes in scene order.
/// Both call [onSelect], so [activeId] must follow it. Enter and Space open
/// the active node through [onOpen]. `+`, `-` and `0` zoom in, zoom out and
/// fit. Escape dismisses the hover card.
/// Give it a [GlobalKey] to reach [KnowledgeGraphCanvasState.fit] and
/// [KnowledgeGraphCanvasState.recentre] from a toolbar. Keep the same [scene]
/// instance across rebuilds: a new one clears the label cache.
final class KnowledgeGraphCanvas extends StatefulWidget {
  /// A canvas drawing [scene].
  const KnowledgeGraphCanvas({
    super.key,
    required this.scene,
    required this.palette,
    required this.activeId,
    required this.attentionOf,
    required this.onSelect,
    required this.onOpen,
    this.openId,
    this.brokenLinksOf,
    this.showLegend = true,
    this.controlsBuilder,
    this.fitPadding = const EdgeInsets.all(24),
    this.typeIconOf,
    this.kindIconOf,
    this.tooltipBuilder,
    this.labels = const KnowledgeGraphLabels(),
  });

  /// The graph to draw.
  final KnowledgeGraphScene scene;

  /// The colour of each concept type.
  final KnowledgeTypePalette palette;

  /// The selected node.
  final String? activeId;

  /// The document the host has open, ringed. A local graph rings its focus.
  final String? openId;

  /// The findings a node's attention dot stands for, or null for no dot.
  final KnowledgeSeverity? Function(KnowledgeGraphSceneNode node) attentionOf;

  /// How many broken links a node has. One or more gives it an error's dot,
  /// and its card says how many. Without it, no node has any.
  final int Function(KnowledgeGraphSceneNode node)? brokenLinksOf;

  /// Whether a legend explains the types and the two kinds of line. Without
  /// it, every line is solid.
  final bool showLegend;

  /// The host's zoom and fit controls, 12 px inside the top end corner and
  /// under the hover card. Rebuilt as the view moves. Leave room for them in
  /// [fitPadding].
  final Widget Function(BuildContext context, KnowledgeGraphCanvasState canvas)?
  controlsBuilder;

  /// The room Fit keeps between the dots and the canvas's edges. Names may
  /// use half of the default.
  final EdgeInsets fitPadding;

  /// Called with a node's id when it is selected.
  final ValueChanged<String> onSelect;

  /// Called with a node's id when it is opened.
  final ValueChanged<String> onOpen;

  /// The legend's icon for a concept type, or null for none.
  final IconData? Function(String type)? typeIconOf;

  /// The legend's icon for targets that are no concept, or null for none.
  final IconData? Function(KnowledgeGraphNodeKind kind)? kindIconOf;

  /// Wraps a legend row in the host's tooltip. Without it, the message is
  /// only announced to assistive technology.
  final KnowledgeTooltipBuilder? tooltipBuilder;

  /// The words the canvas shows and announces.
  final KnowledgeGraphLabels labels;

  /// Clicks on one node closer together than this open it.
  static const doubleClick = Duration(milliseconds: 350);

  @override
  State<KnowledgeGraphCanvas> createState() => KnowledgeGraphCanvasState();
}

/// The state of a [KnowledgeGraphCanvas], for moving its view from a toolbar.
final class KnowledgeGraphCanvasState extends State<KnowledgeGraphCanvas>
    with TickerProviderStateMixin {
  final _viewport = KnowledgeGraphViewport();
  final _hover = ValueNotifier<KnowledgeGraphHover?>(null);
  final _labels = KnowledgeGraphLabelCache();
  final _legendKey = GlobalKey();
  final _focusNode = FocusNode(debugLabel: 'KnowledgeGraphCanvas');

  /// The room each name needs; cleared with [_labels].
  List<Size>? _labelSizes;

  /// Where the names go; null once the layout, the zoom or the text changed.
  KnowledgeGraphNames? _names;

  /// The zoom [_names] is for.
  double? _namesScale;

  /// Ends a run of wheel events.
  Timer? _wheelRest;
  late final _fade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
    value: 1,
  );
  late final _move = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );

  /// Where the running Fit or Re-centre started and where it ends.
  ({double scale, Offset pan}) _moveFrom = (scale: 1, pan: Offset.zero);
  ({double scale, Offset pan}) _moveTo = (scale: 1, pan: Offset.zero);
  Size _size = Size.zero;
  bool _needsFit = true;

  /// Whether the layout has yet to take the shape of the view.
  bool _needsShape = true;

  /// The size of the area the graph was last fitted to.
  Size _fitArea = Size.zero;

  /// Whether the view is still the fitted one: nobody has panned, zoomed
  /// or re-centred since. Framing changes then fit again.
  bool _fitted = false;
  Size _legendSize = Size.zero;
  late WayfinderReaderThemeData _theme;
  double _startScale = 1;
  Offset _startPan = Offset.zero, _startFocal = Offset.zero;
  ({String id, Offset position, Duration at})? _lastClick;
  TextScaler _textScaler = TextScaler.noScaling;
  TextDirection _textDirection = TextDirection.ltr;
  bool _reduceMotion = false;

  /// What the last pointer down was, so a long press knows about touch.
  PointerDeviceKind _pointerKind = PointerDeviceKind.mouse;

  KnowledgeGraphScene get scene => widget.scene;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_highlightChanged);
    _focusNode.addListener(() => setState(() {}));
    _move.addListener(_stepMove);
    _move.addStatusListener((status) {
      if (status == AnimationStatus.completed) _zoomSettled();
    });
  }

  void _highlightChanged(FocusHighlightMode mode) {
    // Touch and keyboard can alternate without a focus or selection change.
    if (_focusNode.hasFocus) setState(() {});
  }

  bool get _showsFocus =>
      _focusNode.hasFocus &&
      FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  @override
  void didUpdateWidget(KnowledgeGraphCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget;
    if (!identical(old.scene, scene)) {
      _clearLabels();
      _hover.value = null;
      if (!scene.indexById.containsKey(_lastClick?.id)) _lastClick = null;
      if (!sameKnowledgeGraphLayout(old.scene, scene)) {
        _needsFit = _needsShape = true;
        if (_reduceMotion) {
          _fade.value = 1;
        } else {
          _fade.forward(from: 0);
        }
      }
    }
    if (old.openId != widget.openId) _names = null;
    if (_fitted && old.fitPadding != widget.fitPadding) _needsFit = true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final textScaler =
        MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
    final textDirection = Directionality.maybeOf(context) ?? TextDirection.ltr;
    // The legend changes sides, and names take other sides.
    if (_fitted && _textDirection != textDirection) _needsFit = true;
    _textScaler = textScaler;
    _textDirection = textDirection;
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _theme = WayfinderReaderTheme.of(context);
    _clearLabels();
  }

  void _clearLabels() {
    _labels.clear();
    _labelSizes = null;
    _names = null;
  }

  @override
  void dispose() {
    _wheelRest?.cancel();
    _viewport.dispose();
    _hover.dispose();
    FocusManager.instance.removeHighlightModeListener(_highlightChanged);
    _focusNode.dispose();
    _clearLabels();
    _fade.dispose();
    _move.dispose();
    super.dispose();
  }

  /// Labels in the order they claim space: the focus, then nearer and more
  /// linked nodes.
  static List<int> _priority(KnowledgeGraphScene scene) {
    final order = List<int>.generate(scene.nodes.length, (i) => i);
    order.sort((a, b) {
      if (a == scene.focus) return -1;
      if (b == scene.focus) return 1;
      final da = scene.nodes[a].distance ?? 0;
      final db = scene.nodes[b].distance ?? 0;
      if (da != db) return da.compareTo(db);
      final byDegree = scene.degrees[b].compareTo(scene.degrees[a]);
      return byDegree != 0 ? byDegree : a.compareTo(b);
    });
    return order;
  }

  /// How far names may reach past the area the dots are fitted to.
  static const _nameReach = 12.0;

  /// The room kept between the framed graph and the legend card.
  static const _legendGap = 12.0;

  /// How far the legend card and the controls sit from the canvas's corner.
  static const _legendInset = 12.0;

  /// The node of the open document.
  int? get _openIndex => scene.indexById[widget.openId] ?? scene.focus;

  /// How far node [i] reaches from its middle at [scale], its ring included.
  double _edge(int i, double scale) =>
      knowledgeGraphNodeRadius(scene, i, scale) +
      (i == _openIndex
          ? knowledgeGraphRingGap + knowledgeGraphRingWidth / 2
          : 0);

  /// Every dot with its ring at [scale], before the pan: what Fit frames.
  Rect _extent(double scale) {
    if (scene.nodes.isEmpty) return Rect.zero;
    var extent = Rect.fromCircle(
      center: _viewport.unpanned(scene, 0, scale),
      radius: _edge(0, scale),
    );
    for (var i = 1; i < scene.nodes.length; i++) {
      extent = extent.expandToInclude(
        Rect.fromCircle(
          center: _viewport.unpanned(scene, i, scale),
          radius: _edge(i, scale),
        ),
      );
    }
    if (scene.focus case final focus?) {
      // A local graph keeps its focus in the middle of what it frames.
      final centre = _viewport.unpanned(scene, focus, scale);
      return Rect.fromCenter(
        center: centre,
        width: 2 * math.max(centre.dx - extent.left, extent.right - centre.dx),
        height: 2 * math.max(centre.dy - extent.top, extent.bottom - centre.dy),
      );
    }
    return extent;
  }

  /// Where each name goes at the current zoom.
  KnowledgeGraphNames get _placedNames {
    if (_names case final names?) return names;
    final scale = _namesScale = _viewport.scale;
    final extent = _extent(scale);
    return _names = KnowledgeGraphNames(
      dots: [
        for (var i = 0; i < scene.nodes.length; i++)
          _viewport.unpanned(scene, i, scale),
      ],
      radii: [for (var i = 0; i < scene.nodes.length; i++) _edge(i, scale)],
      sizes: _labelSizes ??= knowledgeGraphLabelSizes(
        scene,
        _theme,
        _textScaler,
        _textDirection,
      ),
      lines: [for (final link in scene.links) (link.source, link.target)],
      arrows: [
        for (final link in scene.links) ...[
          (link.source, link.target),
          if (link.backward) (link.target, link.source),
        ],
      ],
      // The view when all of the graph fits it, else the graph itself.
      frame: Rect.fromCenter(
        center: extent.center,
        width: math.max(extent.width, _fitArea.width) + 2 * _nameReach,
        height: math.max(extent.height, _fitArea.height) + 2 * _nameReach,
      ),
      order: _priority(scene),
    );
  }

  /// Node [i] with its ring and its name, on the canvas.
  Rect _nodeBounds(int i) {
    final names = _placedNames;
    final at = _screen(i), edge = _edge(i, _viewport.scale);
    final dot = Rect.fromCircle(center: at, radius: edge);
    final side = i == scene.indexById[widget.activeId]
        ? names.forcedSideOf(i)
        : names.sideOf(i);
    return side == null
        ? dot
        : dot.expandToInclude(
            knowledgeGraphNameBox(
              at,
              edge,
              names.sizes[i],
              side,
              gap: names.gapAt(i, side),
            ),
          );
  }

  /// The largest scale, up to 1.4, at which [_extent] fits [area].
  double _scaleToFit(Size area) {
    bool fits(double scale) {
      final extent = _extent(scale);
      return extent.width <= area.width && extent.height <= area.height;
    }

    const lowest = 0.12, highest = 1.4;
    if (fits(highest)) return highest;
    if (!fits(lowest)) return lowest;
    // The extent only grows with the scale: bisect for the largest fit.
    var low = lowest, high = highest;
    for (var step = 0; step < 24; step++) {
      final mid = (low + high) / 2;
      if (fits(mid)) {
        low = mid;
      } else {
        high = mid;
      }
    }
    return low;
  }

  /// Candidate frames in [canvas] above or beside the legend, respecting text
  /// direction.
  List<Rect> _frames(Rect canvas) {
    return _legendSize.isEmpty
        ? [canvas]
        : [
            // Above the legend.
            Rect.fromLTRB(
              canvas.left,
              canvas.top,
              canvas.right,
              math.min(
                canvas.bottom,
                _size.height - _legendInset - _legendSize.height - _legendGap,
              ),
            ),
            // Beside it, on the side away from the legend.
            if (_textDirection == TextDirection.rtl)
              Rect.fromLTRB(
                canvas.left,
                canvas.top,
                math.min(
                  canvas.right,
                  _size.width - _legendInset - _legendSize.width - _legendGap,
                ),
                canvas.bottom,
              )
            else
              Rect.fromLTRB(
                math.max(
                  canvas.left,
                  _legendInset + _legendSize.width + _legendGap,
                ),
                canvas.top,
                canvas.right,
                canvas.bottom,
              ),
          ];
  }

  /// Stretches a new layout towards the shape of the view, so it fills it.
  /// A local graph keeps its rings round.
  void _takeShape() {
    _viewport.shape = const Offset(1, 1);
    if (scene.focus != null) return;
    final extent = _extent(1);
    final area = widget.fitPadding.deflateSize(_size);
    if (extent.isEmpty || area.isEmpty) return;
    final stretch = math
        .sqrt(area.aspectRatio / extent.size.aspectRatio)
        .clamp(0.7, 1.45);
    _viewport.shape = Offset(stretch, 1 / stretch);
  }

  /// The view that frames every dot inside the canvas,
  /// clear of the legend: the legend's footprint insets the canvas from
  /// below or from the left, whichever leaves the graph larger.
  ({double scale, Offset pan}) _fitTarget() {
    final canvas = _fitCanvas;
    final areas = _frames(canvas);
    Rect? best;
    var bestScale = -1.0;
    for (final area in areas) {
      if (area.width <= 1 || area.height <= 1) continue;
      final scale = _scaleToFit(area.size);
      if (scale > bestScale) {
        best = area;
        bestScale = scale;
      }
    }
    final area = best ?? canvas;
    _fitArea = area.size;
    final scale = best == null ? _scaleToFit(canvas.size) : bestScale;
    return (scale: scale, pan: area.center - _extent(scale).center);
  }

  /// The canvas inside [KnowledgeGraphCanvas.fitPadding].
  Rect get _fitCanvas => widget.fitPadding.deflateRect(Offset.zero & _size);

  /// Places the names again after a zoom, which only carried them along.
  void _zoomSettled() {
    _wheelRest?.cancel();
    if (!mounted) return;
    if (_viewport.scale != _namesScale) {
      setState(() => _names = null);
    } else {
      _viewSettled();
    }
  }

  /// Rebuilds what screen readers see, which paints alone would leave where
  /// the nodes were.
  void _viewSettled() {
    if (mounted && SemanticsBinding.instance.semanticsEnabled) setState(() {});
  }

  /// Fits the whole scene in view.
  void fit() {
    final target = _fitTarget();
    _animateTo(target.scale, target.pan);
    _fitted = true;
  }

  /// Applies the fitted view at once.
  void _fitNow({bool notify = false}) {
    _move.stop();
    final target = _fitTarget();
    _viewport.set(target.scale, target.pan, notify: notify);
    _names = null;
    _fitted = true;
  }

  /// What Fit keeps in view at the current view, in global coordinates,
  /// for tests.
  @visibleForTesting
  Rect framedBounds() {
    final box = context.findRenderObject()! as RenderBox;
    var extent = _extent(_viewport.scale).shift(_viewport.pan);
    for (var i = 0; i < scene.nodes.length; i++) {
      extent = extent.expandToInclude(_nodeBounds(i));
    }
    return box.localToGlobal(extent.topLeft) & extent.size;
  }

  /// Where the legend card is, in global coordinates, for tests.
  @visibleForTesting
  Rect? legendBounds() {
    final box = _legendKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// Measures the legend after layout; a new size refits a view nobody
  /// has moved.
  void _measureLegend(Duration _) {
    if (!mounted) return;
    final size = _legendKey.currentContext?.size ?? Size.zero;
    if (size == _legendSize) return;
    _legendSize = size;
    if (_fitted && !_size.isEmpty) {
      setState(() => _fitNow(notify: true));
    }
  }

  /// Centres the focus (or the selected node) in view.
  void recentre() {
    _fitted = false;
    final index = scene.focus ?? scene.indexById[widget.activeId];
    if (index == null) {
      fit();
      return;
    }
    final scale = math.max(_viewport.scale, 0.9);
    final centre = _size.center(Offset.zero);
    _animateTo(scale, centre - _viewport.unpanned(scene, index, scale));
  }

  void _animateTo(double scale, Offset pan) {
    if (_reduceMotion) {
      _move.stop();
      _viewport.set(scale, pan);
      _zoomSettled();
      return;
    }
    _moveFrom = (scale: _viewport.scale, pan: _viewport.pan);
    _moveTo = (scale: scale, pan: pan);
    _move.forward(from: 0);
  }

  void _stepMove() {
    final t = Curves.easeOutCubic.transform(_move.value);
    final (:scale, :pan) = _moveFrom;
    _viewport.set(
      scale + (_moveTo.scale - scale) * t,
      Offset.lerp(pan, _moveTo.pan, t)!,
    );
  }

  Offset _screen(int node) => _viewport.at(scene, node);

  double _radius(int node) =>
      knowledgeGraphNodeRadius(scene, node, _viewport.scale);

  /// The node under [point], or null. A finger needs more room than a pointer.
  int? _nodeAt(Offset point, {bool touch = false}) {
    int? best;
    var bestDistance = double.infinity;
    for (var i = 0; i < scene.nodes.length; i++) {
      final d = (_screen(i) - point).distance;
      final reach = math.max(_radius(i) + 5, touch ? 22.0 : 9.0);
      if (d <= reach && d < bestDistance) {
        best = i;
        bestDistance = d;
      }
    }
    return best;
  }

  /// The link under [point], or null.
  int? _linkAt(Offset point) {
    for (var l = 0; l < scene.links.length; l++) {
      final link = scene.links[l];
      final a = _screen(link.source), b = _screen(link.target);
      final ab = b - a;
      final length2 = ab.distanceSquared;
      if (length2 < 1) continue;
      final t = ((point - a).dx * ab.dx + (point - a).dy * ab.dy) / length2;
      if (t < 0 || t > 1) continue;
      if ((a + ab * t - point).distance <= 4) return l;
    }
    return null;
  }

  /// Where [id] is drawn, in global coordinates, for tests.
  @visibleForTesting
  Offset? globalPositionOf(String id) {
    final index = scene.indexById[id];
    final box = context.findRenderObject() as RenderBox?;
    if (index == null || box == null) return null;
    return box.localToGlobal(_screen(index));
  }

  void _hoverAt(Offset point) {
    final node = _nodeAt(point);
    final link = node == null ? _linkAt(point) : null;
    final next = node == null && link == null
        ? null
        : KnowledgeGraphHover(node: node, link: link, at: point);
    _hover.value = next;
  }

  bool get _touching =>
      _pointerKind == PointerDeviceKind.touch ||
      _pointerKind == PointerDeviceKind.stylus;

  void _tap(TapUpDetails details) {
    final now = Duration(microseconds: DateTime.now().microsecondsSinceEpoch);
    final last = _lastClick;
    final touch =
        details.kind == PointerDeviceKind.touch ||
        details.kind == PointerDeviceKind.stylus;
    // A second click in the same place opens the node of the first, even
    // though selecting it re-centred the graph under the pointer.
    if (last != null &&
        now - last.at <= KnowledgeGraphCanvas.doubleClick &&
        (details.localPosition - last.position).distance <= (touch ? 24 : 8)) {
      _lastClick = null;
      widget.onOpen(last.id);
      return;
    }
    final node = _nodeAt(details.localPosition, touch: touch);
    // Touch has no hover, so a tap shows what hovering would.
    if (touch) {
      final link = node == null ? _linkAt(details.localPosition) : null;
      _hover.value = node == null && link == null
          ? null
          : KnowledgeGraphHover(
              node: node,
              link: link,
              at: details.localPosition,
            );
    }
    if (node == null) {
      _lastClick = null;
      return;
    }
    final id = scene.nodes[node].id;
    _lastClick = (id: id, position: details.localPosition, at: now);
    widget.onSelect(id);
  }

  void _longPress(LongPressStartDetails details) {
    if (!_touching) return;
    final node = _nodeAt(details.localPosition, touch: true);
    if (node != null) widget.onOpen(scene.nodes[node].id);
  }

  /// The node the keyboard starts from: the active one, else the focus.
  int? get _keyboardOrigin =>
      scene.indexById[widget.activeId] ??
      scene.focus ??
      (scene.nodes.isEmpty ? null : 0);

  /// The node nearest to [from] in the direction of [direction] on screen, or
  /// null. Nodes within 45 degrees of the direction come first; any node
  /// ahead of [from] is the fallback.
  int? _neighbourToward(int from, Offset direction) {
    final origin = _screen(from);
    int? best;
    var bestScore = double.infinity;
    var bestInCone = false;
    for (var i = 0; i < scene.nodes.length; i++) {
      if (i == from) continue;
      final delta = _screen(i) - origin;
      final ahead = delta.dx * direction.dx + delta.dy * direction.dy;
      if (ahead <= 0) continue;
      final aside = (delta.dx * direction.dy - delta.dy * direction.dx).abs();
      final inCone = aside <= ahead;
      if (bestInCone && !inCone) continue;
      final score = ahead + 2 * aside;
      if ((inCone && !bestInCone) || score < bestScore) {
        best = i;
        bestScore = score;
        bestInCone = inCone;
      }
    }
    return best;
  }

  void _selectWithKeyboard(int index) {
    final id = scene.nodes[index].id;
    // The selection stands out, not what a resting pointer is still on.
    _hover.value = null;
    widget.onSelect(id);
    // The host may decline the selection or replace the scene.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_focusNode.hasFocus || widget.activeId != id) return;
      final active = scene.indexById[id];
      if (active != null) _reveal(active);
    });
  }

  /// Keep the selected ring and label visible without changing the zoom.
  void _reveal(int index) {
    // The dot stays as far inside as Fit puts it, and its name may reach on.
    final bounds = _nodeBounds(index).expandToInclude(
      Rect.fromCircle(
        center: _screen(index),
        radius: _edge(index, _viewport.scale) + _nameReach,
      ),
    );
    final canvas = _fitCanvas.inflate(_nameReach);
    Offset? best;
    for (final area in _frames(canvas)) {
      if (area.width < bounds.width || area.height < bounds.height) continue;
      final delta = Offset(
        0.0.clamp(area.left - bounds.left, area.right - bounds.right),
        0.0.clamp(area.top - bounds.top, area.bottom - bounds.bottom),
      );
      if (delta == Offset.zero) return;
      if (best == null || delta.distanceSquared < best.distanceSquared) {
        best = delta;
      }
    }
    // On a very small canvas the label may never fit. Keep the node visible.
    final delta = best ?? canvas.center - _screen(index);
    _move.stop();
    _fitted = false;
    _viewport.set(_viewport.scale, _viewport.pan + delta);
    _viewSettled();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.pageUp) {
      final count = scene.nodes.length;
      if (keys.isShiftPressed || count == 0) return KeyEventResult.ignored;
      final forward = key == LogicalKeyboardKey.pageDown;
      final active = scene.indexById[widget.activeId];
      _selectWithKeyboard(
        active == null
            ? (forward ? 0 : count - 1)
            : (active + (forward ? 1 : -1)) % count,
      );
      return KeyEventResult.handled;
    }
    final direction = switch (key) {
      LogicalKeyboardKey.arrowLeft => const Offset(-1, 0),
      LogicalKeyboardKey.arrowRight => const Offset(1, 0),
      LogicalKeyboardKey.arrowUp => const Offset(0, -1),
      LogicalKeyboardKey.arrowDown => const Offset(0, 1),
      _ => null,
    };
    if (direction != null) {
      final from = _keyboardOrigin;
      if (from == null) return KeyEventResult.ignored;
      // Nothing is active yet: the first arrow selects the origin itself.
      if (scene.indexById[widget.activeId] == null) {
        _selectWithKeyboard(from);
        return KeyEventResult.handled;
      }
      final next = _neighbourToward(from, direction);
      if (next != null) _selectWithKeyboard(next);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      if (scene.indexById[widget.activeId] case final active?) {
        widget.onOpen(scene.nodes[active].id);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.add ||
        key == LogicalKeyboardKey.numpadAdd) {
      zoomIn();
      if (scene.indexById[widget.activeId] case final active?) _reveal(active);
    } else if (key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.numpadSubtract) {
      zoomOut();
    } else if (key == LogicalKeyboardKey.digit0 ||
        key == LogicalKeyboardKey.numpad0) {
      fit();
    } else if (key == LogicalKeyboardKey.escape) {
      if (_hover.value == null) return KeyEventResult.ignored;
      _hover.value = null;
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// The zoom, 1 at the size the graph was laid out at.
  double get zoom => _viewport.scale;

  /// Zooms in one step around the middle.
  void zoomIn() => _zoomAt(_size.center(Offset.zero), 1.25);

  /// Zooms out one step around the middle.
  void zoomOut() => _zoomAt(_size.center(Offset.zero), 0.8);

  /// Zooms around [point]. A turn of a wheel comes as many small steps, and
  /// the zoom has settled when they stop.
  void _zoomAt(Offset point, double factor, {bool wheel = false}) {
    _move.stop();
    _fitted = false;
    final scale = (_viewport.scale * factor).clamp(0.08, 4.0);
    final world = (point - _viewport.pan) / _viewport.scale;
    _viewport.set(scale, point - world * scale);
    if (wheel) {
      _wheelRest?.cancel();
      _wheelRest = Timer(const Duration(milliseconds: 120), _zoomSettled);
      _viewSettled();
    } else {
      _zoomSettled();
    }
  }

  /// The card of a node takes the place of its name.
  Widget _card(KnowledgeGraphHover hover, List<int> brokenLinks) =>
      KnowledgeGraphHoverCard(
        scene: scene,
        hover: hover,
        anchor: switch (hover.node) {
          final node? => Rect.fromCircle(
            center: _screen(node),
            radius: _edge(node, _viewport.scale),
          ),
          null => hover.at & Size.zero,
        },
        side: switch (hover.node) {
          final node? => _placedNames.forcedSideOf(node),
          null => KnowledgeGraphNameSide.above,
        },
        brokenLinks: switch (hover.node) {
          final node? => brokenLinks[node],
          null => 0,
        },
        labels: widget.labels,
      );

  @override
  Widget build(BuildContext context) {
    final theme = _theme;
    WidgetsBinding.instance.addPostFrameCallback(_measureLegend);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (size != _size) {
          _size = size;
          // A resize keeps a fitted view fitted.
          if (_fitted) _needsFit = true;
        }
        if (_needsFit && size.width > 0 && size.height > 0) {
          _needsFit = false;
          if (_needsShape) {
            _needsShape = false;
            _takeShape();
          }
          _fitNow();
        }
        final active = scene.indexById[widget.activeId];
        final brokenLinks = [
          for (final node in scene.nodes) widget.brokenLinksOf?.call(node) ?? 0,
        ];
        final painter = KnowledgeGraphPainter(
          scene: scene,
          viewport: _viewport,
          hover: _hover,
          labels: _labels,
          names: _placedNames,
          showLegend: widget.showLegend,
          palette: widget.palette,
          theme: theme,
          textScaler: _textScaler,
          textDirection: _textDirection,
          activeIndex: active,
          openIndex: _openIndex,
          showsFocus: _showsFocus,
          attention: [for (final node in scene.nodes) widget.attentionOf(node)],
          brokenLinks: brokenLinks,
          words: widget.labels,
          onSelect: widget.onSelect,
          onOpen: widget.onOpen,
        );
        return Focus(
          focusNode: _focusNode,
          onKeyEvent: _key,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            // With nothing selected, the focus shows on the canvas itself.
            decoration: BoxDecoration(
              border: _showsFocus && active == null
                  ? Border.all(color: theme.focusRing, width: 2)
                  : null,
              borderRadius: BorderRadius.all(theme.smallRadius),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fill(
                  child: Listener(
                    onPointerDown: (event) {
                      _pointerKind = event.kind;
                      _focusNode.requestFocus();
                    },
                    onPointerSignal: (event) {
                      if (event is PointerScrollEvent) {
                        GestureBinding.instance.pointerSignalResolver.register(
                          event,
                          (event) => _zoomAt(
                            event.localPosition,
                            math.exp(
                              -(event as PointerScrollEvent).scrollDelta.dy /
                                  400,
                            ),
                            wheel: true,
                          ),
                        );
                      }
                    },
                    child: ValueListenableBuilder<KnowledgeGraphHover?>(
                      valueListenable: _hover,
                      builder: (context, hover, child) => MouseRegion(
                        cursor: hover?.node != null
                            ? SystemMouseCursors.click
                            : MouseCursor.defer,
                        onHover: (event) => _hoverAt(event.localPosition),
                        onExit: (_) => _hover.value = null,
                        child: child,
                      ),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: _tap,
                        onLongPressStart: _longPress,
                        onScaleEnd: (_) => _zoomSettled(),
                        onScaleStart: (details) {
                          _move.stop();
                          _fitted = false;
                          _startScale = _viewport.scale;
                          _startPan = _viewport.pan;
                          _startFocal = details.localFocalPoint;
                        },
                        onScaleUpdate: (details) {
                          final scale = (_startScale * details.scale).clamp(
                            0.08,
                            4.0,
                          );
                          final world = (_startFocal - _startPan) / _startScale;
                          _viewport.set(
                            scale,
                            details.localFocalPoint - world * scale,
                          );
                        },
                        child: FadeTransition(
                          opacity: _fade,
                          // Stack only clips layout overflow, not painter overflow.
                          child: ClipRect(
                            child: CustomPaint(
                              key: const Key('knowledge-graph-paint'),
                              painter: painter,
                              size: Size.infinite,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (widget.showLegend)
                  PositionedDirectional(
                    start: _legendInset,
                    bottom: _legendInset,
                    child: KeyedSubtree(
                      key: _legendKey,
                      child: KnowledgeGraphLegend(
                        scene: scene,
                        palette: widget.palette,
                        typeIconOf: widget.typeIconOf,
                        kindIconOf: widget.kindIconOf,
                        tooltipBuilder: widget.tooltipBuilder,
                        labels: widget.labels,
                      ),
                    ),
                  ),
                if (scene.links.isEmpty && scene.nodes.length <= 1)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 32,
                    child: Center(
                      child: Text(
                        scene.query.scope == KnowledgeGraphScope.local
                            ? widget.labels.noLinksWithin(scene.query.depth)
                            : widget.labels.noLinksInBundle,
                        key: const Key('graph-no-links'),
                        style: theme.caption,
                      ),
                    ),
                  ),
                if (widget.controlsBuilder case final controls?)
                  PositionedDirectional(
                    end: _legendInset,
                    top: _legendInset,
                    child: ListenableBuilder(
                      listenable: _viewport,
                      builder: (context, _) => controls(context, this),
                    ),
                  ),
                ListenableBuilder(
                  listenable: Listenable.merge([_hover, _viewport]),
                  builder: (context, _) => switch (_hover.value) {
                    final hover? => _card(hover, brokenLinks),
                    null => const SizedBox.shrink(),
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
