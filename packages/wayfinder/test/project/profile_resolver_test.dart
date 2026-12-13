// The tests edit wayfinder.json and wayfinder.lock as decoded JSON.
// ignore_for_file: avoid_dynamic_calls

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:okf/okf.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/project.dart';
import 'package:wayfinder/src/project/profile_resolver.dart'
    show resolveSourcePackage;
import 'package:wayfinder/wayfinder.dart';

import 'support.dart';

final _bitwild = ProfileId.parse('bitwild-profile');
final _client = ProfileId.parse('client-profile');
final _hostile = ProfileId.parse('hostile-profile');

void main() {
  late Directory temp;
  late Directory source;
  late Directory project;
  late Directory data;

  late Map<String, List<int>> sourceFiles;
  setUpAll(() async {
    sourceFiles = await bitwildSourceFiles();
  });

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('wayfinder-profile-source-');
    (:source, :project, :data) = await bitwildProject(
      temp,
      sourceFiles: sourceFiles,
    );
  });

  tearDown(() => temp.delete(recursive: true));

  Future<Map<String, dynamic>> config() async =>
      jsonDecode(
            await File(p.join(project.path, 'wayfinder.json')).readAsString(),
          )
          as Map<String, dynamic>;

  Future<void> saveConfig(Map<String, dynamic> value) => File(
    p.join(project.path, 'wayfinder.json'),
  ).writeAsString(jsonEncode(value));

  Future<String> lockCommit() async {
    final lock =
        jsonDecode(
              await File(p.join(project.path, 'wayfinder.lock')).readAsString(),
            )
            as Map<String, dynamic>;
    return (lock['packages']
            as Map<String, dynamic>)['bitwild-profile']['resolved_commit']
        as String;
  }

  Future<Map<String, dynamic>> readLock() async =>
      jsonDecode(
            await File(p.join(project.path, 'wayfinder.lock')).readAsString(),
          )
          as Map<String, dynamic>;

  Future<String> sourceCommit() =>
      _gitOutput(source.path, ['rev-parse', 'HEAD']);

  /// What `wayfinder validate --output=json` prints for [bundle], and its
  /// exit code.
  Future<(int, Map<String, dynamic>)> validateJson(
    String bundle, {
    bool fix = false,
  }) async {
    final result = await validateWithProfileSources(
      bundle,
      resolver: WayfinderProfileResolver(dataDirectory: data),
      fix: fix,
    );
    return (
      result.exitCode,
      jsonDecode(jsonEncode(result.toJson())) as Map<String, dynamic>,
    );
  }

  Future<ProfileResolutionResult> get() =>
      WayfinderProfileResolver(dataDirectory: data).resolve(project.path);

  Future<void> advanceSource() async {
    await File(
      p.join(source.path, 'revision.txt'),
    ).writeAsString(DateTime.now().microsecondsSinceEpoch.toString());
    await _git(source.path, ['add', '.']);
    await _git(source.path, ['commit', '-q', '-m', 'Advance Profile']);
  }

  test(
    'seeded fixtures isolate refs, working files, index locks and caches',
    () async {
      final siblingRoot = await Directory(
        p.join(temp.path, 'sibling'),
      ).create();
      final sibling = await bitwildProject(
        siblingRoot,
        sourceFiles: sourceFiles,
      );
      final siblingBefore = await fileSnapshot(sibling.source.path);
      final originalCommit = await sourceCommit();
      await advanceSource();
      await _git(source.path, ['tag', 'isolated']);
      await _git(source.path, ['tag', '-d', 'v2026.3']);
      await _git(source.path, ['config', 'user.name', 'Only this fixture']);
      await File(
        p.join(source.path, '.git', 'index.lock'),
      ).writeAsString('held');
      await data.create();
      await File(p.join(data.path, 'cache')).writeAsString('private');

      expect(await fileSnapshot(sibling.source.path), siblingBefore);
      expect(
        await fixtureGit(sibling.source.path, ['rev-parse', 'HEAD']),
        originalCommit,
      );
      expect(await fixtureGit(sibling.source.path, ['tag']), 'v2026.3');
      expect(
        await fixtureGit(sibling.source.path, ['status', '--porcelain']),
        isEmpty,
      );
      expect(
        await fixtureGit(sibling.source.path, ['config', 'user.name']),
        'Wayfinder Test',
      );
      expect(await sibling.data.exists(), isFalse);
      expect(sibling.project.path, isNot(project.path));
      expect(() => sourceFiles.clear(), throwsUnsupportedError);
      expect(() => sourceFiles.values.first.clear(), throwsUnsupportedError);
    },
  );

  group('borrowed repositories', () {
    Future<void> noMirrors() async {
      final profiles = Directory(p.join(data.path, 'profiles'));
      if (!await profiles.exists()) return;
      expect(
        await profiles
            .list()
            .where(
              (entry) =>
                  entry is Directory && p.basename(entry.path) != 'packages',
            )
            .toList(),
        isEmpty,
      );
    }

    test(
      'same-repository worktrees and independent clones create no mirrors',
      () async {
        await configureSelfHostingProfile(source);
        await _git(source.path, ['add', 'wayfinder.json']);
        await _git(source.path, ['commit', '-q', '-m', 'Bind own Profile']);
        final worktree = Directory(p.join(temp.path, 'work tree'));
        final clone = Directory(p.join(temp.path, 'independent clone'));
        await _git(source.path, ['worktree', 'add', '--detach', worktree.path]);
        await _git(temp.path, ['clone', '--no-local', source.path, clone.path]);
        final resolver = WayfinderProfileResolver(dataDirectory: data);
        for (final root in [source, worktree, clone]) {
          await Directory(
            p.join(root.path, 'knowledge'),
          ).create(recursive: true);
          final common = await fixtureGit(root.path, [
            'rev-parse',
            '--git-common-dir',
          ]);
          final gitDirectory = p.normalize(p.join(root.path, common));
          final before = await fileSnapshot(gitDirectory);
          await resolver.resolve(root.path, allowFetch: (_) => false);
          expect(await fileSnapshot(gitDirectory), before);
        }
        await noMirrors();
      },
    );

    test(
      'a same-repository file URL is borrowed without changing its spelling',
      () async {
        await configureSelfHostingProfile(source, git: source.uri.toString());
        final plan = await WayfinderProfileResolver(
          dataDirectory: data,
        ).plan(source.path, allowFetch: (_) => false);
        expect(plan.packages[_bitwild]?.git, source.uri.toString());
        expect(plan.fetches, isEmpty);
        await noMirrors();
      },
    );

    test(
      'borrowed resolution reads committed package and skill bytes',
      () async {
        await configureSelfHostingProfile(source);
        final package = File(
          p.join(source.path, 'profiles/bitwild/wayfinder-profile.json'),
        );
        final skill = File(
          p.join(source.path, 'profiles/bitwild/skill/SKILL.md'),
        );
        final committedSkill = await skill.readAsBytes();
        await package.writeAsString('uncommitted invalid package');
        await skill.writeAsString('uncommitted invalid skill');
        final before = await fileSnapshot(source.path);
        final calls = <List<String>>[];
        final resolver = WayfinderProfileResolver(
          dataDirectory: data,
          git: _spy(calls),
        );
        final plan = await resolver.plan(source.path);
        expect(await fileSnapshot(source.path), before);
        expect(plan.packages[_bitwild]?.commit, await sourceCommit());
        expect(plan.fetches, isEmpty);
        for (final call in calls.where(
          (call) =>
              {'show', 'cat-file', 'ls-tree'}.contains(gitSubcommand(call)),
        )) {
          expect(call.take(3), wayfinderBorrowedGitOptions);
        }
        await resolver.apply(plan);
        expect(
          await File(
            p.join(source.path, '.agents/skills/bitwild-profile/SKILL.md'),
          ).readAsBytes(),
          committedSkill,
        );
        expect(await package.readAsString(), 'uncommitted invalid package');
        await noMirrors();
      },
    );

    for (final path in [
      'profiles/missing',
      'missing/bitwild',
      'profiles/bitwild/skill',
      'profiles/bitwild/wayfinder-profile.json',
    ]) {
      test('absent borrowed package at $path keeps the path error', () async {
        await configureSelfHostingProfile(source);
        final configFile = File(p.join(source.path, 'wayfinder.json'));
        final value = jsonDecode(await configFile.readAsString()) as Map;
        value['profiles']['bitwild-profile']['source']['path'] = path;
        await configFile.writeAsString(jsonEncode(value));
        final commit = await sourceCommit();
        final calls = <List<String>>[];
        final resolver = WayfinderProfileResolver(
          dataDirectory: data,
          git: _spy(calls),
        );
        final error = throwsA(
          isA<WayfinderProfileResolutionException>().having(
            (error) => error.message,
            'message',
            'Profile package $path at . ($commit) has no package at '
                '$path/wayfinder-profile.json.',
          ),
        );
        await expectLater(resolver.plan(source.path), error);
        await expectLater(
          resolveSourcePackage(
            resolver,
            projectRoot: source.path,
            git: '.',
            ref: 'v2026.3',
            path: path,
          ),
          error,
        );
        expect(calls.where(gitMayReachRemote), isEmpty);
        await noMirrors();
      });
    }

    for (final skill in [
      'missing',
      'missing/nested',
      'wayfinder-profile.json',
    ]) {
      test('invalid borrowed skill $skill keeps the directory error', () async {
        final packageFile = File(
          p.join(source.path, 'profiles/bitwild/wayfinder-profile.json'),
        );
        final package = jsonDecode(await packageFile.readAsString()) as Map;
        package['skill'] = skill;
        await packageFile.writeAsString(jsonEncode(package));
        await _git(source.path, ['add', '.']);
        await _git(source.path, ['commit', '-q', '-m', 'Invalid skill path']);
        final commit = await sourceCommit();
        await configureSelfHostingProfile(source, ref: commit);
        final calls = <List<String>>[];
        await expectLater(
          WayfinderProfileResolver(
            dataDirectory: data,
            git: _spy(calls),
          ).plan(source.path),
          throwsA(
            isA<WayfinderProfileResolutionException>().having(
              (error) => error.message,
              'message',
              'Profile bitwild-profile skill profiles/bitwild/$skill at . '
                  '($commit) is not a directory.',
            ),
          ),
        );
        expect(calls.where(gitMayReachRemote), isEmpty);
        await noMirrors();
      });
    }

    test('default branch resolution uses the source worktree HEAD', () async {
      final old = await sourceCommit();
      final worktree = Directory(p.join(temp.path, 'other worktree'));
      await _git(source.path, [
        'worktree',
        'add',
        '--detach',
        worktree.path,
        old,
      ]);
      await advanceSource();
      final before = await fileSnapshot(p.join(source.path, '.git'));
      final resolver = WayfinderProfileResolver(dataDirectory: data);
      final result = await resolveSourcePackage(
        resolver,
        projectRoot: source.path,
        git: worktree.path,
        ref: null,
        path: 'profiles/bitwild',
        offline: true,
        allowFetch: (_) => false,
      );
      expect(result.package.commit, old);
      expect(result.package.commit, isNot(await sourceCommit()));
      expect(result.fetches, isEmpty);
      expect(await fileSnapshot(p.join(source.path, '.git')), before);
      await noMirrors();
    });

    test('missing shallow history never fetches into the project', () async {
      await configureSelfHostingProfile(source);
      final resolver = WayfinderProfileResolver(dataDirectory: data);
      await resolver.resolve(source.path);
      final old = await sourceCommit();
      await advanceSource();
      final shallow = Directory(p.join(temp.path, 'shallow'));
      await _git(temp.path, [
        'clone',
        '--depth=1',
        '--no-tags',
        source.uri.toString(),
        shallow.path,
      ]);
      await Directory(
        p.join(shallow.path, 'knowledge'),
      ).create(recursive: true);
      expect(
        (await runGit([
          'cat-file',
          '-e',
          old,
        ], workingDirectory: shallow.path)).exitCode,
        isNot(0),
      );
      final before = await fileSnapshot(shallow.path);
      final calls = <List<String>>[];
      final using = WayfinderProfileResolver(
        dataDirectory: data,
        git: _spy(calls),
      );
      await expectLater(
        using.plan(shallow.path, lockedOnly: true, allowFetch: (_) => false),
        throwsA(
          isA<WayfinderProfileResolutionException>().having(
            (error) => error.message,
            'message',
            contains('unavailable locally'),
          ),
        ),
      );
      expect(calls.where(gitMayReachRemote), isEmpty);
      expect(await fileSnapshot(shallow.path), before);
      await noMirrors();
    });

    for (final path in [
      'profiles/bitwild/wayfinder-profile.json',
      'profiles/bitwild/skill/SKILL.md',
      'profiles/bitwild/skill',
      'profiles/bitwild',
    ]) {
      test(
        'missing $path uses an existing mirror at the locked commit',
        () async {
          // Seed the pre-existing mirror through a different, non-Git project.
          await get();
          final mirror = Directory(
            p.join(
              data.path,
              'profiles',
              sha256.convert(utf8.encode(source.path)).toString(),
            ),
          );
          await configureSelfHostingProfile(source, git: source.path);
          final object = await fixtureGit(source.path, [
            'rev-parse',
            'HEAD:$path',
          ]);
          await File(
            p.join(
              source.path,
              '.git/objects',
              object.substring(0, 2),
              object.substring(2),
            ),
          ).delete();
          final before = await fileSnapshot(source.path);
          final calls = <List<String>>[];
          final resolver = WayfinderProfileResolver(
            dataDirectory: data,
            git: _spy(calls),
          );
          final plan = await resolver.plan(
            source.path,
            allowFetch: (_) => false,
          );
          final discovered = await resolveSourcePackage(
            resolver,
            projectRoot: source.path,
            git: source.path,
            ref: 'v2026.3',
            path: 'profiles/bitwild',
            allowFetch: (_) => false,
          );
          expect(plan.packages[_bitwild]?.commit, await sourceCommit());
          expect(plan.fetches, isEmpty);
          expect(discovered.package.commit, await sourceCommit());
          expect(discovered.fetches, isEmpty);
          expect(await mirror.exists(), isTrue);
          expect(calls.where(gitMayReachRemote), isEmpty);
          expect(await fileSnapshot(source.path), before);
        },
      );
    }

    test(
      'an externally removed skill object fails without applying partial results',
      () async {
        await configureSelfHostingProfile(source);
        final resolver = WayfinderProfileResolver(dataDirectory: data);
        await resolver.resolve(source.path);
        final lock = await File(
          p.join(source.path, 'wayfinder.lock'),
        ).readAsBytes();
        for (final agents in ['.agents', '.claude']) {
          await Directory(
            p.join(source.path, agents, 'skills', 'bitwild-profile'),
          ).delete(recursive: true);
        }
        final object = await fixtureGit(source.path, [
          'rev-parse',
          'HEAD:profiles/bitwild/skill/SKILL.md',
        ]);
        final file = File(
          p.join(
            source.path,
            '.git/objects',
            object.substring(0, 2),
            object.substring(2),
          ),
        );
        var removed = false;
        final using = WayfinderProfileResolver(
          dataDirectory: data,
          git: (arguments, {workingDirectory, cancel}) async {
            if (!removed &&
                gitSubcommand(arguments) == 'cat-file' &&
                arguments.last == object) {
              await file.delete();
              removed = true;
            }
            return runGit(
              arguments,
              workingDirectory: workingDirectory,
              cancel: cancel,
            );
          },
        );
        await expectLater(
          using.resolve(source.path),
          throwsA(isA<WayfinderProfileResolutionException>()),
        );
        expect(removed, isTrue);
        expect(
          await File(p.join(source.path, 'wayfinder.lock')).readAsBytes(),
          lock,
        );
        await noMirrors();
      },
    );

    test(
      'replacement objects cannot change borrowed package or skill bytes',
      () async {
        await configureSelfHostingProfile(source);
        final original = await sourceCommit();
        final package = File(
          p.join(source.path, 'profiles/bitwild/wayfinder-profile.json'),
        );
        final changed =
            jsonDecode(await package.readAsString()) as Map<String, dynamic>;
        changed['release'] = 'replacement';
        await package.writeAsString(jsonEncode(changed));
        await _git(source.path, [
          'add',
          'profiles/bitwild/wayfinder-profile.json',
        ]);
        await _git(source.path, ['commit', '-q', '-m', 'Replacement']);
        await _git(source.path, ['replace', original, await sourceCommit()]);
        final before = await fileSnapshot(source.path);
        final plan = await WayfinderProfileResolver(
          dataDirectory: data,
        ).plan(source.path);
        expect(plan.packages[_bitwild]?.release, '2026.3');
        expect(plan.packages[_bitwild]?.commit, original);
        expect(await fileSnapshot(source.path), before);
        await noMirrors();
      },
    );

    test(
      'foreign Windows paths retain their normal source spelling on POSIX',
      () async {
        for (final location in [r'C:\profiles\repo', r'\\server\share\repo']) {
          final value = await config();
          (value['profiles']['bitwild-profile']['source'] as Map)['git'] =
              location;
          await saveConfig(value);
          final calls = <List<String>>[];
          final resolver = WayfinderProfileResolver(
            dataDirectory: data,
            git: _spy(calls),
          );
          await expectLater(
            resolver.plan(project.path, allowFetch: (_) => false),
            throwsA(
              isA<ProfileFetchRequiredException>().having(
                (error) => error.fetch.location,
                'location',
                location,
              ),
            ),
          );
          expect(calls, isEmpty);
        }
      },
      skip: Platform.isWindows ? 'exercises foreign paths on POSIX' : false,
    );

    test('partial-clone object reads cannot lazy-fetch', () async {
      await configureSelfHostingProfile(source);
      final remote = p.join(temp.path, 'promisor.git');
      await _git(temp.path, [
        'clone',
        '--bare',
        '--no-hardlinks',
        source.path,
        remote,
      ]);
      await _git(source.path, ['config', 'remote.origin.url', remote]);
      await _git(source.path, ['config', 'remote.origin.promisor', 'true']);
      await _git(source.path, [
        'config',
        'remote.origin.partialclonefilter',
        'blob:none',
      ]);
      final object = await fixtureGit(source.path, [
        'rev-parse',
        'HEAD:profiles/bitwild/wayfinder-profile.json',
      ]);
      await File(
        p.join(
          source.path,
          '.git/objects',
          object.substring(0, 2),
          object.substring(2),
        ),
      ).delete();
      final starts = <List<String>>[];
      final errors = <String>[];
      final resolver = WayfinderProfileResolver(
        dataDirectory: data,
        git: (arguments, {workingDirectory, cancel}) async {
          starts.add(arguments);
          final result = await runGit(
            arguments,
            workingDirectory: workingDirectory,
            cancel: cancel,
          );
          errors.add(result.stderr);
          return result;
        },
      );
      final before = await fileSnapshot(source.path);
      await expectLater(
        resolver.plan(source.path, allowFetch: (_) => false),
        throwsA(isA<WayfinderProfileResolutionException>()),
      );
      expect(starts.where(gitMayReachRemote), isEmpty);
      // The origin has the blob: an implicit fetch would recover it and change
      // the source object store, even though the injected runner saw no fetch.
      expect(errors.join(), isNot(contains('From ')));
      expect(await fileSnapshot(source.path), before);
      await noMirrors();
      // Prove this fixture really can lazy-fetch, rather than merely having a
      // remote setting Git ignores. Only this positive control is unguarded.
      final recovered = await runGit([
        'cat-file',
        'blob',
        object,
      ], workingDirectory: source.path);
      expect(recovered.exitCode, 0, reason: recovered.stderr);
      expect(recovered.stdout, isNotEmpty);
    });

    test('nested submodules use the normal source path', () async {
      await _git(project.path, ['init', '-q']);
      await _git(project.path, [
        '-c',
        'protocol.file.allow=always',
        'submodule',
        'add',
        source.path,
        'nested',
      ]);
      final value = await config();
      (value['profiles']['bitwild-profile']['source'] as Map)['git'] =
          './nested';
      await saveConfig(value);
      final calls = <List<String>>[];
      await WayfinderProfileResolver(
        dataDirectory: data,
        git: _spy(calls),
      ).resolve(project.path);
      expect(
        calls.where((call) => gitSubcommand(call) == 'clone'),
        hasLength(1),
      );
    });

    test(
      'a nested independent repository is not borrowed by path containment',
      () async {
        await _git(project.path, ['init', '-q']);
        final nested = p.join(project.path, 'nested');
        await _git(project.path, ['clone', source.path, nested]);
        final value = await config();
        (value['profiles']['bitwild-profile']['source'] as Map)['git'] =
            './nested';
        await saveConfig(value);
        final calls = <List<String>>[];
        await WayfinderProfileResolver(
          dataDirectory: data,
          git: _spy(calls),
        ).resolve(project.path);
        expect(
          calls.where((call) => gitSubcommand(call) == 'clone'),
          hasLength(1),
        );
      },
    );

    test(
      'locked borrowed plans keep the exact commit after a branch moves',
      () async {
        final branch = await fixtureGit(source.path, [
          'branch',
          '--show-current',
        ]);
        await configureSelfHostingProfile(source, ref: branch);
        final resolver = WayfinderProfileResolver(dataDirectory: data);
        final initial = await resolver.resolve(source.path);
        final locked = initial.packages[_bitwild]!.commit;
        final lock = await File(
          p.join(source.path, 'wayfinder.lock'),
        ).readAsBytes();
        await advanceSource();
        final pinned = await resolver.plan(
          source.path,
          lockedOnly: true,
          allowFetch: (_) => false,
        );
        expect(pinned.packages[_bitwild]?.commit, locked);
        expect(pinned.lockChanged, isFalse);
        await resolver.apply(pinned);
        expect(
          await File(p.join(source.path, 'wayfinder.lock')).readAsBytes(),
          lock,
        );
        final upgrade = await resolver.plan(
          source.path,
          upgrade: true,
          allowFetch: (_) => false,
        );
        expect(upgrade.packages[_bitwild]?.commit, await sourceCommit());
        expect(upgrade.fetches, isEmpty);
        await noMirrors();
      },
    );

    test(
      'Windows absolute backslash source and worktree gitfile are borrowed',
      () async {
        final worktree = Directory(p.join(temp.path, 'windows worktree'));
        await _git(source.path, ['worktree', 'add', '--detach', worktree.path]);
        expect(await File(p.join(worktree.path, '.git')).exists(), isTrue);
        await configureSelfHostingProfile(
          worktree,
          git: p.windows.normalize(worktree.path),
        );
        final plan = await WayfinderProfileResolver(
          dataDirectory: data,
        ).plan(worktree.path, allowFetch: (_) => false);
        expect(plan.fetches, isEmpty);
        await noMirrors();
      },
      skip: !Platform.isWindows ? 'requires native Windows paths' : false,
    );

    test('borrowed branch and tag ambiguity is rejected', () async {
      await configureSelfHostingProfile(source);
      await _git(source.path, ['branch', 'v2026.3']);
      final before = await fileSnapshot(source.path);
      await expectLater(
        WayfinderProfileResolver(dataDirectory: data).plan(source.path),
        throwsA(
          isA<WayfinderProfileResolutionException>().having(
            (error) => error.message,
            'message',
            contains('ambiguous'),
          ),
        ),
      );
      expect(await fileSnapshot(source.path), before);
      await noMirrors();
    });

    test(
      'unsupported borrowed Git controls use managed fetch policy and reporting',
      () async {
        await configureSelfHostingProfile(source);
        final calls = <List<String>>[];
        final resolver = WayfinderProfileResolver(
          dataDirectory: data,
          git: (arguments, {workingDirectory, cancel}) {
            calls.add(arguments);
            if (arguments.contains('--no-lazy-fetch')) {
              return Future.value(
                const GitResult(129, [], 'unknown option: --no-lazy-fetch'),
              );
            }
            return runGit(
              arguments,
              workingDirectory: workingDirectory,
              cancel: cancel,
            );
          },
        );
        final refused = <ProfileFetch>[];
        await expectLater(
          resolver.plan(
            source.path,
            allowFetch: (fetch) {
              refused.add(fetch);
              return false;
            },
          ),
          throwsA(isA<ProfileFetchRequiredException>()),
        );
        expect(refused.single.kind, ProfileFetchKind.clone);
        expect(calls.where(gitMayReachRemote), isEmpty);
        await noMirrors();
        calls.clear();
        final allowed = <ProfileFetch>[];
        final plan = await resolver.plan(
          source.path,
          allowFetch: (fetch) {
            allowed.add(fetch);
            return true;
          },
        );
        expect(plan.packages[_bitwild]?.commit, await sourceCommit());
        expect(plan.fetches.single.kind, ProfileFetchKind.clone);
        expect(allowed.single.kind, ProfileFetchKind.clone);
        expect(
          calls.where((call) => gitSubcommand(call) == 'clone'),
          hasLength(1),
        );
        expect(
          calls
              .where(
                (call) => {
                  'show',
                  'cat-file',
                  'ls-tree',
                }.contains(gitSubcommand(call)),
              )
              .every((call) => !call.contains('--no-lazy-fetch')),
          isTrue,
        );
      },
    );

    test('a sharing violation before a snapshot exists is retried', () async {
      await configureSelfHostingProfile(source);
      final writes = _SnapshotWrites(failures: 1, code: 32);
      await IOOverrides.runWithIOOverrides(
        () => WayfinderProfileResolver(dataDirectory: data).plan(source.path),
        writes,
      );
      expect(writes.paths, hasLength(2));
      expect(writes.paths.toSet(), hasLength(2));
      final files = Directory(p.join(data.path, 'profiles', 'packages'));
      final snapshot = (await files.list().single) as File;
      final original = await runGit([
        'show',
        'HEAD:profiles/bitwild/wayfinder-profile.json',
      ], workingDirectory: source.path);
      expect(original.exitCode, 0);
      expect(await snapshot.readAsBytes(), original.stdout);
      await noMirrors();
    });

    for (final code in [32, 13]) {
      test('persistent snapshot error $code reaches the caller', () async {
        await configureSelfHostingProfile(source);
        final writes = _SnapshotWrites(failures: 10, code: code);
        await expectLater(
          IOOverrides.runWithIOOverrides(
            () =>
                WayfinderProfileResolver(dataDirectory: data).plan(source.path),
            writes,
          ),
          throwsA(
            isA<PathAccessException>().having(
              (error) => error.osError?.errorCode,
              'code',
              code,
            ),
          ),
        );
        expect(writes.paths, hasLength(code == 32 ? 4 : 1));
        await noMirrors();
      });
    }

    test(
      'concurrent borrowed resolutions leave repository state unchanged',
      () async {
        await configureSelfHostingProfile(source);
        final worktree = Directory(p.join(temp.path, 'worktree'));
        await _git(source.path, ['worktree', 'add', '--detach', worktree.path]);
        await configureSelfHostingProfile(worktree);
        final before = await fileSnapshot(source.path);
        final otherBefore = await fileSnapshot(worktree.path);
        final plans = await Future.wait([
          WayfinderProfileResolver(dataDirectory: data).plan(source.path),
          WayfinderProfileResolver(dataDirectory: data).plan(worktree.path),
        ]);
        expect(plans.map((plan) => plan.fetches), everyElement(isEmpty));
        expect(await fileSnapshot(source.path), before);
        expect(await fileSnapshot(worktree.path), otherBefore);
        await noMirrors();
      },
    );
  });

  test('resolves a Git Profile and writes a lock', () async {
    final result = await WayfinderProfileResolver(
      dataDirectory: data,
    ).resolve(project.path);
    expect(result.reused, isFalse);
    expect(result.upgraded, isFalse);
    final lock =
        jsonDecode(await File(result.lockPath).readAsString())
            as Map<String, Object?>;
    expect(lock.keys, ['lock_version', 'configuration_sha256', 'packages']);
    expect(lock['lock_version'], 1);
    expect(lock['configuration_sha256'], isA<String>());
    expect(lock['packages'], {
      'bitwild-profile': {
        'source': source.path,
        'requested_ref': 'v2026.3',
        'resolved_commit': await sourceCommit(),
        'path': 'profiles/bitwild',
        'release': '2026.3',
      },
    });
    expect(result.packages[_bitwild]?.extendsId, isNull);
  });

  test(
    'resolves a relative local Git source from the configuration root',
    () async {
      final value = await config();
      (value['profiles']['bitwild-profile']['source'] as Map)['git'] =
          '../source';
      await saveConfig(value);
      final resolver = WayfinderProfileResolver(dataDirectory: data);
      final resolved = await resolver.resolve(project.path);
      expect(resolved.packages[_bitwild]?.release, '2026.3');
      expect(
        ((await readLock())['packages'] as Map)['bitwild-profile']['source'],
        '../source',
      );
      final selection = await resolver.select(
        p.join(project.path, 'knowledge'),
      );
      expect((selection as SelectedProfile).profile.selected.release, '2026.3');
    },
  );

  test(
    'get twice fetches nothing and leaves the lock byte-identical',
    () async {
      final calls = <List<String>>[];
      final resolver = WayfinderProfileResolver(
        dataDirectory: data,
        git: _spy(calls),
      );
      await resolver.resolve(project.path);
      final lock = File(p.join(project.path, 'wayfinder.lock'));
      final first = await lock.readAsBytes();
      final modified = await lock.lastModified();
      calls.clear();
      final second = await resolver.resolve(project.path);
      expect(second.reused, isTrue);
      expect(second.upgraded, isFalse);
      expect(await lock.readAsBytes(), first);
      expect(await lock.lastModified(), modified);
      expect(calls.where(_fetches), isEmpty);
    },
  );

  test(
    'canonical hash ignores formatting and object key order, but not arrays',
    () {
      final original = WayfinderProfileResolver.canonicalConfigurationSha256(
        '{"version":1,"profiles":{"x":{"applies_to":["a","b"]}}}',
      );
      expect(
        WayfinderProfileResolver.canonicalConfigurationSha256(
          '{ "profiles": {"x": {"applies_to": ["a", "b"]}}, "version": 1 }',
        ),
        original,
      );
      expect(
        WayfinderProfileResolver.canonicalConfigurationSha256(
          '{"version":1,"profiles":{"x":{"applies_to":["b","a"]}}}',
        ),
        isNot(original),
      );
    },
  );

  test('get keeps a locked branch while upgrade advances it', () async {
    final branch = await _gitOutput(source.path, [
      'symbolic-ref',
      '--short',
      'HEAD',
    ]);
    final value = await config();
    (value['profiles']['bitwild-profile']['source'] as Map)['ref'] = branch;
    await saveConfig(value);
    final resolver = WayfinderProfileResolver(dataDirectory: data);
    await resolver.resolve(project.path);
    final first = await lockCommit();
    await advanceSource();
    expect(await sourceCommit(), isNot(first));
    expect((await resolver.resolve(project.path)).reused, isTrue);
    expect(await lockCommit(), first);
    final upgraded = await resolver.resolve(project.path, upgrade: true);
    expect(upgraded.upgraded, isTrue);
    expect(await lockCommit(), await sourceCommit());
  });

  test(
    'a pinned commit and current lock work without the source repository',
    () async {
      final commit = await sourceCommit();
      final value = await config();
      (value['profiles']['bitwild-profile']['source'] as Map)['ref'] = commit;
      await saveConfig(value);
      final resolver = WayfinderProfileResolver(dataDirectory: data);
      await resolver.resolve(project.path);
      await source.rename(p.join(temp.path, 'source-moved'));
      expect((await resolver.resolve(project.path)).reused, isTrue);
      expect(
        (await resolver.resolve(project.path, upgrade: true)).upgraded,
        isTrue,
      );
      expect(await lockCommit(), commit);
    },
  );

  test('upgrade follows a moved tag while get retains its lock', () async {
    final resolver = WayfinderProfileResolver(dataDirectory: data);
    await resolver.resolve(project.path);
    final first = await lockCommit();
    await advanceSource();
    await _git(source.path, ['tag', '-f', 'v2026.3']);
    expect((await resolver.resolve(project.path)).reused, isTrue);
    expect(await lockCommit(), first);
    await resolver.resolve(project.path, upgrade: true);
    expect(await lockCommit(), await sourceCommit());
  });

  test('get resolves the current branch when the lock is missing', () async {
    final branch = await _gitOutput(source.path, [
      'symbolic-ref',
      '--short',
      'HEAD',
    ]);
    final value = await config();
    (value['profiles']['bitwild-profile']['source'] as Map)['ref'] = branch;
    await saveConfig(value);
    final resolver = WayfinderProfileResolver(dataDirectory: data);
    await resolver.resolve(project.path);
    final first = await lockCommit();
    await advanceSource();
    await File(p.join(project.path, 'wayfinder.lock')).delete();
    expect((await resolver.resolve(project.path)).reused, isFalse);
    expect(await lockCommit(), await sourceCommit());
    expect(await lockCommit(), isNot(first));
  });

  test(
    'missing cache recovers the exact locked commit after a branch moves',
    () async {
      final branch = await _gitOutput(source.path, [
        'symbolic-ref',
        '--short',
        'HEAD',
      ]);
      final value = await config();
      (value['profiles']['bitwild-profile']['source'] as Map)['ref'] = branch;
      await saveConfig(value);
      final resolver = WayfinderProfileResolver(dataDirectory: data);
      await resolver.resolve(project.path);
      final before = await lockCommit();
      await advanceSource();
      await data.delete(recursive: true);
      expect((await resolver.resolve(project.path)).reused, isFalse);
      expect(await lockCommit(), before);
    },
  );

  test(
    'unavailable locked commit fails without silently moving the branch',
    () async {
      final branch = await _gitOutput(source.path, [
        'symbolic-ref',
        '--short',
        'HEAD',
      ]);
      final value = await config();
      (value['profiles']['bitwild-profile']['source'] as Map)['ref'] = branch;
      await saveConfig(value);
      final resolver = WayfinderProfileResolver(dataDirectory: data);
      await resolver.resolve(project.path);
      final before = await File(
        p.join(project.path, 'wayfinder.lock'),
      ).readAsString();
      await data.delete(recursive: true);
      await source.delete(recursive: true);
      await copyBitwildPackage(source.path);
      await _git(source.path, ['init', '-q', '-b', branch]);
      await _git(source.path, ['config', 'user.email', 'test@example.test']);
      await _git(source.path, ['config', 'user.name', 'Wayfinder Test']);
      await _git(source.path, ['add', '.']);
      await _git(source.path, [
        'commit',
        '-q',
        '-m',
        'Unrelated Profile history',
      ]);
      await expectLater(
        resolver.resolve(project.path),
        throwsA(isA<WayfinderProfileResolutionException>()),
      );
      expect(
        await File(p.join(project.path, 'wayfinder.lock')).readAsString(),
        before,
      );
    },
  );

  test(
    'semantic configuration changes keep the prior resolved commit',
    () async {
      final branch = await _gitOutput(source.path, [
        'symbolic-ref',
        '--short',
        'HEAD',
      ]);
      final value = await config();
      (value['profiles']['bitwild-profile']['source'] as Map)['ref'] = branch;
      await saveConfig(value);
      final resolver = WayfinderProfileResolver(dataDirectory: data);
      await resolver.resolve(project.path);
      final first = await lockCommit();
      await advanceSource();
      value['profiles']['bitwild-profile']['tags'] = [
        {'name': 'project-topic', 'description': 'A project topic'},
      ];
      await saveConfig(value);
      expect((await resolver.resolve(project.path)).reused, isFalse);
      expect(await lockCommit(), first);
    },
  );

  test('a package outside its schema fails at the offending path', () async {
    final manifest = File(
      p.join(source.path, 'profiles', 'bitwild', 'wayfinder-profile.json'),
    );
    final invalid =
        jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
    (invalid['types'] as List<dynamic>).add({'name': 'Extra'});
    await manifest.writeAsString(jsonEncode(invalid));
    await _git(source.path, ['commit', '-qam', 'Invalid Profile']);
    await _git(source.path, ['tag', '-f', 'v2026.3']);
    final index = (invalid['types'] as List<dynamic>).length - 1;
    expect(
      WayfinderProfileResolver(dataDirectory: data).resolve(project.path),
      throwsA(
        isA<WayfinderProfileResolutionException>()
            .having(
              (error) => error.diagnostic,
              'diagnostic',
              DiagnosticCode.profileInvalid,
            )
            .having(
              (error) => error.message,
              'message',
              endsWith(
                'cannot be evaluated by this validator: is missing required '
                'property description at types[$index].description.',
              ),
            ),
      ),
    );
  });

  test(
    'an unreadable package on upgrade leaves the previous lock intact',
    () async {
      final branch = await _gitOutput(source.path, [
        'symbolic-ref',
        '--short',
        'HEAD',
      ]);
      final value = await config();
      (value['profiles']['bitwild-profile']['source'] as Map)['ref'] = branch;
      await saveConfig(value);
      final resolver = WayfinderProfileResolver(dataDirectory: data);
      await resolver.resolve(project.path);
      final before = await File(
        p.join(project.path, 'wayfinder.lock'),
      ).readAsString();
      final manifest = File(
        p.join(source.path, 'profiles', 'bitwild', 'wayfinder-profile.json'),
      );
      final invalid =
          jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      invalid['format'] = 4;
      await manifest.writeAsString(jsonEncode(invalid));
      await _git(source.path, ['add', '.']);
      await _git(source.path, ['commit', '-q', '-m', 'Invalid Profile']);
      await expectLater(
        resolver.resolve(project.path, upgrade: true),
        throwsA(
          isA<WayfinderProfileResolutionException>()
              .having(
                (error) => error.diagnostic,
                'diagnostic',
                DiagnosticCode.profileUnsupported,
              )
              .having(
                (error) => error.message,
                'message',
                contains('package format 4 is not supported'),
              ),
        ),
      );
      expect(
        await File(p.join(project.path, 'wayfinder.lock')).readAsString(),
        before,
      );
      expect((await resolver.resolve(project.path)).reused, isTrue);
    },
  );

  test(
    'missing source path and malformed lock fail or refresh safely',
    () async {
      final resolver = WayfinderProfileResolver(dataDirectory: data);
      await resolver.resolve(project.path);
      final original = await File(
        p.join(project.path, 'wayfinder.lock'),
      ).readAsString();
      final value = await config();
      (value['profiles']['bitwild-profile']['source'] as Map)['path'] =
          'missing';
      await saveConfig(value);
      await expectLater(
        resolver.resolve(project.path),
        throwsA(isA<WayfinderProfileResolutionException>()),
      );
      expect(
        await File(p.join(project.path, 'wayfinder.lock')).readAsString(),
        original,
      );
      (value['profiles']['bitwild-profile']['source'] as Map)['path'] =
          'profiles/bitwild';
      await saveConfig(value);
      await File(
        p.join(project.path, 'wayfinder.lock'),
      ).writeAsString('{broken');
      expect((await resolver.resolve(project.path)).reused, isFalse);
      expect(await lockCommit(), await sourceCommit());
    },
  );

  test(
    'a bundle symlink outside the project fails before lock creation',
    () async {
      await Directory(p.join(project.path, 'knowledge')).delete();
      final outside = await Directory(p.join(temp.path, 'outside')).create();
      await Link(p.join(project.path, 'knowledge')).create(outside.path);
      await expectLater(
        WayfinderProfileResolver(dataDirectory: data).resolve(project.path),
        throwsA(isA<WayfinderProfileResolutionException>()),
      );
      expect(
        await File(p.join(project.path, 'wayfinder.lock')).exists(),
        isFalse,
      );
    },
  );

  Future<void> commitPackage(
    String directory,
    Map<String, Object?> package, {
    Directory? repository,
    String? tag,
  }) async {
    final root = repository ?? source;
    final target = Directory(p.join(root.path, directory));
    await target.create(recursive: true);
    await File(
      p.join(target.path, 'wayfinder-profile.json'),
    ).writeAsString(jsonEncode(package));
    await _git(root.path, ['add', '.']);
    await _git(root.path, ['commit', '-q', '-m', 'Package $directory']);
    if (tag != null) await _git(root.path, ['tag', tag]);
  }

  Future<void> bindOnly(
    String id,
    Map<String, Object?> source, {
    Map<String, Object?> additions = const {},
  }) => saveConfig({
    'version': 1,
    'profiles': {
      id: {
        'source': source,
        'applies_to': ['./knowledge'],
        ...additions,
      },
    },
  });

  test(
    'a package names its parent; the project never wires the chain',
    () async {
      await commitPackage('child', {
        'format': 3,
        'id': 'client-profile',
        'release': '3',
        'implements': {'id': 'okf', 'release': '0.2'},
        'extends': {'path': 'profiles/bitwild'},
        'types': [
          {'name': 'Client Note', 'description': 'A client-specific note'},
        ],
        'tags': [
          {'name': 'client-topic', 'description': 'A client topic'},
        ],
        'relationships': [
          {'name': 'escalated-to', 'description': 'A client escalation'},
        ],
        'rules': <Object?>[],
      }, tag: 'client-v3');
      await bindOnly(
        'client-profile',
        {'git': source.path, 'ref': 'client-v3', 'path': 'child'},
        additions: {
          'relationships': [
            {'name': 'runs-after', 'description': 'A project ordering'},
          ],
        },
      );
      final resolver = WayfinderProfileResolver(dataDirectory: data);
      final result = await resolver.resolve(project.path);
      final commit = await sourceCommit();
      expect(result.packages.keys, unorderedEquals([_bitwild, _client]));
      expect((await readLock())['packages'], {
        'bitwild-profile': {
          'source': source.path,
          'requested_ref': 'client-v3',
          'resolved_commit': commit,
          'path': 'profiles/bitwild',
          'release': '2026.3',
        },
        'client-profile': {
          'source': source.path,
          'requested_ref': 'client-v3',
          'resolved_commit': commit,
          'path': 'child',
          'release': '3',
          'extends': 'bitwild-profile',
        },
      });

      final selection =
          await resolver.select(p.join(project.path, 'knowledge'))
              as SelectedProfile;
      final composed = selection.profile;
      expect(composed.chain.map((package) => package.id), [_bitwild, _client]);
      expect(composed.selected.release, '3');
      expect(selection.commits, {_bitwild: commit, _client: commit});
      expect(
        composed.vocabulary.relationships,
        containsAll(['depends-on', 'escalated-to', 'runs-after']),
      );
      expect(composed.vocabulary.types, containsAll(['Guide', 'Client Note']));
      expect(composed.vocabulary.tags, contains('client-topic'));

      final colliding = await config();
      (colliding['profiles']['client-profile']['relationships'] as List).add({
        'name': 'escalated-to',
        'description': 'Repeats the child package',
      });
      await saveConfig(colliding);
      final locked = await File(
        p.join(project.path, 'wayfinder.lock'),
      ).readAsString();
      await expectLater(
        resolver.resolve(project.path),
        throwsA(
          isA<WayfinderProfileResolutionException>()
              .having(
                (error) => error.diagnostic,
                'diagnostic',
                DiagnosticCode.profileComposition,
              )
              .having(
                (error) => error.message,
                'message',
                'Profile client-profile: The project declares relationship '
                    'escalated-to, which Profile client-profile already '
                    'declares.',
              ),
        ),
      );
      expect(
        await File(p.join(project.path, 'wayfinder.lock')).readAsString(),
        locked,
        reason: 'composition runs at get, before the lock is written',
      );
    },
  );

  test('a parent at another revision resolves from its own ref', () async {
    final other = await Directory(p.join(temp.path, 'other')).create();
    await _git(other.path, ['init', '-q']);
    await _git(other.path, ['config', 'user.email', 'test@example.test']);
    await _git(other.path, ['config', 'user.name', 'Wayfinder Test']);
    await commitPackage(
      'profile',
      {
        'format': 3,
        'id': 'client-profile',
        'release': '1',
        'implements': {'id': 'okf', 'release': '0.2'},
        'extends': {
          'git': source.path,
          'ref': 'v2026.3',
          'path': 'profiles/bitwild',
        },
        'rules': <Object?>[],
      },
      repository: other,
      tag: 'client-v1',
    );
    await bindOnly('client-profile', {
      'git': other.path,
      'ref': 'client-v1',
      'path': 'profile',
    });
    final resolver = WayfinderProfileResolver(dataDirectory: data);
    await resolver.resolve(project.path);
    final packages = (await readLock())['packages'] as Map<String, dynamic>;
    expect(packages['bitwild-profile'], {
      'source': source.path,
      'requested_ref': 'v2026.3',
      'resolved_commit': await sourceCommit(),
      'path': 'profiles/bitwild',
      'release': '2026.3',
    });
    expect(packages['client-profile']['source'], other.path);
    expect(packages['client-profile']['extends'], 'bitwild-profile');
    final selection = await resolver.select(p.join(project.path, 'knowledge'));
    expect(
      (selection as SelectedProfile).profile.chain.map((package) => package.id),
      [_bitwild, _client],
    );
  });

  test('two revisions of one Profile fail at get, naming both refs', () async {
    final base = await sourceCommit();
    await advanceSource();
    await _git(source.path, ['tag', 'v2026.4']);
    final other = await Directory(p.join(temp.path, 'other')).create();
    await _git(other.path, ['init', '-q']);
    await _git(other.path, ['config', 'user.email', 'test@example.test']);
    await _git(other.path, ['config', 'user.name', 'Wayfinder Test']);
    await commitPackage(
      'profile',
      {
        'format': 3,
        'id': 'client-profile',
        'release': '1',
        'implements': {'id': 'okf', 'release': '0.2'},
        'extends': {
          'git': source.path,
          'ref': 'v2026.4',
          'path': 'profiles/bitwild',
        },
        'rules': <Object?>[],
      },
      repository: other,
      tag: 'client-v1',
    );
    await Directory(p.join(project.path, 'client')).create();
    final value = await config();
    value['profiles']['client-profile'] = {
      'source': {'git': other.path, 'ref': 'client-v1', 'path': 'profile'},
      'applies_to': ['./client'],
    };
    await saveConfig(value);
    await expectLater(
      WayfinderProfileResolver(dataDirectory: data).resolve(project.path),
      throwsA(
        isA<WayfinderProfileResolutionException>().having(
          (error) => error.message,
          'message',
          'Profile bitwild-profile is needed from two sources: '
              '${source.path} profiles/bitwild at v2026.3 ($base) and '
              '${source.path} profiles/bitwild at v2026.4 '
              '(${await sourceCommit()}). A project locks one source per '
              'Profile id; the refs must agree.',
        ),
      ),
    );
    expect(
      await File(p.join(project.path, 'wayfinder.lock')).exists(),
      isFalse,
    );
  });

  group('a parent bound directly and reached through a child', () {
    late Directory other;

    Future<void> extendParentAt(String ref) async {
      other = await Directory(p.join(temp.path, 'other')).create();
      await _git(other.path, ['init', '-q']);
      await _git(other.path, ['config', 'user.email', 'test@example.test']);
      await _git(other.path, ['config', 'user.name', 'Wayfinder Test']);
      await commitPackage(
        'profile',
        {
          'format': 3,
          'id': 'client-profile',
          'release': '1',
          'implements': {'id': 'okf', 'release': '0.2'},
          'extends': {
            'git': source.path,
            'ref': ref,
            'path': 'profiles/bitwild',
          },
          'rules': <Object?>[],
        },
        repository: other,
        tag: 'client-v1',
      );
      await Directory(p.join(project.path, 'client')).create();
    }

    Map<String, Object?> direct() => {
      'source': {
        'git': source.path,
        'ref': 'v2026.3',
        'path': 'profiles/bitwild',
      },
      'applies_to': ['./knowledge'],
    };

    Map<String, Object?> child() => {
      'source': {'git': other.path, 'ref': 'client-v1', 'path': 'profile'},
      'applies_to': ['./client'],
    };

    test(
      'under two refs at one commit fails get, naming both sources',
      () async {
        await _git(source.path, ['branch', 'trunk']);
        await extendParentAt('trunk');
        final commit = await sourceCommit();
        final tagged = '${source.path} profiles/bitwild at v2026.3 ($commit)';
        final branched = '${source.path} profiles/bitwild at trunk ($commit)';
        final orders = [
          (
            {'bitwild-profile': direct(), 'client-profile': child()},
            tagged,
            branched,
          ),
          (
            {'client-profile': child(), 'bitwild-profile': direct()},
            branched,
            tagged,
          ),
        ];
        for (final (profiles, first, second) in orders) {
          await saveConfig({'version': 1, 'profiles': profiles});
          await expectLater(
            WayfinderProfileResolver(dataDirectory: data).resolve(project.path),
            throwsA(
              isA<WayfinderProfileResolutionException>().having(
                (error) => error.message,
                'message',
                'Profile bitwild-profile is needed from two sources: $first and '
                    '$second. A project locks one source per Profile id; the '
                    'refs must agree.',
              ),
            ),
            reason: profiles.keys.join(' then '),
          );
          expect(
            await File(p.join(project.path, 'wayfinder.lock')).exists(),
            isFalse,
            reason: profiles.keys.join(' then '),
          );
        }
      },
    );

    test('under one ref locks it once, and get converges', () async {
      await extendParentAt('v2026.3');
      await saveConfig({
        'version': 1,
        'profiles': {'bitwild-profile': direct(), 'client-profile': child()},
      });
      final calls = <List<String>>[];
      final resolver = WayfinderProfileResolver(
        dataDirectory: data,
        git: _spy(calls),
      );
      await resolver.resolve(project.path);
      final packages = (await readLock())['packages'] as Map<String, dynamic>;
      expect(packages['bitwild-profile'], {
        'source': source.path,
        'requested_ref': 'v2026.3',
        'resolved_commit': await sourceCommit(),
        'path': 'profiles/bitwild',
        'release': '2026.3',
      });
      expect(packages['client-profile']['extends'], 'bitwild-profile');
      calls.clear();
      expect((await resolver.resolve(project.path)).reused, isTrue);
      expect(calls.where(_fetches), isEmpty);
      for (final bundle in ['knowledge', 'client']) {
        expect(
          await resolver.select(p.join(project.path, bundle)),
          isA<SelectedProfile>(),
          reason: bundle,
        );
      }
    });
  });

  test('a refresh follows a source that moved its default branch', () async {
    final resolver = WayfinderProfileResolver(dataDirectory: data);
    final first = await resolveSourcePackage(
      resolver,
      projectRoot: project.path,
      git: source.path,
      ref: null,
      path: 'profiles/bitwild',
    );
    final previous = await _gitOutput(source.path, [
      'rev-parse',
      '--abbrev-ref',
      'HEAD',
    ]);
    await _git(source.path, ['checkout', '-q', '-b', 'relocated-default']);
    await advanceSource();
    final moved = await sourceCommit();
    expect(moved, isNot(first.package.commit));

    final second = await resolveSourcePackage(
      resolver,
      projectRoot: project.path,
      git: source.path,
      ref: null,
      path: 'profiles/bitwild',
    );
    expect(second.package.commit, moved);
    expect(second.fetches.single.kind, ProfileFetchKind.refresh);
    expect(second.fetches.single.ref, isNull);

    await _git(source.path, ['branch', '-D', previous]);
    await advanceSource();
    final afterDelete = await sourceCommit();
    final third = await resolveSourcePackage(
      resolver,
      projectRoot: project.path,
      git: source.path,
      ref: null,
      path: 'profiles/bitwild',
    );
    expect(third.package.commit, afterDelete);
  });

  test('get fetches a locked commit the mirror lacks', () async {
    final branch = await _gitOutput(source.path, [
      'symbolic-ref',
      '--short',
      'HEAD',
    ]);
    final value = await config();
    (value['profiles']['bitwild-profile']['source'] as Map)['ref'] = branch;
    await saveConfig(value);
    final calls = <List<String>>[];
    final resolver = WayfinderProfileResolver(
      dataDirectory: data,
      git: _spy(calls),
    );
    await resolver.resolve(project.path);
    await advanceSource();
    final pinned = await sourceCommit();
    final lock = await readLock();
    (lock['packages'] as Map)['bitwild-profile']['resolved_commit'] = pinned;
    await File(
      p.join(project.path, 'wayfinder.lock'),
    ).writeAsString(jsonEncode(lock));
    calls.clear();
    final result = await resolver.resolve(project.path);
    expect(result.reused, isFalse);
    expect(await lockCommit(), pinned);
    expect(calls.where(_fetches).map((call) => call.take(2).toList()), [
      ['remote', 'update'],
    ]);
    expect(
      await resolver.select(p.join(project.path, 'knowledge')),
      isA<SelectedProfile>(),
    );
  });

  test('git ignores the repository variables of a hook or worktree', () async {
    final unrelated = await Directory(p.join(temp.path, 'unrelated')).create();
    await _git(unrelated.path, ['init', '-q']);
    final environment = {
      ...Platform.environment,
      'GIT_DIR': p.join(unrelated.path, '.git'),
      'GIT_WORK_TREE': unrelated.path,
    };
    final resolver = WayfinderProfileResolver(
      dataDirectory: data,
      git: (arguments, {workingDirectory, cancel}) => runGit(
        arguments,
        workingDirectory: workingDirectory,
        cancel: cancel,
        environment: environment,
      ),
    );
    await resolver.resolve(project.path);
    expect(await lockCommit(), await sourceCommit());
    expect(
      await resolver.select(p.join(project.path, 'knowledge')),
      isA<SelectedProfile>(),
    );
    final mirror = await Directory(p.join(data.path, 'profiles'))
        .list()
        .where(
          (entry) => entry is Directory && p.basename(entry.path) != 'packages',
        )
        .single;
    final gitDir = await runGit(
      ['rev-parse', '--git-dir'],
      workingDirectory: mirror.path,
      environment: environment,
    );
    expect(gitDir.text.trim(), '.');
  });

  test('a package that extends itself fails at get', () async {
    await commitPackage('a', {
      'format': 3,
      'id': 'loop-a',
      'release': '1',
      'implements': {'id': 'okf', 'release': '0.2'},
      'extends': {'path': 'b'},
      'rules': <Object?>[],
    });
    await commitPackage('b', {
      'format': 3,
      'id': 'loop-b',
      'release': '1',
      'implements': {'id': 'okf', 'release': '0.2'},
      'extends': {'path': 'a'},
      'rules': <Object?>[],
    }, tag: 'loop');
    await bindOnly('loop-a', {'git': source.path, 'ref': 'loop', 'path': 'a'});
    await expectLater(
      WayfinderProfileResolver(dataDirectory: data).resolve(project.path),
      throwsA(
        isA<WayfinderProfileResolutionException>().having(
          (error) => error.message,
          'message',
          'Profile loop-a extends itself through loop-a, loop-b.',
        ),
      ),
    );
  });

  group('a child Profile package ships rules', () {
    Map<String, Object?> childPackage(Map<String, Object?> check) => {
      'format': 3,
      'id': 'client-profile',
      'release': '2026.3',
      'implements': {'id': 'okf', 'release': '0.2'},
      'extends': {'path': 'profiles/bitwild'},
      'docs': 'https://client.example/profile/README.md',
      'rules': [
        {
          'id': 'type-allowed',
          'category': 'vocabulary',
          'severity': 'error',
          'status': 'stable',
          'description':
              'A client concept is a Decision, an Analysis or a Question.',
          'message': 'Client bundles do not use the {type} type.',
          'check': check,
          if (!check.containsKey('builtin'))
            'tests': {
              'valid': [
                {'type': 'Decision'},
              ],
              'invalid': [
                {'type': 'Guide'},
              ],
            },
        },
      ],
    };

    const typeSubset = {
      'subject': 'concept',
      'schema': {
        'properties': {
          'type': {
            'enum': ['Decision', 'Analysis', 'Question'],
          },
        },
      },
    };

    late String bundle;

    Future<void> commitChild(Map<String, Object?> package, String tag) async {
      final child = Directory(p.join(source.path, 'child'));
      await child.create();
      await File(
        p.join(child.path, 'wayfinder-profile.json'),
      ).writeAsString(jsonEncode(package));
      await _git(source.path, ['add', '.']);
      await _git(source.path, ['commit', '-q', '-m', 'Child Profile $tag']);
      await _git(source.path, ['tag', tag]);
    }

    Future<void> configure(String ref) => bindOnly(
      'client-profile',
      {'git': source.path, 'ref': ref, 'path': 'child'},
      additions: {
        'actors': {
          'process:fixture': {'name': 'Fixture process'},
        },
        'tags': [
          {'name': 'governance', 'description': 'Governance topic'},
        ],
      },
    );

    setUp(() async {
      await commitChild(childPackage(typeSubset), 'child-good');
      await commitChild(
        childPackage({'builtin': 'nonexistent-check'}),
        'child-bad',
      );
      await commitChild({
        ...childPackage(typeSubset),
        'id': 'someone-else',
      }, 'child-misnamed');
      final fixture = Directory(
        '../../packages/wayfinder/test/fixtures/configured-project/knowledge',
      );
      bundle = p.join(project.path, 'knowledge');
      await for (final entity in fixture.list()) {
        if (entity is File) {
          await entity.copy(p.join(bundle, p.basename(entity.path)));
        }
      }
      await configure('child-good');
    });

    test('its rules add findings in the child namespace', () async {
      final resolved = await WayfinderProfileResolver(
        dataDirectory: data,
      ).resolve(project.path);
      expect(resolved.packages[_client]?.extendsId, _bitwild);
      expect(resolved.packages[_bitwild]?.extendsId, isNull);
      final lock = await readLock();
      expect((lock['packages']['client-profile'] as Map).keys, [
        'source',
        'requested_ref',
        'resolved_commit',
        'path',
        'release',
        'extends',
      ]);
      final commit = resolved.packages[_client]!.commit;

      final (code, report) = await validateJson(bundle);
      expect(code, 1);
      final profile = report['profile'] as Map<String, dynamic>;
      expect(profile['state'], 'FAIL');
      expect(profile['id'], 'client-profile');
      expect(profile['release'], '2026.3');
      expect(profile['chain'], [
        {'id': 'bitwild-profile', 'release': '2026.3', 'commit': commit},
        {'id': 'client-profile', 'release': '2026.3', 'commit': commit},
      ]);
      expect(profile['findings'], [
        {
          'id': 'client-profile/type-allowed',
          'severity': 'error',
          'message': 'Client bundles do not use the Guide type.',
          'location': {'path': 'sample.md'},
          'profile_release': '2026.3',
          'help_uri': 'https://client.example/profile/README.md#type-allowed',
        },
      ]);
      expect(report['engine'], {'okf': okfVersion});
    });

    test(
      'a package the engine cannot evaluate is NOT ASSESSED, never partial',
      () async {
        await get();
        final lockFile = File(p.join(project.path, 'wayfinder.lock'));
        final locked = await lockFile.readAsString();

        await configure('child-bad');
        await expectLater(
          get(),
          throwsA(
            isA<WayfinderProfileResolutionException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('cannot be evaluated by this validator'),
                contains(
                  'unknown builtin nonexistent-check; this wayfinder provides '
                  'files-present, path-targets-exist, matches-generated at '
                  'rules[0].check.builtin',
                ),
              ),
            ),
          ),
        );
        expect(await lockFile.readAsString(), locked);

        // Only what a plan read is in the cache, so plan the parent at the
        // commit the hand-written lock below names.
        await bindOnly('bitwild-profile', {
          'git': source.path,
          'ref': 'child-bad',
          'path': 'profiles/bitwild',
        });
        await WayfinderProfileResolver(dataDirectory: data).plan(project.path);
        await configure('child-bad');
        final raw = await File(
          p.join(project.path, 'wayfinder.json'),
        ).readAsString();
        final bad = await _gitOutput(source.path, [
          'rev-parse',
          'child-bad^{commit}',
        ]);
        await lockFile.writeAsString(
          jsonEncode({
            'lock_version': 1,
            'configuration_sha256':
                WayfinderProfileResolver.canonicalConfigurationSha256(raw),
            'packages': {
              'bitwild-profile': {
                'source': source.path,
                'requested_ref': 'child-bad',
                'resolved_commit': bad,
                'path': 'profiles/bitwild',
                'release': '2026.3',
              },
              'client-profile': {
                'source': source.path,
                'requested_ref': 'child-bad',
                'resolved_commit': bad,
                'path': 'child',
                'release': '2026.3',
                'extends': 'bitwild-profile',
              },
            },
          }),
        );
        final (code, report) = await validateJson(bundle);
        expect(code, 2);
        expect((report['okf'] as Map)['state'], 'PASS');
        final profile = report['profile'] as Map<String, dynamic>;
        expect(profile['state'], 'NOT ASSESSED');
        expect(profile['findings'], isEmpty);
        final diagnostic = (report['diagnostics'] as List).single as Map;
        expect(diagnostic['id'], 'wayfinder/profile-unsupported');
        expect(
          diagnostic['message'],
          contains('unknown builtin nonexistent-check'),
        );
        expect(report['gate'], {'state': 'INCOMPLETE'});
      },
    );

    test(
      'a package-declared parent keeps its findings byte-identical',
      () async {
        final index = File(p.join(bundle, 'index.md'));
        await index.writeAsString(
          (await index.readAsString()).replaceFirst(
            'A sample guide.',
            'An edited guide.',
          ),
        );
        Future<List<Object?>> findings() async {
          await get();
          final (_, report) = await validateJson(bundle);
          return (report['profile'] as Map)['findings'] as List<Object?>;
        }

        final child = await findings();
        await bindOnly(
          'bitwild-profile',
          {'git': source.path, 'ref': 'child-good', 'path': 'profiles/bitwild'},
          additions: {
            'actors': {
              'process:fixture': {'name': 'Fixture process'},
            },
            'tags': [
              {'name': 'governance', 'description': 'Governance topic'},
            ],
          },
        );
        final parent = await findings();
        expect(parent.map((f) => (f! as Map)['id']), [
          'bitwild-profile/index-current',
        ]);
        expect(
          jsonEncode([
            for (final finding in child)
              if (((finding! as Map)['id'] as String).startsWith('bitwild-'))
                finding,
          ]),
          jsonEncode(parent),
        );
        expect(child.map((f) => (f! as Map)['id']).toSet(), {
          'bitwild-profile/index-current',
          'client-profile/type-allowed',
        });
      },
    );

    test('a package must declare the id the configuration names', () async {
      await configure('child-misnamed');
      await expectLater(
        WayfinderProfileResolver(dataDirectory: data).resolve(project.path),
        throwsA(
          isA<WayfinderProfileResolutionException>()
              .having(
                (error) => error.diagnostic,
                'diagnostic',
                DiagnosticCode.profileInvalid,
              )
              .having(
                (error) => error.message,
                'message',
                contains(
                  'declares id someone-else; the configuration names it '
                  'client-profile',
                ),
              ),
        ),
      );
    });
  });

  test(
    'missing Profile source does not prevent independent OKF validation or graph',
    () async {
      final fixture = Directory(
        '../../packages/wayfinder/test/fixtures/configured-project/knowledge',
      );
      await for (final entity in fixture.list()) {
        if (entity is File) {
          await entity.copy(
            p.join(project.path, 'knowledge', p.basename(entity.path)),
          );
        }
      }
      final value = await config();
      (value['profiles']['bitwild-profile']['source'] as Map)['ref'] =
          'missing-ref';
      await saveConfig(value);
      final bundle = p.join(project.path, 'knowledge');
      final (code, report) = await validateJson(bundle);
      expect(code, 2);
      expect((report['okf'] as Map)['state'], 'PASS');
      expect((report['profile'] as Map)['state'], 'NOT ASSESSED');
      final graph = await projectWayfinderGraph(bundle);
      expect(graph.exitCode, 0);
      expect(graph.toJson(), contains('nodes'));
      await expectLater(
        get(),
        throwsA(
          isA<WayfinderProfileResolutionException>().having(
            (error) => error.message,
            'message',
            contains('missing-ref'),
          ),
        ),
      );
      expect(
        await File(p.join(project.path, 'wayfinder.lock')).exists(),
        isFalse,
      );
    },
  );

  test(
    'validate is read-only until get prepares the selected Profile',
    () async {
      final fixture = Directory(
        '../../packages/wayfinder/test/fixtures/configured-project/knowledge',
      );
      await for (final entity in fixture.list()) {
        if (entity is File) {
          await entity.copy(
            p.join(project.path, 'knowledge', p.basename(entity.path)),
          );
        }
      }
      final value = await config();
      value['profiles']['bitwild-profile']['actors'] = {
        'process:fixture': {'name': 'Fixture process'},
      };
      value['profiles']['bitwild-profile']['tags'] = [
        {'name': 'governance', 'description': 'Governance topic'},
      ];
      await saveConfig(value);
      final bundle = p.join(project.path, 'knowledge');
      final (unresolvedCode, unresolved) = await validateJson(bundle);
      expect(unresolvedCode, 2);
      expect((unresolved['okf'] as Map)['state'], 'PASS');
      expect((unresolved['profile'] as Map)['state'], 'NOT ASSESSED');
      expect(
        await File(p.join(project.path, 'wayfinder.lock')).exists(),
        isFalse,
      );
      await get();
      final lock = File(p.join(project.path, 'wayfinder.lock'));
      expect(await lock.exists(), isTrue);
      final lockedBytes = await lock.readAsBytes();
      final (code, report) = await validateJson(bundle);
      expect(code, 0);
      expect((report['profile'] as Map)['state'], 'PASS');
      expect(await lock.readAsBytes(), lockedBytes);

      (value['profiles']['bitwild-profile']['tags'] as List).add({
        'name': 'new-topic',
        'description': 'A new project topic',
      });
      await saveConfig(value);
      final (staleCode, stale) = await validateJson(bundle);
      expect(staleCode, 2);
      expect((stale['okf'] as Map)['state'], 'PASS');
      expect((stale['profile'] as Map)['state'], 'NOT ASSESSED');
      expect(await lock.readAsBytes(), lockedBytes);
    },
  );

  test('validate --fix writes generated indexes, then passes', () async {
    final bundle = p.join(project.path, 'knowledge');
    await File(p.join(bundle, 'log.md')).writeAsString(
      '# Bundle Update Log\n\n## 2026-10-01\n\n'
      '* **Creation**: Created the bundle.\n',
    );
    await Directory(p.join(bundle, 'billing')).create();
    await File(p.join(bundle, 'billing', 'invoice.md')).writeAsString(
      '---\ntype: Guide\ntitle: Invoice\n'
      'description: How invoices are issued.\nstatus: stable\n---\n\n'
      '# Invoice\n',
    );
    await File(p.join(bundle, 'index.md')).writeAsString(
      '---\nokf_version: "0.2"\n---\n\n# Bundle\n\n'
      '* [Knowledge Log](log.md)\n\n# Directories\n\n'
      '* [billing](billing/)\n',
    );
    final resolver = WayfinderProfileResolver(dataDirectory: data);
    await resolver.resolve(project.path);

    final failing = await validateWithProfileSources(
      bundle,
      resolver: resolver,
    );
    expect(failing.exitCode, 1);
    expect(
      failing.toTextLines(),
      contains(contains('bitwild-profile/index-current')),
    );

    final fixing = await validateWithProfileSources(
      bundle,
      resolver: resolver,
      fix: true,
    );
    expect(fixing.exitCode, 0);
    final output = fixing.toTextLines().toList();
    expect(output.take(2), [
      'Fix: wrote billing/index.md',
      'Fix: wrote index.md',
    ]);
    expect(output, contains('Profile bitwild-profile 2026.3: PASS'));
    expect(
      await File(p.join(bundle, 'billing', 'index.md')).readAsString(),
      '# Guide\n\n* [Invoice](invoice.md) - How invoices are issued.\n',
    );
    final fixed = await _snapshot(bundle);

    final (code, again) = await validateJson(bundle, fix: true);
    expect(code, 0);
    expect(again['fix'], {'written': <String>[]});
    expect(again['diagnostics'], isEmpty);
    expect((again['profile'] as Map)['state'], 'PASS');
    expect(await _snapshot(bundle), fixed);
  });

  test('a Profile with no Bitwild resolves and validates on its own', () async {
    final acme = Directory(p.join(source.path, 'acme'));
    await acme.create();
    await File(p.join(acme.path, 'wayfinder-profile.json')).writeAsString(
      jsonEncode({
        'format': 3,
        'id': 'acme-notes',
        'release': '1.0',
        'implements': {'id': 'okf', 'release': '0.2'},
        'docs': 'https://git.acme.example/notes-profile/blob/v1.0/README.md',
        'types': [
          {'name': 'Runbook', 'description': 'Steps to operate a system'},
        ],
        'rules': [
          {
            'id': 'known-type',
            'category': 'vocabulary',
            'severity': 'error',
            'status': 'stable',
            'description': 'Every concept type MUST be declared.',
            'message': 'Type {type} is not declared.',
            'check': {
              'subject': 'concept',
              'schema': {
                'properties': {
                  'type': {r'$ref': r'#/$defs/type-name'},
                },
              },
            },
            'tests': {
              'slots': {
                'profile.types': ['Runbook'],
              },
              'valid': [
                {'type': 'Runbook'},
              ],
              'invalid': [
                {'type': 'Memo'},
              ],
            },
          },
        ],
        r'$defs': {
          'type-name': {r'$ref': r'#/$defs/profile.types'},
        },
      }),
    );
    await _git(source.path, ['add', '.']);
    await _git(source.path, ['commit', '-q', '-m', 'Acme Profile']);
    await _git(source.path, ['tag', 'acme-v1.0']);
    final fixture = Directory(
      '../../packages/wayfinder/test/fixtures/configured-project/knowledge',
    );
    final bundle = p.join(project.path, 'knowledge');
    await for (final entity in fixture.list()) {
      if (entity is File) {
        await entity.copy(p.join(bundle, p.basename(entity.path)));
      }
    }
    final entry = {
      'source': {'git': source.path, 'ref': 'acme-v1.0', 'path': 'acme'},
      'applies_to': ['./knowledge'],
      'actors': {
        'process:fixture': {'name': 'Fixture process'},
      },
      'tags': [
        {'name': 'governance', 'description': 'Governance topic'},
      ],
    };
    await saveConfig({
      'version': 1,
      'profiles': {'acme-notes': entry},
    });
    final resolver = WayfinderProfileResolver(dataDirectory: data);
    final resolved = await resolver.resolve(project.path);
    final acmeId = ProfileId.parse('acme-notes');
    expect(resolved.packages.keys, [acmeId]);
    final lock = await readLock();
    expect((lock['packages'] as Map).keys, ['acme-notes']);
    expect(lock['packages']['acme-notes']['release'], '1.0');

    var (code, report) = await validateJson(bundle);
    expect(code, 1);
    expect((report['profile'] as Map)['release'], '1.0');
    expect((report['profile'] as Map)['findings'], [
      {
        'id': 'acme-notes/known-type',
        'severity': 'error',
        'message': 'Type Guide is not declared.',
        'location': {'path': 'sample.md'},
        'profile_release': '1.0',
        'help_uri':
            'https://git.acme.example/notes-profile/blob/v1.0/README.md'
            '#known-type',
      },
    ]);
    expect(report['gate'], {'state': 'FAIL'});

    entry['types'] = [
      {'name': 'Guide', 'description': 'A guide'},
    ];
    await saveConfig({
      'version': 1,
      'profiles': {'acme-notes': entry},
    });
    await get();
    (code, report) = await validateJson(bundle);
    expect(code, 0);
    expect((report['profile'] as Map)['state'], 'PASS');
    expect((report['profile'] as Map)['findings'], isEmpty);
    expect((report['diagnostics'] as List).map((d) => (d as Map)['id']), [
      'wayfinder/project-type',
    ]);
    expect(report['gate'], {'state': 'PASS'});
  });

  group('select', () {
    late Map<String, String> tags;
    late List<List<String>> calls;
    late WayfinderProfileResolver resolver;
    late String bundle;

    /// Plans the current configuration, as `get` would, so the Profile
    /// cache holds each package the plan reads, even one that fails it.
    Future<void> cacheConfigured() async {
      try {
        await resolver.plan(project.path);
      } on WayfinderException {
        // The package was read and kept before it failed.
      }
      calls.clear();
    }

    Future<void> writeLock(Map<String, Object?> packages) async {
      final raw = await File(
        p.join(project.path, 'wayfinder.json'),
      ).readAsString();
      await File(p.join(project.path, 'wayfinder.lock')).writeAsString(
        jsonEncode({
          'lock_version': 1,
          'configuration_sha256':
              WayfinderProfileResolver.canonicalConfigurationSha256(raw),
          'packages': packages,
        }),
      );
    }

    Map<String, Object?> locked(
      String tag,
      String path, {
      String release = '2026.3',
      String? extendsId,
    }) => {
      'source': source.path,
      'requested_ref': tag,
      'resolved_commit': tags[tag]!,
      'path': path,
      'release': release,
      'extends': ?extendsId,
    };

    setUp(() async {
      Map<String, Object?> package(String id, {Object? extend}) => {
        'format': 3,
        'id': id,
        'release': '2026.3',
        'implements': {'id': 'okf', 'release': '0.2'},
        'extends': ?extend,
        'rules': <Object?>[],
      };
      await commitPackage(
        'child',
        package('client-profile', extend: {'path': 'profiles/bitwild'}),
        tag: 'arm-child',
      );
      await commitPackage(
        'misnamed',
        package('someone-else'),
        tag: 'arm-misnamed',
      );
      await commitPackage('unsupported', {
        ...package('client-profile'),
        'format': 4,
      }, tag: 'arm-unsupported');
      await commitPackage('copy', package('bitwild-profile'), tag: 'arm-copy');
      await commitPackage(
        'hostile',
        jsonDecode(
              await File(
                p.join(
                  'test',
                  'project',
                  'fixtures',
                  'hostile-pattern',
                  'wayfinder-profile.json',
                ),
              ).readAsString(),
            )
            as Map<String, Object?>,
        tag: 'arm-hostile',
      );
      tags = {
        for (final tag in [
          'v2026.3',
          'arm-child',
          'arm-misnamed',
          'arm-unsupported',
          'arm-copy',
          'arm-hostile',
        ])
          tag: await _gitOutput(source.path, ['rev-parse', '$tag^{commit}']),
      };
      calls = [];
      resolver = WayfinderProfileResolver(
        dataDirectory: data,
        git: _spy(calls),
      );
      await resolver.resolve(project.path);
      bundle = p.join(project.path, 'knowledge');
      calls.clear();
    });

    tearDown(() {
      expect(calls, isEmpty, reason: 'select never runs Git');
    });

    Future<EngineDiagnostic> reason({String? configPath, String? at}) async {
      final selection = await resolver.select(
        at ?? bundle,
        configPath: configPath,
      );
      expect(selection, isA<UnselectedProfile>());
      return (selection as UnselectedProfile).reasons.single;
    }

    /// The status of the binding [id], which must be [state] and report
    /// exactly what [select] reports for the bundle.
    Future<ProfileBindingStatus> agrees(
      ProfileBindingState state, {
      ProfileId? id,
      WayfinderProfileResolver? using,
    }) async {
      final reading = using ?? resolver;
      final status = (await reading.status(project.path)).of(id ?? _bitwild)!;
      expect(status.state, state);
      switch (await reading.select(bundle)) {
        case UnselectedProfile(:final reasons):
          expect(status.diagnostic?.toJson(), reasons.single.toJson());
          expect(status.diagnostic?.remedy, reasons.single.remedy);
          expect(status.diagnostic?.lockChange, reasons.single.lockChange);
        case SelectedProfile(:final notes):
          expect(status.diagnostic, isNull);
          expect(
            status.notes.map((note) => note.toJson()),
            notes.map((note) => note.toJson()),
          );
      }
      // The lock change is data exactly where the lock is why.
      expect(status.lockChange?.state, switch (state) {
        ProfileBindingState.lockMissing ||
        ProfileBindingState.lockStale => state,
        _ => null,
      });
      if (status.lockChange case final change?) {
        expect(change.reason, status.diagnostic?.message);
      }
      // ...and its diagnostic carries the kind, for a host to word.
      expect(status.diagnostic?.lockChange, status.lockChange?.kind);
      return status;
    }

    test('selects the locked chain with its commits', () async {
      final selection = await resolver.select(bundle) as SelectedProfile;
      expect(selection.profile.selected.id, _bitwild);
      expect(selection.commits, {_bitwild: tags['v2026.3']});
      expect(selection.config?.path, 'wayfinder.json');
      final status = await agrees(ProfileBindingState.resolved);
      expect(status.chain.map((locked) => locked.commit), [tags['v2026.3']]);
      expect(status.missing, isEmpty);
      expect(status.lockChange, isNull);
      Map<String, Object?> current(String root) => {
        'profile': 'bitwild-profile',
        'root': root,
        'path': '$root/bitwild-profile',
        'state': 'current',
        'installed': {'release': '2026.3', 'commit': tags['v2026.3']},
      };
      expect(status.toJson(), {
        'id': 'bitwild-profile',
        'state': 'resolved',
        'source': {
          'git': source.path,
          'ref': 'v2026.3',
          'path': 'profiles/bitwild',
        },
        'applies_to': ['knowledge'],
        'chain': [
          {'id': 'bitwild-profile', ...locked('v2026.3', 'profiles/bitwild')},
        ],
        'missing': <Object?>[],
        'copies': [
          {
            'id': 'bitwild-profile',
            'location': source.path,
            'has_mirror': true,
            'has_package': true,
          },
        ],
        'lock_change': null,
        'diagnostic': null,
        'notes': <Object?>[],
        'skill_directories': [
          current('.claude/skills'),
          current('.agents/skills'),
        ],
      });
    });

    test('status reports each binding, in id order', () async {
      final solo = ProfileId.parse('solo-profile');
      await commitPackage('solo', {
        'format': 3,
        'id': 'solo-profile',
        'release': '1.0',
        'implements': {'id': 'okf', 'release': '0.2'},
        'rules': <Object?>[],
      }, tag: 'arm-solo');
      await Directory(p.join(project.path, 'other')).create();
      final value = await config();
      value['profiles']['solo-profile'] = {
        'source': {'git': source.path, 'ref': 'arm-solo', 'path': 'solo'},
        'applies_to': ['./other'],
      };
      await saveConfig(value);
      await resolver.resolve(project.path);
      calls.clear();

      var status = await resolver.status(project.path);
      expect(status.resolved, isTrue);
      expect(status.bindings.map((binding) => binding.id), [_bitwild, solo]);

      // One read of the lock serves the project's lockChange and every
      // binding, so all of them describe the same lock even while a get
      // replaces it; select reads it once too.
      for (final read in [
        () => resolver.status(project.path),
        () => resolver.select(bundle),
      ]) {
        final opens = _LockOpens();
        await IOOverrides.runWithIOOverrides(read, opens);
        expect(opens.count, 1);
      }
      expect(status.of(solo)!.appliesTo, ['other']);
      expect(status.toJson(), containsPair('resolved', true));

      final locked = status.of(solo)!.chain.single;
      await File(
        p.join(
          data.path,
          'profiles',
          'packages',
          '${sha256.convert(utf8.encode('${locked.commit}\u0000solo'))}.json',
        ),
      ).delete();
      status = await resolver.status(project.path);
      expect(status.resolved, isFalse);
      expect(status.of(_bitwild)!.state, ProfileBindingState.resolved);
      expect(status.of(solo)!.state, ProfileBindingState.cacheMissing);
      expect(status.of(solo)!.missing.map((package) => package.toJson()), [
        locked.toJson(),
      ]);
      expect(
        status.of(solo)!.diagnostic?.code,
        DiagnosticCode.profileUnresolved,
      );
    });

    test("status names each skill directory and each member's local copy, "
        'without Git', () async {
      await bindOnly('client-profile', {
        'git': source.path,
        'ref': 'arm-child',
        'path': 'child',
      });
      await resolver.resolve(project.path);
      calls.clear();
      final commit = tags['arm-child']!;
      const claude = '.claude/skills/bitwild-profile';
      const agents = '.agents/skills/bitwild-profile';
      List<(ProfileId, String, bool, bool)> copies(
        ProfileBindingStatus status,
      ) => [
        for (final copy in status.copies)
          (copy.locked.id, copy.location, copy.hasMirror, copy.hasPackage),
      ];
      List<(String, ProfileSkillDirectoryState)> directories(
        ProfileBindingStatus status,
      ) => [
        for (final directory in status.skillDirectories)
          (directory.path, directory.state),
      ];

      var status = await agrees(ProfileBindingState.resolved, id: _client);
      expect(status.chain.map((locked) => locked.id), [_bitwild, _client]);
      expect(copies(status), [
        (_bitwild, source.path, true, true),
        (_client, source.path, true, true),
      ]);
      // Only the root ships a skill.
      expect(directories(status), [
        (claude, ProfileSkillDirectoryState.current),
        (agents, ProfileSkillDirectoryState.current),
      ]);
      expect(status.skillDirectories.first.installed, (
        id: _bitwild,
        release: '2026.3',
        commit: commit,
      ));
      expect(status.notes, isEmpty);

      await Directory(p.join(project.path, claude)).delete(recursive: true);
      await File(
        p.join(project.path, agents, '.wayfinder-profile'),
      ).writeAsString(
        ProfileSkills.markerText((
          id: _bitwild,
          release: '2026.2',
          commit: 'f' * 40,
        )),
      );
      status = await agrees(ProfileBindingState.resolved, id: _client);
      expect(directories(status), [
        (claude, ProfileSkillDirectoryState.missing),
        (agents, ProfileSkillDirectoryState.stale),
      ]);
      expect(status.skillDirectories.last.toJson(), {
        'profile': 'bitwild-profile',
        'root': '.agents/skills',
        'path': agents,
        'state': 'stale',
        'installed': {'release': '2026.2', 'commit': 'f' * 40},
      });
      expect(
        status.notes.single.message,
        'Profile bitwild-profile skill in $claude and $agents is not the '
        'locked commit $commit.',
      );
      expect(status.notes.single.remedy, DiagnosticRemedy.resolveProfiles);

      // Something that is not the Profile's own is in the way.
      await File(p.join(project.path, claude)).writeAsString('mine');
      status = await agrees(ProfileBindingState.resolved, id: _client);
      expect(directories(status).first, (
        claude,
        ProfileSkillDirectoryState.unmarked,
      ));

      // Selection reads package files, so it needs no mirror; a download
      // would contact the source to bring one back.
      await Directory(
        p.join(
          data.path,
          'profiles',
          sha256.convert(utf8.encode(source.path)).toString(),
        ),
      ).delete(recursive: true);
      status = await agrees(ProfileBindingState.resolved, id: _client);
      expect(copies(status), [
        (_bitwild, source.path, false, true),
        (_client, source.path, false, true),
      ]);

      await File(
        p.join(
          data.path,
          'profiles',
          'packages',
          '${sha256.convert(utf8.encode('$commit\u0000profiles/bitwild'))}.json',
        ),
      ).delete();
      status = await agrees(ProfileBindingState.cacheMissing, id: _client);
      expect(copies(status), [
        (_bitwild, source.path, false, false),
        (_client, source.path, false, true),
      ]);
      expect(status.missing.map((locked) => locked.id), [_bitwild]);
      expect(status.diagnostic?.remedy, DiagnosticRemedy.resolveProfiles);
      expect(status.skillDirectories, isEmpty);
      expect(status.toJson()['copies'], [
        {
          'id': 'bitwild-profile',
          'location': source.path,
          'has_mirror': false,
          'has_package': false,
        },
        {
          'id': 'client-profile',
          'location': source.path,
          'has_mirror': false,
          'has_package': true,
        },
      ]);
    });

    test('config-missing when the named file does not exist', () async {
      final missing = p.join(project.path, 'missing.json');
      final diagnostic = await reason(configPath: missing);
      expect(diagnostic.code, DiagnosticCode.configMissing);
      expect(diagnostic.message, 'Configuration file $missing does not exist.');
    });

    test('config-invalid when wayfinder.json does not parse', () async {
      await File(p.join(project.path, 'wayfinder.json')).writeAsString('{');
      final diagnostic = await reason();
      expect(diagnostic.code, DiagnosticCode.configInvalid);
      expect(diagnostic.location?.path, 'wayfinder.json');
      await expectLater(
        resolver.status(project.path),
        throwsA(
          isA<WayfinderException>().having(
            (error) => error.code,
            'code',
            'config-invalid',
          ),
        ),
      );
    });

    test('bundle-unbound when no entry applies to the bundle', () async {
      final other = await Directory(p.join(project.path, 'other')).create();
      final diagnostic = await reason(at: other.path);
      expect(diagnostic.code, DiagnosticCode.bundleUnbound);
      expect(
        diagnostic.message,
        'Bundle ${other.path} is not listed in wayfinder.json.',
      );
    });

    test('profile-unresolved without a lock', () async {
      await File(p.join(project.path, 'wayfinder.lock')).delete();
      final diagnostic = await reason();
      expect(diagnostic.code, DiagnosticCode.profileUnresolved);
      expect(diagnostic.message, 'Profile lock is missing or unreadable.');
      expect(diagnostic.remedy, DiagnosticRemedy.resolveProfiles);
      expect(diagnostic.location?.path, 'wayfinder.json');
      final status = await agrees(ProfileBindingState.lockMissing);
      expect(status.chain, isEmpty);
      expect(status.copies, isEmpty);
      expect(status.lockChange?.toJson(), {
        'kind': 'lock-missing',
        'reason': 'Profile lock is missing or unreadable.',
        'profile': null,
        'packages': <Object?>[],
      });
    });

    test('profile-unresolved when the configuration changed', () async {
      final value = await config();
      value['profiles']['bitwild-profile']['tags'] = [
        {'name': 'new-topic', 'description': 'A new topic'},
      ];
      await saveConfig(value);
      final diagnostic = await reason();
      expect(diagnostic.code, DiagnosticCode.profileUnresolved);
      expect(
        diagnostic.message,
        'Profile lock is stale: the configuration changed after the lock was '
        'written.',
      );
      expect(diagnostic.remedy, DiagnosticRemedy.resolveProfiles);
      // The cause, as data a host words: the command says `after wayfinder
      // get`, as it did when the library named the command.
      expect(diagnostic.lockChange, ProfileLockChangeKind.configurationChanged);
      expect(
        (await agrees(ProfileBindingState.lockStale)).lockChange?.kind,
        ProfileLockChangeKind.configurationChanged,
      );
    });

    test('profile-unresolved when the lock lacks the chain', () async {
      await writeLock({
        'client-profile': locked(
          'arm-child',
          'child',
          extendsId: 'bitwild-profile',
        ),
      });
      final diagnostic = await reason();
      expect(diagnostic.code, DiagnosticCode.profileUnresolved);
      expect(
        diagnostic.message,
        'Profile lock has no complete chain for Profile bitwild-profile.',
      );
      expect(diagnostic.remedy, DiagnosticRemedy.resolveProfiles);
      final change = (await agrees(ProfileBindingState.lockStale)).lockChange!;
      expect(change.kind, ProfileLockChangeKind.chainMissing);
      expect(change.profile, _bitwild);
    });

    group('profile-unresolved when the lock records another', () {
      String message(String git, String ref, String path) =>
          'Profile lock records bitwild-profile from $git at $ref ($path); '
          'the configuration names ${source.path} at v2026.3 '
          '(profiles/bitwild).';

      Future<void> agreesSourceChanged() async {
        final change = (await agrees(
          ProfileBindingState.lockStale,
        )).lockChange!;
        expect(change.kind, ProfileLockChangeKind.sourceChanged);
        expect(change.profile, _bitwild);
        expect(change.packages, [_bitwild]);
      }

      test('source', () async {
        final other = p.join(project.path, 'elsewhere');
        await writeLock({
          'bitwild-profile': {
            ...locked('v2026.3', 'profiles/bitwild'),
            'source': other,
          },
        });
        final diagnostic = await reason();
        expect(diagnostic.code, DiagnosticCode.profileUnresolved);
        expect(
          diagnostic.message,
          message(other, 'v2026.3', 'profiles/bitwild'),
        );
        await agreesSourceChanged();
      });

      test('ref', () async {
        await writeLock({
          'bitwild-profile': locked('arm-child', 'profiles/bitwild'),
        });
        final diagnostic = await reason();
        expect(diagnostic.code, DiagnosticCode.profileUnresolved);
        expect(
          diagnostic.message,
          message(source.path, 'arm-child', 'profiles/bitwild'),
        );
        await agreesSourceChanged();
      });

      test('path', () async {
        await writeLock({
          'bitwild-profile': {
            ...locked('arm-copy', 'copy'),
            'requested_ref': 'v2026.3',
          },
        });
        final diagnostic = await reason();
        expect(diagnostic.code, DiagnosticCode.profileUnresolved);
        expect(diagnostic.message, message(source.path, 'v2026.3', 'copy'));
        await agreesSourceChanged();
      });
    });

    test('profile-unresolved when the cache lacks a locked package', () async {
      await data.delete(recursive: true);
      final diagnostic = await reason();
      expect(diagnostic.code, DiagnosticCode.profileUnresolved);
      expect(
        diagnostic.message,
        'Profile bitwild-profile at ${source.path} (${tags['v2026.3']}) is '
        'not in the local cache.',
      );
      expect(diagnostic.remedy, DiagnosticRemedy.resolveProfiles);
      final status = await agrees(ProfileBindingState.cacheMissing);
      expect(status.missing.map((locked) => locked.commit), [tags['v2026.3']]);
      expect(status.chain, status.missing);
      expect(status.copies.map((copy) => copy.toJson()), [
        {
          'id': 'bitwild-profile',
          'location': source.path,
          'has_mirror': false,
          'has_package': false,
        },
      ]);
    });

    test('profile-unresolved when only the mirror survives, as a 0.2 cache '
        'left it', () async {
      await Directory(
        p.join(data.path, 'profiles', 'packages'),
      ).delete(recursive: true);
      final diagnostic = await reason();
      expect(diagnostic.code, DiagnosticCode.profileUnresolved);
      expect(
        diagnostic.message,
        'Profile bitwild-profile at ${source.path} (${tags['v2026.3']}) has '
        'no package file in the local cache, as in a cache an earlier '
        'Wayfinder wrote.',
      );
      expect(diagnostic.remedy, DiagnosticRemedy.resolveProfilesFromMirror);
      final copy = (await agrees(
        ProfileBindingState.cacheMissing,
      )).copies.single;
      expect((copy.hasMirror, copy.hasPackage), (true, false));
    });

    test('profile-unresolved when the package release differs', () async {
      await writeLock({
        'bitwild-profile': locked(
          'v2026.3',
          'profiles/bitwild',
          release: '2026.9',
        ),
      });
      final diagnostic = await reason();
      expect(diagnostic.code, DiagnosticCode.profileUnresolved);
      expect(
        diagnostic.message,
        'Profile bitwild-profile at ${tags['v2026.3']} declares release '
        '2026.3; the lock records 2026.9.',
      );
      expect(diagnostic.remedy, DiagnosticRemedy.resolveProfiles);
      final status = await agrees(ProfileBindingState.lockStale);
      expect(status.chain, hasLength(1));
      expect(status.lockChange?.toJson(), {
        'kind': 'package-changed',
        'reason': diagnostic.message,
        'profile': 'bitwild-profile',
        'packages': ['bitwild-profile'],
      });
    });

    test('profile-unresolved when the package parent differs', () async {
      await bindOnly('client-profile', {
        'git': source.path,
        'ref': 'arm-child',
        'path': 'child',
      });
      await cacheConfigured();
      await writeLock({'client-profile': locked('arm-child', 'child')});
      final diagnostic = await reason();
      expect(diagnostic.code, DiagnosticCode.profileUnresolved);
      expect(
        diagnostic.message,
        'Profile client-profile at ${tags['arm-child']} declares another '
        'parent than the lock records.',
      );
      expect(diagnostic.remedy, DiagnosticRemedy.resolveProfiles);
      final change = (await agrees(
        ProfileBindingState.lockStale,
        id: _client,
      )).lockChange!;
      expect(change.kind, ProfileLockChangeKind.packageChanged);
      expect(change.packages, [_client]);
    });

    test('profile-invalid when the package declares another id', () async {
      await bindOnly('client-profile', {
        'git': source.path,
        'ref': 'arm-misnamed',
        'path': 'misnamed',
      });
      await cacheConfigured();
      await writeLock({'client-profile': locked('arm-misnamed', 'misnamed')});
      final diagnostic = await reason();
      expect(diagnostic.code, DiagnosticCode.profileInvalid);
      expect(
        diagnostic.message,
        'Profile package misnamed at ${source.path} (${tags['arm-misnamed']}) '
        'declares id someone-else; the lock names it client-profile.',
      );
      await agrees(ProfileBindingState.packageInvalid, id: _client);
    });

    test('profile-unsupported when the package format is unknown', () async {
      await bindOnly('client-profile', {
        'git': source.path,
        'ref': 'arm-unsupported',
        'path': 'unsupported',
      });
      await cacheConfigured();
      await writeLock({
        'client-profile': locked('arm-unsupported', 'unsupported'),
      });
      final diagnostic = await reason();
      expect(diagnostic.code, DiagnosticCode.profileUnsupported);
      expect(diagnostic.message, contains('package format 4 is not supported'));
      await agrees(ProfileBindingState.packageUnsupported, id: _client);
    });

    test('profile-timeout when reading a package runs past the bound, and the '
        'mirror is free again', () async {
      final bounded = WayfinderProfileResolver(
        dataDirectory: data,
        git: _spy(calls),
        packageTimeout: const Duration(milliseconds: 300),
      );
      await bindOnly('hostile-profile', {
        'git': source.path,
        'ref': 'arm-hostile',
        'path': 'hostile',
      });
      final watch = Stopwatch()..start();
      await expectLater(
        bounded.plan(project.path),
        throwsA(
          isA<WayfinderProfileResolutionException>()
              .having((error) => error.code, 'code', 'profile-timeout')
              .having(
                (error) => error.diagnostic,
                'diagnostic',
                DiagnosticCode.profileTimeout,
              )
              // Where the parse stopped depends on the runner's speed;
              // profile_package_bound_test names the rule exactly.
              .having(
                (error) => error.message,
                'message',
                startsWith(
                  'Profile package hostile at ${source.path} '
                  '(${tags['arm-hostile']}) cannot be evaluated by this '
                  'validator: did not finish within 300 milliseconds at ',
                ),
              ),
        ),
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 20)));
      expect(
        await WayfinderFileLock.isHeld(
          File(
            p.join(
              data.path,
              'profiles',
              '${sha256.convert(utf8.encode(source.path))}.lock',
            ),
          ),
        ),
        isFalse,
      );
      calls.clear();

      await writeLock({
        'hostile-profile': locked('arm-hostile', 'hostile', release: '1.0'),
      });
      final selection = await bounded.select(bundle) as UnselectedProfile;
      expect(selection.reasons.single.code, DiagnosticCode.profileTimeout);
      await agrees(
        ProfileBindingState.packageTimeout,
        id: _hostile,
        using: bounded,
      );
      final validation = await validateWithProfileSources(
        bundle,
        resolver: bounded,
      );
      expect(validation.gate, GateState.incomplete);
      expect(validation.diagnostics.map((diagnostic) => diagnostic.id), [
        'wayfinder/profile-timeout',
      ]);
    });

    test('profile-composition when the project repeats a chain name', () async {
      final value = await config();
      value['profiles']['bitwild-profile']['tags'] = [
        {'name': 'draft', 'description': 'Collides with an OKF status'},
      ];
      await saveConfig(value);
      await writeLock({
        'bitwild-profile': locked('v2026.3', 'profiles/bitwild'),
      });
      final diagnostic = await reason();
      expect(diagnostic.code, DiagnosticCode.profileComposition);
      expect(
        diagnostic.message,
        'Profile bitwild-profile: The project declares tag draft, which '
        'equals an OKF status value.',
      );
      await agrees(ProfileBindingState.compositionFailed);
    });
  });
}

