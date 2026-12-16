"""Check both CI runs and select the verified artifact for a manual native release."""
import os
import re
import subprocess
import sys

from publication import (
    REPOSITORY, ROOT, git, published_versions, run_api, source_ci, verified_artifact,
    workspace_packages,
)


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

    gate = source_ci(run_api(source), sha)
    if gate.status != 'passed':
        raise ValueError(gate.message)
    artifact_id = verified_artifact(native, sha, run_api)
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
