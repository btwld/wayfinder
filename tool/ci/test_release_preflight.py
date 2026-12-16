"""Contract checks for the read-only release preflight; no Dart or network."""

import importlib.util
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
from contextlib import redirect_stdout
from unittest import mock


SPEC = importlib.util.spec_from_file_location(
    'release_preflight', Path(__file__).with_name('release-preflight.py'))
preflight = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = preflight
SPEC.loader.exec_module(preflight)
publication = importlib.import_module('publication')
CLI_VERSIONS = {'wayfinder': '1.0.0', 'wayfinder_embeddings': '1.0.0'}
BAD_METADATA = (
    'not JSON', '', '{}', '{"versions":{}}', '{"versions":[{}]}',
    '{"versions":[{"version":null}]}', '{"versions":[{"version":""}]}',
    '{"versions":[{"version":" "}]}', '{"versions":[{"version":"1.0.0"},{}]}',
    '{"versions":[]}\n{"versions":[]}',
)


def ci(**changes):
    return {'repository': {'full_name': 'btwld/wayfinder'},
            'path': '.github/workflows/ci.yml', 'head_sha': 'checked-sha',
            'status': 'completed', 'conclusion': 'success', 'event': 'push',
            'head_branch': 'main', 'html_url': 'https://example.test/ci', **changes}


def graph(**sources):
    return {'root': 'wayfinder_cli', 'packages': [
        {'name': 'wayfinder_cli', 'source': 'root'},
        *[{'name': name, 'source': sources.get(name, 'hosted'), 'version': '1.0.0'}
          for name in CLI_VERSIONS],
    ]}


def commit(root):
    environment = dict(os.environ, GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL=os.devnull)
    for command in (['git', 'add', '.'],
                    ['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.test',
                     '-c', 'commit.gpgsign=false', 'commit', '-qm', 'fixture']):
        subprocess.run(command, cwd=root, env=environment, check=True)
    return preflight.git(root, 'rev-parse', 'HEAD')


def repository(root):
    subprocess.run(['git', 'init', '-q', '-b', 'main'], cwd=root, check=True)
    return commit(root)


def upload_packages(root):
    # Registry/floor/sibling checks still include every workspace member;
    # only publication workflow assertions exclude explicit publish_to:none.
    return {
        name: package for name, package in preflight.workspace_packages(root).items()
        if not re.search(r'^publish_to:[ \t]*([\'"]?)none\1[ \t]*(?:#.*)?$',
                         (root / package.member / 'pubspec.yaml').read_text(), re.M)
    }


class SourceCiTest(unittest.TestCase):
    def test_exact_successful_push_main_is_release_eligible(self):
        self.assertEqual(preflight.source_ci(ci(), 'checked-sha').status, 'passed')

    def test_successful_pr_is_candidate_evidence_not_a_failed_check(self):
        result = preflight.source_ci(ci(event='pull_request', head_branch='feature'), 'checked-sha')
        self.assertEqual(result.status, 'blocked')
        self.assertEqual(result.details['event'], 'pull_request')

    def test_wrong_repo_workflow_or_sha_cannot_supply_release_evidence(self):
        for changes in ({'repository': {'full_name': 'someone/else'}},
                        {'path': '.github/workflows/other.yml'},
                        {'head_sha': 'another-sha'}):
            with self.subTest(changes=changes):
                self.assertEqual(preflight.source_ci(ci(**changes), 'checked-sha').status, 'failed')

    def test_running_and_failed_ci_are_distinct(self):
        self.assertEqual(preflight.source_ci(ci(status='in_progress', conclusion=None),
                                            'checked-sha').status, 'blocked')
        self.assertEqual(preflight.source_ci(ci(conclusion='failure'),
                                            'checked-sha').status, 'failed')

    def test_all_publication_workflows_require_source_ci_before_dependencies(self):
        packages = upload_packages(preflight.ROOT)
        self.assertEqual(len(packages), 5)
        for package in packages:
            with self.subTest(package=package):
                workflow = f'publish-{package.replace("_", "-")}.yml'
                text = (preflight.ROOT / '.github/workflows' / workflow).read_text()
                self.assertNotIn('pull_request:', text)
                self.assertIn('cancel-in-progress: false', text)
                self.assertNotIn('ubuntu-slim', text)
                self.assertNotIn('macos', text.casefold())
                verify, publish = text.split('\n  publish:\n')
                self.assertIn('actions: read', verify)
                self.assertNotIn('id-token: write', verify)
                self.assertIn('needs: verify', publish)
                self.assertIn('id-token: write', publish)
                steps = verify.split('\n  verify:\n')[1].splitlines()
                gate = '        run: python3 tool/ci/verify-release-ci.py'
                self.assertIn(gate, steps)
                self.assertLess(steps.index(gate), steps.index('      - run: dart pub get'))

    def test_publication_adapter_accepts_only_exact_push_main_success(self):
        spec = importlib.util.spec_from_file_location(
            'verify_release_ci', preflight.ROOT / 'tool/ci/verify-release-ci.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        for changes in ({'event': 'pull_request'}, {'event': 'workflow_dispatch'},
                        {'head_sha': 'other'},
                        {'head_branch': 'feature'}, {'conclusion': 'failure'}):
            self.assertEqual(module.verify([ci(**changes)], 'checked-sha',
                                           'btwld/wayfinder').status, 'blocked')
        self.assertEqual(module.verify([ci(event='pull_request'), ci()],
                                       'checked-sha', 'btwld/wayfinder').status, 'passed')


