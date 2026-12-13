import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Copies the repository's Bitwild package into [repository] at
/// `profiles/bitwild`, as a Profile source repository holds it.
Future<void> copyBitwildPackage(String repository) async {
  final package = Directory(p.join('..', '..', 'profiles', 'bitwild'));
  await for (final entity in package.list(recursive: true)) {
    if (entity is! File) continue;
    final target = File(
      p.join(
        repository,
        'profiles',
        'bitwild',
        p.relative(entity.path, from: package.path),
      ),
    );
    await target.parent.create(recursive: true);
    await entity.copy(target.path);
  }
}

/// Runs `git` in [directory] for a fixture and returns its trimmed stdout.
Future<String> fixtureGit(String directory, List<String> arguments) async {
  final result = await Process.run(
    'git',
    arguments,
    workingDirectory: directory,
  );
  if (result.exitCode != 0) {
    throw StateError('git ${arguments.join(' ')} failed: ${result.stderr}');
  }
  return result.stdout.toString().trim();
}

/// Make one loose object unavailable to Git in a disposable fixture.
/// Windows refuses to delete read-only objects. Moving the directory entry
/// leaves the bytes and attributes of any hard-linked source object alone.
Future<void> hideFixtureGitObject(
  Directory temp,
  String gitDirectory,
  String hash,
) async {
  final object = File(
    p.join(gitDirectory, 'objects', hash.substring(0, 2), hash.substring(2)),
  );
  if (!p.isWithin(temp.path, object.path)) {
    throw StateError('Expected a Git object inside the fixture');
  }
  await object.rename(p.join(temp.path, hash));
}

/// Snapshot one initialized source per suite. Restore the bytes in fresh
/// directories so tests can independently edit their refs, config and index.
Future<Map<String, List<int>>> bitwildSourceFiles() async {
  final seed = await Directory.systemTemp.createTemp('wayfinder-profile-seed-');
  try {
    final fixture = await bitwildProject(seed);
    return Map.unmodifiable({
      for (final MapEntry(:key, :value) in (await fileSnapshot(
        fixture.source.path,
      )).entries)
        key: List<int>.unmodifiable(value),
    });
  } finally {
    await seed.delete(recursive: true);
  }
}

/// A Git repository holding Bitwild at tag `v2026.3`, and a project whose
/// `knowledge/` bundle binds it, under [temp]. [sourceFiles] optionally restores
/// a suite's immutable [fileSnapshot] of an initialized seed. Every file,
/// including Git objects, refs, config and index, is written independently;
/// project state, locks and resolver caches remain fresh for each fixture.
Future<({Directory source, Directory project, Directory data})> bitwildProject(
  Directory temp, {
  Map<String, List<int>>? sourceFiles,
}) async {
  final source = await Directory(p.join(temp.path, 'source')).create();
  final project = await Directory(p.join(temp.path, 'project')).create();
  await Directory(p.join(project.path, 'knowledge')).create();
  if (sourceFiles == null) {
    await fixtureGit(source.path, ['init', '-q']);
    // Commits in the seed and its copies must not start background jobs
    // that remove objects/maintenance.lock during a byte-for-byte snapshot.
    await fixtureGit(source.path, ['config', 'maintenance.auto', 'false']);
    await fixtureGit(source.path, [
      'config',
      'user.email',
      'test@example.test',
    ]);
    await fixtureGit(source.path, ['config', 'user.name', 'Wayfinder Test']);
    await copyBitwildPackage(source.path);
    await fixtureGit(source.path, ['add', '.']);
    await fixtureGit(source.path, ['commit', '-q', '-m', 'Profile']);
    await fixtureGit(source.path, ['tag', 'v2026.3']);
  } else {
    for (final MapEntry(:key, :value) in sourceFiles.entries) {
      final file = File(p.join(source.path, key));
      await file.parent.create(recursive: true);
      await file.writeAsBytes(value);
    }
  }
  await File(p.join(project.path, 'wayfinder.json')).writeAsString(
    jsonEncode({
      'version': 1,
      'profiles': {
        'bitwild-profile': {
          'source': {
            'git': source.path,
            'ref': 'v2026.3',
            'path': 'profiles/bitwild',
          },
          'applies_to': ['./knowledge'],
        },
      },
    }),
  );
  return (
    source: source,
    project: project,
    data: Directory(p.join(temp.path, 'data')),
  );
}

/// Every file under [root], by its relative path, with its bytes.
Future<Map<String, List<int>>> fileSnapshot(String root) async => {
  await for (final entity in Directory(root).list(recursive: true))
    if (entity is File)
      p.relative(entity.path, from: root): await entity.readAsBytes(),
};

/// Binds the committed Bitwild fixture in a self-hosting checkout.
Future<void> configureSelfHostingProfile(
  Directory root, {
  String git = '.',
  String ref = 'v2026.3',
}) async {
  await Directory(p.join(root.path, 'knowledge')).create(recursive: true);
  await File(p.join(root.path, 'wayfinder.json')).writeAsString(
    jsonEncode({
      'version': 1,
      'profiles': {
        'bitwild-profile': {
          'source': {'git': git, 'ref': ref, 'path': 'profiles/bitwild'},
          'applies_to': ['./knowledge'],
        },
      },
    }),
  );
}
