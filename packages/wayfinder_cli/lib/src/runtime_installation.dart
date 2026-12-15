import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:wayfinder/project.dart'
    show WayfinderDataDirectory, WayfinderException, WayfinderFileLock;

const _receiptName = '.wayfinder-runtime.json';
const _historyName = '.wayfinder-activations.json';
const _mutationName = '.wayfinder-install.lock';
final _runtimeId = RegExp(r'^[0-9][0-9A-Za-z.-]*$');
String get _binary => Platform.isWindows ? 'wayfinder.exe' : 'wayfinder';
String _bin(String directory) => p.join(directory, 'bin', _binary);
String get _legacyRecord =>
    Platform.isWindows ? 'installed-bin.txt' : 'install-dir.txt';

bool _same(String one, String two) => Platform.isWindows
    ? p.equals(one, two) && one.toLowerCase() == two.toLowerCase()
    : one == two;

FileSystemEntityType _type(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false);

bool _plain(String path, FileSystemEntityType type) {
  if (_type(path) != type) return false;
  final entity = type == FileSystemEntityType.directory
      ? Directory(path)
      : File(path);
  return _same(entity.resolveSymbolicLinksSync(), path);
}

bool _file(String path) =>
    _plain(path, FileSystemEntityType.file) &&
    (Platform.isWindows || (FileStat.statSync(path).mode & 0xf000) == 0x8000);
bool _directory(String path) => _plain(path, FileSystemEntityType.directory);

Never _unsafe(String reason) =>
    throw WayfinderException('runtime-installation', reason);

String _safeDirectory(String path) {
  if (!p.isAbsolute(path) ||
      !_same(p.normalize(path), path) ||
      p.dirname(path) == path ||
      (Platform.isWindows && !RegExp(r'^[a-zA-Z]:\\').hasMatch(path)) ||
      !_directory(path)) {
    _unsafe('Unsafe or redirected installation directory: $path');
  }
  return path;
}

// Canonicalize a user-facing path once (e.g. Windows' 8.3 names or macOS
// /var). An existing managed installation will still check its recorded path.
String installerDirectory(String path) {
  final normalized = p.normalize(path);
  final resolved = Directory(normalized).resolveSymbolicLinksSync();
  // PowerShell callers can supply a short path. Get-Item can detect an
  // explicit reparse point even when resolution returns a usable long path.
  if (!p.isAbsolute(normalized) ||
      _type(normalized) != FileSystemEntityType.directory ||
      (!Platform.isWindows && !_same(normalized, resolved))) {
    _unsafe('Expected a regular absolute installation directory: $path');
  }
  return _safeDirectory(resolved);
}

String? _read(String path) {
  if (_type(path) == FileSystemEntityType.notFound) return null;
  if (!_file(path)) _unsafe('Unsafe installation record: $path');
  return File(path).readAsStringSync().replaceFirst(RegExp(r'^\uFEFF'), '');
}

Map<String, dynamic>? _readJson(String path) {
  final contents = _read(path);
  if (contents == null) return null;
  final decoded = jsonDecode(contents);
  if (decoded is! Map<String, dynamic>) _unsafe('Invalid record: $path');
  return decoded;
}

bool _missing(String path) => _type(path) == FileSystemEntityType.notFound;

bool _overlaps(String a, String b) =>
    _same(a, b) || p.isWithin(a, b) || p.isWithin(b, a);

/// One short mutation lock per root, and an independent lifetime lease per
/// runtime. The active command (POSIX link or Windows user PATH) is the
/// commit point. History records the active target before each switch.
final class RuntimeInstallation {
  RuntimeInstallation(this.root, {this.executable, required this.out});

  factory RuntimeInstallation.running(void Function(String) out) {
    final executable = Platform.resolvedExecutable;
    return RuntimeInstallation(
      p.dirname(p.dirname(p.dirname(executable))),
      executable: executable,
      out: out,
    );
  }

  final String root;
  final String? executable;
  final void Function(String) out;

  String _at(String name) => p.join(root, name);
  String _lease(String id) => _at('.use-$id');

  static RandomAccessFile? _takeLease(String path, {required bool shared}) {
    if (!_file(path)) _unsafe('Runtime lease is missing or redirected: $path');
    final file = File(
      path,
    ).openSync(mode: shared ? FileMode.read : FileMode.append);
    try {
      file.lockSync(shared ? FileLock.shared : FileLock.exclusive, 0, 1);
      return file;
    } on FileSystemException {
      // A sharing violation or any other OS uncertainty keeps the runtime.
      file.closeSync();
      return null;
    }
  }

