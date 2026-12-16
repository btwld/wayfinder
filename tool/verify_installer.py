"""Run the POSIX installer with real native assets and a local download fixture."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent / 'ci'))
from bitwild_example import get_and_validate, prepare
from verify_wayfinder_mcp import Session

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('archive', type=Path)
parser.add_argument('--legacy-q8-archive', type=Path,
                    help='Optional published Wayfinder 0.4.0 Linux/macOS archive')
args = parser.parse_args()
archive = args.archive.resolve()
workspace = Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix='wayfinder install ') as temporary:
    root = Path(temporary)
    downloads = root / 'downloads'
    downloads.mkdir()
    def use_archive(source):
        for file in [source, source.with_name(source.name + '.sha256')]:
            shutil.copy2(file, downloads / file.name)

    use_archive(archive)
    shim = root / 'shim'
    shim.mkdir()
    curl = shim / 'curl'
    curl.write_text('''#!/bin/sh
set -eu
url= destination=
while [ "$#" -gt 0 ]; do
  case "$1" in
    https://*) url="$1"; shift ;;
    -o) destination="$2"; shift 2 ;;
    *) shift ;;
  esac
done
if [ -z "$destination" ]; then
  printf 'https://github.com/btwld/wayfinder/releases/tag/wayfinder-v%s' "$WAYFINDER_VERSION"
else
  cp "$WAYFINDER_TEST_DOWNLOADS/${url##*/}" "$destination"
  if [ -n "${WAYFINDER_TEST_PAUSE:-}" ]; then
    touch "$WAYFINDER_TEST_PAUSE"
    sleep 60
  fi
fi
''')
    curl.chmod(0o755)
    package_version = re.search(
        r'^version: (.+)$',
        (workspace / 'packages/wayfinder_cli/pubspec.yaml').read_text(),
        re.M,
    )[1]
    home = root / 'home'
    env = dict(os.environ,
               HOME=str(home),
               PATH=f'{shim}:/usr/bin:/bin:/usr/sbin:/sbin',
               WAYFINDER_TEST_DOWNLOADS=str(downloads),
               WAYFINDER_INSTALL_ROOT=str(root / 'runtime'),
               WAYFINDER_INSTALL_DIR=str(root / 'commands'),
               WAYFINDER_DATA_DIR=str(root / 'data'),
               WAYFINDER_VERSION=package_version)
    if shutil.which('dart', path=env['PATH']):
        raise RuntimeError('Probe PATH must not contain Dart')
    for name in ['WAYFINDER_EMBEDDING_MODEL', 'KNOWLEDGE_EMBEDDING_MODEL']:
        env.pop(name, None)
    installer = ['/bin/sh', str(workspace / 'tool/install.sh')]

    def install(expected=0):
        result = subprocess.run(installer, env=env, cwd=root, capture_output=True,
                                text=True, timeout=120)
        if result.returncode != expected:
            raise AssertionError((result.returncode, result.stdout, result.stderr))
        return result.stdout

    binary = root / 'commands/wayfinder'
    # Keep the supplied paths above. The installer records physical paths
    # (for example /private/var when macOS supplies /var as the temp parent).
    physical_root = root.resolve(strict=True)
    runtime = physical_root / 'runtime'
    corpus = workspace / 'packages/wayfinder_cli/test/fixtures/knowledge'

    def command(*arguments, expected=0):
        result = subprocess.run([str(binary), *map(str, arguments)], env=env,
                                cwd=root, capture_output=True, text=True, timeout=120)
        assert result.returncode == expected, (result.stdout, result.stderr)
        return result

    def snapshot(path, *, metadata=False):
        entries = {}
        for entry in sorted(path.rglob('*')):
            info = entry.lstat()
            value = None
            if entry.is_symlink():
                value = os.readlink(entry)
            elif entry.is_file():
                with entry.open('rb') as file:
                    value = hashlib.file_digest(file, 'sha256').hexdigest()
            entries[str(entry.relative_to(path))] = (
                value, info.st_mtime_ns if metadata else None)
        return entries

    legacy = None
    if args.legacy_q8_archive:
        use_archive(args.legacy_q8_archive.resolve())
        env['WAYFINDER_VERSION'] = '0.4.0'
        install()
        legacy = binary.resolve()
        command('index', corpus, '--output=json')
        command('search', corpus, 'password', '--output=json')
        before = snapshot(root / 'data/indexes')
        assert before
        env['WAYFINDER_VERSION'] = package_version
        env['WAYFINDER_UPDATE_BUNDLE'] = str(corpus)
        use_archive(archive)
        result = install()
        del env['WAYFINDER_UPDATE_BUNDLE']
        assert 'missing.' in result and 'wayfinder index' in result, result
        assert snapshot(root / 'data/indexes') == before
        failed = command('search', corpus, 'password', '--output=json', expected=2)
        assert 'Run wayfinder index <bundle>' in failed.stderr, failed.stderr
        command('index', corpus, '--output=json')
        command('search', corpus, 'password', '--output=json')
        print('PASS: 0.4.0 Q8_0 to F16, old index bytes preserved and explicit reindex restored search.')
    else:
        install()
    # Without a claude CLI, skills are copied for Claude Code and other agents.
    skill_files = [home / base / 'skills/use-wayfinder/SKILL.md'
                   for base in ['.claude', '.agents']]
    assert all(file.is_file() for file in skill_files), skill_files
    recorded = (runtime / 'install-dir.txt').read_text().strip()
    assert recorded == str(physical_root / 'commands'), (recorded, physical_root)
    for file in skill_files:
        shutil.rmtree(file.parent)
    env['WAYFINDER_SKILLS'] = 'none'
    install()
    assert not any(file.exists() for file in skill_files)
    del env['WAYFINDER_SKILLS']
    first = json.loads(command('index', corpus, '--output=json').stdout)
    if legacy is None:
        assert first['embeddedChunks'] > 0
    else:
        assert first['embeddedChunks'] == 0
    command('search', corpus, 'password', '--output=json')
    # Reinstall repairs a missing model and preserves existing retrieval data.
    installed = binary.resolve().parent.parent
    (installed / 'models/embedding.gguf').unlink()
    install()
    repeated = json.loads(command('index', corpus, '--output=json').stdout)
    assert repeated['embeddedChunks'] == 0
    previous = binary.resolve()
    # A bad download checksum must leave the working commands intact.
    checksum = downloads / (archive.name + '.sha256')
    checksum.write_text('0' * 64 + '  ' + archive.name + '\n')
    install(expected=1)
    assert binary.resolve() == previous
    command('search', corpus, 'password', '--output=json')
    use_archive(archive)
    env['WAYFINDER_SKILLS'] = 'none'

    unknown = runtime / '0.0.0-unrelated'
    unknown.mkdir()
    (unknown / 'sentinel').write_text('keep')
    before = set(runtime.glob('.install.*'))
    ready = root / 'download-started'
    with subprocess.Popen(installer, cwd=root, stdout=subprocess.DEVNULL,
                          env=dict(env, WAYFINDER_TEST_PAUSE=str(ready)),
                          start_new_session=True) as process:
        try:
            deadline = time.monotonic() + 15
            while not ready.exists() and process.poll() is None and time.monotonic() < deadline:
                time.sleep(0.01)
            assert ready.exists(), 'Installer did not reach the download'
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGKILL)
    assert binary.resolve() == previous
    interrupted, = set(runtime.glob('.install.*')) - before
    redirect = runtime / 'redirect'
    redirect.symlink_to(unknown, target_is_directory=True)
    project = root / 'local project'
    project.mkdir()
    (project / 'wayfinder.lock').write_text('synthetic untouched lock')
    (project / 'wayfinder.json').write_text('synthetic untouched configuration')
    (project / 'wayfinder-profile.json').write_text('synthetic untouched Profile')
    models = root / 'data/models/cached'
    models.mkdir(parents=True)
    (models / 'model.gguf').write_text('synthetic cached model')
    user_state = snapshot(project), snapshot(root / 'data')

    # Keep a real MCP process using the now-obsolete runtime while two
    # activation requests compete. The previous target comes from history.
    mcp = Session(previous, corpus, root, env)
    try:
        mcp.initialize()
        with ThreadPoolExecutor(max_workers=2) as pool:
            outputs = list(pool.map(
                lambda _: command('update', f'--version={package_version}').stdout,
                range(2),
            ))
        assert 'busy or activity could not be verified' in '\n'.join(outputs), outputs
        assert mcp.tool('search', {'query': 'password'})
        busy = command('cleanup', '--dry-run').stdout
        assert f'Keep {previous.parent.parent}: runtime is busy' in busy, busy
    finally:
        mcp.close()
    active = binary.resolve()
    assert active != previous
    history = json.loads((runtime / '.wayfinder-activations.json').read_text())['history']
    assert history[0] == active.parent.parent.name
    retained = runtime / history[1]
    assert retained.is_dir() and installed.is_dir()  # previous and incomplete
    assert legacy is None or legacy.exists()

    # Refuse a redirected record. No collateral changes are allowed.
    record = runtime / 'install-dir.txt'
    saved = runtime / 'saved-record'
    record.rename(saved)
    record.symlink_to(saved)
    command('cleanup', '--dry-run', expected=2)
    record.unlink()
    saved.rename(record)

    before = snapshot(runtime, metadata=True)
    preview = command('cleanup', '--dry-run').stdout
    candidate = previous.parent.parent
    assert f'Would remove {candidate}:' in preview, preview
    assert 'previous working runtime' in preview and 'incomplete or modified runtime' in preview, preview
    assert 'link, junction or redirected directory' in preview, preview
    assert str(unknown) in preview and str(interrupted) in preview, preview
    assert snapshot(runtime, metadata=True) == before
    removed = command('cleanup').stdout
    assert f'Removed {candidate} (' in removed and not candidate.exists(), removed
    before = snapshot(runtime, metadata=True)
    assert 'Reclaimed bytes: 0.' in command('cleanup').stdout
    assert snapshot(runtime, metadata=True) == before
    assert user_state == (snapshot(project), snapshot(root / 'data'))
    assert active.exists() and retained.is_dir()

    # A marker named like a retirement destination must block deletion
    # without touching either copy or preventing future activation.
    mcp = Session(active, corpus, root, env)
    try:
        mcp.initialize()
        install()
        install()
    finally:
        mcp.close()
    blocked = runtime / ('.retired-' + active.parent.parent.name)
    blocked.mkdir()
    with (blocked / 'keep').open('w') as file:
        file.write('unrelated')
    report = command('cleanup').stdout
    assert 'retirement destination already exists' in report.lower(), report
    assert active.exists()
    shutil.rmtree(blocked)
    # Actually fail a deletion after retirement on POSIX, while retaining
    # the active binary. This subcase needs a non-root test runner.
    if os.getuid() != 0:
        active.parent.chmod(0o555)
        try:
            result = command('cleanup').stdout
            assert 'Removal incomplete' in result, result
            command('--version')
        finally:
            bin_dir = blocked / 'bin' if blocked.exists() else active.parent
            bin_dir.chmod(0o755)

    if legacy is not None:
        # Explicit downgrade through the running manager keeps the working
        # F16 installation available and marks the Q8_0 copy as unleased.
        before = binary.resolve()
        use_archive(args.legacy_q8_archive.resolve())
        command('update', '--version=0.4.0')
        assert '0.4.0' in command('--version').stdout
        assert before.exists() and legacy.exists()
        use_archive(archive)
        install()
        assert 'previous working runtime' in command('cleanup', '--dry-run').stdout

    get_and_validate([str(binary)], prepare(root / 'example'), env=env, cwd=root,
                     timeout=120)
    assert not (root / 'commands/okfp').exists()
    print('PASS: no-Dart install, agent skills, quoted paths, retrieval, repair, index reuse, corrupt download refusal, activation order, busy MCP, parallel installs, preview parity, and deletion failures.')
