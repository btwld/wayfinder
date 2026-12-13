import 'dart:convert';

/// Computes an unambiguous storage key for one chunk/source/model embedding.
String embeddingIdentityKey({
  required String chunkId,
  required String source,
  required String modelName,
}) => jsonEncode(<String>[chunkId, source, modelName]);

/// Key for an input hash within a chunk. JSON arrays cannot collide with
/// legacy model-only keys ending in `:okf-context-v2` or `:okf-body-v1`.
String embeddingInputKey(String source, String modelName) =>
    jsonEncode([source, modelName]);
