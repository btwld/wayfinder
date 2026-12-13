import 'dart:convert';

import 'package:test/test.dart';
import 'package:wayfinder/knowledge.dart';
import 'package:wayfinder/src/knowledge/manifest.dart';

import 'reader_test.dart' show fixture;

void main() {
  test('inventory addresses include bundle scope and must be unique', () {
    final original = fixture();
    final projectFile = KnowledgeCapturedFile(path: 'a.md', bytes: [1]);
    KnowledgeCapture capture(List<KnowledgeCapturedFile> files) =>
        KnowledgeCapture(files: files, bundles: original.bundles);
    expect(capture([projectFile, ...original.files]).files, hasLength(3));
    expect(() => capture([projectFile]), throwsArgumentError);
    expect(
      () => capture([...original.files, original.files.first]),
      throwsArgumentError,
    );
    expect(
      () => capture([
        ...original.files,
        KnowledgeCapturedFile(bundle: 'missing', path: 'a.md', bytes: [1]),
      ]),
      throwsArgumentError,
    );
  });

  test('manifest ignores enumeration order and covers inventory bytes', () {
    final original = fixture();
    final reordered = KnowledgeCapture(
      files: original.files.reversed,
      bundles: original.bundles,
    );
    final fingerprints = [
      for (final capture in [original, reordered, fixture('changed')])
        knowledgeManifestFingerprint(
          files: capture.files,
          bundles: [for (final b in capture.bundles) (b.id, b.summary.path)],
        ),
    ];
    expect(fingerprints[1], fingerprints[0]);
    expect(fingerprints[2], isNot(fingerprints[0]));
  });

  test(
    'uncaptured identity ignores failure wording but detects metadata changes',
    () {
      KnowledgeCapture capture(DateTime time, String message) =>
          KnowledgeCapture(
            files: [
              KnowledgeCapturedFile.metadata(
                path: 'asset.bin',
                sizeBytes: 8,
                modifiedAt: time,
                code: KnowledgeFailureCode.unavailable,
                reason: message,
              ),
            ],
            bundles: [],
          );
      final time = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      final first = capture(time, 'first wording');
      expect(capture(time, 'other wording').revision, first.revision);

      expect(
        capture(time.add(const Duration(seconds: 1)), 'first wording').revision,
        isNot(first.revision),
      );
    },
  );

  test('uncaptured identity uses instants across local and UTC times', () {
    KnowledgeCapture capture(DateTime time) => KnowledgeCapture(
      files: [
        KnowledgeCapturedFile.metadata(
          path: 'asset.bin',
          sizeBytes: 8,
          modifiedAt: time,
          code: KnowledgeFailureCode.unavailable,
          reason: 'omitted',
        ),
      ],
      bundles: [],
    );
    final local = DateTime.fromMillisecondsSinceEpoch(1700000000000);
    expect(capture(local).revision, capture(local.toUtc()).revision);
  });

  test('raw reads preserve malformed UTF-8 and Markdown bytes', () async {
    for (final bytes in [
      [255],
      utf8.encode('---\ntype: [\n---\n'),
    ]) {
      final base = fixture();
      final project = MemoryKnowledgeProject(
        id: 'p',
        capture: KnowledgeCapture(
          files: [
            KnowledgeCapturedFile(bundle: 'docs', path: 'a.md', bytes: bytes),
          ],
          bundles: base.bundles,
        ),
      );
      final snapshot = await project.refresh();
      final source = await snapshot.read(snapshot.files.single.handle);
      expect(source.bytes, bytes);
      expect(() => source.bytes[0] = 0, throwsUnsupportedError);
      expect(() => snapshot.files.clear(), throwsUnsupportedError);
      await project.close();
    }
  });
}