class NativeReleaseTest(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location(
            'native_release', preflight.ROOT / 'tool/ci/verify-native-release.py')
        self.release = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.release)
        self.env = {'GITHUB_REPOSITORY': 'btwld/wayfinder', 'GITHUB_REF': 'refs/heads/main',
                    'GITHUB_SHA': 'checked-sha', 'CI_RUN_ID': '123', 'VERIFICATION_RUN_ID': '456'}
        self.version = publication.workspace_packages(preflight.ROOT)['wayfinder_cli'].version
        self.artifact = {'name': 'wayfinder-distribution', 'id': 789, 'expired': False,
                         'digest': 'sha256:' + 'a' * 64,
                         'workflow_run': {'id': 456, 'head_sha': 'checked-sha'}}
        self.jobs = [{'name': name, 'conclusion': 'success'} for name in (
            'native-retrieval (ubuntu-latest, stable)', 'native-retrieval (macos-15, stable)',
            'native-retrieval (windows-2025, stable)', 'verify-archives')]
        self.responses = {
            '123': ci(id=123),
            '456': ci(id=456, event='workflow_dispatch', run_attempt=2,
                      head_repository={'full_name': 'btwld/wayfinder'}),
            '456/attempts/2/jobs?per_page=100': {'jobs': self.jobs},
            '456/artifacts?name=wayfinder-distribution': {'artifacts': [self.artifact]},
        }

    def prepare(self, *, tag='checked-sha', published=True):
        def git(root, *args):
            if args == ('rev-parse', 'HEAD'):
                return 'checked-sha'
            self.assertEqual(args, ('rev-list', '-n', '1', f'refs/tags/wayfinder-v{self.version}'))
            return tag

        with mock.patch.object(self.release, 'git', git), \
                mock.patch.object(self.release, 'run_api', self.responses.__getitem__), \
                mock.patch.object(self.release, 'published_versions',
                                  return_value={self.version} if published else set()):
            return self.release.prepare(self.env)

    def test_publisher_cannot_pick_up_an_unverified_extra_archive_or_checksum(self):
        verifier = preflight.ROOT / 'tool/ci/verify-distribution.py'
        for name in ('extra.tar.gz', 'extra.sha256'):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as directory:
                (Path(directory) / name).touch()
                result = subprocess.run([sys.executable, str(verifier), directory],
                                        text=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f'Unexpected release asset: {name}', result.stderr)

    def test_selects_the_distribution_from_the_manual_run(self):
        self.assertEqual(self.prepare(), (self.version, 789))

    def test_requires_main_two_run_ids_the_matching_tag_and_hosted_cli(self):
        for key, value in [('GITHUB_REPOSITORY', 'other/wayfinder'), ('GITHUB_REF', 'refs/heads/dev'),
                           ('CI_RUN_ID', ''), ('VERIFICATION_RUN_ID', '123'),
                           ('VERIFICATION_RUN_ID', '456/other')]:
            with self.subTest(key=key), mock.patch.dict(self.env, {key: value}), \
                    self.assertRaises(ValueError):
                self.prepare()
        with self.assertRaisesRegex(ValueError, 'tag|wayfinder-v'):
            self.prepare(tag='other')
        with self.assertRaisesRegex(ValueError, 'pub.dev'):
            self.prepare(published=False)

    def test_neither_run_can_replace_the_other(self):
        for key, event in [('123', 'workflow_dispatch'), ('456', 'push')]:
            for field, value in [('event', event), ('event', 'pull_request'),
                                 ('repository', {'full_name': 'other/wayfinder'}),
                                 ('head_branch', 'feature'), ('head_sha', 'other'),
                                 ('path', '.github/workflows/other.yml'),
                                 ('status', 'in_progress'), ('conclusion', 'failure')]:
                with self.subTest(run=key, field=field), \
                        mock.patch.dict(self.responses[key], {field: value}), \
                        self.assertRaises(ValueError):
                    self.prepare()

    def test_requires_each_platform_and_archive_job_in_the_same_attempt(self):
        for job in self.jobs:
            with self.subTest(job=job['name']), mock.patch.dict(job, conclusion='skipped'), \
                    self.assertRaisesRegex(ValueError, 'Missing successful jobs'):
                self.prepare()

    def test_rejects_missing_ambiguous_or_unverified_artifacts(self):
        response = self.responses['456/artifacts?name=wayfinder-distribution']
        for artifacts in ([], [self.artifact, self.artifact]):
            with mock.patch.dict(response, artifacts=artifacts), self.assertRaises(ValueError):
                self.prepare()
        for changes in ({'name': 'other'}, {'expired': True}, {'digest': None},
                        {'id': 0}, {'workflow_run': {'id': 123, 'head_sha': 'checked-sha'}},
                        {'workflow_run': {'id': 456, 'head_sha': 'other'}}):
            with self.subTest(changes=changes), mock.patch.dict(self.artifact, changes), \
                    self.assertRaises(ValueError):
                self.prepare()


class HostedProbeTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='preflight-source-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.cli = self.root / preflight.CLI
        self.cli.mkdir(parents=True)
        (self.cli / 'pubspec.yaml').write_text(
            'name: wayfinder_cli\nversion: 1.0.0\nresolution: workspace\n'
            'environment:\n  sdk: ">=3.11.0 <4.0.0"\n'
            'dependencies:\n  wayfinder: ^1.0.0\n  wayfinder_embeddings: ^1.0.0\n')
        (self.cli / 'lib').mkdir()
        (self.cli / 'lib' / 'owned.dart').write_text('const owned = true;\n')
        # These must never reach the hosted package, even though they exist
        # in the source workspace and are convenient for a local dry-run.
        (self.cli / '.dart_tool').mkdir()
        (self.cli / '.dart_tool' / 'package_config.json').write_text('workspace config')
        (self.cli / 'ignored.txt').write_text('not in the checked source')
        (self.root / 'packages/wayfinder').mkdir()
        (self.root / 'packages/wayfinder' / 'workspace-only.dart').write_text('not hosted')
        for name in CLI_VERSIONS:
            directory = self.root / 'packages' / name
            directory.mkdir(exist_ok=True)
            (directory / 'pubspec.yaml').write_text(f'name: {name}\nversion: 1.0.0\n')
        (self.root / 'pubspec.yaml').write_text('workspace:\n' + ''.join(
            f'  - packages/{name}\n' for name in (*CLI_VERSIONS, 'wayfinder_cli')))
        (self.root / '.gitignore').write_text('**/.dart_tool/\n**/ignored.txt\n')
        self.sha = repository(self.root)

    def test_external_stage_uses_only_checked_files_and_hosted_dependencies(self):
        calls = []
        source_pubspec = (self.cli / 'pubspec.yaml').read_bytes()

        def runner(command, cwd, environment):
            self.assertNotEqual(cwd, self.root)
            self.assertNotIn(self.root, cwd.parents)
            self.assertEqual((cwd / 'lib/owned.dart').read_text(), 'const owned = true;\n')
            self.assertFalse((cwd / 'ignored.txt').exists())
            self.assertFalse((cwd / 'packages').exists())
            self.assertNotIn('resolution:', (cwd / 'pubspec.yaml').read_text())
            self.assertEqual(environment['PUB_HOSTED_URL'], 'https://pub.dev')
            if not calls:
                self.assertFalse((cwd / '.dart_tool').exists())
            calls.append(command)
            return subprocess.CompletedProcess(command, 0,
                                               json.dumps(graph()) if command[2] == 'deps' else 'ok', '')

        result = preflight.hosted_cli(self.root, self.sha, None, runner, versions=CLI_VERSIONS)
        self.assertEqual(result.status, 'passed')
        self.assertEqual(calls, [
            ['dart', 'pub', 'get'], ['dart', 'pub', 'deps', '--json'],
            ['dart', 'analyze', '--fatal-infos'], ['dart', 'pub', 'publish', '--dry-run']])
        self.assertEqual((self.cli / 'pubspec.yaml').read_bytes(), source_pubspec)
        self.assertEqual((self.cli / '.dart_tool/package_config.json').read_text(), 'workspace config')

    def test_stage_reads_immutable_commit_bytes_not_current_worktree(self):
        source = self.cli / 'lib/owned.dart'
        source.write_text('const untested = true;\n')

        def runner(command, cwd, environment):
            self.assertEqual((cwd / 'lib/owned.dart').read_text(), 'const owned = true;\n')
            return subprocess.CompletedProcess(command, 0,
                                               json.dumps(graph()) if command[2] == 'deps' else 'ok', '')

        result = preflight.hosted_cli(self.root, self.sha, None, runner, versions=CLI_VERSIONS)
        self.assertEqual(result.status, 'passed')
        self.assertEqual(source.read_text(), 'const untested = true;\n')

    def test_workspace_path_or_git_sibling_is_refused_before_analysis(self):
        for source in ('root', 'path', 'git'):
            calls = []

            def runner(command, cwd, environment):
                calls.append(command)
                return subprocess.CompletedProcess(command, 0,
                                                   json.dumps(graph(wayfinder=source)), '')

            with self.subTest(source=source):
                with self.assertRaises(ValueError):
                    preflight.hosted_cli(self.root, self.sha, None, runner, versions=CLI_VERSIONS)
                self.assertEqual(len(calls), 2)

    def test_command_failure_retains_exit_and_logs_without_upload(self):
        with tempfile.TemporaryDirectory() as temporary:
            logs = Path(temporary)
            result = preflight.hosted_cli(
                self.root, self.sha, logs,
                lambda command, cwd, environment: subprocess.CompletedProcess(command, 1, '', 'resolution failed'),
                versions=CLI_VERSIONS)
            self.assertEqual(result.status, 'failed')
            self.assertEqual(result.details[0]['exit_code'], 1)
            self.assertEqual((logs / 'hosted-cli-pub-get.log').read_text(), 'resolution failed')

    def test_override_file_and_override_keys_are_not_staged(self):
        for text in ('dependency_overrides:\n  wayfinder: any\n',
                     '"dependency_overrides": {}\n',
                     '<<: *overrides\n', '{name: cli, dependency_overrides: {}}\n'):
            with self.subTest(text=text):
                with self.assertRaises(ValueError):
                    preflight.standalone_pubspec('resolution: workspace\n' + text)
        (self.cli / 'pubspec_overrides.yaml').write_text('dependency_overrides: {}\n')
        sha = commit(self.root)
        with self.assertRaises(ValueError):
            preflight.hosted_cli(self.root, sha, None, versions=CLI_VERSIONS)

    @unittest.skipIf(os.name == 'nt', 'fixture needs a POSIX symlink')
    def test_git_symlink_mode_is_refused(self):
        (self.cli / 'linked.dart').symlink_to('lib/owned.dart')
        sha = commit(self.root)
        with self.assertRaisesRegex(ValueError, 'regular Git file'):
            preflight.hosted_cli(self.root, sha, None, versions=CLI_VERSIONS)


class PreflightPrerequisiteTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='preflight-committed-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        for name in (*CLI_VERSIONS, 'wayfinder_cli'):
            directory = self.root / 'packages' / name
            directory.mkdir(parents=True)
            (directory / 'pubspec.yaml').write_text(
                f'name: {name}\nversion: 1.0.0\nresolution: workspace\n')
        (self.root / 'pubspec.yaml').write_text('workspace:\n' + ''.join(
            f'  - packages/{name}\n' for name in (*CLI_VERSIONS, 'wayfinder_cli')))
        with (self.root / preflight.CLI / 'pubspec.yaml').open('a') as pubspec:
            pubspec.write('dependencies:\n  wayfinder: ^1.0.0\n  wayfinder_embeddings: ^1.0.0\n')
        self.sha = repository(self.root)

    def add_extra_sibling(self):
        directory = self.root / 'packages/extra_sibling'
        directory.mkdir()
        (directory / 'pubspec.yaml').write_text('name: extra_sibling\nversion: 2.0.0\n')
        with (self.root / 'pubspec.yaml').open('a') as pubspec:
            pubspec.write('  - packages/extra_sibling\n')
        with (self.root / preflight.CLI / 'pubspec.yaml').open('a') as pubspec:
            pubspec.write('  extra_sibling: ^2.0.0\n')
        self.sha = commit(self.root)

    def root_report(self):
        output = io.StringIO()

        def response(url, **kwargs):
            versions = ['1.0.0'] if url.rsplit('/', 1)[-1] in CLI_VERSIONS else []
            return io.BytesIO(json.dumps({'versions': [
                {'version': version} for version in versions]}).encode())

        with mock.patch.object(sys, 'argv', ['release-preflight.py', '--root', str(self.root)]), \
                mock.patch('urllib.request.urlopen', side_effect=response), redirect_stdout(output):
            status = preflight.main()
        return status, json.loads(output.getvalue())

    def test_root_cli_checks_extra_committed_sibling(self):
        self.add_extra_sibling()
        status, report = self.root_report()
        gates = {gate['name']: gate for gate in report['gates']}
        self.assertEqual(status, 2)
        self.assertEqual(gates['source-tree']['status'], 'passed')
        self.assertEqual(gates['hosted-dependencies']['status'], 'blocked')
        self.assertEqual(gates['hosted-dependencies']['details']['unpublished'],
                         ['extra_sibling 2.0.0'])

    def test_root_cli_uses_captured_metadata_even_when_live_files_are_malformed(self):
        self.add_extra_sibling()
        for relative in ('pubspec.yaml', 'packages/wayfinder_cli/pubspec.yaml',
                         'packages/extra_sibling/pubspec.yaml'):
            (self.root / relative).write_text('not a pubspec\n')
        status, report = self.root_report()
        gates = {gate['name']: gate for gate in report['gates']}
        self.assertEqual(status, 2)
        self.assertEqual(report['head'], self.sha)
        self.assertEqual(gates['source-tree']['status'], 'blocked')
        self.assertEqual(gates['hosted-dependencies']['details']['unpublished'],
                         ['extra_sibling 2.0.0'])

    def test_root_cli_reports_malformed_committed_metadata_with_completed_gates(self):
        (self.root / 'packages/wayfinder/pubspec.yaml').write_text('name: wayfinder\n')
        commit(self.root)
        status, report = self.root_report()
        gates = {gate['name']: gate for gate in report['gates']}
        self.assertEqual(status, 1)
        self.assertEqual(gates['source-tree']['status'], 'passed')
        self.assertEqual(gates['source-ci']['status'], 'blocked')
        self.assertEqual(gates['hosted-dependencies']['status'], 'failed')
        self.assertIn('packages/wayfinder/pubspec.yaml', gates['hosted-dependencies']['message'])
        self.assertEqual(gates['hosted-cli']['status'], 'blocked')

    def test_extra_sibling_must_resolve_hosted_at_its_captured_version(self):
        self.add_extra_sibling()
        for source, version, accepted in [('hosted', '2.0.0', True), ('hosted', '2.1.0', False),
                                          ('path', '2.0.0', False), (None, None, False)]:
            def runner(command, cwd, environment):
                data = ci(head_sha=self.sha) if command[0] == 'gh' else graph()
                if command[1:3] == ['pub', 'deps'] and source:
                    data['packages'].append({'name': 'extra_sibling',
                                             'source': source, 'version': version})
                return subprocess.CompletedProcess(command, 0, json.dumps(data), '')
            with self.subTest(source=source, version=version):
                report = preflight.preflight(self.root, '123', True, None,
                                            published=lambda _: {'1.0.0', '2.0.0'}, runner=runner)
                self.assertEqual(report['status'], 'passed' if accepted else 'failed')

    def test_help_does_not_read_the_script_checkouts_member_metadata(self):
        with tempfile.TemporaryDirectory() as temporary:
            checkout = Path(temporary)
            scripts = checkout / 'tool/ci'
            scripts.mkdir(parents=True)
            for name in ('publication.py', 'release-preflight.py'):
                shutil.copyfile(preflight.ROOT / 'tool/ci' / name, scripts / name)
            (checkout / 'pubspec.yaml').write_text('workspace:\n  - broken\n')
            (checkout / 'broken').mkdir()
            (checkout / 'broken/pubspec.yaml').write_text('name: broken\n')
            result = subprocess.run([sys.executable, str(scripts / 'release-preflight.py'), '--help'],
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('--root', result.stdout)

    def test_unpublished_siblings_do_not_run_hosted_commands(self):
        def refuse(command, cwd, environment):
            self.fail(f'No hosted process may run for unpublished dependencies: {command}')

        report = preflight.preflight(self.root, None, True, None,
                                    published=lambda name: {'0.2.0'}, runner=refuse)
        self.assertEqual(report['status'], 'blocked')
        gates = {gate['name']: gate for gate in report['gates']}
        self.assertEqual(gates['source-tree']['status'], 'passed')
        self.assertEqual(gates['hosted-dependencies']['details']['unpublished'],
                         ['wayfinder 1.0.0', 'wayfinder_embeddings 1.0.0'])
        self.assertEqual(gates['hosted-cli']['status'], 'blocked')

    def test_environment_failures_keep_completed_gates(self):
        for error in (FileNotFoundError('gh'), subprocess.TimeoutExpired('gh', 300)):
            def runner(command, cwd, environment):
                raise error
            report = preflight.preflight(self.root, '123', False, None,
                                        published=lambda name: {'1.0.0'}, runner=runner)
            self.assertEqual(report['status'], 'blocked')
            self.assertEqual(report['gates'][0]['status'], 'passed')
            self.assertEqual(report['gates'][1]['name'], 'source-ci')
            self.assertEqual(report['gates'][1]['status'], 'blocked')

    def test_later_hosted_sibling_version_is_not_exact_prepared_evidence(self):
        def runner(command, cwd, environment):
            data = ci(head_sha=self.sha) if command[0] == 'gh' else graph()
            if command[1:3] == ['pub', 'deps']:
                data['packages'][1]['version'] = '1.1.0'
            return subprocess.CompletedProcess(command, 0, json.dumps(data), '')
        report = preflight.preflight(self.root, '123', True, None,
                                    published=lambda name: {'1.0.0'}, runner=runner)
        self.assertEqual(report['status'], 'failed')
        self.assertEqual(report['gates'][0]['status'], 'passed')
        self.assertIn('prepared version', report['gates'][-1]['message'])

    def test_dirty_tracked_or_untracked_source_never_becomes_ready(self):
        def ci_only(command, cwd, environment):
            self.assertEqual(command[0], 'gh', 'Dirty source must not run the hosted probe.')
            return subprocess.CompletedProcess(command, 0, json.dumps(ci(head_sha=self.sha)), '')

        for relative in ('packages/wayfinder/pubspec.yaml', 'untracked.dart'):
            with self.subTest(relative=relative):
                file = self.root / relative
                original = file.read_bytes() if file.exists() else None
                file.write_text((file.read_text() if file.exists() else '') + '# untested edit\n')
                try:
                    report = preflight.preflight(self.root, '123', True, None,
                                                published=lambda name: {'1.0.0'}, runner=ci_only)
                    self.assertEqual(report['status'], 'blocked')
                    self.assertEqual(report['gates'][0]['status'], 'blocked')
                finally:
                    file.write_bytes(original) if original is not None else file.unlink()

    def test_clean_exact_source_and_independent_hosted_graph_can_pass(self):
        calls = []

        def runner(command, cwd, environment):
            calls.append(command)
            if command[0] == 'gh':
                result = ci(head_sha=self.sha)
            elif command[1:3] == ['pub', 'deps']:
                result = graph()
                result['packages'].append({'name': 'flutter', 'source': 'sdk'})
            else:
                result = {}
            return subprocess.CompletedProcess(command, 0, json.dumps(result), '')

        report = preflight.preflight(self.root, '123', True, None,
                                    published=lambda name: {'1.0.0'}, runner=runner)
        self.assertEqual(report['status'], 'passed')
        self.assertTrue(all(gate['status'] == 'passed' for gate in report['gates']))
        self.assertEqual(len(calls), 5)
        self.assertEqual(calls[-1], ['dart', 'pub', 'publish', '--dry-run'])

    def test_tracked_edit_during_ci_lookup_blocks_before_hosted_probe(self):
        def runner(command, cwd, environment):
            self.assertEqual(command[0], 'gh', 'Stale source must not run the hosted probe.')
            (self.root / 'packages/wayfinder_cli/pubspec.yaml').write_text(
                'name: wayfinder_cli\nversion: 99.0.0\nresolution: workspace\n')
            return subprocess.CompletedProcess(command, 0, json.dumps(ci(head_sha=self.sha)), '')

        report = preflight.preflight(self.root, '123', True, None,
                                    published=lambda name: {'1.0.0'}, runner=runner)
        self.assertEqual(report['status'], 'blocked')
        self.assertEqual(report['gates'][0]['status'], 'blocked')
        self.assertIn('rerun', report['gates'][0]['message'])

    def test_clean_head_advance_during_ci_lookup_still_requires_rerun(self):
        def runner(command, cwd, environment):
            self.assertEqual(command[0], 'gh', 'A different HEAD must not run hosted commands.')
            (self.root / 'new-source.txt').write_text('new commit\n')
            commit(self.root)
            return subprocess.CompletedProcess(command, 0, json.dumps(ci(head_sha=self.sha)), '')

        report = preflight.preflight(self.root, '123', True, None,
                                    published=lambda name: {'1.0.0'}, runner=runner)
        self.assertEqual(preflight.git(self.root, 'status', '--porcelain'), '')
        self.assertEqual(report['status'], 'blocked')
        self.assertNotEqual(report['gates'][0]['details']['head'],
                            report['gates'][0]['details']['current_head'])

    def test_edit_during_hosted_commands_blocks_final_report(self):
        def runner(command, cwd, environment):
            if command[0] == 'gh':
                data = ci(head_sha=self.sha)
            else:
                if command == ['dart', 'pub', 'get']:
                    (self.root / 'late-source.txt').write_text('untested edit\n')
                data = graph() if command[1:3] == ['pub', 'deps'] else {}
            return subprocess.CompletedProcess(command, 0, json.dumps(data), '')

        report = preflight.preflight(self.root, '123', True, None,
                                    published=lambda name: {'1.0.0'}, runner=runner)
        self.assertEqual(report['status'], 'blocked')
        self.assertEqual(report['gates'][0]['status'], 'blocked')
        self.assertEqual(report['gates'][-1]['status'], 'passed')


class SiblingPublicationTests(unittest.TestCase):
    def test_comments_and_eof_preserve_every_cli_sibling_at_the_captured_commit(self):
        root = publication.ROOT
        expected = {'wayfinder', 'wayfinder_embeddings', 'wayfinder_drift'}
        original = (root / publication.CLI / 'pubspec.yaml').read_text()

        def read_commit(checkout, sha, path):
            self.assertEqual((checkout, sha), (root, 'captured'))
            if path == 'packages/wayfinder_cli/pubspec.yaml':
                return text.encode()
            return (root / path).read_bytes()

        for text in (original, original.replace('\ndependencies:', '\ndependencies: # constraints'),
                     original.replace('\n  wayfinder: ^', '\n# Core\n  wayfinder: ^'),
                     'name: wayfinder_cli\nversion: 1.0.0\ndependencies:\n'
                     '  wayfinder_embeddings: any\n  wayfinder_drift: any\n  wayfinder: any'):
            with self.subTest(text=text), mock.patch.object(
                    publication, 'committed_bytes', side_effect=read_commit):
                versions = publication.prepared_versions(root, 'captured')
                self.assertEqual(set(versions), expected)
                gate = publication.hosted_dependencies(versions, lambda _: set())
                self.assertEqual(gate.status, 'blocked')
                self.assertEqual(gate.details['unpublished'],
                                 [f'{name} {versions[name]}' for name in sorted(expected)])
                graph = {'root': 'wayfinder_cli', 'packages': [
                    {'name': name, 'source': 'hosted', 'version': version}
                    for name, version in versions.items()
                ]}
                publication.check_hosted_graph(graph, versions)
                graph['packages'][0]['version'] = '0.0.0'
                with self.assertRaisesRegex(ValueError, 'prepared version'):
                    publication.check_hosted_graph(graph, versions)

    def test_plain_constraints_and_map_entries_survive_comments(self):
        text = ('dependencies: # direct\n# comment\n  flutter:\n    sdk: flutter\n'
                '  wayfinder: ^1.0.0  # core\n\n  other: any\n'
                'dev_dependencies:\n  test: any')
        self.assertEqual(publication.dependencies(text),
                         {'flutter': '', 'wayfinder': '^1.0.0', 'other': 'any'})

    def test_unsupported_or_ambiguous_dependency_declarations_are_rejected(self):
        for text in ('dependencies: {wayfinder: any}', 'dependencies: *alias',
                     '  dependencies:\n    wayfinder: any',
                     '"dependencies":\n  wayfinder: any', 'dependencies:\n  "wayfinder": any',
                     'dependencies:\n    wayfinder: any', 'dependencies:\n  <<: *deps',
                     'dependencies:\n  wayfinder: any\n  wayfinder: any',
                     'dependencies:\n  wayfinder: any\ndependencies:\n  other: any'):
            with self.subTest(text=text), self.assertRaises(ValueError):
                publication.dependencies(text)

    def test_duplicate_package_keys_are_rejected_even_with_unsupported_values(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'pubspec.yaml').write_text('workspace:\n  - core\n')
            (root / 'core').mkdir()
            pubspec = root / 'core/pubspec.yaml'
            for duplicate in ("name: 'other'", "version: '2.0.0'", 'version: # missing'):
                pubspec.write_text(f'name: core\nversion: 1.0.0\n{duplicate}\n')
                with self.subTest(duplicate=duplicate), self.assertRaisesRegex(
                        ValueError, 'Duplicate top-level pubspec key'):
                    publication.workspace_packages(root)

    def test_new_workspace_dependency_is_discovered_without_a_second_list(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'pubspec.yaml').write_text(
                'workspace: # members\n  - cli\n# another\n  - added\n'
                'topics:\n  - unrelated\n')
            for member, name, deps in [('cli', 'cli', '  added: ^2.0.0\n  http: ^1.0.0\n'),
                                       ('added', 'added', '')]:
                (root / member).mkdir()
                (root / member / 'pubspec.yaml').write_text(
                    f'name: {name}\nversion: 2.0.0\ndependencies:\n{deps}')
            versions = preflight.sibling_versions('cli', root)
            self.assertEqual(versions, {'added': '2.0.0'})
            missing = preflight.missing_siblings(versions, lambda _: {'1.0.0'})
            self.assertEqual(missing, ['added 2.0.0'])

    def test_drift_is_discovered_by_the_floor_and_sibling_checks(self):
        packages = publication.workspace_packages(publication.ROOT)
        driver = packages['wayfinder_drift']
        embeddings = packages['wayfinder_embeddings'].version
        self.assertEqual(driver.dependencies['wayfinder_embeddings'], f'^{embeddings}')
        self.assertEqual(packages['wayfinder_cli'].dependencies['wayfinder_drift'],
                         f'^{driver.version}')
        self.assertEqual(publication.sibling_versions('wayfinder_drift'),
                         {'wayfinder_embeddings': embeddings})
        self.assertEqual(publication.sibling_versions('wayfinder_cli')['wayfinder_drift'],
                         driver.version)

    def test_malformed_registry_metadata_cannot_count_as_an_empty_list(self):
        for body in BAD_METADATA:
            with self.subTest(body=body), mock.patch(
                    'urllib.request.urlopen', return_value=io.BytesIO(body.encode())):
                with self.assertRaises(ValueError):
                    publication.listed_versions('example')

    def test_retracted_versions_are_not_publication_prerequisites(self):
        response = mock.MagicMock()
        response.__enter__.return_value.read.return_value = json.dumps({'versions': [
            {'version': '1.0.0', 'retracted': True}, {'version': '2.0.0'}]}).encode()
        with mock.patch('urllib.request.urlopen', return_value=response):
            self.assertEqual(publication.listed_versions('example'), {'1.0.0', '2.0.0'})
            self.assertEqual(publication.published_versions('example'), {'2.0.0'})


@unittest.skipIf(os.name == 'nt', 'publication workflows run in Bash on Linux')
class PublicationShellTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='publication-shell-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        scripts = self.root / 'tool/ci'
        scripts.mkdir(parents=True)
        for name in ('publication.py', 'pub-version-published.sh',
                     'verify-siblings-published.py', 'verify-workspace-floors.py'):
            shutil.copyfile(preflight.ROOT / 'tool/ci' / name, scripts / name)
        shutil.copyfile(preflight.ROOT / 'pubspec.yaml', self.root / 'pubspec.yaml')
        for member, _, _ in preflight.workspace_packages(preflight.ROOT).values():
            (self.root / member).mkdir(parents=True)
            shutil.copyfile(preflight.ROOT / member / 'pubspec.yaml',
                            self.root / member / 'pubspec.yaml')
        self.metadata = self.root / 'response.json'
        self.output = self.root / 'github-output'
        binaries = self.root / 'bin'
        binaries.mkdir()
        (binaries / 'python3').symlink_to(sys.executable)
        curl = binaries / 'curl'
        curl.write_text(f'#!{sys.executable}\n' + textwrap.dedent('''\
            import os, pathlib, sys
            status = os.environ['PUB_STATUS']
            if status in ('timeout', 'offline'):
                sys.exit(28 if status == 'timeout' else 7)
            pathlib.Path(sys.argv[sys.argv.index('--output') + 1]).write_bytes(
                pathlib.Path(os.environ['PUB_RESPONSE']).read_bytes())
            print(status, end='')
            '''))
        curl.chmod(0o755)
        network = self.root / 'network'
        network.mkdir()
        (network / 'sitecustomize.py').write_text(textwrap.dedent('''\
            import io, os, pathlib, urllib.error, urllib.request
            def response(url, **kwargs):
                status = int(os.environ['PUB_STATUS'])
                if status != 200:
                    raise urllib.error.HTTPError(url, status, 'fixture', {}, None)
                return io.BytesIO(pathlib.Path(os.environ['PUB_RESPONSE']).read_bytes())
            urllib.request.urlopen = response
            '''))
        self.environment = dict(os.environ, PATH=str(binaries) + os.pathsep + os.environ['PATH'],
                                PYTHONPATH=str(network), PYTHONDONTWRITEBYTECODE='1',
                                PUB_RESPONSE=str(self.metadata), PUB_STATUS='200',
                                GITHUB_WORKSPACE=str(self.root), GITHUB_OUTPUT=str(self.output))

    def test_unpublished_members_remain_registered_without_upload_workflows(self):
        manifest = self.root / 'pubspec.yaml'
        manifest.write_text(manifest.read_text().replace(
            'workspace:\n', 'workspace:\n  - packages/private_example\n'))
        private = self.root / 'packages/private_example'
        private.mkdir()
        (private / 'pubspec.yaml').write_text(
            'name: private_example\nversion: 0.1.0\npublish_to: "none"\n')
        self.assertIn('private_example', preflight.workspace_packages(self.root))
        self.assertNotIn('private_example', upload_packages(self.root))

    def test_all_upload_workflow_checks_skip_occupied_versions_including_retracted(self):
        for package, (member, version, _) in upload_packages(self.root).items():
            workflow = (preflight.ROOT / '.github/workflows' /
                        f'publish-{package.replace("_", "-")}.yml').read_text()
            section = workflow.split('      - name: Check whether pub.dev already has this version\n', 1)[1]
            command = textwrap.dedent(section.split('        run: |\n', 1)[1].split('      - if:', 1)[0])
            self.assertIn("if: steps.pub.outputs.published != 'true'\n        run: dart pub publish --force",
                          section)
            for entries, status, expected in [([{'version': version}], '200', 'true'),
                                               ([{'version': version, 'retracted': True}], '200', 'true'),
                                               ([], '200', 'false'), ([], '404', 'false')]:
                with self.subTest(package=package, entries=entries, status=status):
                    self.metadata.write_text(json.dumps({'versions': entries}))
                    self.output.write_text('')
                    result = subprocess.run(['bash', '-euo', 'pipefail', '-c', command],
                                            cwd=self.root / member,
                                            env=dict(self.environment, PUB_STATUS=status),
                                            capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(self.output.read_text(), f'published={expected}\n')

    def test_sibling_workflow_commands_reject_retracted_versions_and_accept_usable_versions(self):
        for package in upload_packages(self.root):
            versions = preflight.sibling_versions(package, self.root)
            if not versions:
                continue
            workflow = (preflight.ROOT / '.github/workflows' /
                        f'publish-{package.replace("_", "-")}.yml').read_text()
            command = workflow.split('      - name: Verify exact sibling dependencies are published\n', 1)[1]
            command = command.split('        run: ', 1)[1].splitlines()[0]
            for retracted in (False, True):
                with self.subTest(package=package, retracted=retracted):
                    self.metadata.write_text(json.dumps({'versions': [
                        {'version': version, 'retracted': retracted} for version in set(versions.values())]}))
                    result = subprocess.run(['bash', '-euo', 'pipefail', '-c', command], cwd=self.root,
                                            env=self.environment, capture_output=True, text=True)
                    self.assertEqual(result.returncode, 1 if retracted else 0, result.stderr)
                    if retracted:
                        self.assertIn('Unpublished or retracted siblings:', result.stderr)
                        for name, version in versions.items():
                            self.assertIn(f'{name} {version}', result.stderr)

    def test_upload_probe_rejects_unexpected_status_redirects_and_transport_errors(self):
        self.metadata.write_text(json.dumps({'versions': []}))
        for status in ('201', '302', '307', '500', 'offline', 'timeout'):
            with self.subTest(status=status):
                result = subprocess.run(
                    ['bash', 'tool/ci/pub-version-published.sh', 'wayfinder', '1.0.0'],
                    cwd=self.root, env=dict(self.environment, PUB_STATUS=status),
                    capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, '')

    def test_upload_probe_fails_closed_on_unreadable_metadata(self):
        for body in BAD_METADATA:
            with self.subTest(body=body):
                self.metadata.write_text(body)
                result = subprocess.run(
                    ['bash', 'tool/ci/pub-version-published.sh', 'wayfinder', '1.0.0'],
                    cwd=self.root, env=self.environment, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, '')


if __name__ == '__main__':
    unittest.main()
