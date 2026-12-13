import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:wayfinder/wayfinder.dart';

import 'support.dart';

void main() {
  test('directory facts are neutral for an independent Profile', () async {
    final bundle = (await siblingDirectoryFixture()).bundle;

    final neutral = ProfilePackage.parse(
      packageJson(
        id: 'directory-probe',
        rules: [
          ruleJson(
            'same-stem-directory',
            subject: 'concept',
            schema: {
              'properties': {
                'sibling_directory': {'const': false},
              },
            },
            valid: [
              {'sibling_directory': false},
            ],
            invalid: [
              {'sibling_directory': true},
            ],
          ),
        ],
      ),
    );
    final neutralResult = await const ProfileValidator().validate(
      bundle,
      SelectedProfile(EffectiveProfile.compose([neutral])),
    );
    Map<String, Object?> projection(ProfileValidationResult result) => {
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
    };
    final expected = jsonDecode(
      await File('test/contract_goldens/sibling-directory.json').readAsString(),
    );
    expect({'independent_profile': projection(neutralResult)}, expected);
  });
}
