import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/project.dart';
import 'package:wayfinder/src/project/profile_cache.dart'
    show ProfileMirrorCache;
import 'package:wayfinder/wayfinder.dart' show SelectedProfile;

import 'support.dart';

void main() {
  late Directory temp;
  late Directory source;
  late Directory project;
  late Directory data;
  late WayfinderProfileResolver resolver;

  late Map<String, List<int>> sourceFiles;
  setUpAll(() async {
    sourceFiles = await bitwildSourceFiles();
  });

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('wayfinder-mirror-prune-');
    (:source, :project, :data) = await bitwildProject(
      temp,
      sourceFiles: sourceFiles,
    );
    resolver = WayfinderProfileResolver(dataDirectory: data);
  });

  tearDown(() => temp.delete(recursive: true));

  String key(String location) =>
      sha256.convert(utf8.encode(location)).toString();
  Directory mirror([String? location]) =>
      Directory(p.join(data.path, 'profiles', key(location ?? source.path)));
  File metadata(Directory root) => File('${root.path}.metadata.json');

  Future<void> age(Directory root) async {
    final file = metadata(root);
    final value = jsonDecode(await file.readAsString()) as Map<String, Object?>;
    value['last_used'] = DateTime.now()
        .subtract(const Duration(days: 31))
        .toUtc()
        .toIso8601String();
    await file.writeAsString(jsonEncode(value));
  }

  Future<Directory> legacy(String location) async {
    final root = mirror(location);
    await root.create(recursive: true);
    await fixtureGit(root.path, ['init', '--bare', '-q']);
    await fixtureGit(root.path, ['config', 'remote.origin.url', location]);
    return root;
  }

  test('resolution succeeds when usage metadata is unwritable', () async {
    await Directory(metadata(mirror()).path).create(recursive: true);
    final result = await resolver.resolve(project.path);
    expect(result.packages, isNotEmpty);
    expect(
      await resolver.select(p.join(project.path, 'knowledge')),
      isA<SelectedProfile>(),
    );
    // Explicit pruning still reports the metadata error.
    expect((await resolver.pruneMirrors()).errors, hasLength(1));
  });

  test('usage metadata failure preserves the action exception', () async {
    await resolver.resolve(project.path);
    await metadata(mirror()).delete();
    await Directory(metadata(mirror()).path).create();
    final failure = StateError('package read failed');
    final failing = WayfinderProfileResolver(
      dataDirectory: data,
      git: (arguments, {workingDirectory, cancel}) async {
        if (arguments.first == 'show') throw failure;
        return runGit(
          arguments,
          workingDirectory: workingDirectory,
          cancel: cancel,
        );
      },
    );
    await expectLater(failing.plan(project.path), throwsA(same(failure)));
  });

  test(
    'a failed mirror read preserves deletion evidence and last use',
    () async {
      await resolver.resolve(project.path);
      await age(mirror());
      final record = jsonDecode(await metadata(mirror()).readAsString()) as Map;
      record['deleting'] = 'unused';
      await metadata(mirror()).writeAsString(jsonEncode(record));
      final before = await metadata(mirror()).readAsString();
      await File(p.join(mirror().path, 'config')).delete();
      final failure = StateError('package read failed');
      final failing = WayfinderProfileResolver(
        dataDirectory: data,
        git: (arguments, {workingDirectory, cancel}) async {
          if (arguments.first == 'show') throw failure;
          return runGit(
            arguments,
            workingDirectory: workingDirectory,
            cancel: cancel,
          );
        },
      );
      await expectLater(failing.plan(project.path), throwsA(same(failure)));
      expect(await metadata(mirror()).readAsString(), before);
      expect(
        (await resolver.pruneMirrors()).removed.single.path,
        mirror().path,
      );
    },
  );

  test(
    'a successful mirror read preserves an existing deletion marker',
    () async {
      await resolver.resolve(project.path);
      await age(mirror());
      final record = jsonDecode(await metadata(mirror()).readAsString()) as Map;
      record['deleting'] = 'unused';
      await metadata(mirror()).writeAsString(jsonEncode(record));
      await resolver.plan(project.path);
      final updated =
          jsonDecode(await metadata(mirror()).readAsString()) as Map;
      expect(updated['last_used'], isNot(record['last_used']));
      expect(updated['deleting'], 'unused');
      final preview = await resolver.pruneMirrors(dryRun: true);
      expect(preview.candidates.single.pendingDeletion, isTrue);
      expect(
        preview.candidates.single.lastUsed?.toIso8601String(),
        updated['last_used'],
      );
      expect(
        (await resolver.pruneMirrors()).removed.single.path,
        mirror().path,
      );
    },
  );

  test('restoration succeeds when usage metadata is unwritable', () async {
    await resolver.resolve(project.path);
    await metadata(mirror()).delete();
    await Directory(metadata(mirror()).path).create();
    await Directory(
      p.join(data.path, 'profiles', 'packages'),
    ).delete(recursive: true);
    expect(
      await resolver.restoreCachedPackages(p.join(project.path, 'knowledge')),
      1,
    );
    expect(
      await resolver.select(p.join(project.path, 'knowledge')),
      isA<SelectedProfile>(),
    );
  });

  for (final operation in ['record', 'forget']) {
    test(
      '$operation staging metadata failure preserves clone exception',
      () async {
        final overrides = _FailingStagingMetadata()
          ..fail = operation == 'record';
        final failure = StateError('clone failed');
        var cloned = false;
        final cloning = WayfinderProfileResolver(
          dataDirectory: data,
          git: (arguments, {workingDirectory, cancel}) async {
            if (arguments.first == 'clone') {
              cloned = true;
              overrides.fail = true;
              throw failure;
            }
            return runGit(
              arguments,
              workingDirectory: workingDirectory,
              cancel: cancel,
            );
          },
        );
        await IOOverrides.runWithIOOverrides(
          () => expectLater(
            cloning.resolve(project.path),
            throwsA(same(failure)),
          ),
          overrides,
        );
        expect(cloned, isTrue);
        expect(overrides.failures, greaterThan(0));
      },
    );

    // Calls the cache directly: a whole resolution inside IOOverrides stalls
    // package parsing on Dart 3.11.
    test('$operation staging metadata failure completes normally', () async {
      final cache = ProfileMirrorCache(data, runGit);
      final staging = Directory(
        p.join(data.path, 'profiles', '${'0' * 64}.tmp-1-2'),
      );
      final overrides = _FailingStagingMetadata()..fail = true;
      await IOOverrides.runWithIOOverrides(
        () => operation == 'record'
            ? cache.recordTemporary(staging)
            : cache.forgetTemporary(staging),
        overrides,
      );
      expect(overrides.failures, greaterThan(0));
    });
  }

  test('preview preserves the only offline copy of a locked skill', () async {
    // The retained copy predates a local revision used by this project.
    final retained = Directory(p.join(temp.path, 'retained'));
    await fixtureGit(temp.path, [
      'clone',
      '--bare',
      '--no-local',
      source.path,
      retained.path,
    ]);
    final skill = File(p.join(source.path, 'profiles/bitwild/skill/SKILL.md'));
    await skill.writeAsString('\nLocal revision.\n', mode: FileMode.append);
    final expected = await skill.readAsBytes();
    await fixtureGit(source.path, ['commit', '-qam', 'Local skill']);
    await fixtureGit(source.path, ['tag', '-f', 'v2026.3']);
    final resolution = await resolver.resolve(project.path);
    final pin = resolution.packages.values.single.commit;
    final lock = File(p.join(project.path, 'wayfinder.lock'));
    final locked = await lock.readAsBytes();

    // Refresh the mirror against the retained copy. The visible refs match,
    // but only the mirror still has the locked commit.
    await source.delete(recursive: true);
    await retained.rename(source.path);
    await fixtureGit(mirror().path, [
      '-c',
      'gc.auto=0',
      '-c',
      'maintenance.auto=false',
      'remote',
      'update',
      '--prune',
      'origin',
    ]);
    const refs = ['show-ref', '--head'];
    expect(
      await fixtureGit(mirror().path, refs),
      await fixtureGit(source.path, refs),
    );
    Future<bool> hasPin(Directory repository) async =>
        (await Process.run('git', [
          'cat-file',
          '-e',
          '$pin^{commit}',
        ], workingDirectory: repository.path)).exitCode ==
        0;
    expect(await hasPin(source), isFalse);
    expect(await hasPin(mirror()), isTrue);

    final installed = [
      for (final root in ['.agents', '.claude'])
        File(
          p.join(project.path, root, 'skills', 'bitwild-profile', 'SKILL.md'),
        ),
    ];
    Future<ProfileResolutionPlan> reinstall() async {
      for (final file in installed) {
        await file.parent.delete(recursive: true);
      }
      return resolver.plan(
        project.path,
        lockedOnly: true,
        allowFetch: (_) => false,
      );
    }

    await age(mirror());
    for (final reason in [
      ProfileMirrorPruneReason.unused,
      ProfileMirrorPruneReason.missingSource,
    ]) {
      if (reason == ProfileMirrorPruneReason.missingSource) {
        await source.delete(recursive: true);
      }
      final preview = await resolver.pruneMirrors(dryRun: true);
      expect(preview.errors, isEmpty);
      expect(preview.removed, isEmpty);
      expect(preview.candidates.single.reason, reason);
      expect(preview.candidates.single.locked, isTrue);
      expect(preview.candidates.single.pendingDeletion, isFalse);
      expect(preview.candidates.single.estimatedLogicalBytes, greaterThan(0));
      final plan = await reinstall();
      expect(plan.fetches, isEmpty);
      await resolver.apply(plan);
      for (final file in installed) {
        expect(await file.readAsBytes(), expected);
      }
      expect(await lock.readAsBytes(), locked);
    }

    // Explicit eviction leaves package selection usable but loses the skill.
    expect((await resolver.pruneMirrors()).removed.single.path, mirror().path);
    await expectLater(
      reinstall(),
      throwsA(isA<ProfileFetchRequiredException>()),
    );
    expect(
      await resolver.select(p.join(project.path, 'knowledge')),
      isA<SelectedProfile>(),
    );
    expect(await lock.readAsBytes(), locked);
  });

  test('missing local sources make mirrors eligible', () async {
    await resolver.resolve(project.path);
    await source.delete(recursive: true);
    final result = await resolver.pruneMirrors();
    expect(result.removed.map((entry) => entry.path), [mirror().path]);
    expect(
      result.removed.single.reason,
      ProfileMirrorPruneReason.missingSource,
    );
    expect(result.errors, isEmpty);
    expect(await mirror().exists(), isFalse);
    // Keep the sibling lock inode for planners which already opened it.
    expect(await File('${mirror().path}.lock').exists(), isTrue);
    expect(await metadata(mirror()).exists(), isFalse);
    // The package snapshot still supports ordinary offline selection.
    expect(
      await resolver.select(p.join(project.path, 'knowledge')),
      isA<SelectedProfile>(),
    );
  });

  test('held mirrors and newly used mirrors survive prune', () async {
    await resolver.resolve(project.path);
    await age(mirror());
    final held = await WayfinderFileLock.exclusive(
      File('${mirror().path}.lock'),
    );
    try {
      final result = await resolver.pruneMirrors();
      expect(result.busy, [mirror().path]);
      expect(result.removed, isEmpty);
    } finally {
      await held.release();
    }
    await resolver.plan(project.path);
    expect((await resolver.pruneMirrors()).removed, isEmpty);
    await age(mirror());
    expect(
      (await resolver.pruneMirrors(
        unusedFor: const Duration(days: 60),
      )).removed,
      isEmpty,
    );
    expect((await resolver.pruneMirrors()).removed, hasLength(1));
  });

  test('preview checks localhost file URIs as local paths on POSIX', () async {
    final path = p.join(temp.path, 'local source');
    final location = Uri.file(path).replace(host: 'localhost').toString();
    final root = await legacy(location);
    final missing = await resolver.pruneMirrors(dryRun: true);
    expect(missing.errors, isEmpty);
    expect(missing.candidates.single.path, root.path);
    expect(
      missing.candidates.single.reason,
      ProfileMirrorPruneReason.missingSource,
    );

    // Recognizing localhost for preview must not expand deletion eligibility.
    final collection = await resolver.pruneMirrors();
    expect(collection.removed, isEmpty);
    expect(collection.candidates, isEmpty);
    expect(collection.errors.single.path, root.path);
    expect(await root.exists(), isTrue);
    expect(await metadata(root).exists(), isFalse);

    await Directory(path).create();
    final restored = await resolver.pruneMirrors(dryRun: true);
    expect(restored.errors, isEmpty);
    expect(restored.candidates, isEmpty);
  }, skip: Platform.isWindows);

  test('an unsupported file URI does not abort or mutate a preview', () async {
    final broken = await legacy('file:///project?private');
    final healthy = await legacy(p.join(temp.path, 'gone'));
    final before = await fileSnapshot(data.path);
    final times = await _modifiedTimes(data);

    final result = await resolver.pruneMirrors(dryRun: true);

    expect(result.errors.single.path, broken.path);
    expect(result.errors.single.message, isNot(contains('private')));
    expect(result.candidates.single.path, healthy.path);
    expect(result.removed, isEmpty);
    expect(await fileSnapshot(data.path), before);
    expect(await _modifiedTimes(data), times);
  });

  test('legacy remote mirrors receive an observation grace period', () async {
    final root = await legacy('https://example.test/profiles.git');
    final first = await resolver.pruneMirrors();
    expect(first.removed, isEmpty);
    final value = jsonDecode(await metadata(root).readAsString()) as Map;
    expect(value['version'], 1);
    expect(value['last_used'], isNull);
    expect(value['observed_at'], isA<String>());
    value['observed_at'] = DateTime.now()
        .subtract(const Duration(days: 31))
        .toUtc()
        .toIso8601String();
    await metadata(root).writeAsString(jsonEncode(value));
    final second = await resolver.pruneMirrors();
    expect(second.removed.single.path, root.path);
    expect(second.removed.single.reason, ProfileMirrorPruneReason.unused);
  });

  test('a legacy missing source is eligible without a grace period', () async {
    final root = await legacy(p.join(temp.path, 'removed-source'));
    expect((await resolver.pruneMirrors()).removed.single.path, root.path);
  });

  test(
    'a missing source parent leaves the mirror to the unused rule',
    () async {
      final root = await legacy(p.join(temp.path, 'unmounted', 'source'));
      final first = await resolver.pruneMirrors();
      expect(first.candidates, isEmpty);
      expect(first.errors, isEmpty);
      expect(await root.exists(), isTrue);
      await age(root);
      final second = await resolver.pruneMirrors();
      expect(second.removed.single.path, root.path);
      expect(second.removed.single.reason, ProfileMirrorPruneReason.unused);
    },
  );

  test(
    'a removed source worktree is eligible while its repository survives',
    () async {
      final worktree = Directory(p.join(temp.path, 'source-worktree'));
      await fixtureGit(source.path, [
        'worktree',
        'add',
        '--detach',
        worktree.path,
        'v2026.3',
      ]);
      final config = File(p.join(project.path, 'wayfinder.json'));
      await config.writeAsString(
        (await config.readAsString()).replaceAll(source.path, worktree.path),
      );
      await resolver.resolve(project.path);
      await fixtureGit(source.path, ['worktree', 'remove', worktree.path]);
      final result = await resolver.pruneMirrors();
      expect(result.removed.single.path, mirror(worktree.path).path);
      expect(
        result.removed.single.reason,
        ProfileMirrorPruneReason.missingSource,
      );
      expect(await source.exists(), isTrue);
    },
  );

  test('legacy inspection never discovers an enclosing repository', () async {
    final origin = p.join(temp.path, 'gone');
    await fixtureGit(source.path, ['config', 'remote.origin.url', origin]);
    final nestedData = Directory(p.join(source.path, 'cache'));
    final unknown = await Directory(
      p.join(nestedData.path, 'profiles', key(origin)),
    ).create(recursive: true);
    await File(p.join(unknown.path, 'keep')).writeAsString('keep');
    final nested = WayfinderProfileResolver(dataDirectory: nestedData);
    final result = await nested.pruneMirrors();
    expect(result.removed, isEmpty);
    expect(result.errors, hasLength(1));
    expect(await unknown.exists(), isTrue);
  });

  test('legacy inspection never follows a linked Git config', () async {
    final root = await legacy(p.join(temp.path, 'gone'));
    final config = File(p.join(root.path, 'config'));
    final outside = await config.rename(p.join(temp.path, 'outside'));
    await Link(config.path).create(outside.path);
    final before = await outside.readAsBytes();
    for (final dryRun in [true, false]) {
      final result = await resolver.pruneMirrors(dryRun: dryRun);
      expect(result.candidates, isEmpty);
      expect(result.errors.single.path, root.path);
      expect(await root.exists(), isTrue);
      expect(await metadata(root).exists(), isFalse);
      expect(await outside.readAsBytes(), before);
    }
  });

  for (final name in ['commondir', 'config.worktree']) {
    test('legacy inspection refuses redirected $name before Git', () async {
      final root = await legacy(p.join(temp.path, 'gone'));
      final path = p.join(root.path, name);
      if (name == 'commondir') {
        await File(path).writeAsString('${source.path}/.git\n');
      } else {
        await Link(path).create(p.join(source.path, '.git', 'config'));
      }
      var called = false;
      final inspecting = WayfinderProfileResolver(
        dataDirectory: data,
        git: (arguments, {workingDirectory, cancel}) {
          called = true;
          fail('unexpected Git lookup');
        },
      );
      for (final dryRun in [true, false]) {
        final result = await inspecting.pruneMirrors(dryRun: dryRun);
        expect(called, isFalse);
        expect(result.candidates, isEmpty);
        expect(result.removed, isEmpty);
        expect(result.errors.single.path, root.path);
        expect(await root.exists(), isTrue);
        expect(await metadata(root).exists(), isFalse);
      }
    });
  }

  test('restore records mirror use; package-only selection does not', () async {
    await resolver.resolve(project.path);
    await age(mirror());
    final before = await metadata(mirror()).readAsString();
    await resolver.select(p.join(project.path, 'knowledge'));
    expect(await metadata(mirror()).readAsString(), before);
    final packages = Directory(p.join(data.path, 'profiles', 'packages'));
    await packages.delete(recursive: true);
    expect(
      await resolver.restoreCachedPackages(p.join(project.path, 'knowledge')),
      1,
    );
    expect(await metadata(mirror()).readAsString(), isNot(before));
    expect((await resolver.pruneMirrors()).removed, isEmpty);
  });

  test('dry-run changes no files or timestamps', () async {
    await resolver.resolve(project.path);
    await age(mirror());
    await legacy('https://example.test/legacy.git');
    // The legacy entry has no sibling lock. Dry-run must not create one.
    final before = await fileSnapshot(data.path);
    final times = await _modifiedTimes(data);
    final result = await resolver.pruneMirrors(dryRun: true);
    expect(result.candidates.map((entry) => entry.path), [mirror().path]);
    expect(result.removed, isEmpty);
    expect(result.errors, isEmpty);
    expect(await fileSnapshot(data.path), before);
    expect(await _modifiedTimes(data), times);
    expect((await resolver.pruneMirrors()).removed.single.path, mirror().path);
  });

  test(
    'dry-run lists a legacy missing source without creating its lock',
    () async {
      final root = await legacy(p.join(temp.path, 'gone'));
      final before = await fileSnapshot(data.path);
      final times = await _modifiedTimes(data);
      final result = await resolver.pruneMirrors(dryRun: true);
      expect(result.candidates.single.path, root.path);
      expect(result.candidates.single.locked, isFalse);
      expect(result.candidates.single.observedAt, isNull);
      expect(result.removed, isEmpty);
      expect(await fileSnapshot(data.path), before);
      expect(await _modifiedTimes(data), times);
      expect(await File('${root.path}.lock').exists(), isFalse);
    },
  );

  test('package snapshots and symlink targets survive prune', () async {
    await resolver.resolve(project.path);
    await age(mirror());
    final packages = Directory(p.join(data.path, 'profiles', 'packages'));
    final snapshots = await fileSnapshot(packages.path);
    final target = await Directory(p.join(temp.path, 'target')).create();
    await File(p.join(target.path, 'keep')).writeAsString('keep');
    await Link(p.join(data.path, 'profiles', 'a' * 64)).create(target.path);
    await Link(p.join(mirror().path, 'linked')).create(target.path);
    final preview = await resolver.pruneMirrors(dryRun: true);
    final regular = mirror()
        .list(recursive: true, followLinks: false)
        .where((e) => e is File);
    final bytes = await regular.fold<int>(
      0,
      (sum, file) => sum + (file as File).lengthSync(),
    );
    expect(preview.candidates.single.estimatedLogicalBytes, bytes);
    final result = await resolver.pruneMirrors();
    expect(result.removed, hasLength(1));
    expect(await fileSnapshot(packages.path), snapshots);
    expect(await File(p.join(target.path, 'keep')).readAsString(), 'keep');
    expect(
      await Link(p.join(data.path, 'profiles', 'a' * 64)).exists(),
      isTrue,
    );
  });

  test(
    'a valid sidecar for another location never authorizes eviction',
    () async {
      await resolver.resolve(project.path);
      await age(mirror());
      final sidecar = metadata(mirror());
      final record = jsonDecode(await sidecar.readAsString()) as Map;
      record['location'] = p.join(temp.path, 'other-source');
      await sidecar.writeAsString(jsonEncode(record));
      final before = await fileSnapshot(data.path);
      for (final dryRun in [true, false]) {
        final result = await resolver.pruneMirrors(dryRun: dryRun);
        expect(result.candidates, isEmpty);
        expect(result.removed, isEmpty);
        expect(result.errors.single.path, mirror().path);
        expect(await fileSnapshot(data.path), before);
      }
    },
  );

  test('unknown metadata and origin lookup errors preserve mirrors', () async {
    await resolver.resolve(project.path);
    await metadata(mirror()).writeAsString('{"version":999}');
    final broken = await Directory(
      p.join(data.path, 'profiles', 'b' * 64),
    ).create();
    final result = await resolver.pruneMirrors(unusedFor: Duration.zero);
    expect(result.removed, isEmpty);
    expect(result.errors, hasLength(2));
    expect(await mirror().exists(), isTrue);
    expect(await broken.exists(), isTrue);
  });

  test(
    'foreign Windows paths are not mistaken for missing local sources',
    () async {
      if (Platform.isWindows) return;
      final root = await legacy(r'C:\removed\source');
      final unc = await legacy(r'\\server\share\source');
      final slashUnc = await legacy('//server/share/source');
      expect((await resolver.pruneMirrors()).removed, isEmpty);
      expect(await root.exists(), isTrue);
      expect(await unc.exists(), isTrue);
      expect(await slashUnc.exists(), isTrue);
    },
  );

  test('collectors in different isolates use the same mirror lock', () async {
    final root = await legacy('https://example.test/concurrent.git');
    final inspecting = Completer<void>();
    final proceed = Completer<void>();
    final first = WayfinderProfileResolver(
      dataDirectory: data,
      git: (arguments, {workingDirectory, cancel}) async {
        inspecting.complete();
        await proceed.future;
        return runGit(
          arguments,
          workingDirectory: workingDirectory,
          cancel: cancel,
        );
      },
    ).pruneMirrors();
    await inspecting.future;
    try {
      final dataPath = data.path;
      final busy = await _busyInOtherIsolate(dataPath);
      expect(busy, [root.path]);
    } finally {
      proceed.complete();
      expect((await first).errors, isEmpty);
    }
  });

  test('only old owned clone staging directories are collected', () async {
    await resolver.resolve(project.path);
    final old = DateTime.now().subtract(const Duration(days: 31)).toUtc();
    Future<Directory> staging(DateTime created, {bool owned = true}) async {
      final root = await Directory(
        '${mirror().path}.tmp-321-${created.microsecondsSinceEpoch}',
      ).create();
      await File(p.join(root.path, 'partial')).writeAsString('partial clone');
      if (owned) {
        await metadata(root).writeAsString(
          jsonEncode({
            'version': 1,
            'mirror': key(source.path),
            'created_at': created.toIso8601String(),
          }),
        );
      }
      return root;
    }

    final owned = await staging(old);
    final unowned = await staging(
      old.subtract(const Duration(seconds: 1)),
      owned: false,
    );
    final recent = await staging(DateTime.now().toUtc());
    final held = await WayfinderFileLock.exclusive(
      File('${mirror().path}.lock'),
    );
    try {
      final result = await resolver.pruneMirrors();
      expect(result.removed, isEmpty);
      expect(result.busy, contains(owned.path));
    } finally {
      await held.release();
    }
    final before = await fileSnapshot(data.path);
    final preview = await resolver.pruneMirrors(dryRun: true);
    expect(preview.candidates.single.path, owned.path);
    expect(preview.candidates.single.createdAt, old);
    expect(
      preview.candidates.single.estimatedLogicalBytes,
      'partial clone'.length,
    );
    expect(await fileSnapshot(data.path), before);
    final result = await resolver.pruneMirrors();
    expect(result.removed.single.path, owned.path);
    expect(
      result.removed.single.reason,
      ProfileMirrorPruneReason.abandonedTemporary,
    );
    expect(await unowned.exists(), isTrue);
    expect(await recent.exists(), isTrue);
  });

  test('metadata and lock symlinks are never followed', () async {
    await resolver.resolve(project.path);
    final target = File(p.join(temp.path, 'keep'));
    await target.writeAsString('keep');
    await metadata(mirror()).delete();
    final metadataLink = Link(metadata(mirror()).path);
    await metadataLink.create(target.path);
    expect((await resolver.pruneMirrors()).errors, hasLength(1));
    await metadataLink.delete();
    final lock = File('${mirror().path}.lock');
    await lock.delete();
    await Link(lock.path).create(target.path);
    expect((await resolver.pruneMirrors()).errors, hasLength(1));
    expect(await target.readAsString(), 'keep');
    expect(await mirror().exists(), isTrue);
  });

  test('a symlinked cache root is not traversed', () async {
    final target = await Directory(p.join(temp.path, 'other-cache')).create();
    await Directory(p.join(target.path, 'c' * 64)).create();
    await data.create();
    await Link(p.join(data.path, 'profiles')).create(target.path);
    final before = await fileSnapshot(target.path);
    final result = await resolver.pruneMirrors();
    expect(result.errors, hasLength(1));
    expect(await fileSnapshot(target.path), before);
  });

  test('source lookup errors are not evidence of disappearance', () async {
    final parent = await Directory(p.join(temp.path, 'inaccessible')).create();
    final root = await legacy(p.join(parent.path, 'source'));
    await Process.run('chmod', ['000', parent.path]);
    try {
      try {
        await parent.list().toList();
        markTestSkipped(
          'This user can list directories without read permission.',
        );
        return;
      } on FileSystemException {
        // The lookup is actually denied for this user.
      }
      final result = await resolver.pruneMirrors();
      expect(result.removed, isEmpty);
      expect(result.errors, hasLength(1));
      expect(await root.exists(), isTrue);
    } finally {
      await Process.run('chmod', ['700', parent.path]);
    }
  }, skip: Platform.isWindows ? 'POSIX permission probe' : false);

  test('file URLs identify missing local sources', () async {
    final root = await legacy(
      Uri.file(p.join(temp.path, 'missing source')).toString(),
    );
    final result = await resolver.pruneMirrors();
    expect(result.removed.single.path, root.path);
    expect(
      result.removed.single.reason,
      ProfileMirrorPruneReason.missingSource,
    );
  });

  test('legacy origins preserve spaces in local source paths', () async {
    final root = await legacy(p.join(temp.path, 'gone source '));
    expect((await resolver.pruneMirrors()).removed.single.path, root.path);
  });

  test(
    'missing caches stay absent and negative retention is refused',
    () async {
      expect((await resolver.pruneMirrors(dryRun: true)).candidates, isEmpty);
      expect((await resolver.pruneMirrors()).removed, isEmpty);
      expect(await data.exists(), isFalse);
      await expectLater(
        resolver.pruneMirrors(unusedFor: const Duration(days: -1)),
        throwsArgumentError,
      );
    },
  );

  test('a plan still applies after its mirror is collected', () async {
    final plan = await resolver.plan(project.path);
    await source.delete(recursive: true);
    expect((await resolver.pruneMirrors()).removed, hasLength(1));
    final result = await resolver.apply(plan);
    expect(result.packages, isNotEmpty);
    expect(
      await resolver.select(p.join(project.path, 'knowledge')),
      isA<SelectedProfile>(),
    );
  });

  test(
    'a partial deletion retries without Git config or stale timestamps',
    () async {
      await resolver.resolve(project.path);
      final record = jsonDecode(await metadata(mirror()).readAsString()) as Map;
      record['deleting'] = 'unused';
      await metadata(mirror()).writeAsString(jsonEncode(record));
      await File(p.join(mirror().path, 'config')).delete();
      final withoutGit = WayfinderProfileResolver(
        dataDirectory: data,
        git: (arguments, {workingDirectory, cancel}) => fail('prune ran Git'),
      );
      expect(
        (await withoutGit.pruneMirrors()).removed.single.path,
        mirror().path,
      );
    },
  );

  test('interrupted deletion records the reason before retry', () async {
    await resolver.resolve(project.path);
    await age(mirror());
    final blocked = await Directory(p.join(mirror().path, 'blocked')).create();
    final child = await File(p.join(blocked.path, 'held')).writeAsString('x');
    try {
      expect((await Process.run('chmod', ['500', blocked.path])).exitCode, 0);
      try {
        await child.delete();
        markTestSkipped('This user deletes files in a read-only directory.');
        return;
      } on FileSystemException {
        // Deletion is actually denied in this fixture.
      }
      final result = await resolver.pruneMirrors();
      expect(result.errors.single.path, mirror().path);
      expect(result.removed, isEmpty);
      final record = jsonDecode(await metadata(mirror()).readAsString()) as Map;
      expect(record['deleting'], 'unused');
    } finally {
      await Process.run('chmod', ['700', blocked.path]);
    }
    final retry = await resolver.pruneMirrors(
      unusedFor: const Duration(days: 60),
    );
    expect(retry.errors, isEmpty);
    expect(retry.removed.single.path, mirror().path);
    expect(await mirror().exists(), isFalse);
  }, skip: Platform.isWindows ? 'chmod is POSIX' : false);

  test('partial deletion remains retryable on Windows', () async {
    await resolver.resolve(project.path);
    await age(mirror());
    final blocked = File(p.join(mirror().path, 'objects', 'held'));
    await blocked.writeAsString('held');
    final handle = await blocked.open();
    try {
      final result = await resolver.pruneMirrors();
      if (Platform.isWindows) {
        expect(result.errors, hasLength(1));
        expect(await metadata(mirror()).exists(), isTrue);
      } else {
        expect(result.removed, hasLength(1));
      }
    } finally {
      await handle.close();
    }
    if (Platform.isWindows) {
      // Git config may already have been deleted; retry uses the retained
      // deletion record rather than trying to rediscover a legacy mirror.
      expect(
        (await resolver.pruneMirrors()).removed.single.path,
        mirror().path,
      );
    }
    expect(await mirror().exists(), isFalse);
  });
}

final class _FailingStagingMetadata extends IOOverrides {
  bool fail = false;
  int failures = 0;

  @override
  File createFile(String path) {
    if (fail && RegExp(r'\.tmp-\d+-\d+\.metadata\.json$').hasMatch(path)) {
      failures++;
      throw FileSystemException('Staging metadata is unwritable', path);
    }
    return super.createFile(path);
  }
}

Future<Map<String, DateTime>> _modifiedTimes(Directory root) async => {
  root.path: (await root.stat()).modified,
  await for (final entity in root.list(recursive: true, followLinks: false))
    entity.path: (await entity.stat()).modified,
};

Future<List<String>> _busyInOtherIsolate(String dataPath) =>
    Isolate.run(() async {
      final result = await WayfinderProfileResolver(
        dataDirectory: Directory(dataPath),
      ).pruneMirrors();
      return result.busy;
    });
