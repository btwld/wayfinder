"""Path classification and the required check, without network or Dart."""

import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SPEC = importlib.util.spec_from_file_location(
    'classify_changes', Path(__file__).with_name('classify_changes.py'))
classify = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(classify)

ROOT = Path(__file__).resolve().parents[2]
PULL_REQUEST_TYPES = 'types: [opened, synchronize, reopened, ready_for_review]'
PULL_REQUEST_WORKFLOWS = (
    'ci.yml',
    'installer-scripts.yml',
    'verify-public-install.yml',
)
DISPATCH_RUNNER = (
    "${{ github.event_name == 'workflow_dispatch' && inputs.runner "
    "|| 'ubuntu-latest' }}"
)


class ClassificationTest(unittest.TestCase):
    def test_documentation_readme_license_template_and_assets_are_non_code(self):
        non_code = [
            'docs/install.md',
            'README.md',
            'readme',
            'packages/wayfinder/README.md',
            'packages/wayfinder_drift/third_party/sqlite_vec/README.md',
            'LICENSE',
            'packages/wayfinder/LICENSE',
            'tool/LICENSE.txt',
            '.github/ISSUE_TEMPLATE/bug.md',
            '.github/PULL_REQUEST_TEMPLATE/pull_request.md',
            '.github/pull_request_template.md',
            'assets/logo.svg',
            'docs/images/flow.png',
            'skills/author-knowledge-bundle/SKILL.md',
            'implementation/okf-implementation-guide.md',
            'profiles/bitwild/README.md',
            'skills/adopt-knowledge-bundle/SEEDING.md',
            'AGENTS.md',
            'examples/README.md',
            'knowledge/ways-of-working/keep-one-living-concept-per-subject.md',
            'knowledge/architecture/entry-points.md',
            'knowledge/log.md',
        ]
        for path in non_code:
            with self.subTest(path=path):
                self.assertTrue(classify.is_non_code(path))
                self.assertFalse(classify.should_run([path], 'code'))

    def test_contract_examples_skill_fixtures_and_sources_are_code(self):
        code = [
            'docs/schemas/wayfinder.schema.json',
            'docs/schemas/wayfinder-profile.schema.json',
            '.github/workflows/ci.yml',
            'packages/wayfinder/lib/wayfinder.dart',
            'packages/wayfinder_drift/hook/build.dart',
            'packages/wayfinder_drift/third_party/sqlite_vec/vec0.so',
            'packages/wayfinder_drift/third_party/sqlite_vec/LICENSE-MIT',
            'packages/wayfinder/test/a_test.dart',
            'packages/wayfinder/test/fixtures/note.md',
            'packages/wayfinder_embeddings/fixtures/corpus/page.md',
            'packages/wayfinder_objectbox/tool/objectbox_assets/LICENSE',
            'examples/bitwild/knowledge/index.md',
            'examples/profiles/two-rule/wayfinder-profile.json',
            'profiles/bitwild/skill/references/types.md',
            'profiles/bitwild/wayfinder-profile.json',
            'profiles/bitwild/versions/okf-profile-2026.2.md',
            'tool/install.sh',
            'tool/ci/classify_changes.py',
            'pubspec.yaml',
            'wayfinder.json',
            '.wayfinder/profile/wayfinder-profile.json',
        ]
        for path in code:
            with self.subTest(path=path):
                self.assertTrue(classify.is_code(path))

    def test_one_code_path_keeps_heavy_jobs(self):
        self.assertTrue(classify.should_run(
            ['docs/install.md', 'packages/wayfinder/lib/wayfinder.dart'],
            'code',
        ))

    def test_empty_or_unknown_history_runs_code_jobs(self):
        self.assertTrue(classify.should_run([], 'code'))
        self.assertTrue(classify.should_run(None, 'code'))
        self.assertIsNone(classify.changed_paths('0' * 40, 'a' * 40, '..'))

    def test_installer_and_public_install_watch_their_own_files(self):
        self.assertTrue(classify.should_run(['tool/install.sh'], 'installer'))
        self.assertFalse(classify.should_run(['docs/install.md'], 'installer'))
        self.assertTrue(classify.should_run(
            ['tool/verify_public_install.py'], 'public-install'))
        self.assertFalse(classify.should_run(
            ['tool/test_install_platform.sh'], 'public-install'))
        self.assertTrue(classify.should_run(None, 'installer'))

    def test_git_diff_separates_a_readme_commit_from_a_source_commit(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            environment = dict(
                os.environ, GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL=os.devnull)
            subprocess.run(['git', 'init', '-q', '-b', 'main'], cwd=root, check=True)
            (root / 'README.md').write_text('a\n', encoding='utf-8')
            base = _commit(root, environment)
            (root / 'README.md').write_text('b\n', encoding='utf-8')
            head = _commit(root, environment)
            original = Path.cwd()
            try:
                os.chdir(root)
                paths = classify.changed_paths(base, head, '..')
                self.assertEqual(paths, ['README.md'])
                self.assertFalse(classify.should_run(paths, 'code'))
                (root / 'lib.dart').write_text('void main() {}\n', encoding='utf-8')
                source = _commit(root, environment)
                paths = classify.changed_paths(head, source, '..')
                self.assertEqual(paths, ['lib.dart'])
                self.assertTrue(classify.should_run(paths, 'code'))
            finally:
                os.chdir(original)


class RequiredCheckTest(unittest.TestCase):
    def test_code_changes_require_every_heavy_job(self):
        passed, _ = classify.evaluate(
            changes='success', run=True,
            results={'test': 'success', 'native-retrieval': 'success'},
            may_skip=set(),
        )
        self.assertEqual(passed, 'passed')
        failed, message = classify.evaluate(
            changes='success', run=True,
            results={'test': 'success', 'native-retrieval': 'skipped'},
            may_skip=set(),
        )
        self.assertEqual(failed, 'failed')
        self.assertIn('native-retrieval=skipped', message)

    def test_non_code_skip_still_passes_the_required_check(self):
        status, message = classify.evaluate(
            changes='success', run=False,
            results={'test': 'skipped', 'native-retrieval': 'skipped'},
            may_skip=set(),
        )
        self.assertEqual(status, 'passed')
        self.assertIn('still reports success', message)

    def test_a_knowledge_failure_fails_a_non_code_pull_request(self):
        status, message = classify.evaluate(
            changes='success', run=False,
            results={
                'test': 'skipped',
                'native-retrieval': 'skipped',
                'knowledge': 'failure',
            },
            may_skip=set(),
        )
        self.assertEqual(status, 'failed')
        self.assertIn('knowledge=failure', message)

    def test_a_skipped_always_run_job_fails_a_non_code_pull_request(self):
        status, message = classify.evaluate(
            changes='success', run=False,
            results={
                'test': 'skipped',
                'native-retrieval': 'skipped',
                'knowledge': 'skipped',
            },
            may_skip=set(),
            always_run={'knowledge'},
        )
        self.assertEqual(status, 'failed')
        self.assertIn('knowledge=skipped', message)

    def test_an_intentional_platform_skip_is_allowed_only_by_name(self):
        status, _ = classify.evaluate(
            changes='success', run=True,
            results={'posix': 'success', 'windows': 'skipped'},
            may_skip={'windows'},
        )
        self.assertEqual(status, 'passed')
        failed, _ = classify.evaluate(
            changes='success', run=True,
            results={'posix': 'skipped', 'windows': 'skipped'},
            may_skip={'windows'},
        )
        self.assertEqual(failed, 'failed')

    def test_classification_or_job_failure_fails_the_required_check(self):
        for changes, results in (
            ('failure', {'test': 'skipped'}),
            ('success', {'test': 'failure'}),
            ('success', {'test': 'cancelled'}),
        ):
            with self.subTest(changes=changes, results=results):
                status, _ = classify.evaluate(
                    changes=changes, run=True,
                    results=results, may_skip=set(),
                )
                self.assertEqual(status, 'failed')

    def test_require_cli_needs_an_explicit_decision_to_skip(self):
        ci = (ROOT / '.github/workflows/ci.yml').read_text()
        required = _job_section(ci, 'required-checks:')
        command = 'python3 tool/ci/classify_changes.py --require'
        self.assertIn(f'run: {command}', required)
        for run in (None, '', 'ture', 'False', 'false ', 'true', 'false'):
            with self.subTest(run=run):
                env = dict(os.environ, CHANGES='success', MAY_SKIP='', ALWAYS_RUN='knowledge',
                           RESULTS='test=skipped,release-tool=skipped,native-retrieval=skipped,'
                                   'native-objectbox=skipped,knowledge=success')
                if run is None:
                    env.pop('RUN', None)
                else:
                    env['RUN'] = run
                result = subprocess.run(command.split(), cwd=ROOT, env=env,
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0 if run == 'false' else 1)
                if run not in ('true', 'false'):
                    self.assertIn('RUN', result.stderr)

    def test_require_cli_uses_the_environment(self):
        completed = subprocess.run(
            ['python3', str(ROOT / 'tool/ci/classify_changes.py'), '--require'],
            check=False,
            capture_output=True,
            text=True,
            env=dict(
                os.environ,
                CHANGES='success',
                RUN='false',
                RESULTS='test=skipped',
                MAY_SKIP='',
            ),
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        failed = subprocess.run(
            ['python3', str(ROOT / 'tool/ci/classify_changes.py'), '--require'],
            check=False,
            capture_output=True,
            text=True,
            env=dict(
                os.environ,
                CHANGES='success',
                RUN='true',
                RESULTS='test=failure',
                MAY_SKIP='',
            ),
        )
        self.assertEqual(failed.returncode, 1)


class WorkflowContractTest(unittest.TestCase):
    def test_pull_request_types_are_exactly_the_four_best_practice_types(self):
        forbidden = (
            'labeled', 'unlabeled', 'assigned', 'unassigned', 'edited',
            'converted_to_draft', 'closed', 'locked', 'ready_for_review ',
        )
        for name in PULL_REQUEST_WORKFLOWS:
            text = (ROOT / '.github/workflows' / name).read_text(encoding='utf-8')
            types = [
                line.strip() for line in text.splitlines()
                if line.strip().startswith('types:')
            ]
            with self.subTest(workflow=name):
                self.assertEqual(types, [PULL_REQUEST_TYPES])
                for word in forbidden:
                    self.assertNotIn(word, types[0])
                self.assertNotIn('paths-ignore', text)
                self.assertNotIn('\n    paths:', text)
                self.assertIn('cancel-in-progress: true', text)
                self.assertIn('branches: [main]', text)
                self.assertIn('python3 tool/ci/classify_changes.py --require', text)
                self.assertNotIn('DRAFT:', text)
                self.assertNotIn('Draft pull requests do not satisfy', text)

    def test_every_pull_request_job_skips_a_draft(self):
        for name in (*PULL_REQUEST_WORKFLOWS, 'wayfinder-flutter.yml'):
            text = (ROOT / '.github/workflows' / name).read_text(encoding='utf-8')
            jobs = _job_names(text)
            self.assertGreaterEqual(len(jobs), 2, name)
            with self.subTest(workflow=name):
                for job in jobs:
                    header = _job_section(text, f'{job}:').split('\n    steps:', 1)[0]
                    self.assertIn('if:', header, job)
                    if name == 'ci.yml' and job == 'verify-archives':
                        self.assertIn("\n    if: github.event_name == 'workflow_dispatch'\n",
                                      header)
                        continue
                    self.assertIn(
                        'github.event.pull_request.draft == false', header, job)
        source = (ROOT / 'tool/ci/classify_changes.py').read_text(encoding='utf-8')
        self.assertNotIn("os.environ.get('DRAFT'", source)
        self.assertNotIn('Draft pull requests do not satisfy', source)

    def test_heavy_jobs_skip_drafts_and_light_jobs_use_ubuntu_slim(self):
        expectations = {
            'ci.yml': ('test:', 'release-tool:', 'native-retrieval:', 'native-objectbox:'),
            'installer-scripts.yml': ('posix:', 'windows:'),
            'verify-public-install.yml': ('install:',),
        }
        for name, heavy in expectations.items():
            text = (ROOT / '.github/workflows' / name).read_text(encoding='utf-8')
            with self.subTest(workflow=name):
                self.assertIn('runs-on: ubuntu-slim', _job_section(text, 'required-checks:'))
                classifier = _job_section(text, 'changes:')
                if name == 'ci.yml':
                    self.assertIn("runs-on: ${{ github.event_name == 'workflow_dispatch' "
                                  "&& 'ubuntu-latest' || 'ubuntu-slim' }}", classifier)
                else:
                    self.assertIn('runs-on: ubuntu-slim', classifier)
                for job in heavy:
                    section = _job_section(text, job)
                    self.assertIn('needs.changes.outputs.run', section)
                    self.assertIn('github.event.pull_request.draft == false', section)

    def test_classification_output_reaches_required_jobs(self):
        for name in PULL_REQUEST_WORKFLOWS:
            text = (ROOT / '.github/workflows' / name).read_text()
            with self.subTest(workflow=name):
                changes = _job_section(text, 'changes:')
                self.assertIn('- id: classify', changes)
                self.assertIn('run: ${{ steps.classify.outputs.run }}', changes)
                self.assertIn('RUN: ${{ needs.changes.outputs.run }}',
                              _job_section(text, 'required-checks:'))

    def test_the_knowledge_job_ignores_classification_and_is_required(self):
        ci = (ROOT / '.github/workflows/ci.yml').read_text(encoding='utf-8')
        knowledge = _job_section(ci, 'knowledge:')
        self.assertNotIn('needs', knowledge.split('\n    steps:', 1)[0])
        for command in (
            'python3 tool/ci/verify-links.py',
            'dart test test/bitwild_coverage_test.dart test/adoption/seeds_test.dart',
            'python3 tool/ci/verify-knowledge.py',
        ):
            self.assertIn(command, knowledge)
        required = _job_section(ci, 'required-checks:')
        self.assertIn('knowledge]', required)
        self.assertIn('knowledge=${{ needs.knowledge.result }}', required)
        self.assertIn('ALWAYS_RUN: knowledge', required)

    def test_macos_is_not_a_pull_request_runner(self):
        for path in (ROOT / '.github/workflows').glob('*.yml'):
            text = path.read_text(encoding='utf-8')
            for line in text.splitlines():
                stripped = line.strip()
                if stripped.startswith('runs-on:'):
                    self.assertNotIn('macos', stripped.casefold(), path.name)
        public = (ROOT / '.github/workflows' / 'verify-public-install.yml').read_text(
            encoding='utf-8')
        self.assertIn('macos-15', public)
        self.assertIn(f'runs-on: {DISPATCH_RUNNER}', public)
        ci = (ROOT / '.github/workflows' / 'ci.yml').read_text(encoding='utf-8')
        self.assertIn('os: [ubuntu-latest]', ci)
        installer = (ROOT / '.github/workflows' / 'installer-scripts.yml').read_text(
            encoding='utf-8')
        self.assertNotIn('macos', installer.casefold())

    def test_only_manual_distribution_verifies_all_three_public_installs(self):
        text = (ROOT / '.github/workflows/distribute-wayfinder.yml').read_text(encoding='utf-8')
        self.assertIn('\n  workflow_dispatch:\n', text)
        self.assertNotIn('\n  push:', text)
        prepare = _job_section(text, 'prepare:')
        publish = _job_section(text, 'publish-github:')
        self.assertNotIn('if: ${{ false }}', prepare)
        self.assertLess(prepare.index('python3 tool/ci/verify-native-release.py'),
                        prepare.index('uses: actions/download-artifact@'))
        self.assertIn('python3 tool/ci/verify-distribution.py build/distribution', prepare)
        self.assertIn('needs: prepare', publish)
        self.assertEqual(text.count('contents: write'), 1)
        self.assertIn('contents: write', publish)
        for section in (prepare, publish):
            self.assertIn('fetch-tags: true', section)
            self.assertIn('run-id: ${{ inputs.verification_run_id }}', section)
            self.assertIn('digest-mismatch: error', section)
        self.assertIn('artifact-ids: ${{ steps.verify.outputs.artifact_id }}', prepare)
        self.assertIn('artifact-ids: ${{ needs.prepare.outputs.artifact_id }}', publish)
        self.assertIn('WAYFINDER_VERSION: ${{ needs.prepare.outputs.version }}', text)
        self.assertNotIn('pull_request:', text)
        self.assertIn('cancel-in-progress: false', text)
        self.assertNotIn('ubuntu-slim', text)
        for section in (prepare, publish):
            self.assertIn('runs-on: ubuntu-latest', section)
        install = _job_section(text, 'verify-public-install:')
        self.assertIn('needs: [prepare, publish-github]', install)
        self.assertIn('os: [ubuntu-latest, macos-15, windows-2025]', install)
        self.assertIn('runs-on: ${{ matrix.os }}', install)
        self.assertIn('python tool/verify_public_install.py', install)

    def test_manual_native_verification_requires_main_ci_and_same_run_archives(self):
        ci = (ROOT / '.github/workflows/ci.yml').read_text(encoding='utf-8')
        self.assertIn('\n  workflow_dispatch:\n', ci)
        self.assertNotIn(': write', ci)
        changes = _job_section(ci, 'changes:')
        self.assertIn('actions: read', changes)
        self.assertIn("if: github.event_name == 'workflow_dispatch'", changes)
        self.assertIn('run: python3 tool/ci/verify-release-ci.py', changes)
        self.assertIn("- id: classify\n        if: github.event_name != 'workflow_dispatch'",
                      changes)
        native = _job_section(ci, 'native-retrieval:')
        self.assertIn('needs: changes', native)
        self.assertIn("needs.changes.result == 'success' &&", native)
        self.assertIn("(github.event_name == 'workflow_dispatch' || "
                      "needs.changes.outputs.run == 'true')", native)
        self.assertIn('dart test --concurrency=2 --exclude-tags stress', native)
        self.assertIn('dart test --concurrency=2 --exclude-tags native', native)
        self.assertIn("os: ${{ fromJSON(github.event_name == 'workflow_dispatch' && "
                      """'["ubuntu-latest","macos-15","windows-2025"]' || '["ubuntu-latest"]') }}""",
                      native)
        for runner, platform in [('Linux-X64', 'linux-x64'), ('macOS-ARM64', 'macos-arm64'),
                                 ('Windows-X64', 'windows-x64')]:
            self.assertIn(f'{runner}) platform={platform} ;;', native)
        upload = native.index('name: wayfinder-native-${{ runner.os }}-${{ runner.arch }}')
        self.assertIn('wayfinder-v0.4.0/', native)
        self.assertLess(native.index('--legacy-q8-archive'), upload)
        for command in ('python tool/verify_installer.py', './tool/verify_installer.ps1'):
            self.assertLess(native.index(command), upload)
        archives = _job_section(ci, 'verify-archives:')
        self.assertIn('needs: native-retrieval', archives)
        self.assertIn('pattern: wayfinder-native-*', archives)
        self.assertNotIn('run-id:', archives)
        self.assertLess(archives.index('python3 tool/ci/verify-distribution.py build/distribution'),
                        archives.index('name: wayfinder-distribution'))

    def test_manual_native_checks_keep_independent_results_and_block_archives(self):
        ci = (ROOT / '.github/workflows/ci.yml').read_text(encoding='utf-8')
        native = _job_section(ci, 'native-retrieval:')
        self.assertNotIn('continue-on-error', native)
        steps = native.split('\n      - ')[1:]

        def step(command):
            (match,) = (item for item in steps if command in item)
            return match

        manual = "success() || (!cancelled() && github.event_name == 'workflow_dispatch'"
        self.assertIn('id: model', step('dart run tool/prepare_model.dart'))
        build = step('dart run tool/build_wayfinder.dart')
        self.assertIn('id: bundle', build)
        self.assertIn(f"{manual} && steps.model.outcome == 'success')", build)
        for command in ('python tool/verify_wayfinder.py', 'python tool/verify_wayfinder_mcp.py'):
            self.assertIn(f"{manual} && steps.bundle.outcome == 'success')", step(command))
        cases = step('dart run tool/evaluate_knowledge_cases.dart')
        self.assertIn('id: knowledge-cases', cases)
        self.assertIn(f"{manual} && steps.source.outcome == 'success')", cases)
        for command in ('okf-memory.json"', '--stores=drift', 'dart run tool/benchmark_retrieval.dart'):
            self.assertIn(f"{manual} && steps.knowledge-cases.outcome == 'success')", step(command))
        for command in ('python tool/package_wayfinder.py', 'name: wayfinder-native-'):
            self.assertIn("if: matrix.sdk == 'stable'\n", step(command))

    def test_windows_module_lookup_uses_only_the_resolved_release(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            script = root / 'tool/ci/llamadart-native-cache.py'
            script.parent.mkdir(parents=True)
            script.write_bytes((ROOT / 'tool/ci' / script.name).read_bytes())
            package = root / 'pub cache/llamadart'
            pins = package / 'lib/src/hook/native_release_pins.dart'
            pins.parent.mkdir(parents=True)
            pins.write_text("const llamaCppTag = 'v1';")
            (package / 'pubspec.yaml').write_text('version: 1.0.0')
            config = root / '.dart_tool/package_config.json'
            config.parent.mkdir()
            config.write_text(json.dumps({'packages': [
                {'name': 'llamadart', 'rootUri': package.as_uri()},
            ]}))
            cache = package / '.dart_tool/llamadart/native_bundles'
            for tag in ('v1', 'v2'):
                modules = cache / tag / 'windows-x64/extracted'
                modules.mkdir(parents=True)
                (modules / 'llama.dll').touch()
                if tag == 'v2':
                    (modules / 'ggml-cpu.dll').touch()
            command = [sys.executable, str(script), '--windows-modules']
            stage = root / 'runner temp'
            stage.mkdir()
            env = dict(os.environ, GITHUB_OUTPUT='', RUNNER_TEMP=str(stage))
            missing = subprocess.run(command, env=env, text=True, capture_output=True)
            self.assertNotEqual(missing.returncode, 0)
            self.assertIn('Missing ggml-cpu', missing.stderr)
            pinned = cache / 'v1/windows-x64/extracted'
            for name in ('llama-common.dll', 'ggml.dll', 'ggml-base.dll',
                         'ggml-cpu.dll', 'ggml-cpu-haswell.dll'):
                (pinned / name).write_bytes(name.encode())
            (pinned / 'llama.dll').write_bytes(b'llama')

            def contents(folder):
                return {path.name: path.read_bytes() for path in folder.iterdir()}

            before = contents(pinned)
            line = subprocess.check_output(command, env=env, text=True).strip()
            self.assertTrue(line.startswith('modules='))
            first = Path(line.removeprefix('modules='))
            self.assertEqual(first.parent, stage)
            self.assertEqual(contents(first), {name: before[name] for name in
                             ('llama.dll', 'ggml-cpu.dll', 'ggml-cpu-haswell.dll')})
            self.assertEqual(contents(pinned), before)

            # A repeated run cannot pick up stale modules.
            (pinned / 'ggml-cpu-haswell.dll').unlink()
            output = root / 'github output'
            env['GITHUB_OUTPUT'] = str(output)
            self.assertEqual(subprocess.check_output(command, env=env), b'')
            second = Path(output.read_text().strip().removeprefix('modules='))
            self.assertNotEqual(first, second)
            self.assertEqual(second.parent, stage)
            self.assertEqual(sorted(contents(second)), ['ggml-cpu.dll', 'llama.dll'])

            no_temp = subprocess.run(command, env=dict(env, RUNNER_TEMP=''),
                                     text=True, capture_output=True)
            self.assertNotEqual(no_temp.returncode, 0)
            self.assertIn('RUNNER_TEMP', no_temp.stderr)
            # llama-common.dll cannot substitute for the primary runtime.
            (pinned / 'llama.dll').unlink()
            missing = subprocess.run(command, env=env, text=True, capture_output=True)
            self.assertNotEqual(missing.returncode, 0)
            self.assertIn('Missing llama module', missing.stderr)

    def test_windows_dart_uses_pinned_modules_only_for_source_checks(self):
        ci = (ROOT / '.github/workflows/ci.yml').read_text(encoding='utf-8')
        native = _job_section(ci, 'native-retrieval:')
        setting = 'LLAMADART_BACKEND_MODULE_DIR: ${{ steps.windows-llama.outputs.modules }}'
        self.assertNotIn('GITHUB_ENV', native)
        self.assertIn("- id: windows-llama\n        if: runner.os == 'Windows'", native)
        self.assertLess(native.index('tool/prepare_model.dart'), native.index('- id: windows-llama'))
        self.assertLess(native.index('- id: windows-llama'), native.index('--tags native'))
        for step in native.split('\n      - ')[1:]:
            jit = any(command in step for command in (
                'dart test --concurrency=2 --tags native',
                'run: dart run ../../tool/ci/check_llama_runtime.dart',
                'dart run ../../tool/ci/export_okf_vectors.dart',
                'dart test\n        working-directory: packages/wayfinder_cli',
                'dart run tool/evaluate_knowledge_cases.dart',
                'dart run tool/evaluate_okf_retrieval.dart',
                'dart run tool/benchmark_retrieval.dart',
            ))
            self.assertEqual(setting in step, jit, step)
        self.assertEqual(native.count(setting), 8)

    def test_diagnostics_are_opt_in_and_limited_to_their_platforms(self):
        ci = (ROOT / '.github/workflows/ci.yml').read_text(encoding='utf-8')
        self.assertIn('diagnostics:', ci)
        self.assertIn('type: boolean\n        default: false', ci)
        native = _job_section(ci, 'native-retrieval:')
        self.assertEqual(native.count('check_llama_runtime.dart'), 1)
        self.assertEqual(native.count('export_okf_vectors.dart'), 2)
        for step in native.split('\n      - ')[1:]:
            if 'check_llama_runtime.dart' in step:
                self.assertIn("failure() && inputs.diagnostics && runner.os == 'Windows'", step)
                self.assertIn("steps.source.outcome == 'failure'", step)
            if 'export_okf_vectors.dart' in step:
                self.assertIn("inputs.diagnostics && steps.knowledge-cases.outcome == 'success'", step)
                self.assertIn('--single-thread', step)
                self.assertNotIn('--update-baseline', step)

    def test_native_verifier_uses_extension_capable_python(self):
        ci = (ROOT / '.github/workflows/ci.yml').read_text(encoding='utf-8')
        native = _job_section(ci, 'native-retrieval:')
        self.assertIn("uses: actions/setup-python@v6\n        if: runner.os != 'macOS'", native)
        self.assertIn("if: runner.os == 'macOS'", native)
        prefix = native.index('$(brew --prefix python@3.13)/libexec/bin')
        check = native.index('enable_load_extension(True)')
        self.assertIn('$GITHUB_PATH', native[prefix:check])
        self.assertLess(check, native.index('dart pub get'))

    def test_native_selection_retains_full_lock_stress_and_bundle_gates(self):
        ci = (ROOT / '.github/workflows/ci.yml').read_text(encoding='utf-8')
        matrix = _job_section(ci, 'test:')
        native = _job_section(ci, 'native-retrieval:')
        self.assertIn('sdk: ["3.11.0", stable]', matrix)
        self.assertIn('dart test --concurrency=2 --exclude-tags stress', matrix)
        self.assertIn(
            'dart test --concurrency=2 --tags stress test/project/file_lock_test.dart',
            matrix)
        self.assertIn('dart test --concurrency=2 --exclude-tags native', matrix)
        self.assertIn('dart test --concurrency=2 --tags native', native)
        self.assertIn('WAYFINDER_REQUIRE_NATIVE: "1"', native)
        for command in (
            'dart run tool/prepare_model.dart',
            'dart run tool/build_wayfinder.dart --offline',
            'python tool/verify_wayfinder.py',
            'python tool/verify_wayfinder_mcp.py',
            'dart run tool/evaluate_knowledge_cases.dart',
            '--split=development,held_out',
            '--baseline=fixtures/benchmarks/okf_retrieval_baseline.json',
            '--stores=drift',
            'dart run tool/benchmark_retrieval.dart',
            '--baseline=fixtures/benchmarks/embedding_comparison_baseline.json',
            'dart run tool/build_wayfinder_embeddings.dart --offline',
            '--embedders=dense --store=memory',
            'python tool/verify_installer.py',
        ):
            self.assertIn(command, native, command)
        self.assertNotIn('objectbox:install', native)
        objectbox = _job_section(ci, 'native-objectbox:')
        self.assertIn('dart run melos run objectbox:install', objectbox)
        self.assertLess(objectbox.index('objectbox:install'),
                        objectbox.index('dart test --concurrency=2'))
        self.assertIn('working-directory: packages/wayfinder_objectbox', objectbox)
        self.assertIn('WAYFINDER_REQUIRE_NATIVE: "1"', objectbox)
        self.assertIn('--stores=objectbox', objectbox)
        self.assertIn('--split=development,held_out', objectbox)
        self.assertIn(
            '--baseline=../wayfinder_embeddings/fixtures/benchmarks/okf_retrieval_baseline.json',
            objectbox)
        required = _job_section(ci, 'required-checks:')
        self.assertIn(
            'needs: [changes, test, release-tool, native-retrieval, native-objectbox, knowledge]',
            required)
        self.assertIn('release-tool=${{ needs.release-tool.result }}', required)
        self.assertIn('native-objectbox=${{ needs.native-objectbox.result }}', required)


def _job_names(text: str) -> list[str]:
    """Top-level job ids under ``jobs:``."""
    jobs = text.split('\njobs:\n', 1)[1]
    names = []
    for line in jobs.splitlines():
        if (
            line.startswith('  ')
            and not line.startswith('   ')
            and line.endswith(':')
            and ' ' not in line.strip()[:-1]
        ):
            names.append(line.strip()[:-1])
    return names


def _job_section(text: str, job: str) -> str:
    """The body of a top-level job, through the line before the next job."""
    marker = f'\n  {job}\n'
    start = text.index(marker) + len(marker)
    lines = []
    for line in text[start:].splitlines(keepends=True):
        if len(line) > 2 and line.startswith('  ') and line[2] != ' ':
            break
        lines.append(line)
    return ''.join(lines)


def _commit(root: Path, environment: dict[str, str]) -> str:
    for command in (
        ['git', 'add', '.'],
        ['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.test',
         '-c', 'commit.gpgsign=false', 'commit', '-qm', 'fixture'],
    ):
        subprocess.run(command, cwd=root, env=environment, check=True)
    return subprocess.run(
        ['git', 'rev-parse', 'HEAD'],
        cwd=root, env=environment, check=True, capture_output=True, text=True,
    ).stdout.strip()


if __name__ == '__main__':
    unittest.main()
