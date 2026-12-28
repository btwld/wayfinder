import 'dart:convert';

import 'package:ack/ack.dart';

import 'generated/published_schemas.g.dart';

typedef _FormatImporter =
    AckSchema<Object, Object> Function(Object document, {bool assertFormats});

/// Import published and rule schemas with the same date-time checks.
/// Ack 1 asserts formats by default. Ack 2 requires an explicit opt-in.
AckSchema<Object, Object> importWithFormats(Map<String, Object?> document) {
  const AckSchema<Object, Object> Function(Object) load = Ack.fromJsonSchema;
  if (load is _FormatImporter) return load(document, assertFormats: true);
  return load(document);
}

final _configuration = PublishedSchema(wayfinderConfigurationSchema);
final _package = PublishedSchema(wayfinderProfileSchema);

String? configurationSchemaViolation(Object? configuration) {
  final violation = _configuration.violation(configuration);
  if (violation == null) return null;
  final at = violation.at;
  final where = at.isEmpty
      ? 'the root'
      : at.map((s) => '/${_escape(s)}').join();
  return 'is invalid at $where: ${violation.reason}';
}

/// Why [package], a decoded `wayfinder-profile.json`, does not match
/// `docs/schemas/wayfinder-profile.schema.json`, or null when it does.
({String where, String reason})? profilePackageSchemaViolation(
  Object? package,
) {
  final violation = _package.violation(package);
  if (violation == null) return null;
  return (
    where: _packagePath([...violation.at, ?violation.property]),
    reason: violation.reason,
  );
}

typedef PublishedSchemaViolation = ({
  List<String> at,
  String? property,
  String reason,
});

/// One embedded published schema: its decoded document, which supplies the
/// expected values and descriptions Ack's errors locate but do not carry,
/// and the Ack schema imported from it once.
final class PublishedSchema {
  PublishedSchema(String source)
    : _document = jsonDecode(source) as Map<String, Object?>;

  final Map<String, Object?> _document;
  late final _schema = importWithFormats(_document);

  PublishedSchemaViolation? violation(Object? value) {
    final result = _schema.safeParse(value);
    if (result.isOk) return null;
    return switch (result.getError()) {
      final JsonSchemaValidationError error => _keywordViolation(error),
      // Ack checks a root null before any keyword.
      SchemaConstraintsError() => (
        at: const [],
        property: null,
        reason: 'must not be null',
      ),
      // jsonDecode yields JSON except for numbers too large for a double.
      SchemaValidationError() => (
        at: const [],
        property: null,
        reason: 'must contain only finite numbers',
      ),
      final error => (at: const [], property: null, reason: error.message),
    };
  }

  PublishedSchemaViolation _keywordViolation(JsonSchemaValidationError error) {
    final schemaLocation = _tokens(
      Uri.decodeComponent(error.pointer.substring(1)),
    );
    final evaluationPath = _tokens(error.keywordLocation);
    final path = _instancePath(error.context);
    final owner = path.isEmpty
        ? const <String>[]
        : path.sublist(0, path.length - 1);
    if (_keywordTokens(evaluationPath).contains('propertyNames')) {
      return (
        at: owner,
        property: path.last,
        reason: 'has invalid property name ${jsonEncode(path.last)}',
      );
    }
    return switch (error.keyword) {
      'required' => (
        at: owner,
        property: path.last,
        reason: 'is missing required property ${path.last}',
      ),
      ''
          when _keywordTokens(evaluationPath).lastOrNull ==
              'additionalProperties' =>
        (
          at: owner,
          property: path.last,
          reason: 'has unknown property ${path.last}',
        ),
      final keyword => (
        at: path,
        property: null,
        reason: _reason(
          keyword,
          _at(schemaLocation),
          () => _nearestDescription(schemaLocation),
        ),
      ),
    };
  }

  // SchemaContext.path drops empty segments, so an empty member key would
  // vanish from it.
  static List<String> _instancePath(SchemaContext context) => [
    for (var at = context; at.parent != null; at = at.parent!)
      at.pathSegment ?? at.name,
  ].reversed.toList();

  String? _nearestDescription(List<String> schemaLocation) => switch ((
    _at(schemaLocation.sublist(0, schemaLocation.length - 1)),
    schemaLocation.first == r'$defs'
        ? _at(schemaLocation.take(2).toList())
        : null,
  )) {
    ({'description': final String own}, _) => own,
    (_, {'description': final String def}) => def,
    _ => null,
  };

  Object? _at(List<String> pointer) {
    Object? node = _document;
    for (final token in pointer) {
      node = switch (node) {
        final Map<String, Object?> map => map[token],
        final List<Object?> list => list.elementAtOrNull(
          int.tryParse(token) ?? -1,
        ),
        _ => null,
      };
    }
    return node;
  }

  static const _keywordsFollowedByNameOrIndex = {
    'properties',
    r'$defs',
    'allOf',
    'anyOf',
    'oneOf',
  };

  static Iterable<String> _keywordTokens(List<String> pointer) sync* {
    var skipNext = false;
    for (final token in pointer) {
      if (skipNext) {
        skipNext = false;
        continue;
      }
      yield token;
      skipNext = _keywordsFollowedByNameOrIndex.contains(token);
    }
  }
}

String _reason(
  String keyword,
  Object? keywordValue,
  String? Function() description,
) => switch ((keyword, keywordValue)) {
  ('type', final String type) => 'must be ${_typeNoun(type)}',
  ('type', final List<Object?> types) =>
    'must be ${types.cast<String>().map(_typeNoun).join(' or ')}',
  ('const', _) => 'must be ${jsonEncode(keywordValue)}',
  ('enum', final List<Object?> values) =>
    'must be one of ${values.map((v) => v is String ? v : jsonEncode(v)).join(', ')}',
  ('minLength', 1) => 'must be a non-empty string',
  ('minLength', _) => 'must have at least $keywordValue characters',
  ('maxLength', _) => 'must have at most $keywordValue characters',
  ('minProperties', 1) => 'must not be empty',
  ('minProperties', _) => 'must have at least $keywordValue properties',
  ('minItems', 1) => 'must not be empty',
  ('minItems', _) => 'must have at least $keywordValue items',
  ('pattern', _) => switch (description()) {
    final text? => 'must be $text',
    null => 'must match pattern $keywordValue',
  },
  (
    'anyOf',
    [{'required': [final String first]}, {'required': [final String second]}],
  ) =>
    'must have $first or $second',
  ('oneOf', _) => 'must match exactly one of its allowed shapes',
  _ => 'fails ${keyword.isEmpty ? 'false' : keyword}',
};

List<String> _tokens(String pointer) => [
  for (final token in pointer.split('/').skip(1))
    token.replaceAll('~1', '/').replaceAll('~0', '~'),
];

String _escape(String token) =>
    token.replaceAll('~', '~0').replaceAll('/', '~1');

String _packagePath(List<String> segments) {
  if (segments.isEmpty) return 'package';
  final where = StringBuffer();
  for (final segment in segments) {
    if (int.tryParse(segment) != null) {
      where.write('[$segment]');
    } else {
      where.write(where.isEmpty ? segment : '.$segment');
    }
  }
  return '$where';
}

String _typeNoun(String type) => switch (type) {
  'null' => 'null',
  'object' || 'array' || 'integer' => 'an $type',
  _ => 'a $type',
};
