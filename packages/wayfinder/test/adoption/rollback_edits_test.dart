import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/adoption.dart';
import 'package:wayfinder/project.dart';
import 'package:wayfinder/wayfinder.dart';

import 'support.dart';

void main() {
  late Directory temp;
  late Directory project;
  late KnowledgeAdoption adoption;
  late AdoptionRequest request;
  const agents = '.agents/skills/bitwild-profile';
  const claude = '.claude/skills/bitwild-profile';

  File file(String path) =>
      File(p.joinAll([project.path, ...p.posix.split(path)]));
  Directory directory(String path) => Directory(file(path).path);
  final fault = StateError('host failed');

  setUp(() async {
    final created = await Directory.systemTemp.createTemp(
      'wayfinder-rollback-',
    );
    temp = Directory(await created.resolveSymbolicLinks());
    addTearDown(() => temp.delete(recursive: true));
    final source = await profileSource(temp);
    project = await emptyRepository(temp);
    adoption = KnowledgeAdoption(
      resolver: WayfinderProfileResolver(
        dataDirectory: Directory(p.join(temp.path, 'data')),
      ),
    );
    request = AdoptionRequest(
      projectRoot: project.path,
      source: AdoptionSource(
        git: source.directory.path,
        path: 'profiles/bitwild',
        ref: source.commit,
      ),
    );
  });

  Future<KnowledgeAdoptionException> failHost(
    Future<void> Function() edit, {
    KnowledgeAdoptionPlan? plan,
  }) async {
    plan ??= await adoption.plan(request);
    expect(plan.applicable, isTrue);
    try {
      await adoption.apply(
        plan,
        hostStep: () async {
          await edit();
          throw fault;
        },
      );
    } on KnowledgeAdoptionException catch (failure) {
      expect(failure.cause, same(fault));
      return failure;
    }
    fail('The host failed, so apply must report the failure.');
  }

  Iterable<AdoptionStep> incomplete(KnowledgeAdoptionException failure) =>
      failure.steps
          .where((s) => s.outcome == AdoptionStepOutcome.undoFailed)
          .map((s) => s.step);

  Future<void> oldSkill() async {
    await directory(agents).create(recursive: true);
    await file('$agents/${ProfileSkills.marker}').writeAsString(
      ProfileSkills.markerText((
        id: ProfileId.parse('bitwild-profile'),
        release: '2026.2',
        commit: '0' * 40,
      )),
    );
    await file('$agents/SKILL.md').writeAsString('# Old\n');
  }

  for (final process in [false, if (!Platform.isWindows) true]) {
    test('a failed host step preserves independent edits during adoption'
        '${process ? ' from another process' : ''}', () async {
      final ignore = file('.gitignore');
      await ignore.writeAsString('build/\n');
      final bundle = file('knowledge/editor.md');
      final skill = file('$agents/editor.md');
      final failure = await failHost(() async {
        // The host callback pauses apply while an independent writer edits.
        if (process) {
          final writer = await Process.run('sh', [
            '-c',
            r"""
set -e
echo 'bundle edit' > knowledge/editor.md
echo 'skill edit' > .agents/skills/bitwild-profile/editor.md
echo 'editor/' >> .gitignore
""",
          ], workingDirectory: project.path);
          expect(writer.exitCode, 0, reason: writer.stderr.toString());
        } else {
          await bundle.writeAsString('bundle edit\n');
          await skill.writeAsString('skill edit\n');
          await ignore.writeAsString('editor/\n', mode: FileMode.append);
        }
      });
      expect(await bundle.readAsString(), 'bundle edit\n');
      expect(await skill.readAsString(), 'skill edit\n');
      expect(
        await ignore.readAsString(),
        'build/\nknowledge/.okf.lock\neditor/\n',
      );
      expect(incomplete(failure), [
        AdoptionStep.bundle,
        AdoptionStep.profile,
        AdoptionStep.gitignore,
      ]);
      for (final (step, changed) in [
        (AdoptionStep.bundle, bundle),
        (AdoptionStep.profile, skill),
        (AdoptionStep.gitignore, ignore),
      ]) {
        expect(failure.message, contains(changed.path));
        expect(
          failure.steps.singleWhere((s) => s.step == step).message,
          contains(changed.path),
        );
      }
      for (final owned in [
        'wayfinder.json',
        'wayfinder.lock',
        'knowledge/log.md',
        '$agents/SKILL.md',
      ]) {
        expect(await file(owned).exists(), isFalse, reason: owned);
      }
      expect(await directory('.claude').exists(), isFalse);
    });
  }

  test(
    'changed owned files keep their bytes, the OKF lock and the displaced skill',
    () async {
      await oldSkill();
      await directory('knowledge').create();
      await file('knowledge/.okf.lock').writeAsString('original lock');
      final edits = ['knowledge/index.md', '$agents/SKILL.md', '.gitignore'];
      final failure = await failHost(() async {
        for (final path in edits) {
          await file(path).writeAsString('edited $path');
        }
      });
      expect(incomplete(failure), [
        AdoptionStep.bundle,
        AdoptionStep.profile,
        AdoptionStep.gitignore,
      ]);
      for (final path in edits) {
        expect(await file(path).readAsString(), 'edited $path');
        expect(failure.message, contains(file(path).path));
      }
      expect(await file('knowledge/.okf.lock').readAsString(), 'original lock');
      expect(await file('knowledge/log.md').exists(), isFalse);
      expect(await file('$agents/${ProfileSkills.marker}').exists(), isFalse);
      expect(await directory('$agents/references').exists(), isFalse);
      expect(await directory('.claude').exists(), isFalse);
      expect(await file('wayfinder.lock').exists(), isFalse);
      expect(await file('wayfinder.json').exists(), isFalse);

      final backup = await directory(
        '.agents/skills',
      ).list().where((entry) => entry.path != directory(agents).path).single;
      expect(failure.message, contains(backup.path));
      await ProfileSkills.prune(project.path, {});
      expect(
        await File(p.join(backup.path, 'SKILL.md')).readAsString(),
        '# Old\n',
      );
    },
  );

  test(
    'cancellation keeps edited config and lock and restores the original ignore bytes',
    () async {
      final ignore = file('.gitignore');
      final original = [255, 13, 10];
      await ignore.writeAsBytes(original);
      final plan = await adoption.plan(request);
      final cancellation = WayfinderCancellationController();
      final edits = ['wayfinder.json', 'wayfinder.lock'];
      try {
        await adoption.apply(
          plan,
          cancel: cancellation,
          onStep: (step) {
            if (step.step == AdoptionStep.gitignore &&
                step.outcome == AdoptionStepOutcome.done) {
              for (final path in edits) {
                file(path).writeAsStringSync('changed $path');
              }
              cancellation.cancel();
            }
          },
        );
        fail('Expected cancellation');
      } on KnowledgeAdoptionException catch (failure) {
        expect(failure.code, 'cancelled');
        expect(incomplete(failure), [
          AdoptionStep.configuration,
          AdoptionStep.profile,
        ]);
        for (final path in edits) {
          expect(failure.message, contains(path));
          expect(await file(path).readAsString(), 'changed $path');
        }
      }
      expect(await ignore.readAsBytes(), original);
      expect(await directory('knowledge').exists(), isFalse);
    },
  );

  test(
    'undo refuses replacement links at a file, directory or ancestor',
    () async {
      final elsewhere = await Directory(
        p.join(temp.path, 'elsewhere'),
      ).create();
      final failure = await failHost(() async {
        for (final path in ['knowledge', '.agents']) {
          final moved = await directory(
            path,
          ).rename(p.join(elsewhere.path, path));
          await Link(directory(path).path).create(moved.path);
        }
        final moved = await file(
          '.gitignore',
        ).rename(p.join(elsewhere.path, 'ignore'));
        await Link(file('.gitignore').path).create(moved.path);
      });
      expect(incomplete(failure), [
        AdoptionStep.bundle,
        AdoptionStep.profile,
        AdoptionStep.gitignore,
      ]);
      for (final path in ['knowledge', '.agents', '.gitignore']) {
        expect(await Link(file(path).path).exists(), isTrue, reason: path);
      }
      expect(await file('knowledge/index.md').exists(), isTrue);
      expect(await file('$agents/SKILL.md').exists(), isTrue);
      expect(await file('.gitignore').readAsString(), 'knowledge/.okf.lock\n');
      expect(await directory('.claude').exists(), isFalse);
      expect(await file('wayfinder.json').exists(), isFalse);
    },
    skip: Platform.isWindows ? 'needs symbolic links' : false,
  );

  test(
    'an interrupted bundle rename restores its lock without displacing another file',
    () async {
      await directory('knowledge').create();
      final lock = file('knowledge/.okf.lock');
      await lock.writeAsString('original lock');
      final plan = await adoption.plan(request);
      final edit = file('knowledge/external.md');
      try {
        await adoption.apply(
          plan,
          onStep: (step) {
            if (step.step == AdoptionStep.bundle &&
                step.outcome == AdoptionStepOutcome.started) {
              edit.writeAsStringSync('editor');
            }
          },
        );
        fail('A non-empty bundle cannot be replaced');
      } on KnowledgeAdoptionException catch (failure) {
        expect(failure.steps.last.step, AdoptionStep.bundle);
        expect(failure.steps.last.outcome, AdoptionStepOutcome.failed);
      }
      expect(await lock.readAsString(), 'original lock');
      expect(await edit.readAsString(), 'editor');
      expect(
        await project
            .list()
            .where((entry) => entry.path.contains('.adoption-'))
            .isEmpty,
        isTrue,
      );
    },
  );

  for (final fails in [true, false]) {
    test(
      'a displaced copy edited before ${fails ? 'rollback' : 'success'} survives in place',
      () async {
        await oldSkill();
        final plan = await adoption.plan(request);
        late File edited;
        Future<void> editBackup() async {
          final backup = await directory('.agents/skills')
              .list()
              .where((entry) => entry.path != directory(agents).path)
              .single;
          edited = File(p.join(backup.path, 'SKILL.md'));
          await edited.writeAsString('updated elsewhere');
        }

        if (fails) {
          final failure = await failHost(editBackup, plan: plan);
          expect(incomplete(failure), [AdoptionStep.profile]);
          expect(failure.message, contains(edited.parent.path));
        } else {
          expect(
            (await adoption.apply(plan, hostStep: editBackup)).complete,
            isTrue,
          );
        }
        expect(await edited.readAsString(), 'updated elsewhere');
      },
    );
  }

  Future<void> staleAtProfile(
    void Function(KnowledgeAdoptionPlan plan) edit,
  ) async {
    await oldSkill();
    final plan = await adoption.plan(request);
    expect(plan.applicable, isTrue);
    try {
      await adoption.apply(
        plan,
        onStep: (step) {
          if (step.step == AdoptionStep.profile &&
              step.outcome == AdoptionStepOutcome.started) {
            edit(plan);
          }
        },
      );
      fail('Expected stale inputs at profile installation');
    } on KnowledgeAdoptionException catch (failure) {
      expect(failure.code, 'resolution-stale');
      expect(failure.steps.last.step, AdoptionStep.profile);
      expect(incomplete(failure), isEmpty);
    }
    expect(await file('wayfinder.json').exists(), isFalse);
    expect(await directory('knowledge').exists(), isFalse);
    expect(await directory('.claude').exists(), isFalse);
    expect(await directory('.agents/skills').list().length, 1);
  }

  test(
    'a matching lock written before the resolver starts is not owned',
    () async {
      final lock = file('wayfinder.lock');
      late String text;
      await staleAtProfile((plan) {
        text = plan.files
            .singleWhere((f) => f.kind == AdoptionFileKind.lock)
            .content!;
        lock.writeAsStringSync(text);
      });
      expect(await lock.readAsString(), text);
      expect(await file('$agents/SKILL.md').readAsString(), '# Old\n');
    },
  );

  test('a stale marked skill edited before backup stops adoption', () async {
    final skill = file('$agents/SKILL.md');
    final marker = file('$agents/${ProfileSkills.marker}');
    late List<int> before;
    await staleAtProfile((_) {
      before = marker.readAsBytesSync();
      skill.writeAsStringSync('independent change');
    });
    expect(await skill.readAsString(), 'independent change');
    expect(await marker.readAsBytes(), before);
    expect(await file('wayfinder.lock').exists(), isFalse);
  });

  test('a dangling link in place of the lock stops adoption', () async {
    final link = Link(file('wayfinder.lock').path);
    final outside = File(p.join(temp.path, 'elsewhere'));
    await staleAtProfile((_) => link.createSync(outside.path));
    expect(await link.target(), outside.path);
    expect(await outside.exists(), isFalse);
    expect(await file('$agents/SKILL.md').readAsString(), '# Old\n');
  }, skip: Platform.isWindows ? 'needs symbolic links' : false);

  test('one aliased replacement is backed up and restored once', () async {
    await oldSkill();
    await directory('.claude').create();
    await Link(
      directory('.claude/skills').path,
    ).create(directory('.agents/skills').path);
    final plan = await adoption.plan(request);
    for (final path in [agents, claude]) {
      expect(plan.files.map((f) => f.path), contains('$path/SKILL.md'));
    }
    final failure = await failHost(() async {
      expect(await file('$claude/SKILL.md').readAsString(), isNot('# Old\n'));
    }, plan: plan);
    expect(incomplete(failure), isEmpty);
    expect(await file('$agents/SKILL.md').readAsString(), '# Old\n');
    expect(await directory('.agents/skills').list().length, 1);
  }, skip: Platform.isWindows ? 'needs symbolic links' : false);

  test(
    'adoption leaves a current copy alone while repairing its sibling',
    () async {
      final initial = await adoption.plan(request);
      await directory(claude).create(recursive: true);
      final marker = '$claude/${ProfileSkills.marker}';
      await file(marker).writeAsString(
        initial.files.singleWhere((f) => f.path == marker).content!,
      );
      await file('$claude/SKILL.md').writeAsString('local copy');
      final plan = await adoption.plan(request);
      expect(plan.files.where((f) => f.path.startsWith('$claude/')), isEmpty);
      final failure = await failHost(() async {
        expect(await file('$claude/SKILL.md').readAsString(), 'local copy');
        expect(await directory('.claude/skills').list().length, 1);
        expect(await file('$agents/SKILL.md').exists(), isTrue);
      }, plan: plan);
      expect(incomplete(failure), isEmpty);
      expect(await file('$claude/SKILL.md').readAsString(), 'local copy');
      expect(await directory('.agents').exists(), isFalse);
    },
  );
}