Future<Map<String, List<int>>> _snapshot(String root) async => {
  await for (final entity in Directory(root).list(recursive: true))
    if (entity is File)
      p.relative(entity.path, from: root): await entity.readAsBytes(),
};

Future<void> _git(String directory, List<String> arguments) async {
  final result = await Process.run(
    'git',
    arguments,
    workingDirectory: directory,
  );
  if (result.exitCode != 0) {
    fail('git ${arguments.join(' ')} failed: ${result.stderr}');
  }
}

Future<String> _gitOutput(String directory, List<String> arguments) async {
  final result = await Process.run(
    'git',
    arguments,
    workingDirectory: directory,
  );
  if (result.exitCode != 0) {
    fail('git ${arguments.join(' ')} failed: ${result.stderr}');
  }
  return result.stdout.toString().trim();
}

GitRunner _spy(List<List<String>> calls) =>
    (arguments, {workingDirectory, cancel}) {
      calls.add(arguments);
      return runGit(
        arguments,
        workingDirectory: workingDirectory,
        cancel: cancel,
      );
    };

bool _fetches(List<String> call) => const {
  'clone',
  'fetch',
  'remote',
  'pull',
  'ls-remote',
}.contains(call.first);

/// Counts the `wayfinder.lock` files opened while it is in force.
final class _LockOpens extends IOOverrides {
  var count = 0;

  @override
  File createFile(String path) {
    if (p.basename(path) == 'wayfinder.lock') count++;
    return super.createFile(path);
  }

  // The inherited type lookup passes the native call a path without its
  // terminating NUL, so the real lookup runs outside the overrides instead.
  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) => Zone
      .root
      .run(() => FileSystemEntity.type(path, followLinks: followLinks));
}

/// Simulate a competing writer before its snapshot is available for reread.
final class _SnapshotWrites extends IOOverrides {
  _SnapshotWrites({required this.failures, required this.code});
  final int failures;
  final int code;
  final paths = <String>[];

  @override
  File createFile(String path) {
    if (p.basename(p.dirname(path)) == 'packages' &&
        p.basename(path).contains('.json.tmp-')) {
      paths.add(path);
      if (paths.length <= failures) {
        throw PathAccessException(path, OSError('busy', code));
      }
    }
    return super.createFile(path);
  }

  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) => Zone
      .root
      .run(() => FileSystemEntity.type(path, followLinks: followLinks));
}
