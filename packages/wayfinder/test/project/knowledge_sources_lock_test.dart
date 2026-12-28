import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/project.dart';
import 'package:wayfinder/wayfinder.dart';

import 'support.dart';

final _handbook = KnowledgeSourceId.parse('handbook');
final _bitwild = ProfileId.parse('bitwild-profile');
final _commit = 'a' * 40;

const _source = WayfinderKnowledgeSource(
  git: 'https://example.test/handbook.git',
  ref: 'main',
  bundles: ['bundles/team'],
);

/// The lock's text as `get` writes it.
String _text(ProfileLock lock) =>
    '${const JsonEncoder.withIndent('  ').convert(lock.toJson())}\n';

void main() {
  group('wayfinder.lock', () {
    final json = {
      'lock_version': 1,
      'configuration_sha256': 'b' * 64,
      'packages': <String, Object?>{},
      'knowledge_sources': {
        'handbook': {
          'source': _source.git,
          'requested_ref': 'main',
          'resolved_commit': _commit,
        },
      },
    };

    test('holds knowledge sources without a Profile', () {
      final lock = ProfileLock.tryParse(json)!;
      expect(lock.packages, isEmpty);
      expect(lock.knowledgeSources[_handbook]!.commit, _commit);
      expect(lock.toJson(), json);
    });

    test('is read as absent when a source is malformed or none is left', () {
      Object? edited(Object? sources) => {
        ...json,
        'knowledge_sources': sources,
      };
      final source = (json['knowledge_sources']! as Map)['handbook'] as Map;
      for (final sources in [
        <String, Object?>{},
        null,
        {'Hand book': source},
        {
          'handbook': {...source, 'resolved_commit': 'main'},
        },
        {
          'handbook': {...source, 'path': 'bundles/team'},
        },
      ]) {
        expect(ProfileLock.tryParse(edited(sources)), isNull);
      }
      expect(
        ProfileLock.tryParse({...json}..remove('knowledge_sources')),
        isNull,
      );
      expect(ProfileLock.tryParse({...json, 'extra': 1}), isNull);
    });
  });

  group('resolving a project', () {
    late Directory temp;
    late Directory source;
    late Directory project;
    late File config;
    late File lock;
    late WayfinderProfileResolver resolver;
    late Map<String, List<int>> sourceFiles;

    setUpAll(() async => sourceFiles = await bitwildSourceFiles());

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('wayfinder-sources-');
      final Directory data;
      (:source, :project, :data) = await bitwildProject(
        temp,
        sourceFiles: sourceFiles,
      );
      config = File(p.join(project.path, 'wayfinder.json'));
      lock = File(p.join(project.path, 'wayfinder.lock'));
      resolver = WayfinderProfileResolver(dataDirectory: data);
      await resolver.resolve(project.path);
    });

    tearDown(() => temp.delete(recursive: true));

    Future<ProfileLock> readLock() async =>
        ProfileLock.tryParse(jsonDecode(await lock.readAsString()))!;

    Future<void> edit(
      void Function(WayfinderConfigEditor editor) change,
    ) async {
      final editor = WayfinderConfigEditor.parse(await config.readAsString());
      change(editor);
      await config.writeAsString(editor.encode(minimal: true));
    }

    /// Adds the handbook to `wayfinder.json` and its commit to the lock.
    Future<void> addLockedSource() async {
      await edit((editor) => editor.setKnowledgeSource(_handbook, _source));
      await lock.writeAsString(
        _text(
          ProfileLock(
            configurationSha256:
                WayfinderProfileResolver.canonicalConfigurationSha256(
                  await config.readAsString(),
                ),
            packages: (await readLock()).packages,
            knowledgeSources: {
              _handbook: LockedKnowledgeSource(
                git: _source.git,
                requestedRef: _source.ref,
                commit: _commit,
              ),
            },
          ),
        ),
      );
    }

    test(
      'a lock without sources has the shape and bytes it always had',
      () async {
        final text = await lock.readAsString();
        expect((jsonDecode(text) as Map).keys, [
          'lock_version',
          'configuration_sha256',
          'packages',
        ]);
        expect(_text(await readLock()), text);
      },
    );

    test(
      'a source the lock pins keeps its commit while Profiles move',
      () async {
        await addLockedSource();
        final pinned = await lock.readAsString();
        expect((await resolver.resolve(project.path)).reused, isTrue);
        expect(await lock.readAsString(), pinned);

        final before = (await readLock()).packages[_bitwild]!.commit;
        await File(p.join(source.path, 'NOTES.md')).writeAsString('Moved.\n');
        await fixtureGit(source.path, ['add', '.']);
        await fixtureGit(source.path, ['commit', '-q', '-m', 'Moved']);
        await fixtureGit(source.path, ['tag', '-f', 'v2026.3']);
        await resolver.resolve(project.path, upgrade: true);
        final after = await readLock();
        expect(after.packages[_bitwild]!.commit, isNot(before));
        expect(after.knowledgeSources[_handbook]!.commit, _commit);
      },
    );

    test('dropping the source keeps the commits of the Profiles', () async {
      final without = await lock.readAsString();
      await addLockedSource();
      await edit((editor) => editor.removeKnowledgeSource(_handbook));
      await resolver.resolve(project.path);
      expect(await lock.readAsString(), without);
    });

    test('a source no lock pins is refused, and nothing is written', () async {
      final before = await lock.readAsString();
      await edit((editor) => editor.setKnowledgeSource(_handbook, _source));
      await expectLater(
        resolver.resolve(project.path),
        throwsA(
          isA<WayfinderException>().having(
            (error) => error.code,
            'code',
            'knowledge-source-unlocked',
          ),
        ),
      );
      expect(await lock.readAsString(), before);
    });

    test('a project with only sources resolves with no Profile', () async {
      await addLockedSource();
      await edit((editor) => editor.removeProfile(_bitwild));
      final result = await resolver.resolve(project.path);
      expect(result.packages, isEmpty);
      expect((await readLock()).knowledgeSources, hasLength(1));
      final status = await resolver.status(project.path);
      expect(status.bindings, isEmpty);
      expect(status.lockChange, isNull);
      await lock.delete();
      expect(
        (await resolver.status(project.path)).lockChange!.kind,
        ProfileLockChangeKind.lockMissing,
      );
    });

    test('relock keeps the sources, and refuses to add, move or drop '
        'one', () async {
      await addLockedSource();
      String changed(
        String text,
        void Function(WayfinderConfigEditor editor) change,
      ) {
        final editor = WayfinderConfigEditor.parse(text);
        change(editor);
        return editor.encode(minimal: true);
      }

      await resolver.relock(
        project.path,
        edit: (text) => changed(
          text,
          (editor) => editor.putActor(
            _bitwild,
            'human:sam',
            const WayfinderActorMetadata(name: 'Sam'),
          ),
        ),
      );
      expect((await readLock()).knowledgeSources[_handbook]!.commit, _commit);
      expect((await resolver.status(project.path)).lockChange, isNull);

      final files = (await config.readAsString(), await lock.readAsString());
      for (final change in <void Function(WayfinderConfigEditor)>[
        (editor) => editor.setKnowledgeSource(
          KnowledgeSourceId.parse('another'),
          _source,
        ),
        (editor) => editor.setKnowledgeSource(
          _handbook,
          const WayfinderKnowledgeSource(
            git: 'https://example.test/handbook.git',
            ref: 'v2',
            bundles: ['bundles/team'],
          ),
        ),
        (editor) => editor.removeKnowledgeSource(_handbook),
      ]) {
        await expectLater(
          resolver.relock(project.path, edit: (text) => changed(text, change)),
          throwsA(
            isA<ProfileLockChangeRequiredException>()
                .having(
                  (error) => error.change.kind,
                  'kind',
                  ProfileLockChangeKind.sourceChanged,
                )
                .having(
                  (error) => error.change.reason,
                  'reason',
                  contains('different knowledge sources'),
                ),
          ),
        );
      }
      expect((await config.readAsString(), await lock.readAsString()), files);
    });
  });
}
