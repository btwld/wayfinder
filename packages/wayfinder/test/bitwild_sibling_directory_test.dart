import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/wayfinder.dart';

import 'support.dart';

/// Bitwild's directory exemptions are a Profile regression. The golden lives
/// with the package; the engine contract golden covers only an independent
/// Profile.
void main() {
  test('Bitwild keeps its directory exemptions in its own golden', () async {
    final (:bundle, :project) = await siblingDirectoryFixture();

    final configuration = WayfinderProjectConfig.parse(
      await File(p.join(project.path, 'wayfinder.json')).readAsString(),
    );
    final result = await const ProfileValidator().validate(
      bundle,
      SelectedProfile(
        EffectiveProfile.compose([
          bitwild,
        ], project: configuration.profiles[bitwild.id]!.project),
      ),
      fix: true,
    );
    expect(
      {
        'okf': result.okfState.wireValue,
        'gate': result.gate.wireValue,
        'findings': [
          for (final finding in result.findings)
            {
              'id': finding.id,
              'severity': finding.severity.wireValue,
              'path': finding.path,
            },
        ],
      },
      jsonDecode(
        await File(
          '../../profiles/bitwild/test/goldens/sibling-directory.json',
        ).readAsString(),
      ),
    );
  });
}
