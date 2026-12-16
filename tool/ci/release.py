#!/usr/bin/env python3
"""Prepare locally or coordinate an approved stable CLI and native release."""

import argparse
import json
import re
import subprocess
import sys
import time

from publication import (
    CLI, REPOSITORY, ROOT, git, github_api, listed_versions, preflight, published_versions,
    run_api, source_ci, unreleased, verified_artifact, workspace_packages,
)

REMOTE = f'https://github.com/{REPOSITORY}.git'
PACKAGE = 'wayfinder_cli'
PUBLISH = 'publish-wayfinder-cli.yml'
DISTRIBUTE = 'distribute-wayfinder.yml'


def stable(version):
    if not re.fullmatch(r'(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}', version):
        raise ValueError(f'Expected a stable X.Y.Z version, got {version}.')
    return tuple(map(int, version.split('.')))


def prepare(version):
    """Validate all four files before writing any of them."""
    old = workspace_packages(ROOT)[PACKAGE].version
    if stable(version) <= stable(old.split('-')[0]) and not old.startswith(version + '-'):
        raise ValueError(f'Choose a version newer than {old}.')
    notes = ROOT / CLI / 'CHANGELOG.md'
    if not notes.read_text().startswith('# Unreleased\n') or not unreleased(notes):
        raise ValueError('Start the CLI changelog with nonempty # Unreleased notes.')
    edits = {}
    for path, template in (
        (ROOT / CLI / 'pubspec.yaml', 'version: {}'),
        (ROOT / CLI / 'lib/src/version.dart', "const wayfinderVersion = '{}';"),
        (ROOT / '.claude-plugin/plugin.json', '  "version": "{}",'),
        (notes, '# {}'),
    ):
        text = path.read_text()
        before = template.format('Unreleased' if path == notes else old) + '\n'
        lines = text.splitlines(keepends=True)
        if lines.count(before) != 1:
            raise ValueError(f'Expected a single aligned version in {path}.')
        lines[lines.index(before)] = template.format(version) + '\n'
        edits[path] = ''.join(lines)
    for path, text in edits.items():
        path.write_text(text)


def find_run(workflow, sha, event, branch='main'):
    runs = github_api(f'actions/workflows/{workflow}/runs?head_sha={sha}&event={event}&per_page=100')
    return next((str(run['id']) for run in runs['workflow_runs']
                 if run['head_branch'] == branch and run['head_sha'] == sha), None)


def dispatch(workflow, **inputs):
    command = ['gh', 'workflow', 'run', workflow, '--repo', f'github.com/{REPOSITORY}',
               '--ref', 'main']
    for name, value in inputs.items():
        command.extend(['-f', f'{name}={value}'])
    url = subprocess.check_output(command, text=True).strip()
    match = re.fullmatch(rf'https://github.com/{REPOSITORY}/actions/runs/([1-9][0-9]*)', url)
    if not match:
        raise ValueError(f'Check Actions for {workflow}. gh returned no run URL. {url}')
    return match[1]


def wait_run(run_id, workflow, sha, event, branch='main'):
    print(f'{workflow} https://github.com/{REPOSITORY}/actions/runs/{run_id}', flush=True)
    for _ in range(240):
        run = run_api(run_id)
        if (str(run['id']) != run_id or run['repository']['full_name'] != REPOSITORY
                or run['head_sha'] != sha or run['head_branch'] != branch
                or run['path'] != f'.github/workflows/{workflow}' or run['event'] != event):
            raise ValueError(f'Unexpected {workflow} run or main advanced. Stopping.')
        if run['status'] == 'completed':
            if run['conclusion'] != 'success':
                raise ValueError(f"{workflow} run {run_id} ended with {run['conclusion']}.")
            return run
        time.sleep(20)
    raise ValueError(f'Timed out waiting for {workflow} run {run_id}.')


def check_source(sha, tag):
    """Recheck local and remote state before each write. Never replace a tag."""
    if git(ROOT, 'rev-parse', 'HEAD') != sha or git(ROOT, 'status', '--porcelain'):
        raise ValueError('Use a clean checkout of the prepared commit.')
    ref = f'refs/tags/{tag}'
    remote = git(ROOT, 'ls-remote', '--refs', REMOTE, 'refs/heads/main', ref)
    refs = {name: commit for commit, name in (line.split() for line in remote.splitlines())}
    if refs.get('refs/heads/main') != sha or refs.get(ref, sha) != sha:
        raise ValueError(f'Expected main and any existing {tag} to match {sha}.')
    return ref in refs


