import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wayfinder/project.dart' show LocalKnowledgeProject;
import 'package:wayfinder_flutter/wayfinder_flutter.dart';

import 'reader_fixture.dart';

void main() {
  testWidgets(
    'shared reader navigates memory concepts/source/attachments/graph with no search',
    (tester) async {
      final project = MemoryKnowledgeProject(
        id: 'memory',
        capture: readerFixture(),
      );
      final controller = KnowledgeReaderController(project: project);
      await controller.refresh();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: KnowledgeReader(controller: controller)),
        ),
      );
      expect(find.text('Semantic search is not configured.'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.text('knowledge/first.md'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-concept')), findsOneWidget);
      expect(controller.concept!.id, 'first');
      await tester.tap(find.text('Source'));
      await tester.pumpAndSettle();
      expect(find.textContaining('type: Guide'), findsOneWidget);
      await tester.tap(find.text('knowledge/asset.bin'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-binary')), findsOneWidget);
      expect(find.textContaining('00 ff 80'), findsOneWidget);
      await tester.tap(find.text('Graph'));
      await tester.pumpAndSettle();
      expect(find.byType(KnowledgeGraphCanvas), findsOneWidget);
      expect(controller.scene!.nodes.length, 2);
      await tester.tap(find.text('Validation'));
      await tester.pumpAndSettle();
      expect(find.textContaining('not assessed'), findsOneWidget);
      expect(find.text('PASS'), findsNothing);
      await tester.tap(find.byKey(const Key('reader-bundles')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('other').last);
      await tester.pumpAndSettle();
      expect(controller.bundle!.id, 'other');
      expect(find.text('other/other.md'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await controller.close();
        controller.dispose();
        // Borrowed project remains usable after controller teardown.
        final borrowed = await project.refresh();
        await borrowed.release();
        await project.close();
      });
    },
  );
  testWidgets(
    'wide inventory builds rows on demand and opens the last file with large text',
    (tester) async {
      final fixture = readerFixture();
      final project = MemoryKnowledgeProject(
        id: 'memory',
        capture: KnowledgeCapture(
          bundles: fixture.bundles,
          files: [
            ...fixture.files,
            for (var i = 0; i < 80; i++)
              KnowledgeCapturedFile(
                bundle: 'docs',
                path: 'file$i.txt',
                bytes: [i],
              ),
          ],
        ),
      );
      final controller = KnowledgeReaderController(project: project);
      addTearDown(
        () => tester.runAsync(() async {
          await controller.close();
          controller.dispose();
          await project.close();
        }),
      );
      await controller.refresh();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
              child: KnowledgeReader(controller: controller),
            ),
          ),
        ),
      );
      final list = find.byType(ListView);
      expect(
        tester.widget<ListView>(list).childrenDelegate,
        isA<SliverChildBuilderDelegate>(),
      );
      final last = find.text('knowledge/file79.txt');
      expect(last, findsNothing);
      await tester.scrollUntilVisible(
        last,
        400,
        scrollable: find.descendant(
          of: list,
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(controller.source!.bytes, [79]);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'same reader/controller browses a real local source and narrow file selector',
    (tester) async {
      late Directory root;
      late LocalKnowledgeProject project;
      late KnowledgeReaderController controller;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('reader-widget-');
        await Directory('${root.path}/knowledge').create();
        await File('${root.path}/knowledge/local.md')
            .writeAsString('---\ntype: Guide\ntitle: Local\n---\nLocal body');
        project = await LocalKnowledgeProject.open(
          root: root,
          id: 'local',
          bundleIds: {'knowledge': 'docs'},
        );
        controller = KnowledgeReaderController(project: project);
        await controller.refresh();
      });
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: KnowledgeReader(controller: controller)),
        ),
      );
      await tester.tap(find.byKey(const Key('reader-files')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('knowledge/local.md').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('Local body'), findsOneWidget);
      expect(controller.concept!.title, 'Local');
      await tester.tap(find.text('Graph'));
      await tester.pumpAndSettle();
      expect(find.byType(KnowledgeGraphCanvas), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await controller.close();
        controller.dispose();
        await project.close();
        await root.delete(recursive: true);
      });
    },
  );
  for (final width in [400.0, 1000.0]) {
    testWidgets(
      'local file refusals show size and preserve reading at width $width',
      (tester) async {
        late Directory root;
        late LocalKnowledgeProject project;
        late KnowledgeReaderController controller;
        await tester.runAsync(() async {
          root = await Directory.systemTemp.createTemp('reader-limits-');
          await Directory('${root.path}/knowledge').create();
          for (final entry in {
            'a.md': 'body',
            'big.md': 'oversized',
            'asset.bin': 'x' * 20,
          }.entries) {
            await File('${root.path}/knowledge/${entry.key}')
                .writeAsString(entry.value);
          }
          project = await LocalKnowledgeProject.open(
            root: root,
            id: 'local',
            maxFileBytes: 10,
            maxCaptureBytes: 8,
          );
          controller = KnowledgeReaderController(project: project);
          await controller.refresh();
        });
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          await project.close();
          await root.delete(recursive: true);
        });
        expect(controller.error, isNull);
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: KnowledgeReader(controller: controller)),
          ),
        );
        for (final label in [
          'knowledge/big.md · Not captured: exceeds the remaining project capture budget. · 9 bytes',
          'knowledge/asset.bin · Attachment not captured; only its metadata is available. · 20 bytes',
          'knowledge/a.md',
        ]) {
          if (width < 700) {
            await tester.tap(find.byKey(const Key('reader-files')));
            await tester.pumpAndSettle();
          }
          await tester.tap(find.text(label).last);
          await tester.pumpAndSettle();
          expect(controller.snapshot, isNotNull);
          if (label != 'knowledge/a.md') {
            expect(
              find.byKey(const Key('reader-not-captured')),
              findsOneWidget,
            );
            expect(controller.source, isNull);
          }
        }
        expect(controller.error, isNull);
        expect(find.textContaining('body'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  for (final outcome in [
    'unchanged',
    'changed',
    'removed',
    'over budget',
    'revoked',
  ]) {
    test(
      'refresh reopens the newer selection on its own lease: $outcome',
      () async {
        final gate = Completer<KnowledgeCapture>();
        var loads = 0;
        final project = CallbackProject(
          () => ++loads == 1 ? Future.value(readerFixture()) : gate.future,
        );
        final c = KnowledgeReaderController(project: project, maxReadBytes: 64);
        addTearDown(() async {
          if (!gate.isCompleted) gate.complete(readerFixture());
          await c.close();
          c.dispose();
          await project.close();
        });
        await c.refresh();
        final pending = c.refresh();
        await c.openConcept('second');
        final previous = c.selectedFile!;
        expect(c.concept?.id, 'second');
        if (outcome == 'revoked') project.revoke();
        gate.complete(switch (outcome) {
          'changed' => readerFixture(secondBody: 'new body'),
          'removed' => readerFixture(secondId: 'third'),
          'over budget' => readerFixture(secondBody: 'x' * 65),
          _ => readerFixture(),
        });
        await pending;
        expect(c.refreshing, isFalse);
        expect(c.loading, isFalse);
        if (outcome == 'revoked' || outcome == 'removed') {
          expect(c.snapshot == null, outcome == 'revoked');
          expect(c.selectedFile, isNull);
          expect(c.concept, isNull);
          expect(c.source, isNull);
          return;
        }
        expect(c.selectedFile, isNot(same(previous)));
        expect(c.selectedFile!.handle.revision, c.snapshot!.revision);
        if (outcome == 'over budget') {
          expect(
            (c.error! as KnowledgeFailure).code,
            KnowledgeFailureCode.tooLarge,
          );
          expect(c.concept, isNull);
          expect(c.source, isNull);
          return;
        }
        final body = outcome == 'changed' ? 'new body' : 'second body';
        expect(c.error, isNull);
        expect(c.concept?.id, 'second');
        expect(c.concept?.body, body);
        expect(c.source!.text, endsWith(body));
      },
    );
  }

  test(
    'refresh rebinds project files by scope even while the old read is pending',
    () async {
      final fixture = readerFixture();
      KnowledgeCapture capture(int byte) => KnowledgeCapture(
        bundles: fixture.bundles,
        files: [
          ...fixture.files,
          KnowledgeCapturedFile(path: 'first.md', bytes: [byte]),
        ],
      );
      final memory = MemoryKnowledgeProject(id: 'memory', capture: capture(1));
      final first = await memory.refresh();
      final oldBytes = await first.read(first.files.last.handle);
      final read = Completer<KnowledgeSourceBytes>();
      final old = DelayedSnapshot(first, read);
      memory.current = capture(2);
      final gate = Completer<KnowledgeProjectSnapshot>();
      var loads = 0;
      final project = QueueProject(
        () => ++loads == 1 ? Future.value(old) : gate.future,
      );
      final c = KnowledgeReaderController(project: project);
      addTearDown(() async {
        if (!read.isCompleted) read.complete(oldBytes);
        if (!gate.isCompleted) gate.complete(await memory.refresh());
        await c.close();
        c.dispose();
        await project.close();
        await memory.close();
      });
      await c.refresh();
      final refreshing = c.refresh();
      final pending = c.openFile(first.files.last);
      gate.complete(await memory.refresh());
      await refreshing;
      read.complete(oldBytes);
      await pending;
      expect(c.selectedFile!.handle.bundle, isNull);
      expect(c.source!.bytes, [2]);
      expect(c.concept, isNull);
      expect(c.error, isNull);
    },
  );

  test(
    'only completed scenes from the current lease and bundle are reused',
    () async {
      final project = MemoryKnowledgeProject(
        id: 'memory',
        capture: readerFixture(),
      );
      final c = KnowledgeReaderController(project: project);
      addTearDown(() async {
        await c.close();
        c.dispose();
        await project.close();
      });
      await c.refresh();
      await c.showGraph();
      final first = c.scene!;
      await c.openConcept('second');
      expect(c.scene, isNull);
      await c.showGraph();
      expect(c.scene, same(first));
      expect(c.selectedGraphNodeId, 'second');
      await c.refresh();
      await c.showGraph();
      expect(c.scene, isNot(same(first)));
      expect(c.scene!.nodes, hasLength(2));
      c.selectBundle('other');
      await c.showGraph();
      expect(c.scene!.nodes, isEmpty);
      project.revoke();
      await c.showGraph();
      expect(c.scene, isNull);
      expect(c.snapshot, isNull);
    },
  );

  test('transient refresh retains authorized view; revocation clears and prevents late repopulation', () async {
    Object? failure;
    final project = CallbackProject(() async {
      if (failure != null) throw failure;
      return readerFixture();
    });
    final c = KnowledgeReaderController(project: project);
    await c.refresh();
    await c.openConcept('first');
    final before = c.snapshot;
    failure = StateError('offline');
    await c.refresh();
    expect(identical(before, c.snapshot), isTrue);
    expect(c.concept!.id, 'first');
    expect(c.error, isStateError);
    final pending = c.openConcept('second');
    project.revoke();
    await pending;
    expect(c.snapshot, isNull);
    expect(c.concept, isNull);
    expect(c.source, isNull);
    await c.close();
    c.dispose();
    await project.close();
  });
  test('out-of-order refresh and selection cannot replace the newest view; close drains', () async {
    final memory = MemoryKnowledgeProject(id: 'm', capture: readerFixture());
    final a = await memory.refresh();
    final b = await memory.refresh();
    final first = Completer<KnowledgeProjectSnapshot>();
    var calls = 0;
    final project = QueueProject(
      () => ++calls == 1 ? first.future : Future.value(b),
    );
    final c = KnowledgeReaderController(project: project);
    final slow = c.refresh();
    await c.refresh();
    first.complete(a);
    await slow;
    expect(identical(c.snapshot, b), isTrue);
    expect(() => a.revision, throwsA(isA<KnowledgeFailure>()));
    final gated = Completer<KnowledgeSourceBytes>();
    final wrapped = DelayedSnapshot(b, gated);
    final queue = QueueProject(() => Future.value(wrapped));
    final selection = KnowledgeReaderController(project: queue);
    await selection.refresh();
    final old = selection.openConcept('first');
    await selection.openConcept('second');
    gated.complete(await b.read(b.files.first.handle));
    await old;
    expect(selection.concept!.id, 'second');
    final pending = selection.showGraph();
    final close = selection.close();
    await pending;
    await close;
    expect(selection.snapshot, isNull);
    expect(selection.scene, isNull);
    selection.dispose();
    await queue.close();
    await c.close();
    c.dispose();
    await project.close();
    await memory.close();
  });
}

final class CallbackProject extends CapturedKnowledgeProject {
  CallbackProject(Future<KnowledgeCapture> Function() load)
    : super('callback', capture: load);
}

final class QueueProject implements KnowledgeProject {
  QueueProject(this.load);
  final Future<KnowledgeProjectSnapshot> Function() load;
  final events = StreamController<void>.broadcast(sync: true);
  @override
  String get id => 'queue';
  @override
  Stream<void> get revocations => events.stream;
  @override
  Future<KnowledgeProjectSnapshot> refresh({KnowledgeCancellation? cancel}) =>
      load();
  @override
  Future<void> close() => events.close();
}

final class DelayedSnapshot implements KnowledgeProjectSnapshot {
  DelayedSnapshot(this.delegate, this.gate);
  final KnowledgeProjectSnapshot delegate;
  final Completer<KnowledgeSourceBytes> gate;
  @override
  String get revision => delegate.revision;
  @override
  List<KnowledgeBundleSnapshot> get bundles => delegate.bundles;
  @override
  List<KnowledgeResourceEntry> get files => delegate.files;
  @override
  KnowledgeBundleSnapshot bundle(String id) => delegate.bundle(id);
  @override
  Future<void> release() => delegate.release();
  @override
  Future<KnowledgeSourceBytes> read(
    KnowledgeResourceHandle handle, {
    int maxBytes = 16 * 1024 * 1024,
    KnowledgeCancellation? cancel,
  }) => handle.path == 'first.md'
      ? gate.future
      : delegate.read(handle, maxBytes: maxBytes, cancel: cancel);
}