  /// Called before CLI work, including MCP, detached indexing, and updates.
  /// A process racing retirement can only start using assets after it holds
  /// this lease and has rechecked its executable and receipt.
  static RandomAccessFile? holdRunningRuntime() {
    final exe = Platform.resolvedExecutable;
    if (!_file(exe)) _unsafe('The running executable is no longer at $exe.');
    if (!p.equals(p.basename(exe), _binary) ||
        p.basename(p.dirname(exe)) != 'bin') {
      return null;
    }
    final runtime = p.dirname(p.dirname(exe));
    final receipt = p.join(runtime, _receiptName);
    if (_readJson(receipt) case {
      'protocol': 1,
      'leased': true,
      'root': final String root,
      'id': final String id,
    }) {
      _safeDirectory(root);
      if (!_runtimeId.hasMatch(id) || !_same(p.join(root, id), runtime)) {
        _unsafe('This runtime has moved or is being retired: $runtime');
      }
      final lease = _takeLease(p.join(root, '.use-$id'), shared: true);
      if (lease == null) _unsafe('This runtime is busy with cleanup: $runtime');
      try {
        if (!_file(exe) || !_file(receipt)) {
          _unsafe('This runtime is no longer installed: $runtime');
        }
      } catch (_) {
        lease.closeSync();
        rethrow;
      }
      return lease;
    }
    if (!_file(exe)) _unsafe('The running executable was retired: $exe.');
    return null;
  }

  void _checkRoot(String? commandDirectory) {
    _safeDirectory(root);
    if (!Platform.isWindows && (FileStat.statSync(root).mode & 0x12) != 0) {
      _unsafe('The runtime root is writable by other users: $root');
    }
    if (commandDirectory != null &&
        _overlaps(root, _safeDirectory(commandDirectory))) {
      _unsafe('The runtime root and command directory must be separate.');
    }
    final data = WayfinderDataDirectory.resolve().absolute;
    if (_overlaps(root, p.normalize(data.path)) ||
        (data.existsSync() &&
            _overlaps(root, data.resolveSymbolicLinksSync()))) {
      _unsafe('The runtime root overlaps Wayfinder application data.');
    }
    for (final name in ['HOME', 'USERPROFILE']) {
      final home = Platform.environment[name];
      if (home != null && (_same(root, home) || p.isWithin(root, home))) {
        _unsafe('The runtime root contains the home directory: $root');
      }
    }
  }

  // This file lives alongside, never in, a runtime. All protocol writers keep
  // it in place. A preview opens only the already-existing lock.
  Future<void> cleanup({required bool dryRun}) async {
    final historyPath = _at(_historyName);
    if (_missing(historyPath) && _missing(_at(_legacyRecord))) {
      out('No installer-managed Wayfinder runtime found at $root.');
      return;
    }
    _checkRoot(null);
    final lockPath = _at(_mutationName);
    if (!_file(lockPath)) {
      if (_missing(historyPath) && _missing(lockPath)) {
        for (final entity in _entries()) {
          out(
            'Keep ${entity.path}: no recorded ownership or activity evidence.',
          );
        }
        out('No eligible runtimes. Estimated reclaimable bytes: 0.');
        return;
      }
      _unsafe('The installation lock is missing or redirected: $lockPath');
    }
    final lock = await WayfinderFileLock.tryExclusive(
      File(lockPath),
      create: false,
    );
    if (lock == null) {
      out(
        'Installation is busy. Retry cleanup after the install or cleanup finishes.',
      );
      return;
    }
    try {
      await _cleanup(dryRun: dryRun);
    } finally {
      await lock.release();
    }
  }

