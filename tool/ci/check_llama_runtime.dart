import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:wayfinder_embeddings/wayfinder_embeddings.dart';

/// Diagnose the pinned split Windows runtime in a fresh Dart process.
/// Call only after the source tests fail. This does not replace the tests.
Future<void> main() async {
  final modules = Platform.environment['LLAMADART_BACKEND_MODULE_DIR']!;
  stdout.writeln('Dart ${Platform.version} modules=$modules');
  stdout.writeln(
    'Runtime $wayfinderLlamaCppRuntime model ${localEmbeddingModel.sha256}',
  );
  await LlamaLogging.configure(
    level: LlamaLogLevel.warn,
    nativeLevel: LlamaLogLevel.info,
    handler: (record) => stderr.writeln(record.message.trimRight()),
  );
  final embedder = await LlamaEmbedder.open();
  try {
    final vector = await embedder.generateQueryVector(
      'How do I validate a bundle?',
    );
    if (vector.length != embedder.dimension ||
        !vector.every((value) => value.isFinite) ||
        !vector.any((value) => value != 0)) {
      throw StateError('Invalid query embedding.');
    }
    stdout.writeln('Verified inference with ${vector.length} dimensions.');
  } finally {
    await embedder.dispose();
  }
}
