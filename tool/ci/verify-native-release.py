"""Check both CI runs and select the verified artifact for a manual native release."""
import json
import os
import re
import subprocess
import sys

from publication import REPOSITORY, ROOT, git, published_versions, source_ci, workspace_packages


NATIVE_JOBS = {
    'native-retrieval (ubuntu-latest, stable)',
    'native-retrieval (macos-15, stable)',
    'native-retrieval (windows-2025, stable)',
    'verify-archives',
}


def api(path):
    return json.loads(subprocess.check_output(
        ['gh', 'api', f'repos/{REPOSITORY}/actions/runs/{path}'], text=True))


def verified_artifact(run_id, sha):
    run = api(run_id)
    if (str(run['id']) != run_id or run['repository']['full_name'] != REPOSITORY
            or run['head_repository']['full_name'] != REPOSITORY
            or run['path'] != '.github/workflows/ci.yml'
            or run['event'] != 'workflow_dispatch' or run['head_branch'] != 'main'
            or run['head_sha'] != sha or run['status'] != 'completed'
            or run['conclusion'] != 'success'):
        raise ValueError('Require successful manual CI on main at the tagged commit.')

    # Never combine successful jobs from different attempts.
    jobs = api(f"{run_id}/attempts/{run['run_attempt']}/jobs?per_page=100")['jobs']
    passed = {job['name'] for job in jobs if job['conclusion'] == 'success'}
    missing = NATIVE_JOBS - passed
    if missing:
        raise ValueError(f"Missing successful jobs: {', '.join(sorted(missing))}")

    artifacts = api(f'{run_id}/artifacts?name=wayfinder-distribution')['artifacts']
    if len(artifacts) != 1:
        raise ValueError('Expected exactly one wayfinder-distribution artifact.')
    artifact = artifacts[0]
    if (type(artifact['id']) is not int or artifact['id'] <= 0
            or artifact['name'] != 'wayfinder-distribution' or artifact['expired']
            or artifact['workflow_run']['id'] != run['id']
            or artifact['workflow_run']['head_sha'] != sha
            or not re.fullmatch(r'sha256:[0-9a-f]{64}', artifact['digest'] or '')):
        raise ValueError('Require an unexpired distribution from the verified run with a digest.')
    return artifact['id']


def prepare(env):
    if env['GITHUB_REPOSITORY'] != REPOSITORY or env['GITHUB_REF'] != 'refs/heads/main':
        raise ValueError(f'Dispatch the release from {REPOSITORY} on main.')
    source, native = env['CI_RUN_ID'], env['VERIFICATION_RUN_ID']
    if source == native or not all(re.fullmatch('[1-9][0-9]*', i) for i in (source, native)):
        raise ValueError('Supply two distinct numeric CI run IDs.')
    sha = env['GITHUB_SHA']
    version = workspace_packages(ROOT)['wayfinder_cli'].version
    if not re.fullmatch(r'\d+\.\d+\.\d+(?:-[A-Za-z0-9.-]+)?', version):
        raise ValueError('Invalid application version.')
    tag = f'wayfinder-v{version}'
    if (git(ROOT, 'rev-parse', 'HEAD') != sha
            or git(ROOT, 'rev-list', '-n', '1', f'refs/tags/{tag}') != sha):
        raise ValueError(f'The checkout and {tag} must match the dispatch commit.')

    gate = source_ci(api(source), sha)
    if gate.status != 'passed':
        raise ValueError(gate.message)
    artifact_id = verified_artifact(native, sha)
    if version not in published_versions('wayfinder_cli'):
        raise ValueError(f'Publish wayfinder_cli {version} on pub.dev first.')
    return version, artifact_id


if __name__ == '__main__':
    try:
        version, artifact_id = prepare(os.environ)
    except (OSError, KeyError, TypeError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f'Native release blocked: {error}')
    print(f'Wayfinder {version}: verified distribution artifact {artifact_id}')
    with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
        print(f'version={version}', file=output)
        print(f'artifact_id={artifact_id}', file=output)