  /// Activate a bundle whose archive, manifest and executable have already
  /// been verified by the installer. All new writers enter here.
  Future<String> activate({
    required String bundle,
    required String id,
    required String? commandDirectory,
    required Future<void> Function(String executable, bool leased) installed,
    bool reuseCurrent = false,
  }) async {
    _checkRoot(commandDirectory);
    if (!_runtimeId.hasMatch(id) ||
        !_same(p.dirname(p.dirname(bundle)), root) ||
        !p.basename(p.dirname(bundle)).startsWith('.install.') ||
        p.basename(bundle) != 'bundle' ||
        !_directory(bundle)) {
      _unsafe('Unexpected staging location or runtime ID: $bundle');
    }
    final lockPath = _at(_mutationName);
    if (!_missing(lockPath) && !_file(lockPath)) {
      _unsafe('Unsafe installation lock: $lockPath');
    }
    final lock = await WayfinderFileLock.exclusive(File(lockPath));
    try {
      _checkRoot(commandDirectory);
      final history = _history(commandDirectory);
      final active = await _active(commandDirectory, forInstall: true);
      final previous = _activationOrder(active.id, history);
      final files = _inventory(bundle);
      if (files == null ||
          !_hasManifest(bundle, files) ||
          !files.containsKey('bin/$_binary') ||
          files.containsKey(_receiptName)) {
        _unsafe('Incomplete or redirected staged runtime: $bundle');
      }
      if (active.id case final String current when reuseCurrent) {
        final installedPath = _at(current);
        final present = _inventory(installedPath);
        if (present != null &&
            _ownership(current, present) == null &&
            _read(p.join(installedPath, 'SHA256SUMS')) ==
                _read(p.join(bundle, 'SHA256SUMS')) &&
            await _verifyContents(installedPath, present)) {
          await _afterActivation(_bin(installedPath), true, installed);
          return _bin(installedPath);
        }
      }
      final destination = _at(id);
      if (!_missing(destination) || !_missing(_lease(id))) {
        _unsafe('Runtime destination already exists: $destination');
      }
      final leased = files.containsKey('install/runtime-protocol');
      File(p.join(bundle, _receiptName)).writeAsStringSync(
        jsonEncode({
          'protocol': 1,
          'root': root,
          'id': id,
          'leased': leased,
          'files': files,
        }),
        flush: true,
      );
      if (leased) File(_lease(id)).createSync(exclusive: true);
      Directory(bundle).renameSync(destination);
      _writeHistory(commandDirectory, previous);
      if (!Platform.isWindows) {
        _replaceRecord(_at(_legacyRecord), '$commandDirectory\n');
      }
      if (Platform.isWindows) {
        final bin = p.dirname(_bin(destination));
        await _windowsPath(
          old: active.path,
          replacement: _replaceWindowsBin(active.path!, active.id, bin),
        );
      } else {
        final command = p.join(commandDirectory!, _binary);
        final temporary = Directory(
          commandDirectory,
        ).createTempSync('.wayfinder-link.');
        try {
          final link = Link(p.join(temporary.path, _binary));
          link.createSync(_bin(destination));
          link.renameSync(command);
        } finally {
          if (temporary.existsSync()) temporary.deleteSync(recursive: true);
        }
      }
      // Activation is already committed. These updates are recoverable from
      // the active command if interrupted or rejected by the filesystem.
      try {
        if (Platform.isWindows) {
          _replaceRecord(
            _at(_legacyRecord),
            '${p.dirname(_bin(destination))}\n',
          );
        }
        _writeHistory(commandDirectory, [id, ...previous]);
        await _cleanup(dryRun: false);
      } on Object catch (error) {
        out(
          'Installed the runtime. Cleanup or installation bookkeeping needs attention: $error',
        );
      }
      await _afterActivation(_bin(destination), leased, installed);
      return _bin(destination);
    } finally {
      await lock.release();
    }
  }

  Future<void> _afterActivation(
    String command,
    bool leased,
    Future<void> Function(String, bool) installed,
  ) async {
    try {
      await installed(command, leased);
    } on Object catch (error) {
      out(
        'Installed the runtime. Post-install checks could not finish: $error',
      );
    }
  }

  List<FileSystemEntity> _entries() =>
      Directory(
          root,
        ).listSync(followLinks: false).where((entry) => entry is! File).toList()
        ..sort((left, right) => left.path.compareTo(right.path));

  List<String> _history(String? commands) {
    final data = _readJson(_at(_historyName));
    if (data == null) return [];
    if (data
        case {
          'protocol': 1,
          'root': final String saved,
          'commands': final String? directory,
          'history': final List<dynamic> ids,
        }
        when _same(saved, root) &&
            directory == commands &&
            ids.every((id) => id is String && _runtimeId.hasMatch(id))) {
      return ids.cast<String>();
    }
    _unsafe(
      'Invalid activation history or a different command directory: $root',
    );
  }

  void _writeHistory(String? commands, List<String> history) => _replaceRecord(
    _at(_historyName),
    jsonEncode({
      'protocol': 1,
      'root': root,
      'commands': commands,
      'history': history,
    }),
  );

