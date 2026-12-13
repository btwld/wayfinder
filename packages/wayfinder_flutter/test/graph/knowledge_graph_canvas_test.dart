import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wayfinder_flutter/wayfinder_flutter.dart';

const _guideIcon = IconData(0xe001);
const _attachmentIcon = IconData(0xe002);

KnowledgeGraphSceneNode _node(
  String id,
  String title, {
  int distance = 1,
  String type = 'Guide',
  KnowledgeGraphNodeKind kind = KnowledgeGraphNodeKind.concept,
}) => KnowledgeGraphSceneNode(
  id: id,
  title: title,
  type: type,
  kind: kind,
  distance: distance,
);

KnowledgeGraphSceneLink _link(int target) => KnowledgeGraphSceneLink(
  source: 0,
  target: target,
  backward: false,
  typed: false,
  labels: const ['mentions'],
);

/// A focus at the origin and neighbours on either side.
KnowledgeGraphScene _scene({List<KnowledgeGraphSceneNode>? extra}) {
  final nodes = [
    _node('focus', 'Focus', distance: 0),
    _node('left', 'Left'),
    _node('right', 'Right'),
    ...?extra,
  ];
  return KnowledgeGraphScene(
    query: const KnowledgeGraphQuery(focus: 'focus'),
    nodes: nodes,
    links: [for (var i = 1; i < nodes.length; i++) _link(i)],
    positions: Float64List.fromList([
      0,
      0,
      -160,
      0,
      160,
      0,
      for (var i = 3; i < nodes.length; i++) ...[0.0, 120.0 * (i - 2)],
    ]),
    focus: 0,
  );
}

/// The canvas in a plain [WidgetsApp]: no design kit and no Material.
Future<void> _pump(
  WidgetTester tester,
  KnowledgeGraphScene scene, {
  KnowledgeTypePalette? palette,
  String? activeId = 'focus',
  ValueChanged<String>? onSelect,
  ValueChanged<String>? onOpen,
  IconData? Function(String type)? typeIconOf,
  IconData? Function(KnowledgeGraphNodeKind kind)? kindIconOf,
  KnowledgeTooltipBuilder? tooltipBuilder,
  WayfinderReaderThemeData? theme,
}) async {
  Widget canvas = KnowledgeGraphCanvas(
    scene: scene,
    palette: palette ?? KnowledgeTypePalette.of(const []),
    activeId: activeId,
    attentionOf: (_) => null,
    onSelect: onSelect ?? (_) {},
    onOpen: onOpen ?? (_) {},
    typeIconOf: typeIconOf,
    kindIconOf: kindIconOf,
    tooltipBuilder: tooltipBuilder,
  );
  if (theme != null) {
    canvas = WayfinderReaderTheme(data: theme, child: canvas);
  }
  await tester.pumpWidget(
    WidgetsApp(color: const Color(0xFF000000), builder: (context, _) => canvas),
  );
  await tester.pumpAndSettle();
}

KnowledgeGraphCanvasState _state(WidgetTester tester) =>
    tester.state(find.byType(KnowledgeGraphCanvas));

Color? _legendColor(WidgetTester tester) {
  final card = tester.widget<Container>(find.byKey(const Key('graph-legend')));
  return (card.decoration as BoxDecoration?)?.color;
}

