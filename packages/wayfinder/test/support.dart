import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/wayfinder.dart';

/// One severity/id/path line per profile finding, in report order.
List<String> findingSummary(Map<String, Object?> profile) =>
    (profile['findings']! as List<Object?>).map((value) {
      final finding = value! as Map<String, Object?>;
      final location = finding['location']! as Map<String, Object?>;
      return '${finding['severity']} ${finding['id']} ${location['path']}';
    }).toList();

// Fixture paths use `/` on every platform: a configured fixture's config path
// is reported as supplied, so goldens must not depend on the host separator.
String fixture(String name) => p.posix.join('test', 'fixtures', name);

String fixtureBundle(String path) =>
    File(p.posix.join(path, 'wayfinder.json')).existsSync()
    ? p.posix.join(path, 'knowledge')
    : path;

final ProfilePackage bitwild = ProfilePackage.parse(
  File(
    p.join('..', '..', 'profiles', 'bitwild', 'wayfinder-profile.json'),
  ).readAsStringSync(),
);

Future<ProfileValidationResult> validateFixture(
  String path, {
  bool discoverConfig = false,
  bool fix = false,
  List<ProfilePackage> children = const [],
  ProfileValidator validator = const ProfileValidator(),
}) async {
  final config = p.posix.join(path, 'wayfinder.json');
  var bundle = fixtureBundle(path);
  if (!discoverConfig && !File(config).existsSync()) {
    // Inside the checkout, an unconfigured bundle would discover any
    // wayfinder.json above it, so it is validated from a copy outside.
    final copy = await _copyDirectory(bundle);
    addTearDown(() => copy.delete(recursive: true));
    bundle = copy.path;
  }
  return validator.validate(
    bundle,
    await selectFixture(
      bundle,
      configPath: discoverConfig || !File(config).existsSync() ? null : config,
      children: children,
    ),
    fix: fix,
  );
}

Future<ProfileSelection> selectFixture(
  String bundle, {
  String? configPath,
  List<ProfilePackage> children = const [],
}) async {
  final BoundBundle bound;
  try {
    bound = await WayfinderProjectConfig.bind(bundle, configPath: configPath);
  } on BundleBindingException catch (error) {
    return UnselectedProfile([error.diagnostic]);
  }
  try {
    return SelectedProfile(
      EffectiveProfile.compose([
        bitwild,
        ...children,
      ], project: bound.binding.project),
      config: bound.config,
    );
  } on ProfileCompositionException catch (error) {
    final failure = compositionFailure(bound.binding.id, error);
    return UnselectedProfile([
      EngineDiagnostic(failure.code, failure.message, location: bound.config),
    ]);
  }
}

String packageJson({
  String id = 'probe',
  String release = '1.0',
  List<Object?> rules = const [],
  Map<String, Object?> extra = const {},
}) => jsonEncode({
  'format': 3,
  'id': id,
  'release': release,
  'implements': {'id': 'okf', 'release': '0.2'},
  ...extra,
  'rules': rules,
});

Map<String, Object?> ruleJson(
  String id, {
  required String subject,
  required Object schema,
  required List<Object?> valid,
  required List<Object?> invalid,
  String severity = 'error',
  String message = 'm',
  Map<String, Object?> check = const {},
}) => {
  'id': id,
  'category': 'structure',
  'severity': severity,
  'status': 'stable',
  'description': message,
  'message': message,
  'check': {'subject': subject, 'schema': schema, ...check},
  'tests': {'valid': valid, 'invalid': invalid},
};

/// Use the same folder layout for the independent and Bitwild goldens.
/// Each test supplies its own rules and expectations.
Future<({Directory project, String bundle})> siblingDirectoryFixture() async {
  final project = await copyFixture('configured-project');
  addTearDown(() => project.delete(recursive: true));
  final bundle = p.join(project.path, 'knowledge');
  final template = await File(p.join(bundle, 'sample.md')).readAsString();
  Future<void> write(String path, String content) async {
    final file = File(p.joinAll([bundle, ...p.posix.split(path)]));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  // Include root and nested siblings, plus near-prefix controls.
  for (final stem in [
    'billing',
    'interactions',
    'interactions/dailies',
    'references',
    'references/vendor',
    'references.vendor',
    'references-extra',
    'department/references',
  ]) {
    await write('$stem.md', template);
    await write('$stem/note.md', template);
  }
  await write('asset.md', template);
  await write('asset/original.bin', 'An asset also makes a directory visible.');
  await write('empty.md', template);
  await Directory(p.join(bundle, 'empty')).create();
  return (project: project, bundle: bundle);
}

Future<Directory> copyFixture(String name) => _copyDirectory(fixture(name));

Future<Directory> _copyDirectory(String path) async {
  final source = Directory(path);
  final destination = await Directory.systemTemp.createTemp('okfp-fixture-');
  await for (final entity in source.list(recursive: true)) {
    if (entity is! File) continue;
    final relative = p.relative(entity.path, from: source.path);
    final copy = File(p.join(destination.path, relative));
    await copy.parent.create(recursive: true);
    await entity.copy(copy.path);
  }
  return destination;
}
