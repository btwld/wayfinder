"""Offline release rehearsals. Only the explicit publish action may write remotely."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import release


VERSION = '0.5.1'
TAG = 'wayfinder-v' + VERSION
SHA = 'a' * 40


class ReleaseTest(unittest.TestCase):
    def patch(self, name, **kwargs):
        patcher = mock.patch.object(release, name, **kwargs)
        self.addCleanup(patcher.stop)
        return patcher.start()

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = self.patch('ROOT', new=Path(temporary.name))
        self.cli = self.root / release.CLI
        self.plugin = self.root / '.claude-plugin/plugin.json'
        self.notes = self.cli / 'CHANGELOG.md'
        self.plugin.parent.mkdir()
        (self.cli / 'lib/src').mkdir(parents=True)
        (self.root / 'pubspec.yaml').write_text('workspace:\n  - packages/wayfinder_cli\n')
        (self.cli / 'pubspec.yaml').write_text('name: wayfinder_cli\nversion: 0.5.0\n')
        (self.cli / 'lib/src/version.dart').write_text("const wayfinderVersion = '0.5.0';\n")
        self.plugin.write_text('{\n  "version": "0.5.0",\n  "other": true\n}\n')
        self.notes.write_text('# Unreleased\n\n- Change.\n\n# 0.5.0\n')
        self.git = self.patch('git', return_value=SHA)
        self.dispatch = self.patch('dispatch', side_effect=['2', '4'])
        self.patch('github_api', side_effect=[
            {'tag_name': 'wayfinder-v0.5.0'},
            {'tag_name': TAG, 'draft': False, 'prerelease': False},
        ])
        self.patch('listed_versions', return_value={'0.5.0'})
        self.patch('published_versions', return_value={VERSION})
        self.find = self.patch('find_run', side_effect=['1', None, '3', None])
        self.hosted = self.patch('preflight', return_value={
            'head': SHA, 'status': 'passed', 'gates': []})
        self.graph = self.root / '.context' / 'release' / SHA / 'hosted-cli-dependencies.log'
        self.graph.parent.mkdir(parents=True)
        self.graph.write_text('{"packages": [{"name":"wayfinder_cli","version":"0.5.1"}]}')
        self.artifact = self.patch('verified_artifact', return_value=10)
        self.runs = self.patch('run_api', side_effect=[
            self.run_data('1', 'ci.yml', 'push'),
            self.run_data('2', 'ci.yml', 'workflow_dispatch'),
            self.run_data('3', release.PUBLISH, 'push', TAG),
            self.run_data('4', release.DISTRIBUTE, 'workflow_dispatch'),
        ])

    def run_data(self, run_id, workflow, event, branch='main'):
        return {'id': int(run_id), 'repository': {'full_name': release.REPOSITORY},
                'head_branch': branch, 'head_sha': SHA, 'path': '.github/workflows/' + workflow,
                'event': event, 'status': 'completed', 'conclusion': 'success'}

    def rehearse(self, *, publish=True, tagged=False):
        release.prepare(VERSION)
        with mock.patch.object(release, 'check_source',
                               side_effect=[True] * 4 if tagged else [False, False, False, True]):
            release.release(VERSION, publish)

    def test_prepare_aligns_versions_and_keeps_notes(self):
        release.prepare(VERSION)
        self.assertIn('version: 0.5.1\n', (self.cli / 'pubspec.yaml').read_text())
        self.assertIn("'0.5.1'", (self.cli / 'lib/src/version.dart').read_text())
        self.assertEqual(json.loads(self.plugin.read_text())['version'], VERSION)
        self.assertEqual(self.notes.read_text(), '# 0.5.1\n\n- Change.\n\n# 0.5.0\n')

    def test_bad_inputs_do_not_partially_update_files(self):
        for version in ('0.5.0', '0.4.3', '00.5.1', '0.5.1-beta.1', 'v0.5.1'):
            with self.assertRaises(ValueError):
                release.prepare(version)
        self.plugin.write_text('  "version": "0.4.0",\n')
        with self.assertRaises(ValueError):
            release.prepare(VERSION)
        self.assertIn('version: 0.5.0\n', (self.cli / 'pubspec.yaml').read_text())
        self.assertTrue(self.notes.read_text().startswith('# Unreleased'))

    def test_empty_notes_are_rejected(self):
        self.notes.write_text('# Unreleased\n\n# 0.5.0\n- Prior changes\n')
        with self.assertRaises(ValueError):
            release.prepare(VERSION)

    def test_verify_stops_before_tag(self):
        self.rehearse(publish=False)
        self.dispatch.assert_called_once_with('ci.yml')
        self.artifact.assert_called_once_with('2', SHA)
        self.git.assert_called_once_with(self.root, 'rev-parse', 'HEAD')

    def test_publication_checks_both_runs_and_pushes_one_tag(self):
        self.rehearse()
        self.assertEqual(self.dispatch.call_args_list, [
            mock.call('ci.yml'),
            mock.call(release.DISTRIBUTE, ci_run_id='1', verification_run_id='2')])
        self.git.assert_called_with(self.root, 'push', '--no-follow-tags', release.REMOTE,
                                    f'{SHA}:refs/tags/{TAG}')
        self.assertEqual(self.runs.call_args_list, [mock.call(i) for i in '1234'])

    def test_resume_existing_release_without_writes(self):
        self.find.side_effect = ['1', '2', '3', '4']
        release.listed_versions.return_value = {VERSION}
        self.rehearse(tagged=True)
        self.dispatch.assert_not_called()
        self.hosted.assert_not_called()
        self.git.assert_called_once_with(self.root, 'rev-parse', 'HEAD')

    def test_failed_source_ci_stops_before_dispatch(self):
        failed = self.run_data('1', 'ci.yml', 'push')
        failed['conclusion'] = 'failure'
        self.runs.side_effect = [failed]
        with self.assertRaisesRegex(ValueError, 'failure'):
            self.rehearse()
        self.dispatch.assert_not_called()
        self.hosted.assert_not_called()

    def test_missing_archive_blocks_push(self):
        self.artifact.side_effect = ValueError('Missing Windows')
        with self.assertRaisesRegex(ValueError, 'Missing Windows'):
            self.rehearse()
        self.git.assert_called_once_with(self.root, 'rev-parse', 'HEAD')

    def test_wrong_tag_workflow_blocks_distribution(self):
        self.runs.side_effect = [self.run_data('1', 'ci.yml', 'push'),
                                 self.run_data('2', 'ci.yml', 'workflow_dispatch'),
                                 self.run_data('3', release.PUBLISH, 'push', 'wayfinder-v0.4.0')]
        with self.assertRaisesRegex(ValueError, 'Unexpected'):
            self.rehearse()
        self.dispatch.assert_called_once_with('ci.yml')

    def test_prerelease_in_standalone_graph_blocks_native_and_tag(self):
        self.graph.write_text('{"packages": [{"name":"foo","version":"1.0.0-beta.2"}]}')
        with self.assertRaisesRegex(ValueError, 'Prerelease'):
            self.rehearse()
        self.dispatch.assert_not_called()

    def test_release_without_tag_cannot_claim_occupied_version(self):
        release.listed_versions.return_value = {VERSION}
        with self.assertRaisesRegex(ValueError, 'Occupied'):
            self.rehearse()
        self.dispatch.assert_not_called()

    def test_retracted_version_is_not_republished(self):
        release.listed_versions.return_value = {VERSION}
        release.published_versions.return_value = set()
        with self.assertRaisesRegex(ValueError, 'retracted'):
            self.rehearse(tagged=True)
        self.dispatch.assert_not_called()

    def test_hosted_failure_stops_before_native_dispatch(self):
        self.hosted.return_value['status'] = 'blocked'
        with self.assertRaisesRegex(ValueError, 'preflight'):
            self.rehearse()
        self.dispatch.assert_not_called()

    def test_advancing_main_or_conflicting_tag_blocks_release(self):
        for main, tag in ((SHA, 'other'), ('other', SHA)):
            self.git.side_effect = [SHA, '', f'{main}\trefs/heads/main\n{tag}\trefs/tags/{TAG}']
            with self.assertRaisesRegex(ValueError, 'Expected main'):
                release.check_source(SHA, TAG)
