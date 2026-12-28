import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// One file of a directory Wayfinder installs, by its POSIX path under the
/// directory. [executable] is Git's `100755` mode.
typedef InstalledFile = ({String path, List<int> bytes, bool executable});

/// A directory Wayfinder replaces whole. Its files are staged in a hidden
/// sibling and renamed into place, so a reader never sees half of them.
final class StagedDirectory {
  factory StagedDirectory(Directory target, List<InstalledFile> files) {
    final prefix = p.join(target.parent.path, '.${p.basename(target.path)}.');
    final stamp = '$pid-${DateTime.now().microsecondsSinceEpoch}';
    final staged = '${prefix}staged-$stamp';
    return StagedDirectory._(target, Directory(staged), '${prefix}old-$stamp', [
      for (final file in files)
        (
          file: file,
          path: p.normalize(p.joinAll([staged, ...p.posix.split(file.path)])),
        ),
    ]);
  }

  StagedDirectory._(this.target, this._staged, this._old, this._files);

  final Directory target;
  final Directory _staged;

  /// The name the replaced directory moves to until it is deleted.
  final String _old;
  final List<({InstalledFile file, String path})> _files;

  /// The name of the target that an interrupted [install] left the staged or
  /// replaced copy [name] of; null for any other name.
  static String? interrupted(String name) => _interrupted.firstMatch(name)?[1];
  static final _interrupted = RegExp(
    r'^\.([a-z0-9-]+)\.(?:staged|old)-\d+-\d+$',
  );

  /// The path of a file that would land outside the directory; null when
  /// there is none.
  String? get escapingFile {
    for (final (:file, :path) in _files) {
      if (!p.isWithin(_staged.path, path)) return file.path;
    }
    return null;
  }

  /// Writes the files and [marker] and puts them in place of [target].
  /// [checkTarget] runs just before that, throws when [target] may not be
  /// replaced and says whether something is there. [beforeReplace] runs
  /// only then.
  Future<void> install({
    required ({String name, String text}) marker,
    required Future<bool> Function() checkTarget,
    Future<void> Function()? beforeReplace,
    void Function()? onInstalled,
  }) async {
    await target.parent.create(recursive: true);
    try {
      await _staged.create(recursive: true);
      await File(
        p.join(_staged.path, marker.name),
      ).writeAsString(marker.text, flush: true);
      for (final (:file, :path) in _files) {
        final written = File(path);
        await written.parent.create(recursive: true);
        await written.writeAsBytes(file.bytes, flush: true);
      }
      final executables = [
        for (final (:file, :path) in _files)
          if (file.executable) path,
      ];
      if (executables.isNotEmpty && !Platform.isWindows) {
        final chmod = await Process.run('chmod', ['+x', ...executables]);
        if (chmod.exitCode != 0) {
          throw FileSystemException(
            'could not mark files executable: ${chmod.stderr}',
            _staged.path,
          );
        }
      }
      Directory? previous;
      if (await checkTarget()) {
        await beforeReplace?.call();
        previous = await target.rename(_old);
      }
      try {
        await _staged.rename(target.path);
      } on Object {
        await previous?.rename(target.path);
        rethrow;
      }
      onInstalled?.call();
      await previous?.delete(recursive: true);
    } on Object {
      if (await _staged.exists()) await _staged.delete(recursive: true);
      rethrow;
    }
  }
}

/// Far more than a marker of a real revision needs; a larger file is never
/// read whole and marks nothing.
const ownedMarkerMaxBytes = 64 * 1024;

/// The JSON of the marker [file]; null when it is not a regular file just
/// before it is opened, is larger than [ownedMarkerMaxBytes], or cannot be
/// read or parsed. Without [followLinks], a symbolic link is not a regular
/// file.
Future<Object?> readOwnedMarker(File file, {bool followLinks = false}) async {
  try {
    if (!await isRegularFile(file.path, followLinks: followLinks)) return null;
    final (:bytes, :more) = await readFilePrefix(file, ownedMarkerMaxBytes);
    return more ? null : jsonDecode(utf8.decode(bytes));
  } on FormatException {
    return null;
  } on FileSystemException {
    return null;
  }
}

/// [path] with every symbolic link resolved, appending the segments that do
/// not exist yet to the nearest existing ancestor; null when a link does
/// not resolve, or, with [directory], when that ancestor is no directory.
Future<String?> realPathOf(String path, {bool directory = false}) async {
  final missing = <String>[];
  var existing = path;
  while (await FileSystemEntity.type(existing, followLinks: false) ==
      FileSystemEntityType.notFound) {
    missing.insert(0, p.basename(existing));
    existing = p.dirname(existing);
  }
  try {
    if (directory && !await Directory(existing).exists()) return null;
    return p.joinAll([
      await Directory(existing).resolveSymbolicLinks(),
      ...missing,
    ]);
  } on FileSystemException {
    return null;
  }
}

/// Whether [path] holds a regular file. Checked just before each open,
/// since opening a named pipe waits for a writer.
Future<bool> isRegularFile(String path, {bool followLinks = false}) async =>
    await FileSystemEntity.type(path, followLinks: followLinks) ==
    FileSystemEntityType.file;

/// [file]'s first `limit + 1` bytes at most, and whether it holds more than
/// [limit]. Never reads further.
Future<({Uint8List bytes, bool more})> readFilePrefix(
  File file,
  int limit,
) async {
  const chunkBytes = 64 * 1024;
  final handle = await file.open();
  try {
    final builder = BytesBuilder(copy: false);
    while (builder.length <= limit) {
      // `limit + 1` would overflow for the largest int.
      final remaining = limit - builder.length;
      final chunk = await handle.read(
        remaining < chunkBytes ? remaining + 1 : chunkBytes,
      );
      if (chunk.isEmpty) break;
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    return (bytes: bytes, more: bytes.length > limit);
  } finally {
    await handle.close();
  }
}

/// Replaces [file] with [bytes] through a temporary file beside it, so a
/// failed write leaves it as it was.
Future<void> replaceFile(
  File file,
  List<int> bytes, {
  Future<void> Function()? beforeRename,
}) async {
  // Writers in the same process can start in the same clock tick.
  final suffix = Random.secure().nextInt(1 << 32);
  final temp = File('${file.path}.tmp-$pid-$suffix');
  await temp.create(exclusive: true);
  try {
    await temp.writeAsBytes(bytes, flush: true);
    await beforeRename?.call();
    await temp.rename(file.path);
  } on Object {
    if (await temp.exists()) await temp.delete();
    rethrow;
  }
}
