import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:path/path.dart' as p;
import 'package:wayfinder_embeddings/wayfinder_embeddings.dart';

// Ask the asset staged by Dart, independently of llamadart's fallback lookup.
@Native<Size Function()>(
  assetId: 'package:llamadart/ggml',
  symbol: 'ggml_backend_dev_count',
)
external int _assetDevices();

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
  try {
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
  } finally {
    // Defer all lookups until after inference so they cannot affect loading.
    _reportDevices('Dart asset', _assetDevices);
    final path = p.join(modules, 'ggml.dll');
    if (File(path).existsSync()) {
      _reportDevices(
        path,
        () => DynamicLibrary.open(path)
            .lookupFunction<Size Function(), int Function()>(
              'ggml_backend_dev_count',
            )(),
      );
    }
  }
}

// A missing symbol must not mask the model exception or the other count.
void _reportDevices(String source, int Function() count) {
  try {
    stdout.writeln('Devices in $source: ${count()}');
  } catch (error) {
    stderr.writeln('Cannot inspect $source: $error');
  }
}