  static void _replaceRecord(String path, String value) {
    _read(path); // Refuse an existing redirect before replacing it.
    final directory = File(path).parent.createTempSync('.wayfinder-record.');
    try {
      final file = File(p.join(directory.path, 'record'))
        ..writeAsStringSync(value, flush: true);
      file.renameSync(path);
    } finally {
      directory.deleteSync(recursive: true);
    }
  }

  static List<String> _activationOrder(String? active, List<String> history) =>
      {?active, ...history}.toList();

  String? _idForBin(String bin) {
    final runtime = p.dirname(bin);
    final id = p.basename(runtime);
    return p.equals(p.basename(bin), 'bin') &&
            _same(p.dirname(runtime), root) &&
            _runtimeId.hasMatch(id)
        ? id
        : null;
  }

  Future<({String? id, String? path})> _active(
    String? commands, {
    bool forInstall = false,
  }) async {
    if (Platform.isWindows) {
      final path = await _windowsPath();
      final bins = path
          .split(';')
          .where((bin) => _idForBin(bin) != null)
          .toList();
      if (bins.length > 1) {
        _unsafe('More than one runtime is in the Windows user PATH.');
      }
      return (id: bins.isEmpty ? null : _idForBin(bins.single), path: path);
    }
    final command = p.join(commands!, _binary);
    if (_missing(command)) return (id: null, path: null);
    if (_type(command) != FileSystemEntityType.link) {
      _unsafe('The command belongs to another installation: $command');
    }
    final target = Link(command).targetSync();
    final rawBin = p.dirname(target);
    final id =
        _idForBin(rawBin) ??
        (forInstall && Directory(rawBin).existsSync()
            ? _idForBin(Directory(rawBin).resolveSymbolicLinksSync())
            : null);
    if (id == null ||
        p.basename(target) != _binary ||
        (!forInstall && !_file(target))) {
      _unsafe(
        'The command target is unsafe or belongs to another installation: $command',
      );
    }
    return (id: id, path: null);
  }

  String _replaceWindowsBin(String path, String? old, String bin) => [
    bin,
    ...path
        .split(';')
        .where(
          (entry) =>
              entry.isNotEmpty && (old == null || _idForBin(entry) != old),
        ),
  ].join(';');

  Future<String> _windowsPath({String? old, String? replacement}) async {
    const script = r'''
        $ErrorActionPreference = 'Stop'
        $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($env:WAYFINDER_PATH_ROOT))
        if ($drive.DriveType -ne [IO.DriveType]::Fixed) { throw 'Expected a local fixed drive' }
        $path = [Environment]::GetEnvironmentVariable('PATH', 'User')
        if ($null -eq $path) { $path = '' }
        if ($env:WAYFINDER_PATH_REPLACEMENT) {
          if ($path -cne [string]$env:WAYFINDER_PATH_PREVIOUS) { throw 'User PATH changed during activation' }
          [Environment]::SetEnvironmentVariable('PATH', $env:WAYFINDER_PATH_REPLACEMENT, 'User')
        } else {
          [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($path))
        }
    ''';
    // Windows PowerShell 5.1 expects UTF-16LE and otherwise reparses quoted
    // -Command strings passed through the native process command line.
    final encoded = base64Encode([
      for (final unit in script.codeUnits) ...[unit & 255, unit >> 8],
    ]);
    final result = await Process.run(
      'powershell.exe',
      ['-NoProfile', '-NonInteractive', '-EncodedCommand', encoded],
      environment: {
        'WAYFINDER_PATH_ROOT': root,
        'WAYFINDER_PATH_PREVIOUS': old ?? '',
        'WAYFINDER_PATH_REPLACEMENT': replacement ?? '',
      },
    );
    if (result.exitCode != 0) {
      _unsafe('Could not access the Windows user PATH: ${result.stderr}');
    }
    return utf8.decode(base64Decode((result.stdout as String).trim()));
  }

  // Listing is deliberately exact. Extra files, missing assets, and any
  // redirected descendants make an entire runtime ineligible.
  static Map<String, int>? _inventory(String directory) {
    if (!_directory(directory) || _containsMount(directory)) return null;
    final files = <String, int>{};
    bool walk(String path) {
      for (final entry in Directory(path).listSync(followLinks: false)) {
        final name = p.split(p.relative(entry.path, from: directory)).join('/');
        if (entry is Directory && _directory(entry.path)) {
          files[name] = -1;
          if (!walk(entry.path)) return false;
        } else if (entry is File && _file(entry.path)) {
          files[name] = entry.lengthSync();
        } else {
          return false;
        }
      }
      return true;
    }

    return walk(directory) ? files : null;
  }