void main() {
  for (final movement in ['zoom', 'left', 'right', 'top', 'bottom']) {
    testWidgets('clips graph paint to the viewport after $movement', (
      tester,
    ) async {
      const hostKey = Key('host');
      const hostColor = Color(0xFFFF00FF);
      await tester.pumpWidget(
        WidgetsApp(
          color: hostColor,
          builder: (context, _) => RepaintBoundary(
            key: hostKey,
            child: ColoredBox(
              color: hostColor,
              child: Center(
                child: SizedBox(
                  width: 400,
                  height: 300,
                  child: WayfinderReaderTheme(
                    data: const WayfinderReaderThemeData.dark(),
                    child: KnowledgeGraphCanvas(
                      scene: _scene(),
                      palette: KnowledgeTypePalette.of(const []),
                      activeId: 'focus',
                      attentionOf: (_) => null,
                      onSelect: (_) {},
                      onOpen: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final view = tester.getRect(find.byType(KnowledgeGraphCanvas));
      final state = _state(tester);
      final focus = state.globalPositionOf('focus')!;
      if (movement == 'zoom') {
        final pointer = TestPointer(1, PointerDeviceKind.mouse);
        pointer.hover(focus);
        await tester.sendEventToBinding(pointer.scroll(const Offset(0, -800)));
        await tester.pumpAndSettle();
        expect(state.globalPositionOf('left')!.dx, lessThan(view.left));
        expect(state.globalPositionOf('right')!.dx, greaterThan(view.right));
      } else {
        final target = switch (movement) {
          'left' => Offset(view.left + 4, focus.dy),
          'right' => Offset(view.right - 4, focus.dy),
          'top' => Offset(focus.dx, view.top + 4),
          _ => Offset(focus.dx, view.bottom - 4),
        };
        final drag = await tester.startGesture(focus - const Offset(24, 24));
        await drag.moveTo(focus);
        await drag.moveTo(target);
        await drag.up();
        await tester.pumpAndSettle();
        expect(
          (state.globalPositionOf('focus')! - target).distance,
          lessThan(1),
        );
      }

      // Capture the larger host, not the canvas: a canvas-sized image would
      // hide the overflow itself. No parent clips the graph to its viewport.
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(hostKey),
      );
      final origin = tester.getTopLeft(find.byKey(hostKey));
      final viewport = view.shift(-origin);
      final node = state.globalPositionOf('focus')! - origin;
      final nodeArea = Rect.fromCircle(center: node, radius: 2);
      final counts = await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          var outside = 0, insideNode = 0;
          for (var y = 0; y < image.height; y++) {
            for (var x = 0; x < image.width; x++) {
              final pixel = (y * image.width + x) * 4;
              final isHost = data.getUint32(pixel) == 0xFF00FFFF;
              if (isHost) continue;
              final point = Offset(x + 0.5, y + 0.5);
              if (!viewport.contains(point)) outside++;
              if (nodeArea.contains(point)) insideNode++;
            }
          }
          return (outside: outside, insideNode: insideNode);
        } finally {
          image.dispose();
        }
      });
      expect(
        counts!.insideNode,
        greaterThan(0),
        reason: 'the graph still paints',
      );
      expect(
        counts.outside,
        0,
        reason: 'graph paint must not cover host content',
      );
    });
  }

  testWidgets('draws without a theme, a design kit or Material', (
    tester,
  ) async {
    await _pump(tester, _scene());
    expect(find.byKey(const Key('knowledge-graph-paint')), findsOneWidget);
    expect(find.text('3 concepts · 2 links'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fills the available width under Expanded in a Column', (
    tester,
  ) async {
    final selected = <String>[];
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF000000),
        builder: (context, _) => Column(
          children: [
            const SizedBox(height: 40),
            Expanded(
              child: WayfinderReaderTheme(
                data: const WayfinderReaderThemeData.dark(),
                child: KnowledgeGraphCanvas(
                  scene: _scene(),
                  palette: KnowledgeTypePalette.of(const []),
                  activeId: 'focus',
                  attentionOf: (_) => null,
                  onSelect: selected.add,
                  onOpen: (_) {},
                ),
              ),
            ),
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final host = tester.getSize(find.byType(Column).first);
    final canvas = tester.getRect(find.byType(KnowledgeGraphCanvas));
    expect(canvas.size, Size(host.width, host.height - 80));
    expect(
      tester.getSize(find.byKey(const Key('knowledge-graph-paint'))),
      canvas.size,
    );
    final legend = _state(tester).legendBounds()!;
    expect(legend.width, greaterThan(0));
    expect(canvas.contains(legend.topLeft), isTrue);
    expect(canvas.contains(legend.bottomRight), isTrue);
    await tester.tapAt(_state(tester).globalPositionOf('right')!);
    await tester.pump();
    expect(selected, ['right']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the default theme follows the platform brightness', (
    tester,
  ) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await _pump(tester, _scene());
    expect(
      _legendColor(tester),
      const WayfinderReaderThemeData.dark().background.withValues(alpha: 0.88),
    );
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(
      _legendColor(tester),
      const WayfinderReaderThemeData.light().background.withValues(alpha: 0.88),
    );
  });

  testWidgets('a host theme colours the legend and the hover card', (
    tester,
  ) async {
    const theme = WayfinderReaderThemeData(
      brightness: Brightness.dark,
      background: Color(0xFF102030),
      foreground: Color(0xFFEEEEEE),
      mutedForeground: Color(0xFF999999),
      popover: Color(0xFF304050),
      popoverForeground: Color(0xFFDDDDDD),
      border: Color(0xFF506070),
      error: Color(0xFFFF0000),
      warning: Color(0xFFFFAA00),
    );
    await _pump(tester, _scene(), theme: theme);
    expect(_legendColor(tester), theme.background.withValues(alpha: 0.88));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(_state(tester).globalPositionOf('right')!);
    await tester.pump();
    final card = tester.widget<Container>(
      find.byKey(const Key('graph-hover-card')),
    );
    expect((card.decoration! as BoxDecoration).color, theme.popover);
    expect(find.text('Right'), findsOneWidget);
    expect(find.text('Guide'), findsOneWidget);
  });

  test('a theme maps each severity to its colour', () {
    const theme = WayfinderReaderThemeData.dark();
    expect(theme.severityColor(KnowledgeSeverity.error), theme.error);
    expect(theme.severityColor(KnowledgeSeverity.warning), theme.warning);
    expect(
      theme.severityColor(KnowledgeSeverity.suggestion),
      theme.mutedForeground,
    );
  });

  testWidgets('a click selects a node and a second click opens it', (
    tester,
  ) async {
    final selected = <String>[];
    final opened = <String>[];
    await _pump(tester, _scene(), onSelect: selected.add, onOpen: opened.add);
    final right = _state(tester).globalPositionOf('right')!;
    await tester.tapAt(right);
    await tester.pump(const Duration(milliseconds: 50));
    expect(selected, ['right']);
    expect(opened, isEmpty);
    await tester.tapAt(right);
    await tester.pumpAndSettle();
    expect(opened, ['right']);
  });

  group('keyboard', () {
    Future<void> focus(WidgetTester tester) async {
      // A click on nothing takes focus without selecting.
      await tester.tapAt(const Offset(4, 4));
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('a hardware key shows focus after touch without moving', (
      tester,
    ) async {
      final manager = FocusManager.instance;
      final strategy = manager.highlightStrategy;
      addTearDown(() => manager.highlightStrategy = strategy);
      manager.highlightStrategy = FocusHighlightStrategy.automatic;
      await _pump(tester, _scene());
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      BoxBorder? border() {
        final box = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byType(KnowledgeGraphCanvas),
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is DecoratedBox &&
                      widget.position == DecorationPosition.foreground,
                ),
              )
              .first,
        );
        return (box.decoration as BoxDecoration).border;
      }

      expect(manager.highlightMode, FocusHighlightMode.touch);
      expect(border(), isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(manager.highlightMode, FocusHighlightMode.traditional);
      expect(border(), isNotNull);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(border(), isNull);
    });

    testWidgets('Tab and arrows reveal a zoomed selection before opening it', (
      tester,
    ) async {
      final scene = _scene();
      var active = 'focus';
      final opened = <String>[];
      final after = FocusNode();
      addTearDown(after.dispose);
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xff000000),
          builder: (context, _) => FocusTraversalGroup(
            child: Column(
              children: [
                const Focus(autofocus: true, child: Text('Before')),
                Expanded(
                  child: StatefulBuilder(
                    builder: (context, update) => KnowledgeGraphCanvas(
                      scene: scene,
                      palette: KnowledgeTypePalette.of(const []),
                      activeId: active,
                      attentionOf: (_) => null,
                      onSelect: (id) => update(() => active = id),
                      onOpen: opened.add,
                    ),
                  ),
                ),
                Focus(focusNode: after, child: const Text('After')),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final state = _state(tester);
      final fitted = state.globalPositionOf('focus');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(state.globalPositionOf('focus'), fitted);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      for (var i = 0; i < 6; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      }
      final bounds = tester.getRect(find.byType(KnowledgeGraphCanvas));
      expect(bounds.contains(state.globalPositionOf('right')!), isFalse);
      double spacing() =>
          (state.globalPositionOf('right')! - state.globalPositionOf('focus')!)
              .distance;
      final zoomedSpacing = spacing();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(active, 'right');
      expect(
        bounds.deflate(20).contains(state.globalPositionOf(active)!),
        isTrue,
      );
      expect(spacing(), closeTo(zoomedSpacing, 0.01));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(opened, ['right']);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(after.hasFocus, isTrue);
    });

    for (final disconnected in [false, true]) {
      testWidgets(
        'Page keys reveal and open every node in both directions (disconnected: $disconnected)',
        (tester) async {
          // The connected five-node layout puts C outside all incoming arrow routes.
          final ids = ['A', 'B', 'C', 'D', 'E', if (disconnected) 'F'];
          final graph = KnowledgeGraph(
            bundle: 'b',
            nodes: [
              for (final id in ids)
                KnowledgeGraphNode(
                  id: id,
                  path: 'knowledge/$id.md',
                  title: id,
                  type: 'Guide',
                ),
            ],
            edges: [
              for (final pair in [
                'AB',
                'AC',
                'AD',
                'BC',
                'BE',
                'CD',
                'CE',
                'DE',
              ])
                KnowledgeGraphEdge(
                  source: pair[0],
                  target: pair[1],
                  origin: KnowledgeLinkOrigin.body,
                  resolution: KnowledgeLinkResolution.resolvedConcept,
                ),
            ],
          );
          final scene = knowledgeGraphScene(
            graph,
            const KnowledgeGraphQuery(scope: KnowledgeGraphScope.whole),
          );

          final opened = <String>[];
          String? active;
          await tester.pumpWidget(
            WidgetsApp(
              color: const Color(0xff000000),
              builder: (context, _) => StatefulBuilder(
                builder: (context, update) => KnowledgeGraphCanvas(
                  scene: scene,
                  palette: KnowledgeTypePalette.of(const []),
                  activeId: active,
                  attentionOf: (_) => null,
                  onSelect: (id) => update(() => active = id),
                  onOpen: opened.add,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await focus(tester);
          final state = _state(tester);
          final bounds = tester
              .getRect(find.byType(KnowledgeGraphCanvas))
              .deflate(16);
          double spacing() =>
              (state.globalPositionOf('A')! - state.globalPositionOf('B')!)
                  .distance;
          final fitted = spacing();
          for (final zoom in [false, true]) {
            if (zoom) {
              for (var i = 0; i < 6; i++) {
                await tester.sendKeyEvent(LogicalKeyboardKey.equal);
              }
              expect(spacing(), greaterThan(fitted));
            }
            final distance = spacing();
            for (final forward in [true, false]) {
              opened.clear();
              final order = forward ? ids : ids.reversed;
              for (final id in order) {
                await tester.sendKeyEvent(
                  forward
                      ? LogicalKeyboardKey.pageDown
                      : LogicalKeyboardKey.pageUp,
                );
                await tester.pumpAndSettle();
                expect(active, id);
                expect(bounds.contains(state.globalPositionOf(id)!), isTrue);
                expect(spacing(), closeTo(distance, 0.01));
                await tester.sendKeyEvent(
                  forward ? LogicalKeyboardKey.enter : LogicalKeyboardKey.space,
                );
              }
              expect(opened, orderedEquals(order));
              // Wrap to the far end, the starting point for the next pass.
              await tester.sendKeyEvent(
                forward
                    ? LogicalKeyboardKey.pageDown
                    : LogicalKeyboardKey.pageUp,
              );
              await tester.pumpAndSettle();
              expect(active, order.first);
            }
          }
        },
      );
    }

    testWidgets('an arrow selects the nearest node in its direction', (
      tester,
    ) async {
      final selected = <String>[];
      await _pump(tester, _scene(), onSelect: selected.add);
      await focus(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      expect(selected, ['right', 'left']);
    });

    testWidgets('an arrow with no node that way selects nothing', (
      tester,
    ) async {
      final selected = <String>[];
      await _pump(tester, _scene(), onSelect: selected.add);
      await focus(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      expect(selected, isEmpty);
    });

    testWidgets('with nothing active the first arrow selects the focus', (
      tester,
    ) async {
      final selected = <String>[];
      await _pump(tester, _scene(), activeId: null, onSelect: selected.add);
      await focus(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      expect(selected, ['focus']);
    });

    testWidgets('Enter and Space open the active node', (tester) async {
      final opened = <String>[];
      await _pump(tester, _scene(), activeId: 'left', onOpen: opened.add);
      await focus(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      expect(opened, ['left', 'left']);
    });

    testWidgets('keys with a modifier are left to the host', (tester) async {
      final selected = <String>[];
      await _pump(tester, _scene(), onSelect: selected.add);
      await focus(tester);
      for (final modifier in [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.shiftLeft,
      ]) {
        await tester.sendKeyDownEvent(modifier);
        if (modifier != LogicalKeyboardKey.shiftLeft) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
        await tester.sendKeyUpEvent(modifier);
      }
      expect(selected, isEmpty);
    });

    testWidgets('plus and minus zoom and zero fits', (tester) async {
      await _pump(tester, _scene());
      await focus(tester);
      final fitted = _state(tester).globalPositionOf('right')!;
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      expect(
        (_state(tester).globalPositionOf('right')! -
                _state(tester).globalPositionOf('focus')!)
            .distance,
        greaterThan(
          (fitted - _state(tester).globalPositionOf('focus')!).distance,
        ),
      );
      final state = _state(tester);
      double spacing() =>
          (state.globalPositionOf('right')! - state.globalPositionOf('focus')!)
              .distance;
      final zoomed = spacing();
      await tester.sendKeyEvent(LogicalKeyboardKey.minus);
      expect(spacing(), lessThan(zoomed));
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
      await tester.pumpAndSettle();
      expect(
        _state(tester).globalPositionOf('right')!.dx,
        closeTo(fitted.dx, 1),
      );
    });

    testWidgets('Escape dismisses a card and otherwise passes through', (
      tester,
    ) async {
      await _pump(tester, _scene());
      await focus(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(_state(tester).globalPositionOf('right')!);
      await tester.pumpAndSettle();
      final card = find.byKey(const Key('graph-hover-card'));
      expect(card, findsOneWidget);
      expect(await tester.sendKeyEvent(LogicalKeyboardKey.escape), isTrue);
      await tester.pumpAndSettle();
      expect(card, findsNothing);
      expect(await tester.sendKeyEvent(LogicalKeyboardKey.escape), isFalse);
    });

    testWidgets('unrelated keys are not handled', (tester) async {
      await _pump(tester, _scene());
      await focus(tester);
      expect(await simulateKeyDownEvent(LogicalKeyboardKey.keyA), isFalse);
      await simulateKeyUpEvent(LogicalKeyboardKey.keyA);
    });
  });

  testWidgets('a click on nothing selects nothing', (tester) async {
    final selected = <String>[];
    await _pump(tester, _scene(), onSelect: selected.add);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
  });

  testWidgets('each node is announced and can be selected by assistive tech', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final selected = <String>[];
    await _pump(tester, _scene(), onSelect: selected.add);
    final node = find.semantics.byLabel('Right, Guide');
    expect(node, findsOne);
    tester.semantics.tap(node);
    expect(selected, ['right']);
    semantics.dispose();
  });

  testWidgets('the legend takes its icons from the host', (tester) async {
    final palette = KnowledgeTypePalette.of(const [
      KnowledgeConceptSummary(
        bundle: 'knowledge',
        id: 'a',
        path: 'knowledge/a.md',
        title: 'A',
        type: 'Guide',
      ),
    ]);
    final scene = _scene(
      extra: [
        _node(
          'image',
          'image.png',
          type: '',
          kind: KnowledgeGraphNodeKind.attachment,
        ),
      ],
    );
    await _pump(tester, scene, palette: palette);
    expect(find.byType(Icon), findsNothing, reason: 'icons are optional');

    await _pump(
      tester,
      scene,
      palette: palette,
      typeIconOf: (_) => _guideIcon,
      kindIconOf: (_) => _attachmentIcon,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('graph-legend-type-Guide')),
        matching: find.byIcon(_guideIcon),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(_attachmentIcon), findsOneWidget);
    expect(find.text('Attachment'), findsOneWidget);
  });

  testWidgets('"Other" in the legend is a plain dot, not a type icon', (
    tester,
  ) async {
    // A palette with no hues puts every type under "Other".
    await _pump(tester, _scene(), typeIconOf: (_) => _guideIcon);
    final other = find.byKey(const Key('graph-legend-other'));
    expect(other, findsOneWidget);
    expect(
      find.descendant(of: other, matching: find.text('Other')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: other, matching: find.byType(Icon)),
      findsNothing,
    );
  });

  testWidgets('a host can put its own tooltip on "Other"', (tester) async {
    String? message;
    await _pump(
      tester,
      _scene(),
      tooltipBuilder: (context, text, child) {
        message = text;
        return KeyedSubtree(key: const Key('host-tooltip'), child: child);
      },
    );
    expect(message, 'Guide');
    expect(
      find.descendant(
        of: find.byKey(const Key('host-tooltip')),
        matching: find.byKey(const Key('graph-legend-other')),
      ),
      findsOneWidget,
    );
  });

  testWidgets('without a host tooltip, "Other" is still described', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, _scene());
    expect(
      find.semantics.byPredicate((node) => node.tooltip == 'Guide'),
      findsOne,
    );
    semantics.dispose();
  });

  testWidgets('a lone concept says it has no links', (tester) async {
    await _pump(
      tester,
      KnowledgeGraphScene(
        query: const KnowledgeGraphQuery(focus: 'focus'),
        nodes: [_node('focus', 'Focus', distance: 0)],
        links: const [],
        positions: Float64List.fromList([0, 0]),
        focus: 0,
      ),
    );
    expect(find.byKey(const Key('graph-no-links')), findsOneWidget);
  });

  testWidgets('a wide local graph frames its far labels clear of the legend, '
      'and stays framed when the window shrinks', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final scene = KnowledgeGraphScene(
      query: const KnowledgeGraphQuery(focus: 'focus'),
      nodes: [
        _node(
          'focus',
          'A long title for the concept in focus here',
          distance: 0,
        ),
        _node('below', 'A long title for the concept found below it'),
        _node('left', 'A long title for the concept found on the left'),
        _node('right', 'A long title for the concept found on the right'),
      ],
      links: [_link(1), _link(2), _link(3)],
      // The focus at the origin; one neighbour far below, one low on the
      // left where the legend sits, one far right.
      positions: Float64List.fromList([0, 0, 0, 300, -500, 280, 520, -40]),
      focus: 0,
    );
    await _pump(tester, scene);
    void expectFramed(String reason) {
      final state = _state(tester);
      final view = tester.getRect(find.byType(KnowledgeGraphCanvas));
      final framed = state.framedBounds();
      final legend = state.legendBounds()!;
      final inside = view.deflate(24 - 0.5);
      expect(
        inside.contains(framed.topLeft) && inside.contains(framed.bottomRight),
        isTrue,
        reason: '$reason: $framed leaves $view',
      );
      expect(framed.overlaps(legend), isFalse, reason: '$reason: $legend');
      for (final id in ['focus', 'below', 'left', 'right']) {
        final at = state.globalPositionOf(id)!;
        // Each label sits under its node, inside the frame.
        expect(
          framed.contains(at + const Offset(0, 16)),
          isTrue,
          reason: '$reason: $id',
        );
      }
    }

    expectFramed('1440 × 900');
    await tester.binding.setSurfaceSize(const Size(1080, 540));
    await tester.pumpAndSettle();
    expectFramed('after shrinking to 1080 × 540');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a phone-sized canvas pans and pinches without errors', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(402, 874));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, _scene());
    final before = _state(tester).globalPositionOf('right')!;
    await tester.drag(
      find.byKey(const Key('knowledge-graph-paint')),
      const Offset(40, 60),
    );
    await tester.pumpAndSettle();
    expect(_state(tester).globalPositionOf('right'), isNot(before));
    _state(tester).fit();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