def check_hosted(sha, source):
    logs = ROOT / '.context' / 'release' / sha
    report = preflight(ROOT, source, True, logs)
    for gate in report['gates']:
        print(f"{gate['name']} {gate['status']}  {gate['message']}", flush=True)
    if report['head'] != sha or report['status'] != 'passed':
        raise ValueError(f'Hosted preflight blocked. See {logs}.')
    graph = json.loads((logs / 'hosted-cli-dependencies.log').read_text())
    unstable = [p['name'] for p in graph['packages'] if '-' in p['version'].split('+')[0]]
    if unstable:
        raise ValueError(f'Prerelease dependencies in stable CLI: {", ".join(unstable)}')


def wait_for_package(sha, version, tag):
    for _ in range(24):
        upload = find_run(PUBLISH, sha, 'push', tag)
        if upload:
            break
        time.sleep(5)
    else:
        raise ValueError(f'No publication workflow for {tag}. Check Actions before retrying.')
    wait_run(upload, PUBLISH, sha, 'push', tag)
    for _ in range(40):
        if version in published_versions(PACKAGE):
            return
        time.sleep(15)
    raise ValueError(f'Cannot confirm {PACKAGE} {version} on pub.dev.')


def release(version, publish):
    sha = git(ROOT, 'rev-parse', 'HEAD')
    tag = f'wayfinder-v{version}'
    tagged = check_source(sha, tag)
    if (workspace_packages(ROOT)[PACKAGE].version != version
            or not (ROOT / CLI / 'CHANGELOG.md').read_text().startswith(f'# {version}\n')):
        raise ValueError('Commit the prepared version and release notes first.')
    source = find_run('ci.yml', sha, 'push')
    if not source:
        raise ValueError(f'No push/main CI for {sha}.')
    gate = source_ci(wait_run(source, 'ci.yml', sha, 'push'), sha)
    if gate.status != 'passed':
        raise ValueError(gate.message)

    versions = listed_versions(PACKAGE)
    if version in versions:
        if not tagged or version not in published_versions(PACKAGE):
            raise ValueError(f'Occupied or retracted version {version}.')
    else:
        check_hosted(sha, source)

    latest = github_api('releases/latest')['tag_name']
    previous = stable(latest.removeprefix('wayfinder-v'))
    resuming = tagged and latest == tag
    if not latest.startswith('wayfinder-v') or (previous >= stable(version) and not resuming):
        raise ValueError(f'Cannot supersede {latest} with {tag}.')

    native = find_run('ci.yml', sha, 'workflow_dispatch')
    if not native:
        check_source(sha, tag)
        native = dispatch('ci.yml')
    wait_run(native, 'ci.yml', sha, 'workflow_dispatch')
    artifact = verified_artifact(native, sha)
    print(f'Verified {sha} with distribution artifact {artifact}.', flush=True)
    if not publish:
        return

    if not check_source(sha, tag):
        if tagged or version in listed_versions(PACKAGE):
            raise ValueError('Tag or package state changed during verification.')
        # A maintainer push triggers the existing OIDC workflow on GitHub.
        git(ROOT, 'push', '--no-follow-tags', REMOTE, f'{sha}:refs/tags/{tag}')
    wait_for_package(sha, version, tag)
    if not check_source(sha, tag):
        raise ValueError(f'Missing {tag} after publication.')
    distribution = find_run(DISTRIBUTE, sha, 'workflow_dispatch')
    if not distribution:
        distribution = dispatch(DISTRIBUTE, ci_run_id=source, verification_run_id=native)
    wait_run(distribution, DISTRIBUTE, sha, 'workflow_dispatch')
    latest = github_api('releases/latest')
    if latest['tag_name'] != tag or latest['draft'] or latest['prerelease']:
        raise ValueError(f'Expected {tag} to be the latest stable GitHub release.')
    print(f'Published {PACKAGE} {version} and verified all three public installations.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['prepare', 'verify', 'publish'],
                        help='verify can start native CI. Only publish pushes a tag and distributes.')
    parser.add_argument('version', help='Explicit stable CLI version, e.g. 0.5.1')
    args = parser.parse_args()
    try:
        stable(args.version)
        if args.action == 'prepare':
            prepare(args.version)
        else:
            release(args.version, args.action == 'publish')
    except (OSError, KeyError, TypeError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f'Release stopped: {error}')


if __name__ == '__main__':
    main()
