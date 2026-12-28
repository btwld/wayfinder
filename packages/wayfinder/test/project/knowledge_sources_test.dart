import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/knowledge.dart' show KnowledgeFailureCode;
import 'package:wayfinder/project.dart';
import 'package:wayfinder/wayfinder.dart';

import 'support.dart';

final _handbook = KnowledgeSourceId.parse('handbook');
final _other = KnowledgeSourceId.parse('other');
const _copies = '.wayfinder/knowledge';

void main() {
  late Directory temp;
  late Directory project;
  late Directory data;
  late Directory repository;
  late File config;
  late File lock;
  late List<List<String>> calls;
  late WayfinderKnowledgeSources sources;

  Future<void> write(Directory root, String path, String text) async {
    final file = File(p.join(root.path, path));
    await file.parent.create(recursive: true);
    await file.writeAsString(text);
  }

  Future<String> commit(Directory root, [String message = 'Change']) async {
    await fixtureGit(root.path, ['add', '-A']);
    await fixtureGit(root.path, ['commit', '-q', '-m', message]);
    return fixtureGit(root.path, ['rev-parse', 'HEAD']);
  }

  Future<Directory> initialize(String name) async {
    final root = await Directory(p.join(temp.path, name)).create();
    await fixtureGit(root.path, ['init', '-q', '-b', 'main']);
    await fixtureGit(root.path, ['config', 'user.email', 'test@example.test']);
    await fixtureGit(root.path, ['config', 'user.name', 'Wayfinder Test']);
    await fixtureGit(root.path, ['config', 'maintenance.auto', 'false']);
    return root;
  }

  Future<Directory> knowledgeRepository(String name) async {
    final root = await initialize(name);
    await write(root, 'README.md', 'Not knowledge.\n');
    await write(
      root,
      'bundles/team/index.md',
      '# Team\n\n* [How we choose](decide.md)\n',
    );
    await write(root, 'bundles/team/decide.md', _document('Decide'));
    await write(root, 'bundles/team/assets/logo.svg', '<svg/>\n');
    await write(root, 'bundles/sales/index.md', '# Sales\n');
    await commit(root, 'Knowledge');
    return root;
  }

  WayfinderKnowledgeSource source(
    Directory repository, {
    String ref = 'main',
    List<String> bundles = const ['bundles/team'],
  }) => WayfinderKnowledgeSource(
    git: repository.path,
    ref: ref,
    bundles: bundles,
  );

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('wayfinder-knowledge-');
    temp = Directory(await temp.resolveSymbolicLinks());
    project = await initialize('project');
    data = Directory(p.join(temp.path, 'data'));
    repository = await knowledgeRepository('repository');
    config = File(p.join(project.path, 'wayfinder.json'));
    lock = File(p.join(project.path, 'wayfinder.lock'));
    calls = [];
    sources = WayfinderKnowledgeSources(
      WayfinderProfileResolver(
        dataDirectory: data,
        git: (arguments, {workingDirectory, cancel}) {
          calls.add(arguments);
          return runGit(
            arguments,
            workingDirectory: workingDirectory,
            cancel: cancel,
          );
        },
      ),
    );
  });

  tearDown(() => temp.delete(recursive: true));

  Future<void> configure(
    void Function(WayfinderConfigEditor editor) change,
  ) async {
    final editor = await config.exists()
        ? WayfinderConfigEditor.parse(await config.readAsString())
        : WayfinderConfigEditor.empty();
    change(editor);
    await config.writeAsString(editor.encode(minimal: true));
  }

  Future<ProfileLock> readLock() async =>
      ProfileLock.tryParse(jsonDecode(await lock.readAsString()))!;

  File copied(String path, {KnowledgeSourceId? id}) =>
      File(p.join(project.path, _copies, (id ?? _handbook).value, path));

  /// Every file of the project outside `.git`, with its bytes and its
  /// modification time, so that rewriting the same bytes shows too.
  Future<Map<String, Object>> snapshot() async => {
    await for (final entity in project.list(
      recursive: true,
      followLinks: false,
    ))
      if (entity is File &&
          !p.isWithin(p.join(project.path, '.git'), entity.path))
        p.relative(entity.path, from: project.path): (
          await entity.readAsString(),
          (await entity.stat()).modified,
        ),
  };

  Matcher failure(String code, [Object? message]) => isA<WayfinderException>()
      .having((error) => error.code, 'code', code)
      .having((error) => error.message, 'message', message ?? anything);

  group('get', () {
    test('pins the commit and copies only the chosen bundles', () async {
      await configure(
        (editor) => editor.setKnowledgeSource(_handbook, source(repository)),
      );
      final [status] = await sources.get(project.path);
      final head = await fixtureGit(repository.path, ['rev-parse', 'HEAD']);
      expect(status.problem, isNull);
      expect(status.written, isTrue);
      expect(status.commit, head);
      expect(status.bundles, ['$_copies/handbook/bundles/team']);
      expect((await readLock()).knowledgeSources[_handbook]!.commit, head);
      expect(
        (await snapshot()).keys,
        unorderedEquals([
          'wayfinder.json',
          'wayfinder.lock',
          '$_copies/.gitignore',
          '$_copies/handbook/.wayfinder-knowledge',
          '$_copies/handbook/bundles/team/index.md',
          '$_copies/handbook/bundles/team/decide.md',
          '$_copies/handbook/bundles/team/assets/logo.svg',
        ]),
      );
      expect(
        await copied('bundles/team/decide.md').readAsString(),
        _document('Decide'),
      );
    });

    test('writes nothing and runs no Git the second time', () async {
      await sources.put(project.path, _handbook, source(repository));
      final before = await snapshot();
      calls.clear();
      expect((await sources.get(project.path)).single.written, isFalse);
      expect((await sources.restore(project.path)).single.written, isFalse);
      expect(calls, isEmpty);
      expect(await snapshot(), before);
    });

    test('runs no Git command that reaches a remote when a fetch is '
        'refused', () async {
      await configure(
        (editor) => editor.setKnowledgeSource(_handbook, source(repository)),
      );
      final before = await snapshot();
      final asked = <ProfileFetch>[];
      final [status] = await sources.get(
        project.path,
        allowFetch: (fetch) {
          asked.add(fetch);
          return false;
        },
      );
      expect(status.problem, isA<ProfileFetchRequiredException>());
      expect(asked.single.location, repository.path);
      expect(calls.where(gitMayReachRemote), isEmpty);
      expect(await snapshot(), before);
    });

    test('a source that fails leaves the others', () async {
      await sources.put(project.path, _handbook, source(repository));
      await copied('bundles/team/decide.md').parent.delete(recursive: true);
      final broken = p.join(temp.path, 'absent');
      await configure(
        (editor) => editor.setKnowledgeSource(
          KnowledgeSourceId.parse('broken'),
          source(Directory(broken)),
        ),
      );
      final [first, second] = await sources.get(project.path);
      expect(
        first.problem,
        failure('knowledge-source-unresolved', contains(broken)),
      );
      expect(first.commit, isNull);
      expect(second.problem, isNull);
      expect(await copied('bundles/team/decide.md').exists(), isTrue);
      expect((await readLock()).knowledgeSources.keys, [_handbook]);
    });

    test('a file name that is not UTF-8 stops only the source that holds '
        'it', () async {
      final blob = await fixtureGit(repository.path, [
        'rev-parse',
        'HEAD:README.md',
      ]);
      final odd = await _tree(
        repository,
        '100644 blob $blob\tcaf\xe9.md',
        encoding: latin1,
      );
      final team = await fixtureGit(repository.path, [
        'rev-parse',
        'HEAD:bundles/team',
      ]);
      for (final (branch, entries) in [
        ('inside', '040000 tree $odd\tteam'),
        ('outside', '040000 tree $odd\tsales\n040000 tree $team\tteam'),
      ]) {
        final bundles = await _tree(repository, entries);
        final root = await _tree(
          repository,
          '040000 tree $bundles\tbundles\n100644 blob $blob\tcaf\xe9.md\n'
          '040000 tree $team\tknowledge',
          encoding: latin1,
        );
        final commit = await fixtureGit(repository.path, [
          'commit-tree',
          root,
          '-m',
          branch,
        ]);
        await fixtureGit(repository.path, ['branch', branch, commit]);
      }
      await configure(
        (editor) => editor
          ..setKnowledgeSource(_handbook, source(repository, ref: 'inside'))
          ..setKnowledgeSource(_other, source(repository, ref: 'outside')),
      );
      final [inside, outside] = await sources.get(project.path);
      expect(
        inside.problem,
        failure('knowledge-source-unresolved', contains('not UTF-8')),
      );
      expect(outside.problem, isNull);
      expect(
        await copied('bundles/team/decide.md', id: _other).exists(),
        isTrue,
      );
      expect((await readLock()).knowledgeSources.keys, [_other]);
      final found = await sources.inspect(
        project.path,
        repository.path,
        ref: 'outside',
      );
      expect(found.bundles.single.path, 'knowledge');
      await expectLater(
        sources.put(project.path, _handbook, source(repository, ref: 'inside')),
        throwsA(failure('knowledge-source-unresolved', contains('not UTF-8'))),
      );
    });

    test('rewrites the copy when the bundles changed', () async {
      await sources.put(
        project.path,
        _handbook,
        source(repository, bundles: ['bundles/sales', 'bundles/team']),
      );
      await configure(
        (editor) => editor.setKnowledgeSource(_handbook, source(repository)),
      );
      final [stale] = await WayfinderKnowledgeSources.status(project.path);
      expect(stale.problem, failure('knowledge-copy-stale'));
      expect((await sources.get(project.path)).single.written, isTrue);
      expect(await copied('bundles/sales/index.md').exists(), isFalse);
    });

    test('refuses content that is not what its commit names', () async {
      final altered = WayfinderKnowledgeSources(
        WayfinderProfileResolver(
          dataDirectory: data,
          git: (arguments, {workingDirectory, cancel}) async {
            final result = await runGit(
              arguments,
              workingDirectory: workingDirectory,
              cancel: cancel,
            );
            return arguments.contains('show')
                ? GitResult(result.exitCode, [
                    result.stdout.first ^ 1,
                    ...result.stdout.skip(1),
                  ], result.stderr)
                : result;
          },
        ),
      );
      await expectLater(
        altered.put(project.path, _handbook, source(repository)),
        throwsA(failure('knowledge-source-unresolved', contains('as listed'))),
      );
      expect(await snapshot(), isEmpty);
    });

    test('deletes what a stopped write left', () async {
      await sources.put(project.path, _handbook, source(repository));
      final before = await snapshot();
      final marker = await copied('.wayfinder-knowledge').readAsString();
      for (final name in ['.handbook.staged-1-2', '.handbook.old-1-2']) {
        await write(project, '$_copies/$name/.wayfinder-knowledge', marker);
      }
      await sources.get(project.path);
      expect(await snapshot(), before);
    });

    test('leaves the lock of a project without wayfinder.json', () async {
      await sources.put(project.path, _handbook, source(repository));
      await config.delete();
      final before = await lock.readAsString();
      expect(await sources.get(project.path), isEmpty);
      expect(await lock.readAsString(), before);
    });

    test('keeps the bytes and the executable bit of thousands of '
        'files', () async {
      const count = 1200;
      for (var index = 0; index < count; index++) {
        await write(repository, 'bundles/team/many/$index.md', '$index\n' * 3);
      }
      final binary = File(p.join(repository.path, 'bundles/team/data.bin'));
      await binary.writeAsBytes([for (var i = 0; i < 70000; i++) i % 256]);
      await write(repository, 'bundles/team/empty.md', '');
      await write(repository, 'bundles/team/run.sh', '#!/bin/sh\n');
      await fixtureGit(repository.path, ['add', '-A']);
      await fixtureGit(repository.path, [
        'update-index',
        '--chmod=+x',
        'bundles/team/run.sh',
      ]);
      await fixtureGit(repository.path, ['commit', '-q', '-m', 'Many']);

      await sources.put(project.path, _handbook, source(repository));
      expect(
        await copied('bundles/team/data.bin').readAsBytes(),
        await binary.readAsBytes(),
      );
      expect(await copied('bundles/team/empty.md').length(), 0);
      for (var index = 0; index < count; index++) {
        expect(
          await copied('bundles/team/many/$index.md').readAsString(),
          '$index\n' * 3,
        );
      }
      expect(calls.where((call) => call.first == 'show').length, lessThan(10));
      if (!Platform.isWindows) {
        final mode = (await copied('bundles/team/run.sh').stat()).mode;
        expect(mode & 0x40, isNot(0));
      }
    });
  });

  group('put', () {
    test('creates the files of a project that has none', () async {
      await sources.put(project.path, _handbook, source(repository));
      expect(jsonDecode(await config.readAsString()), {
        'version': 1,
        'knowledge_sources': {'handbook': source(repository).toJson()},
      });
      expect((await readLock()).packages, isEmpty);
    });

    test('writes nothing when the source fails', () async {
      for (final (source, problem) in [
        (
          source(repository, ref: 'absent'),
          failure('knowledge-source-unresolved', contains('absent')),
        ),
        (
          source(repository, bundles: ['bundles/absent']),
          failure('knowledge-source-unresolved', contains('bundles/absent')),
        ),
        (source(repository, bundles: ['../team']), failure('config-invalid')),
      ]) {
        await expectLater(
          sources.put(project.path, _handbook, source),
          throwsA(problem),
        );
        expect(await snapshot(), isEmpty);
      }
    });

    test('changes the bundles and keeps the commit', () async {
      final first = await sources.put(
        project.path,
        _handbook,
        source(repository),
      );
      await write(repository, 'bundles/team/new.md', '# New\n');
      await commit(repository);
      final second = await sources.put(
        project.path,
        _handbook,
        source(repository, bundles: ['bundles/sales']),
      );
      expect(second.commit, first.commit);
      expect(await copied('bundles/sales/index.md').exists(), isTrue);
      expect(await copied('bundles/team').parent.list().length, 1);
    });

    test('refuses to run while another operation changes the '
        'project', () async {
      await configure(
        (editor) => editor.setKnowledgeSource(_handbook, source(repository)),
      );
      var refused = false;
      final writer = WayfinderKnowledgeSources(
        WayfinderProfileResolver(
          dataDirectory: data,
          git: (arguments, {workingDirectory, cancel}) async {
            if (!refused) {
              refused = true;
              await expectLater(
                sources.put(project.path, _other, source(repository)),
                throwsA(isA<ProfileResolutionBusyException>()),
              );
            }
            return runGit(
              arguments,
              workingDirectory: workingDirectory,
              cancel: cancel,
            );
          },
        ),
      );
      expect((await writer.get(project.path)).single.problem, isNull);
      expect(refused, isTrue);
    });
  });

  group('restore', () {
    late (String, String) files;

    setUp(() async {
      await sources.put(project.path, _handbook, source(repository));
      files = (await config.readAsString(), await lock.readAsString());
      calls.clear();
    });

    Future<void> expectFilesKept() async =>
        expect((await config.readAsString(), await lock.readAsString()), files);

    test('brings back a deleted copy without the network', () async {
      final before = (await snapshot()).keys;
      await Directory(
        p.join(project.path, '.wayfinder'),
      ).delete(recursive: true);
      final [status] = await sources.restore(
        project.path,
        allowFetch: (_) => fail('The mirror holds the commit.'),
      );
      expect(status.written, isTrue);
      expect((await snapshot()).keys, unorderedEquals(before));
      expect(calls.where(gitMayReachRemote), isEmpty);
      await expectFilesKept();
    });

    test('keeps the locked commit when the ref moved', () async {
      await write(repository, 'bundles/team/decide.md', '# Moved\n');
      await commit(repository);
      await copied('.wayfinder-knowledge').parent.delete(recursive: true);
      await data.delete(recursive: true);
      final fetches = <ProfileFetchKind>[];
      await sources.restore(
        project.path,
        allowFetch: (fetch) {
          fetches.add(fetch.kind);
          return true;
        },
      );
      expect(fetches, [ProfileFetchKind.clone]);
      expect(
        await copied('bundles/team/decide.md').readAsString(),
        _document('Decide'),
      );
      await expectFilesKept();
    });

    test('follows a lock that another person moved, and reads no stale '
        'copy meanwhile', () async {
      await write(repository, 'bundles/team/decide.md', '# Moved\n');
      final moved = await commit(repository);
      await lock.writeAsString(
        files.$2.replaceAll(
          (await readLock()).knowledgeSources[_handbook]!.commit,
          moved,
        ),
      );
      final [stale] = await WayfinderKnowledgeSources.status(project.path);
      expect(stale.problem, failure('knowledge-copy-stale'));
      expect(stale.bundles, isEmpty);
      final [refused] = await sources.restore(
        project.path,
        allowFetch: (_) => false,
      );
      expect(refused.problem, isA<ProfileFetchRequiredException>());
      expect(refused.commit, moved);
      final [restored] = await sources.restore(project.path);
      expect(restored.problem, isNull);
      expect(
        await copied('bundles/team/decide.md').readAsString(),
        '# Moved\n',
      );
    });

    test('resolves no source that the lock does not pin', () async {
      await configure(
        (editor) => editor.setKnowledgeSource(_other, source(repository)),
      );
      files = (await config.readAsString(), files.$2);
      final [_, other] = await sources.restore(project.path);
      expect(other.problem, failure('knowledge-source-unlocked'));
      expect(calls, isEmpty);
      await expectFilesKept();
    });

    test('deletes the copy of a source the project no longer names', () async {
      await sources.put(project.path, _other, source(repository));
      await configure((editor) => editor.removeKnowledgeSource(_other));
      final stray = File(p.join(project.path, _copies, 'mine', 'note.md'));
      await stray.create(recursive: true);
      await sources.restore(project.path);
      expect(await copied('', id: _other).parent.exists(), isTrue);
      expect(
        await Directory(p.join(project.path, _copies, 'other')).exists(),
        isFalse,
      );
      expect(await stray.exists(), isTrue);
    });
  });

  group('update', () {
    test('says which documents change, then moves only that source', () async {
      final second = await knowledgeRepository('second');
      await sources.put(project.path, _handbook, source(repository));
      final kept = await sources.put(project.path, _other, source(second));
      for (final root in [repository, second]) {
        await write(root, 'bundles/team/decide.md', '# Decide again\n');
        await write(root, 'bundles/team/new.md', '# New\n');
        await write(root, 'bundles/team/assets/logo.svg', '<svg></svg>\n');
        await write(root, 'bundles/sales/new.md', '# Not chosen\n');
        await File(p.join(root.path, 'bundles/team/index.md')).delete();
      }
      final moved = await commit(repository);
      await commit(second);

      final before = await snapshot();
      final update = await sources.planUpdate(project.path, _handbook);
      expect(await snapshot(), before);
      expect(update.isNewer, isTrue);
      expect(update.to, moved);
      expect(update.changes!.added, [
        (path: 'bundles/team/new.md', title: null),
      ]);
      expect(update.changes!.changed, [
        (path: 'bundles/team/decide.md', title: null),
      ]);
      expect(update.changes!.removed, [
        (path: 'bundles/team/index.md', title: null),
      ]);

      calls.clear();
      final status = await sources.update(update);
      expect(calls.where(gitMayReachRemote), isEmpty);
      expect(status.commit, moved);
      expect(await copied('bundles/team/new.md').exists(), isTrue);
      expect(await copied('bundles/team/index.md').exists(), isFalse);
      final pins = (await readLock()).knowledgeSources;
      expect(pins[_handbook]!.commit, moved);
      expect(pins[_other]!.commit, kept.commit);

      final again = await sources.planUpdate(project.path, _handbook);
      expect(again.isNewer, isFalse);
      expect(again.changes!.added, isEmpty);
    });

    test('names each document by its title in the new commit, or in the old '
        'one when it goes', () async {
      String titled(String title) => '---\ntype: Note\ntitle: $title\n---\n';
      await write(repository, 'bundles/team/gone.md', titled('Gone'));
      await write(repository, 'bundles/team/kept.md', titled('Before'));
      await commit(repository);
      await sources.put(project.path, _handbook, source(repository));
      await File(p.join(repository.path, 'bundles/team/gone.md')).delete();
      await write(repository, 'bundles/team/kept.md', titled('After'));
      await write(repository, 'bundles/team/a.md', titled("'  '"));
      await write(repository, 'bundles/team/b.md', titled('[broken'));
      await File(
        p.join(repository.path, 'bundles/team/c.md'),
      ).writeAsBytes(latin1.encode(titled('Caf\xe9')));
      await write(repository, 'bundles/team/d.md', titled('New'));
      await commit(repository);

      final before = await snapshot();
      calls.clear();
      final update = await sources.planUpdate(project.path, _handbook);
      expect(calls.where(gitMayReachRemote), hasLength(1));
      expect(await snapshot(), before);
      expect(update.changes!.added, [
        (path: 'bundles/team/a.md', title: null),
        (path: 'bundles/team/b.md', title: null),
        (path: 'bundles/team/c.md', title: null),
        (path: 'bundles/team/d.md', title: 'New'),
      ]);
      expect(update.changes!.changed, [
        (path: 'bundles/team/kept.md', title: 'After'),
      ]);
      expect(update.changes!.removed, [
        (path: 'bundles/team/gone.md', title: 'Gone'),
      ]);
    });

    test('plans without titles when Git cannot give the content', () async {
      await sources.put(project.path, _handbook, source(repository));
      await write(repository, 'bundles/team/new.md', _document('New'));
      await commit(repository);
      final broken = WayfinderKnowledgeSources(
        WayfinderProfileResolver(
          dataDirectory: data,
          git: (arguments, {workingDirectory, cancel}) async =>
              arguments.contains('show')
              ? const GitResult(128, [], 'fatal: bad object')
              : runGit(
                  arguments,
                  workingDirectory: workingDirectory,
                  cancel: cancel,
                ),
        ),
      );
      final update = await broken.planUpdate(project.path, _handbook);
      expect(update.changes!.added, [
        (path: 'bundles/team/new.md', title: null),
      ]);
    });

    test('is refused when the source changed after the plan', () async {
      await sources.put(project.path, _handbook, source(repository));
      await write(repository, 'bundles/team/new.md', '# New\n');
      await commit(repository);
      final update = await sources.planUpdate(project.path, _handbook);
      await sources.put(
        project.path,
        _handbook,
        source(repository, bundles: ['bundles/sales']),
      );
      await expectLater(
        sources.update(update),
        throwsA(failure('resolution-stale')),
      );
      await sources.remove(project.path, _handbook);
      await expectLater(
        sources.update(update),
        throwsA(failure('resolution-stale')),
      );
      await expectLater(
        sources.planUpdate(project.path, _handbook),
        throwsA(failure('knowledge-source-unknown')),
      );
    });

    test('is refused when the lock moved after the plan', () async {
      await sources.put(project.path, _handbook, source(repository));
      await write(repository, 'bundles/team/new.md', '# New\n');
      await commit(repository);
      final early = await sources.planUpdate(project.path, _handbook);
      await write(repository, 'bundles/team/newer.md', '# Newer\n');
      await commit(repository);
      await sources.update(await sources.planUpdate(project.path, _handbook));
      final before = await snapshot();
      await expectLater(
        sources.update(early),
        throwsA(failure('resolution-stale')),
      );
      expect(await snapshot(), before);
    });

    test('never fetches', () async {
      await sources.put(project.path, _handbook, source(repository));
      await write(repository, 'bundles/team/new.md', '# New\n');
      await commit(repository);
      final update = await sources.planUpdate(project.path, _handbook);
      await data.delete(recursive: true);
      calls.clear();
      await expectLater(
        sources.update(update),
        throwsA(failure('fetch-required')),
      );
      expect(calls.where(gitMayReachRemote), isEmpty);
    });

    test('works when the locked commit is gone from the repository', () async {
      await sources.put(project.path, _handbook, source(repository));
      await data.delete(recursive: true);
      await write(repository, 'bundles/team/decide.md', '# Rewritten\n');
      await fixtureGit(repository.path, ['add', '-A']);
      await fixtureGit(repository.path, [
        'commit',
        '-q',
        '--amend',
        '-m',
        'Rewritten',
      ]);
      await fixtureGit(repository.path, [
        'reflog',
        'expire',
        '--expire=now',
        '--all',
      ]);
      await fixtureGit(repository.path, ['gc', '-q', '--prune=now']);
      await copied('.wayfinder-knowledge').parent.delete(recursive: true);
      final [gone] = await sources.restore(project.path);
      expect(gone.problem, failure('knowledge-commit-unavailable'));
      final update = await sources.planUpdate(project.path, _handbook);
      expect(update.changes, isNull);
      expect((await sources.update(update)).problem, isNull);
    });
  });

  group('remove', () {
    test('takes the entry, the pin and the copy, and keeps the rest', () async {
      await sources.put(project.path, _handbook, source(repository));
      final before = await snapshot();
      await sources.put(project.path, _other, source(repository));
      calls.clear();
      await sources.remove(project.path, _other);
      expect(calls, isEmpty);
      final after = await snapshot();
      expect(after.keys, unorderedEquals(before.keys));
      expect(
        jsonDecode(await config.readAsString()),
        jsonDecode((before['wayfinder.json']! as (String, DateTime)).$1),
      );
      expect(
        await lock.readAsString(),
        (before['wayfinder.lock']! as (String, DateTime)).$1,
      );
    });

    test('takes both files with the last source of a project without '
        'Profiles', () async {
      await write(project, 'knowledge/index.md', '# Own\n');
      await sources.put(project.path, _handbook, source(repository));
      await sources.remove(project.path, _handbook);
      expect((await snapshot()).keys, ['knowledge/index.md']);
      expect(await WayfinderKnowledgeSources.status(project.path), isEmpty);
    });
  });

  group('inspect', () {
    test('names the default branch and the knowledge/ directory', () async {
      final root = await initialize('plain');
      await write(root, 'knowledge/index.md', '# Knowledge\n');
      final head = await commit(root);
      await fixtureGit(root.path, ['branch', '-m', 'trunk']);
      final found = await sources.inspect(project.path, root.path);
      expect(found.ref, 'trunk');
      expect(found.commit, head);
      expect(found.bundles, [(path: 'knowledge', documents: 0)]);
      expect(await snapshot(), isEmpty);
    });

    test('counts the documents that a reader lists', () async {
      final root = await initialize('counted');
      for (final path in [
        'index.md',
        'log.md',
        'one.md',
        'deep/index.md',
        'deep/two.md',
        'deep/.hidden.md',
        '.drafts/three.md',
        'data.json',
      ]) {
        await write(root, 'knowledge/$path', _document('Text'));
      }
      await commit(root);
      final found = await sources.inspect(project.path, root.path);
      expect(found.bundles, [(path: 'knowledge', documents: 2)]);

      await sources.put(
        project.path,
        _handbook,
        source(root, bundles: ['knowledge']),
      );
      final reader = await LocalKnowledgeProject.open(root: project, id: 'app');
      addTearDown(reader.close);
      final read = await reader.refresh();
      expect(read.bundles.single.concepts, hasLength(2));
      await read.release();

      // A copy would refuse the symbolic link; the count leaves it out.
      final blob = await fixtureGit(root.path, [
        'rev-parse',
        'HEAD:knowledge/one.md',
      ]);
      await fixtureGit(root.path, [
        'update-index',
        '--add',
        '--cacheinfo',
        '120000,$blob,knowledge/link.md',
      ]);
      await fixtureGit(root.path, ['commit', '-q', '-m', 'Link']);
      final linked = await sources.inspect(project.path, root.path);
      expect(linked.commit, isNot(found.commit));
      expect(linked.bundles, found.bundles);
    });

    test('names the bundles its own wayfinder.json has', () async {
      await write(
        repository,
        'wayfinder.json',
        jsonEncode({
          'version': 1,
          'profiles': {
            'bitwild-profile': {
              'source': {'git': '.', 'ref': 'main', 'path': 'profiles/bitwild'},
              'applies_to': ['./bundles/team', './bundles/absent'],
            },
          },
        }),
      );
      await commit(repository);
      expect(
        (await sources.inspect(
          project.path,
          repository.path,
          ref: 'main',
        )).bundles,
        [(path: 'bundles/team', documents: 1)],
      );
    });

    test(
      'says so when there is no bundle, no access or no permission',
      () async {
        expect(
          (await sources.inspect(project.path, repository.path)).bundles,
          isEmpty,
        );
        await expectLater(
          sources.inspect(project.path, p.join(temp.path, 'absent')),
          throwsA(failure('knowledge-source-unresolved')),
        );
        calls.clear();
        await expectLater(
          sources.inspect(project.path, 'https://user:secret@example.test/a'),
          throwsA(failure('config-invalid', contains('credentials'))),
        );
        await expectLater(
          sources.inspect(
            project.path,
            'https://example.test/a',
            allowFetch: (_) => false,
          ),
          throwsA(isA<ProfileFetchRequiredException>()),
        );
        expect(calls.where(gitMayReachRemote), isEmpty);
      },
    );
  });

  group('the copy', () {
    test('is invisible to Git and searchable in its own directory', () async {
      await sources.put(project.path, _handbook, source(repository));
      expect(
        await File(p.join(project.path, _copies, '.gitignore')).readAsString(),
        '/*/\n/.gitignore\n',
      );
      expect(
        await fixtureGit(project.path, ['status', '--porcelain']),
        ['?? wayfinder.json', '?? wayfinder.lock'].join('\n'),
      );
      if ((await Process.run('sh', ['-c', 'command -v rg'])).exitCode != 0) {
        markTestSkipped('ripgrep is not installed.');
        return;
      }
      Future<String> search(List<String> arguments) async => (await Process.run(
        'rg',
        ['--files-with-matches', 'Decide', ...arguments],
        workingDirectory: project.path,
      )).stdout.toString().trim();
      expect(
        await search(['$_copies/handbook/bundles/team']),
        '$_copies/handbook/bundles/team/decide.md',
      );
      expect(await search(['--hidden', '.']), isEmpty);
    });

    test('never replaces a directory without its marker', () async {
      final mine = File(p.join(project.path, _copies, 'handbook', 'mine.md'));
      await mine.create(recursive: true);
      calls.clear();
      await expectLater(
        sources.put(project.path, _handbook, source(repository)),
        throwsA(failure('knowledge-copy-unowned', contains('handbook'))),
      );
      expect(calls, isEmpty);
      expect((await snapshot()).keys, ['$_copies/handbook/mine.md']);
    });

    test('says that a directory is where its .gitignore goes', () async {
      final own = p.join(project.path, _copies, '.gitignore');
      await Directory(own).create(recursive: true);
      await configure(
        (editor) => editor.setKnowledgeSource(_handbook, source(repository)),
      );
      for (final [status] in [
        await sources.get(project.path),
        await sources.restore(project.path),
      ]) {
        expect(
          status.problem,
          failure('knowledge-copy-unowned', contains('.gitignore')),
        );
      }
    });

    test('never leaves the project through a symbolic link', () async {
      final outside = await Directory(p.join(temp.path, 'outside')).create();
      await Link(p.join(project.path, '.wayfinder')).create(outside.path);
      await expectLater(
        sources.put(project.path, _handbook, source(repository)),
        throwsA(failure('knowledge-copy-unowned', contains('symbolic link'))),
      );
      expect(await outside.list().isEmpty, isTrue);
    }, testOn: '!windows');

    test('refuses symbolic links, submodules and paths that leave the '
        'bundle', () async {
      Future<void> expectRefused(String ref, String message) => expectLater(
        sources.put(project.path, _handbook, source(repository, ref: ref)),
        throwsA(failure('knowledge-source-unresolved', contains(message))),
      );
      final head = await fixtureGit(repository.path, ['rev-parse', 'HEAD']);
      final blob = await fixtureGit(repository.path, [
        'rev-parse',
        'HEAD:README.md',
      ]);
      for (final (name, mode, object) in [
        ('link', '120000', blob),
        ('module', '160000', head),
      ]) {
        await fixtureGit(repository.path, ['checkout', '-q', '-b', name]);
        await fixtureGit(repository.path, [
          'update-index',
          '--add',
          '--cacheinfo',
          '$mode,$object,bundles/team/$name',
        ]);
        await fixtureGit(repository.path, ['commit', '-q', '-m', name]);
        await expectRefused(name, 'holds $name, which is not a regular file');
        await fixtureGit(repository.path, ['checkout', '-q', '-f', 'main']);
      }
      for (final (branch, name) in [('dots', '..'), ('git', '.GIT')]) {
        var object = await _tree(repository, '100644 blob $blob\tconfig');
        object = await _tree(repository, '040000 tree $object\t$name');
        object = await _tree(repository, '040000 tree $object\tteam');
        object = await _tree(repository, '040000 tree $object\tbundles');
        final crafted = await fixtureGit(repository.path, [
          'commit-tree',
          object,
          '-m',
          'Crafted',
        ]);
        await fixtureGit(repository.path, ['branch', branch, crafted]);
        await expectRefused(branch, 'not a path inside the bundle');
      }
      expect(await snapshot(), isEmpty);
    });

    test('stops above the limits before anything is written', () async {
      await write(repository, 'bundles/team/large.bin', 'x' * (33 << 20));
      await write(repository, 'bundles/sales/large.bin', 'y' * (33 << 20));
      await commit(repository);
      await expectLater(
        sources.put(
          project.path,
          _handbook,
          source(repository, bundles: ['bundles/team', 'bundles/sales']),
        ),
        throwsA(failure('knowledge-source-too-large', contains('64 MiB'))),
      );

      final blob = await fixtureGit(repository.path, [
        'rev-parse',
        'HEAD:README.md',
      ]);
      var tree = await _tree(
        repository,
        [
          for (var index = 0; index < 5001; index++)
            '100644 blob $blob\t${'$index'.padLeft(5, '0')}.md',
        ].join('\n'),
      );
      tree = await _tree(repository, '040000 tree $tree\tmany');
      final many = await fixtureGit(repository.path, [
        'commit-tree',
        tree,
        '-m',
        'Many',
      ]);
      await fixtureGit(repository.path, ['branch', 'many', many]);
      await expectLater(
        sources.put(
          project.path,
          _handbook,
          source(repository, ref: 'many', bundles: ['many']),
        ),
        throwsA(failure('knowledge-source-too-large', contains('5001 files'))),
      );

      await expectLater(
        sources.put(
          project.path,
          _handbook,
          source(
            repository,
            bundles: [
              for (var index = 0; index < 1000; index++)
                'bundles/${'$index'.padLeft(70, 'b')}',
            ],
          ),
        ),
        throwsA(failure('knowledge-source-too-large', contains('marker'))),
      );
      expect(await snapshot(), isEmpty);
    });
  });

  group('reading', () {
    test('finds the bundles of every source whose copy is current', () async {
      await write(project, 'knowledge/own.md', _document('Own'));
      await sources.put(project.path, _handbook, source(repository));
      await configure(
        (editor) => editor.setKnowledgeSource(_other, source(repository)),
      );
      final found = await WayfinderProject.discover(project);
      expect(found.bundles.map((bundle) => bundle.toJson()), [
        {
          'name': 'handbook/team',
          'path': '$_copies/handbook/bundles/team',
          'source': 'handbook',
        },
        {'name': 'knowledge', 'path': 'knowledge'},
      ]);
      expect(found.ownBundles.single.path, 'knowledge');
      final [current, missing] = found.knowledgeSources;
      expect(current.problem, isNull);
      expect(missing.problem, failure('knowledge-source-unlocked'));
      expect(
        (await WayfinderProject.discover(
          project,
          bundleName: 'handbook/team',
        )).bundles.single.source,
        _handbook,
      );
      expect(
        (await lookupWayfinderLiteral(found.bundles, 'Decide')).matches,
        hasLength(1),
      );

      final reader = await LocalKnowledgeProject.open(root: project, id: 'app');
      addTearDown(reader.close);
      final first = await reader.refresh();
      expect(first.bundles.map((bundle) => bundle.summary.path), [
        'knowledge',
        '$_copies/handbook/bundles/team',
      ]);
      await first.release();
      await Directory(p.join(project.path, _copies)).delete(recursive: true);
      final second = await reader.refresh();
      expect(second.bundles.single.summary.path, 'knowledge');
      await second.release();
    });

    test("a large copy leaves the capture budget to the project's own "
        'bundles', () async {
      await write(project, 'knowledge/own.md', _document('Own'));
      await write(repository, 'bundles/team/zoning.md', 'x' * 4000);
      await commit(repository);
      await sources.put(project.path, _handbook, source(repository));
      // One byte less than all the files that a capture reads.
      var budget = -1;
      for (final path in [
        'wayfinder.json',
        'wayfinder.lock',
        'knowledge/own.md',
        for (final name in ['decide.md', 'index.md', 'zoning.md'])
          '$_copies/handbook/bundles/team/$name',
      ]) {
        budget += await File(p.join(project.path, path)).length();
      }
      final reader = await LocalKnowledgeProject.open(
        root: project,
        id: 'app',
        maxCaptureBytes: budget,
      );
      addTearDown(reader.close);
      final snapshot = await reader.refresh();
      expect(
        [
          for (final bundle in snapshot.bundles)
            for (final file in bundle.files)
              if (file.captureFailure?.code == KnowledgeFailureCode.tooLarge)
                file.handle.path,
        ],
        ['zoning.md'],
      );
      await snapshot.release();
    });

    test('says why a project with only an unread source has no '
        'bundles', () async {
      await configure(
        (editor) => editor.setKnowledgeSource(_handbook, source(repository)),
      );
      await expectLater(
        WayfinderProject.discover(project),
        throwsA(failure('bundles-missing', contains('handbook'))),
      );
    });
  });

  group('beside Profiles', () {
    final bitwild = ProfileId.parse('bitwild-profile');
    late Directory profiles;
    late WayfinderProfileResolver resolver;

    setUp(() async {
      final root = await Directory(p.join(temp.path, 'bound')).create();
      (source: profiles, :project, :data) = await bitwildProject(root);
      config = File(p.join(project.path, 'wayfinder.json'));
      lock = File(p.join(project.path, 'wayfinder.lock'));
      resolver = WayfinderProfileResolver(dataDirectory: data);
      sources = WayfinderKnowledgeSources(resolver);
    });

    Future<void> moveBoth() async {
      await write(repository, 'bundles/team/new.md', '# New\n');
      await commit(repository);
      await write(profiles, 'NOTES.md', 'Moved.\n');
      await commit(profiles);
      await fixtureGit(profiles.path, ['tag', '-f', 'v2026.3']);
    }

    test(
      'a source keeps the Profile commits, and fetches no Profile',
      () async {
        await resolver.resolve(project.path);
        final before = await config.readAsString();
        final packages = jsonEncode((await readLock()).toJson()['packages']);
        await moveBoth();
        await sources.put(
          project.path,
          _handbook,
          source(repository),
          allowFetch: (fetch) => fetch.location == repository.path,
        );
        expect(jsonEncode((await readLock()).toJson()['packages']), packages);
        expect((await resolver.status(project.path)).lockChange, isNull);
        expect((await resolver.resolve(project.path)).reused, isTrue);
        await sources.remove(project.path, _handbook);
        expect(await config.readAsString(), before);
        expect((await resolver.resolve(project.path)).reused, isTrue);
      },
    );

    test('the lock goes with the last source while the Profiles are '
        'unresolved', () async {
      final before = await config.readAsString();
      await sources.put(project.path, _handbook, source(repository));
      await write(repository, 'bundles/team/new.md', '# New\n');
      final moved = await commit(repository);
      await sources.remove(project.path, _handbook);
      expect(await lock.exists(), isFalse);
      expect(await config.readAsString(), before);
      final again = await sources.put(
        project.path,
        _handbook,
        source(repository),
      );
      expect(again.commit, moved);
    });

    test('a source works before the Profiles resolve, and leaves them '
        'unresolved', () async {
      await sources.put(
        project.path,
        _handbook,
        source(repository),
        allowFetch: (fetch) => fetch.location == repository.path,
      );
      final pinned = (await readLock()).knowledgeSources[_handbook]!.commit;
      expect((await resolver.status(project.path)).lockChange, isNotNull);
      final result = await resolver.resolve(project.path);
      expect(result.packages, isNotEmpty);
      expect(result.knowledgeSources.single.commit, pinned);
      expect(result.knowledgeSources.single.written, isFalse);
    });

    test('get and upgrade do both, and a source that fails stops '
        'neither', () async {
      await configure((editor) {
        editor
          ..setKnowledgeSource(_handbook, source(repository))
          ..setKnowledgeSource(
            _other,
            source(Directory(p.join(temp.path, 'absent'))),
          );
      });
      final result = await resolver.resolve(project.path);
      expect(result.packages.keys, [bitwild]);
      final [handbook, other] = result.knowledgeSources;
      expect(handbook.written, isTrue);
      expect(other.problem, failure('knowledge-source-unresolved'));
      expect(result.toJson()['knowledge_sources'], hasLength(2));
      // The failing source does not make the Profiles stale either.
      expect((await resolver.status(project.path)).lockChange, isNull);
      final locked = await resolver.plan(project.path, lockedOnly: true);
      expect(locked.lockChanged, isFalse);
      expect(
        locked.knowledgeSources.last.problem,
        failure('knowledge-source-unlocked'),
      );

      await moveBoth();
      final plan = await resolver.plan(project.path, upgrade: true);
      expect(plan.knowledgeSources.first.written, isTrue);
      expect(await copied('bundles/team/new.md').exists(), isFalse);
      final upgraded = await resolver.apply(plan);
      expect(await copied('bundles/team/new.md').exists(), isTrue);
      expect(
        upgraded.knowledgeSources.first.commit,
        await fixtureGit(repository.path, ['rev-parse', 'HEAD']),
      );
      expect(
        upgraded.packages[bitwild]!.commit,
        await fixtureGit(profiles.path, ['rev-parse', 'HEAD']),
      );

      await configure(
        (editor) => editor
          ..removeKnowledgeSource(_handbook)
          ..removeKnowledgeSource(_other),
      );
      final removed = await resolver.resolve(project.path);
      expect(removed.removedKnowledge, ['$_copies/handbook']);
      expect(await Directory(p.join(project.path, _copies)).exists(), isFalse);
      expect((await resolver.resolve(project.path)).reused, isTrue);
    });
  });
}

String _document(String title) => '---\ntype: Decision\n---\n\n# $title\n';

/// Writes the Git tree that `git mktree` makes of [entries].
Future<String> _tree(
  Directory repository,
  String entries, {
  Encoding encoding = utf8,
}) async {
  final process = await Process.start('git', [
    'mktree',
  ], workingDirectory: repository.path);
  process.stdin.add(encoding.encode('$entries\n'));
  await process.stdin.close();
  final text = await process.stdout.transform(utf8.decoder).join();
  if (await process.exitCode != 0) {
    throw StateError(await process.stderr.transform(utf8.decoder).join());
  }
  return text.trim();
}