  // A mount can redirect a subtree without a symbolic link. On Windows,
  // canonical paths detect junctions and _windowsPath checks the drive.
  static bool _containsMount(String directory) {
    bool overlapsMount(String mount, {required bool local}) =>
        p.equals(mount, directory) ||
        p.isWithin(directory, mount) ||
        (!local && p.isWithin(mount, directory));
    if (Platform.isMacOS) {
      final listing = Process.runSync('/sbin/mount', const <String>[]);
      if (listing.exitCode != 0) return true;
      return const LineSplitter().convert(listing.stdout as String).any((line) {
        final match = RegExp(r' on (.*) \(([^()]*)\)$').firstMatch(line);
        return match == null ||
            overlapsMount(
              match[1]!,
              local: match[2]!.split(', ').contains('local'),
            );
      });
    }
    if (!Platform.isLinux) return false;
    return File('/proc/self/mountinfo').readAsLinesSync().any((line) {
      final mount = line
          .split(' ')[4]
          .replaceAllMapped(
            RegExp(r'\\([0-7]{3})'),
            (match) => String.fromCharCode(int.parse(match[1]!, radix: 8)),
          );
      final type = line.split(' - ').last.split(' ').first;
      final uncertain = RegExp(r'^(nfs|cifs|smb|fuse|9p|ceph|afs|virtiofs)');
      return overlapsMount(mount, local: !uncertain.hasMatch(type));
    });
  }

  static Map<String, String>? _manifest(String directory) {
    final text = _read(p.join(directory, 'SHA256SUMS'));
    if (text == null) return null;
    final hashes = <String, String>{};
    for (final line in const LineSplitter().convert(text)) {
      final match = RegExp(r'^([a-f0-9]{64})  (.+)$').firstMatch(line);
      if (match == null || hashes.containsKey(match[2])) return null;
      hashes[match[2]!] = match[1]!;
    }
    return hashes;
  }

  static bool _hasManifest(String directory, Map<String, int> files) {
    final manifest = _manifest(directory);
    return manifest != null && _matchesManifest(manifest, files);
  }

  static bool _matchesManifest(
    Map<String, String> hashes,
    Map<String, int> files,
  ) {
    final content = files.entries.where(
      (entry) =>
          entry.value >= 0 &&
          entry.key != 'SHA256SUMS' &&
          entry.key != _receiptName,
    );
    return content.length == hashes.length &&
        content.every((entry) => hashes.containsKey(entry.key));
  }

  static Future<bool> _verifyContents(
    String directory,
    Map<String, int> files,
  ) async {
    final hashes = _manifest(directory);
    if (hashes == null || !_matchesManifest(hashes, files)) return false;
    for (final entry in hashes.entries) {
      final path = p.joinAll([directory, ...entry.key.split('/')]);
      if (!_file(path) ||
          (await sha256.bind(File(path).openRead()).first).toString() !=
              entry.value) {
        return false;
      }
    }
    return true;
  }

  String? _ownership(String id, Map<String, int> files) {
    final receipt = _readJson(p.join(_at(id), _receiptName));
    if (receipt == null) return 'legacy or unknown ownership';
    if (receipt case {
      'protocol': 1,
      'root': final String saved,
      'id': final String savedId,
      'leased': final bool leased,
      'files': final Map<String, dynamic> expected,
    } when _same(saved, root) && id == savedId) {
      if (expected.length != files.length - 1 ||
          expected.entries.any((entry) => files[entry.key] != entry.value) ||
          !files.containsKey('bin/$_binary') ||
          !files.containsKey('SHA256SUMS')) {
        return 'incomplete or modified runtime';
      }
      if (!leased) return 'legacy runtime with no process lease protocol';
      if (!_file(_lease(id))) return 'missing or redirected process lease';
      return null;
    }
    return 'invalid ownership record';
  }

