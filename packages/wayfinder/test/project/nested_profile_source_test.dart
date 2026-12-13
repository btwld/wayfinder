import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/project.dart';

import 'support.dart';

void main() {
  test(
    'a nested project borrows the repository-root Profile and skill',
    () async {
      final temp = await Directory.systemTemp.createTemp('wayfinder-nested-');
      addTearDown(() => temp.delete(recursive: true));
      final fixture = await bitwildProject(temp);
      final project = await Directory(
        p.join(fixture.source.path, 'app'),
      ).create();
      await configureSelfHostingProfile(project);
      final resolver = WayfinderProfileResolver(dataDirectory: fixture.data);
      final skill = File(
        p.join(fixture.source.path, 'profiles/bitwild/skill/SKILL.md'),
      );
      final expected = await skill.readAsBytes();
      await skill.writeAsString('uncommitted');
      final before = await fileSnapshot(fixture.source.path);
      final pin = await fixtureGit(fixture.source.path, [
        'rev-parse',
        'v2026.3',
      ]);
      final plan = await resolver.plan(project.path, allowFetch: (_) => false);
      expect(plan.fetches, isEmpty);
      expect(await fileSnapshot(fixture.source.path), before);
      expect(plan.packages.values.single.commit, pin);
      await resolver.apply(plan);
      final status = await resolver.status(project.path);
      expect(status.bindings.single.copies.single.hasMirror, isFalse);
      for (final agent in ['.agents', '.claude']) {
        final installed = File(
          p.join(project.path, agent, 'skills/bitwild-profile/SKILL.md'),
        );
        expect(await installed.readAsBytes(), expected, reason: agent);
      }
    },
  );

  test(
    'a missing nested skill tree needs an existing mirror of the pin',
    () async {
      final temp = await Directory.systemTemp.createTemp('wayfinder-nested-');
      addTearDown(() => temp.delete(recursive: true));
      final (:source, :data, project: _) = await bitwildProject(temp);
      final project = await Directory(p.join(source.path, 'app')).create();
      await configureSelfHostingProfile(project);
      final resolver = WayfinderProfileResolver(dataDirectory: data);
      final initial = await resolver.plan(
        project.path,
        skills: false,
        allowFetch: (_) => false,
      );
      await resolver.apply(initial);
      final pin = initial.packages.values.single.commit;
      final lock = File(initial.lockPath);
      final before = await lock.readAsBytes();
      final saved = Directory(p.join(temp.path, 'saved.git'));
      await fixtureGit(source.path, [
        'clone',
        '--mirror',
        '--no-local',
        '.',
        saved.path,
      ]);
      final tree = await fixtureGit(source.path, [
        'rev-parse',
        '$pin:profiles/bitwild/skill',
      ]);
      await File(
        p.join(
          source.path,
          '.git/objects',
          tree.substring(0, 2),
          tree.substring(2),
        ),
      ).delete();

      Future<ProfileResolutionPlan> repair() => resolver.plan(
        project.path,
        lockedOnly: true,
        allowFetch: (_) => false,
      );
      await expectLater(
        repair(),
        throwsA(
          isA<WayfinderProfileResolutionException>().having(
            (error) => error.message,
            'message',
            contains('unavailable locally'),
          ),
        ),
      );
      expect(await lock.readAsBytes(), before);
      expect(
        await Directory(p.join(project.path, '.agents')).exists(),
        isFalse,
      );

      // For git ".", the location is the nested project, not the Git root.
      await saved.rename(
        p.join(
          data.path,
          'profiles',
          sha256.convert(utf8.encode(initial.projectRoot)).toString(),
        ),
      );
      final plan = await repair();
      expect(plan.fetches, isEmpty);
      expect(plan.packages.values.single.commit, pin);
      await resolver.apply(plan);
      expect(await lock.readAsBytes(), before);
      expect(
        await ProfileSkills.stale(
          project.path,
          plan.packages.values.single.revision,
        ),
        isEmpty,
      );
    },
  );
}
