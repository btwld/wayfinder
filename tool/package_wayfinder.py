"""Archive a complete native bundle and write its SHA-256 download checksum."""
import argparse
import hashlib
from pathlib import Path
import tarfile

def sha256_file(file):
    digest = hashlib.sha256()
    with file.open('rb') as data:
        for block in iter(lambda: data.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('bundle', type=Path)
parser.add_argument('archive', type=Path)
args = parser.parse_args()
bundle = args.bundle.resolve()
archive = args.archive.resolve()
if bundle == archive or bundle in archive.parents:
    parser.error('Archive must be outside the bundle')
skills = [f'skills/{name}/SKILL.md' for name in [
    'adopt-knowledge-bundle', 'assess-knowledge-bundle',
    'author-knowledge-bundle', 'create-profile', 'use-wayfinder']]
for name in ['LICENSE', 'models/embedding.gguf', 'models/manifest.json',
             'install/install.sh', 'install/install.ps1', 'install/runtime-protocol',
             'licenses/wayfinder/LICENSE',
             'licenses/dart/packages.json', 'licenses/dart-sdk/LICENSE',
             'licenses/sqlite_vec/LICENSE-MIT', *skills]:
    if not (bundle / name).is_file():
        parser.error(f'Incomplete bundle: {name}')
# Reject obsolete libraries even when packaging a stale prebuilt bundle.
for name in ['lib/libobjectbox.so', 'lib/libobjectbox.dylib',
             'bin/objectbox.dll', 'licenses/objectbox']:
    if (bundle / name).exists():
        parser.error(f'Unexpected ObjectBox asset: {name}')
# Dependency license inventory covers Drift and SQLite; native assets are
# copied by dart build cli and verified in the complete bundle.
for name in ['drift', 'sqlite3']:
    if not (bundle / 'licenses' / 'dart' / name / 'LICENSE').is_file():
        parser.error(f'Missing storage license: {name}')
if not any((bundle / 'lib' / f'vec0.{suffix}').is_file()
           for suffix in ['so', 'dylib', 'dll']):
    parser.error('Missing sqlite-vec library in lib/')
for command in ['wayfinder']:
    if not any((bundle / 'bin' / (command + suffix)).is_file()
               for suffix in ['', '.exe']):
        parser.error(f'Incomplete bundle: {command}')
entries = []
for file in sorted(bundle.rglob('*')):
    if file.is_symlink():
        parser.error(f'Bundle must contain regular files: {file}')
    if file.is_file() and file.name != 'SHA256SUMS':
        digest = sha256_file(file)
        entries.append(f'{digest}  {file.relative_to(bundle).as_posix()}\n')
(bundle / 'SHA256SUMS').write_text(''.join(entries), encoding='utf-8')
archive.parent.mkdir(parents=True, exist_ok=True)
with tarfile.open(archive, 'w:gz') as output:
    for file in sorted(bundle.iterdir()):
        output.add(file, arcname=file.name)
digest = sha256_file(archive)
archive.with_name(archive.name + '.sha256').write_text(
    f'{digest}  {archive.name}\n', encoding='utf-8')
print(archive)
