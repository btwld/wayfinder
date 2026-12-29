import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder_cli/src/mcp_skills.dart';

void main() {
  late Directory source;
  late File skill;

  setUp(() async {
    source = await Directory.systemTemp.createTemp('wayfinder-skills-');
    addTearDown(() => source.delete(recursive: true));
    final family = Directory(p.join('..', '..', 'skills'));
    await for (final file in family.list(recursive: true, followLinks: false)) {
      if (file is! File) continue;
      final target = File(
        p.join(source.path, p.relative(file.path, from: family.path)),
      );
      await target.parent.create(recursive: true);
      await file.copy(target.path);
    }
    skill = File(p.join(source.path, 'use-wayfinder', 'SKILL.md'));
  });

  test('the native family loads together or is omitted together', () async {
    expect(await McpSkills.load(source: source), isNotNull);
    final reference = File(
      p.join(skill.parent.path, 'references', 'operations.md'),
    );
    await reference.delete();
    expect(await McpSkills.load(source: source), isNull);
  });

  test('invalid metadata cannot advertise a different skill', () async {
    for (final header in [
      'name: other\ndescription: other',
      'name: use-wayfinder\ndescription: []',
      'name: use-wayfinder\ndescription: [',
      'name: use-wayfinder\ndescription: " "',
    ]) {
      await skill.writeAsString('---\n$header\n---\n# Body\n');
      expect(await McpSkills.load(source: source), isNull);
    }
    await skill.writeAsBytes([0xff]);
    expect(await McpSkills.load(source: source), isNull);
  });

  test(
    'a link cannot substitute a file or a reference directory',
    () async {
      for (final entity in <FileSystemEntity>[
        skill,
        Directory(p.join(skill.parent.path, 'references')),
      ]) {
        final original = await entity.rename('${entity.path}.original');
        final link = await Link(entity.path).create(original.path);
        expect(await McpSkills.load(source: source), isNull);
        await link.delete();
        await original.rename(link.path);
      }
    },
    skip: Platform.isWindows
        ? 'Symbolic links need privileges on Windows'
        : null,
  );
}
