import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wayfinder_flutter/src/graph/knowledge_graph_names.dart';
import 'package:wayfinder_flutter/src/graph/knowledge_graph_painter.dart';
import 'package:wayfinder_flutter/wayfinder_flutter.dart';

// Flat colours, so that a pixel says what drew it.
const _background = Color(0xFF000000);
const _text = Color(0xFFFFFFFF);
const _muted = Color(0xFF808080);
const _focus = Color(0xFF0000FF);
const _error = Color(0xFFFF0000);
const _theme = WayfinderReaderThemeData(
  brightness: Brightness.dark,
  background: _background,
  foreground: _text,
  mutedForeground: _muted,
  popover: Color(0xFF202020),
  popoverForeground: _text,
  border: Color(0xFF202020),
  error: _error,
  warning: Color(0xFFFFFF00),
  focusRing: _focus,
);

KnowledgeGraphSceneNode _node(String id) => KnowledgeGraphSceneNode(
  id: id,
  title: id,
  type: 'Guide',
  kind: KnowledgeGraphNodeKind.concept,
  distance: null,
);

/// A square with a line along the top, A to B, and one along the bottom, both
/// ways between C and D.
KnowledgeGraphScene _square({double height = 200}) => KnowledgeGraphScene(
  query: const KnowledgeGraphQuery(scope: KnowledgeGraphScope.whole),
  nodes: [_node('A'), _node('B'), _node('C'), _node('D')],
  links: const [
    KnowledgeGraphSceneLink(
      source: 0,
      target: 1,
      edges: [KnowledgeGraphSceneEdge(origin: KnowledgeLinkOrigin.body)],
    ),
    KnowledgeGraphSceneLink(
      source: 2,
      target: 3,
      edges: [
        KnowledgeGraphSceneEdge(origin: KnowledgeLinkOrigin.body),
        KnowledgeGraphSceneEdge(
          origin: KnowledgeLinkOrigin.relationships,
          backward: true,
        ),
      ],
    ),
  ],
  positions: Float64List.fromList([0, 0, 200, 0, 0, height, 200, height]),
  focus: null,
);

const _boundary = Key('boundary');