  Future<void> _cleanup({required bool dryRun}) async {
    final commands = Platform.isWindows
        ? null
        : _read(_at(_legacyRecord))?.trim();
    if (!Platform.isWindows && commands == null) {
      _unsafe('The command directory record is missing.');
    }
    _checkRoot(commands);
    final history = _history(commands);
    final active = (await _active(commands)).id;
    if (active == null || !_file(_bin(_at(active)))) {
      _unsafe('The active runtime cannot be verified. Cleanup skipped.');
    }
    final order = _activationOrder(active, history);
    // If a repair replaced an incomplete runtime, keep the preceding
    // complete one. A legacy runtime can be retained but never deleted.
    String? previous;
    for (final id in order.skip(1)) {
      try {
        final files = _inventory(_at(id));
        if (files == null ||
            !files.containsKey('bin/$_binary') ||
            !files.containsKey('SHA256SUMS')) {
          continue;
        }
        final owner = _ownership(id, files);
        if ((owner == null || owner.startsWith('legacy')) &&
            await _verifyContents(_at(id), files)) {
          previous = id;
          break;
        }
      } on Object {
        // Preserve unreadable entries and look for a verified fallback.
      }
    }
    var bytes = 0;
    for (final entry in _entries()) {
      final id = p.basename(entry.path);
      try {
        final reason = switch (id) {
          _ when _same(id, active) => 'active runtime',
          _ when id == previous => 'previous working runtime',
          _ when entry is! Directory || !_directory(entry.path) =>
            'link, junction or redirected directory',
          _ when !history.contains(id) =>
            'no successful activation recorded (legacy, unknown or interrupted install)',
          // POSIX record locks belong to the process. Never probe the lease
          // that this process holds, including when invoked by an old path.
          _ when executable != null && _same(executable!, _bin(entry.path)) =>
            'running cleanup command',
          _ => null,
        };
        if (reason != null) {
          _keep(entry.path, reason);
        } else {
          bytes += await _inspectObsolete(id, active, commands, dryRun: dryRun);
        }
      } on Object catch (error) {
        _keep(
          entry.path,
          'could not safely inspect or retire runtime ($error)',
        );
      }
    }
    out(
      dryRun
          ? 'Estimated reclaimable bytes: $bytes.'
          : 'Reclaimed bytes: $bytes.',
    );
  }

  void _keep(String path, String reason) => out('Keep $path: $reason.');

  Future<int> _inspectObsolete(
    String id,
    String active,
    String? commands, {
    required bool dryRun,
  }) async {
    final path = _at(id);
    final files = _inventory(path);
    final reason = files == null
        ? 'redirected runtime contents'
        : _ownership(id, files);
    if (reason != null) {
      _keep(path, reason);
      return 0;
    }
    final lease = _takeLease(_lease(id), shared: false);
    if (lease == null) {
      _keep(path, 'runtime is busy or activity could not be verified');
      return 0;
    }
    var removed = false;
    try {
      if (!await _verifyContents(path, files!)) {
        _keep(path, 'incomplete or modified runtime');
        return 0;
      }
      _checkRoot(commands);
      final current = (await _active(commands)).id;
      final checked = _inventory(path);
      if (current != active ||
          !_history(commands).contains(id) ||
          checked == null ||
          _ownership(id, checked) != null) {
        _keep(path, 'installation changed during inspection');
        return 0;
      }
      final retired = _at('.retired-$id');
      if (!_missing(retired)) {
        _keep(path, 'retirement destination already exists ($retired)');
        return 0;
      }
      if (dryRun) {
        final size = checked.values
            .where((length) => length >= 0)
            .fold(0, (total, value) => total + value);
        out('Would remove $path: obsolete and idle ($size bytes).');
        return size;
      }
      // Rename before removing assets. A concurrent startup either has the
      // lease or refuses to start. Windows may also refuse the rename of a
      // mapped image.
      Directory(path).renameSync(retired);
      final (bytes, error) = _deleteRetired(retired, checked);
      removed = error == null;
      out(
        removed
            ? 'Removed $path ($bytes bytes).'
            : 'Removal incomplete for $retired ($bytes bytes removed): $error',
      );
      return bytes;
    } finally {
      lease.closeSync();
      if (removed) {
        try {
          File(_lease(id)).deleteSync();
        } on FileSystemException catch (error) {
          out('Could not remove the unused runtime lease for $path: $error');
        }
      }
    }
  }

  static (int, Object?) _deleteRetired(
    String path,
    Map<String, int> inventory,
  ) {
    var bytes = 0;
    try {
      final paths = inventory.keys.toList()
        ..sort((a, b) => b.length.compareTo(a.length));
      for (final relative in paths) {
        final length = inventory[relative]!;
        final target = p.joinAll([path, ...relative.split('/')]);
        if (length == -1 && _directory(target)) {
          Directory(target).deleteSync();
        } else if (length >= 0 && _file(target)) {
          File(target).deleteSync();
          bytes += length;
        } else {
          _unsafe('Retired entry was redirected: $target');
        }
      }
      Directory(path).deleteSync();
    } on Object catch (error) {
      return (bytes, error);
    }
    return (bytes, null);
  }
}