Future<void> _pump(
  WidgetTester tester,
  KnowledgeGraphScene scene, {
  String? activeId = 'A',
  String? openId = 'A',
  bool showLegend = false,
  EdgeInsets fitPadding = const EdgeInsets.all(24),
  KnowledgeSeverity? attention,
  int Function(KnowledgeGraphSceneNode node)? brokenLinksOf,
  Widget Function(BuildContext, KnowledgeGraphCanvasState)? controls,
}) async {
  await tester.pumpWidget(
    WidgetsApp(
      color: _background,
      builder: (context, _) => RepaintBoundary(
        key: _boundary,
        child: ColoredBox(
          color: _background,
          child: WayfinderReaderTheme(
            data: _theme,
            child: KnowledgeGraphCanvas(
              scene: scene,
              palette: KnowledgeTypePalette.of(const []),
              activeId: activeId,
              openId: openId,
              showLegend: showLegend,
              fitPadding: fitPadding,
              attentionOf: (_) => attention,
              brokenLinksOf: brokenLinksOf,
              controlsBuilder: controls,
              onSelect: (_) {},
              onOpen: (_) {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

KnowledgeGraphCanvasState _state(WidgetTester tester) =>
    tester.state(find.byType(KnowledgeGraphCanvas));

KnowledgeGraphPainter _painter(WidgetTester tester) =>
    tester
            .widget<CustomPaint>(find.byKey(const Key('knowledge-graph-paint')))
            .painter!
        as KnowledgeGraphPainter;

/// The brightest pixel within 2 px above and below [at], and [reach] px beside
/// it, so that a thin line is found.
Future<Color> _colorAt(WidgetTester tester, Offset at, {int reach = 2}) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundary),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = (await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    ))!;
    var best = _background;
    for (var y = at.dy.round() - 2; y <= at.dy.round() + 2; y++) {
      for (var x = at.dx.round() - reach; x <= at.dx.round() + reach; x++) {
        final pixel = data.getUint32((y * image.width + x) * 4);
        final color = Color((pixel >> 8) | 0xFF000000);
        if (color.r + color.g + color.b > best.r + best.g + best.b) {
          best = color;
        }
      }
    }
    image.dispose();
    return best;
  }))!;
}

Future<TestGesture> _mouse(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  addTearDown(mouse.removePointer);
  await mouse.addPointer(location: Offset.zero);
  return mouse;
}

final _card = find.byKey(const Key('graph-hover-card'));

void main() {
  Offset at(WidgetTester tester, String id) =>
      _state(tester).globalPositionOf(id)!;
  Offset between(WidgetTester tester, String a, String b) =>
      Offset.lerp(at(tester, a), at(tester, b), 0.5)!;

  testWidgets('the selected node stands out until the pointer is on another', (
    tester,
  ) async {
    await _pump(tester, _square());
    Future<void> expectStands(
      String a,
      String b, {
      required bool stands,
    }) async {
      for (final point in [at(tester, a), at(tester, b)]) {
        expect(await _colorAt(tester, point), stands ? _text : _muted);
      }
      final line = await _colorAt(tester, between(tester, a, b));
      expect(
        line.computeLuminance(),
        stands ? greaterThan(0.5) : inExclusiveRange(0.01, 0.2),
      );
    }

    await expectStands('A', 'B', stands: true);
    await expectStands('C', 'D', stands: false);

    final mouse = await _mouse(tester);
    await mouse.moveTo(at(tester, 'D'));
    await tester.pumpAndSettle();
    await expectStands('A', 'B', stands: false);

    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    await expectStands('A', 'B', stands: true);
    await expectStands('C', 'D', stands: false);

    // The keyboard takes over from a pointer that rests on a node.
    await mouse.moveTo(at(tester, 'D'));
    await mouse.down(at(tester, 'D'));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(_card, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(_card, findsNothing);
    await expectStands('A', 'B', stands: true);
    await expectStands('C', 'D', stands: false);
  });

  testWidgets('a name keeps its side when the highlight or selection moves', (
    tester,
  ) async {
    final scene = _square();
    await _pump(tester, scene);
    final names = _painter(tester).names;
    final mouse = await _mouse(tester);
    await mouse.moveTo(at(tester, 'D'));
    await tester.pumpAndSettle();
    expect(_painter(tester).names, same(names));
    await _pump(tester, scene, activeId: 'C');
    expect(_painter(tester).names, same(names));
    // The ring moves, and names keep clear of it.
    await _pump(tester, scene, activeId: 'C', openId: 'C');
    expect(_painter(tester).names, isNot(same(names)));
  });

  testWidgets('an arrowhead stands at each end that is linked to', (
    tester,
  ) async {
    final scene = _square();
    // Beside the line, 7 px behind where the tip is: only an arrowhead is as
    // wide there.
    Future<Color> arrow(String id, double direction) {
      final radius = knowledgeGraphNodeRadius(scene, scene.indexById[id]!, 1);
      final back = radius + knowledgeGraphArrowGap + 7;
      return _colorAt(
        tester,
        at(tester, id) + Offset(back * direction, 4),
        reach: 0,
      );
    }

    await _pump(tester, scene, openId: null);
    expect(await arrow('A', 1), _background);
    expect(await arrow('B', -1), isNot(_background));
    expect(await arrow('D', -1), _background, reason: 'not highlighted');
    await _pump(tester, scene, openId: null, activeId: 'C');
    expect(await arrow('C', 1), isNot(_background));
    expect(await arrow('D', -1), isNot(_background));
    // Names make room for the same arrowheads, highlighted or not.
    final names = _painter(tester).names;
    const right = KnowledgeGraphNameSide.right;
    expect(names.gapAt(scene.indexById['A']!, right), knowledgeGraphNameGap);
    expect(
      names.gapAt(scene.indexById['C']!, right),
      knowledgeGraphNameArrowGap,
    );
  });

  testWidgets('no piece of a line shows between a dot and its name', (
    tester,
  ) async {
    // Lines leave the middle dot in every direction, so some go under its
    // name whatever its side.
    const count = 24;
    await _pump(
      tester,
      KnowledgeGraphScene(
        query: const KnowledgeGraphQuery(scope: KnowledgeGraphScope.whole),
        nodes: [_node('Middle'), for (var i = 0; i < count; i++) _node('$i')],
        links: [
          for (var i = 0; i < count; i++)
            KnowledgeGraphSceneLink(
              source: 0,
              target: i + 1,
              edges: const [
                KnowledgeGraphSceneEdge(origin: KnowledgeLinkOrigin.body),
              ],
            ),
        ],
        positions: Float64List.fromList([
          0,
          0,
          for (var i = 0; i < count; i++) ...[
            200 * math.cos(2 * math.pi * i / count),
            200 * math.sin(2 * math.pi * i / count),
          ],
        ]),
        focus: null,
      ),
      activeId: null,
      openId: null,
    );
    final names = _painter(tester).names;
    final side = names.sideOf(0)!;
    final dot = at(tester, 'Middle');
    final box = names.boxAt(0, side).shift(dot - names.dots[0]);
    final (near, far) = switch (side) {
      KnowledgeGraphNameSide.below => (box.topLeft, box.topRight),
      KnowledgeGraphNameSide.above => (box.bottomLeft, box.bottomRight),
      KnowledgeGraphNameSide.right => (box.topLeft, box.bottomLeft),
      KnowledgeGraphNameSide.left => (box.topRight, box.bottomRight),
    };
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_boundary),
    );
    final (data, width) = (await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      final width = image.width;
      image.dispose();
      return (data!, width);
    }))!;
    var checked = 0;
    for (var across = 0.05; across < 0.96; across += 0.01) {
      final end = Offset.lerp(near, far, across)!;
      final length = (end - dot).distance;
      for (var d = names.radii[0] + 2; d < length; d += 0.5) {
        final point = Offset.lerp(dot, end, d / length)!;
        final pixel = data.getUint32(
          (point.dy.floor() * width + point.dx.floor()) * 4,
        );
        expect(
          Color((pixel >> 8) | 0xFF000000).computeLuminance(),
          lessThan(0.01),
          reason: '$point',
        );
        checked++;
      }
    }
    expect(checked, greaterThan(100));
  });

  testWidgets('names are placed once a wheel zoom rests, not on each step', (
    tester,
  ) async {
    await _pump(tester, _square());
    final names = _painter(tester).names;
    final pointer = TestPointer(1, PointerDeviceKind.mouse)
      ..hover(tester.getCenter(find.byType(KnowledgeGraphCanvas)));
    for (var i = 0; i < 3; i++) {
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, 40)));
      await tester.pump(const Duration(milliseconds: 50));
      expect(_painter(tester).names, same(names));
    }
    await tester.pump(const Duration(milliseconds: 200));
    expect(_painter(tester).names, isNot(same(names)));
  });

  testWidgets('only the open document has a ring, and focus has its own', (
    tester,
  ) async {
    final manager = FocusManager.instance;
    final strategy = manager.highlightStrategy;
    addTearDown(() => manager.highlightStrategy = strategy);
    manager.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    final scene = _square();
    await _pump(tester, scene, openId: 'A', activeId: 'D');
    // The ring's top, clear of the lines and of the name.
    Future<Color> ring(String id) => _colorAt(
      tester,
      at(tester, id) -
          Offset(
            0,
            knowledgeGraphNodeRadius(scene, scene.indexById[id]!, 1) +
                knowledgeGraphRingGap +
                1,
          ),
    );
    expect(await ring('A'), _muted, reason: 'open, and D stands out');
    expect(await ring('D'), _background, reason: 'selected only');

    await _pump(tester, scene, openId: 'A', activeId: 'A');
    expect(await ring('A'), _text, reason: 'open, and stands out');

    await tester.tapAt(const Offset(4, 4), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(await ring('A'), _focus);
  });

  testWidgets('without a legend every line is solid', (tester) async {
    Future<int> gaps() async {
      var gaps = 0;
      for (var step = 0; step < 10; step++) {
        final point = between(tester, 'A', 'B') + Offset(step.toDouble(), 0);
        if (await _colorAt(tester, point, reach: 0) == _background) gaps++;
      }
      return gaps;
    }

    await _pump(tester, _square(), activeId: null);
    expect(find.byKey(const Key('graph-legend')), findsNothing);
    expect(await gaps(), 0);
    await _pump(tester, _square(), activeId: null, showLegend: true);
    expect(find.byKey(const Key('graph-legend')), findsOneWidget);
    expect(await gaps(), greaterThan(0));
  });

  testWidgets('broken links give a node a dot, words and a line on its card', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(
      tester,
      _square(),
      brokenLinksOf: (node) => node.id == 'D' ? 2 : 0,
    );
    expect(find.semantics.byLabel('D, Guide, 2 broken links'), findsOne);
    expect(find.semantics.byLabel('C, Guide'), findsOne);
    expect(find.semantics.byLabel('A, Guide, open'), findsOne);
    final corner = knowledgeGraphNodeRadius(_square(), 3, 1) / 1.4142 + 1.5;
    expect(
      await _colorAt(tester, at(tester, 'D') + Offset(corner, -corner)),
      _error,
    );
    // A warning of the host does not hide them.
    await _pump(
      tester,
      _square(),
      attention: KnowledgeSeverity.warning,
      brokenLinksOf: (node) => node.id == 'D' ? 2 : 0,
    );
    expect(
      await _colorAt(tester, at(tester, 'D') + Offset(corner, -corner)),
      _error,
    );
    final mouse = await _mouse(tester);
    await mouse.moveTo(at(tester, 'D'));
    await tester.pumpAndSettle();
    expect(find.text('2 broken links'), findsOneWidget);
    expect(tester.getSize(_card).width, 200);
    await mouse.moveTo(at(tester, 'C'));
    await tester.pumpAndSettle();
    expect(find.textContaining('broken'), findsNothing);
    semantics.dispose();
  });

  testWidgets('the card of a line says each link and stays inside the view', (
    tester,
  ) async {
    final scene = _square();
    await _pump(tester, scene);
    final mouse = await _mouse(tester);
    await mouse.moveTo(between(tester, 'C', 'D'));
    await tester.pumpAndSettle();
    expect(find.text('C links to D · in the text'), findsOneWidget);
    expect(find.text('D links to C · related'), findsOneWidget);

    addTearDown(() => tester.binding.setSurfaceSize(null));
    // A narrow view, and one too short for the whole card.
    for (final size in const [Size(150, 400), Size(150, 100)]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpAndSettle();
      await mouse.moveTo(Offset.zero);
      await mouse.moveTo(between(tester, 'C', 'D'));
      await tester.pumpAndSettle();
      final view = tester.getRect(find.byType(KnowledgeGraphCanvas));
      expect(
        view.deflate(8).expandToInclude(tester.getRect(_card)),
        view.deflate(8),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('a new layout takes the shape of the view once', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    double aspect() {
      final size = at(tester, 'D') - at(tester, 'A');
      return size.dx / size.dy;
    }

    final scene = _square();
    await _pump(tester, scene);
    final wide = aspect();
    expect(wide, greaterThan(1.8));
    await tester.binding.setSurfaceSize(const Size(400, 800));
    await tester.pumpAndSettle();
    expect(aspect(), closeTo(wide, 0.001), reason: 'a resize only fits');
    await _pump(tester, _square(height: 201));
    expect(aspect(), lessThan(0.6), reason: 'a new layout takes the shape');
  });

  testWidgets('Fit keeps the room the host asks for, with a legend too', (
    tester,
  ) async {
    const padding = EdgeInsets.fromLTRB(24, 24, 24, 300);
    for (final showLegend in [false, true]) {
      await _pump(
        tester,
        _square(),
        showLegend: showLegend,
        fitPadding: padding,
      );
      _state(tester).fit();
      await tester.pumpAndSettle();
      final room = padding.deflateRect(
        tester.getRect(find.byType(KnowledgeGraphCanvas)),
      );
      for (final id in ['A', 'B', 'C', 'D']) {
        expect(room.contains(at(tester, id)), isTrue, reason: id);
      }
    }
  });

  testWidgets('the host draws the controls and moves the zoom with them', (
    tester,
  ) async {
    await _pump(
      tester,
      _square(),
      controls: (context, canvas) => GestureDetector(
        onTap: canvas.zoomIn,
        child: Text(
          canvas.zoom.toStringAsFixed(2),
          key: const Key('zoom'),
          textDirection: TextDirection.ltr,
        ),
      ),
    );
    final zoom = find.byKey(const Key('zoom'));
    final view = tester.getRect(find.byType(KnowledgeGraphCanvas));
    expect(tester.getTopRight(zoom), view.topRight + const Offset(-12, 12));
    final before = double.parse(tester.widget<Text>(zoom).data!);
    await tester.tap(zoom);
    await tester.pumpAndSettle();
    final after = double.parse(tester.widget<Text>(zoom).data!);
    expect(after / before, closeTo(1.25, 0.02));
  });

  test('a dot is 8 px, and 16 px for the most linked one', () {
    final scene = _square();
    // B, C and D have one link in, and A none.
    expect(knowledgeGraphNodeRadius(scene, 0, 1), 4);
    expect(knowledgeGraphNodeRadius(scene, 1, 1), 8);
    expect(knowledgeGraphNodeRadius(scene, 1, 2), 8);
    expect(knowledgeGraphNodeRadius(scene, 1, 0.1), 4);
  });
}
