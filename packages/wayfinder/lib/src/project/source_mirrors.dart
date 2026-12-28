import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../diagnostics.dart' show DiagnosticRemedy;
import '../wayfinder_config.dart' show WayfinderProfileSource;
import 'cancellation.dart';
import 'file_lock.dart';
import 'git.dart';
import 'profile_cache.dart';
import 'profile_resolver.dart'
    show
        ProfileFetch,
        ProfileFetchKind,
        ProfileFetchPolicy,
        ProfileFetchRequiredException,
        ProfileResolutionBusyException,
        WayfinderProfileResolutionException,
        WayfinderProfileResolver;

/// A Git repository at a ref, as a Profile source or a knowledge source
/// names it. [noun] is how a failure calls it.
final class GitSource {
  const GitSource(this.git, this.ref, {this.noun = 'Profile'});

  GitSource.profile(WayfinderProfileSource source)
    : this(source.git, source.ref);

  final String git;
  final String ref;
  final String noun;
}

/// One operation's use of the mirrors: the project its relative sources
/// resolve from, what it may fetch, and what it fetched.
base class SourceSession {
  SourceSession({
    required this.projectRoot,
    required this.cancel,
    this.offline = false,
    this.allowFetch,
  });

  final String projectRoot;
  final WayfinderCancellation? cancel;

  /// Refuse to reach the network: a cached mirror is read as it is, without
  /// refreshing a branch or tag, and [fetch] throws `fetch-required`.
  final bool offline;

  /// Decides each fetch when not [offline]; null allows every one.
  final ProfileFetchPolicy? allowFetch;

  bool get fetched => fetches.isNotEmpty;

  /// Each clone or refresh, in order.
  final fetches = <ProfileFetch>[];

  String locationOf(String git) =>
      WayfinderProfileSource.locationOf(git, projectRoot: projectRoot);

  /// Records a fetch of [source] that is about to run, or throws
  /// [ProfileFetchRequiredException] when [offline] or [allowFetch] refuses
  /// it.
  void fetch(
    ProfileFetchKind kind,
    GitSource source,
    String location, {
    bool defaultBranch = false,
  }) {
    final fetch = ProfileFetch(
      kind: kind,
      git: source.git,
      location: location,
      ref: defaultBranch ? null : source.ref,
    );
    if (offline || !(allowFetch?.call(fetch) ?? true)) {
      throw ProfileFetchRequiredException(fetch, offline: offline);
    }
    fetches.add(fetch);
  }
}

/// A regular file of a Git tree: its path under the listed directory, the
/// blob that holds its bytes, and their number.
typedef GitTreeFile = ({String path, String object, int size, bool executable});

/// The bare mirrors under a data directory's `profiles/`, one per Git
/// location, which Profile sources and knowledge sources share.
final class SourceMirrors {
  SourceMirrors(this.dataDirectory, this._runGit);

  final Directory dataDirectory;
  final GitRunner _runGit;

  late final ProfileMirrorCache cache = ProfileMirrorCache(
    dataDirectory,
    _runGit,
  );

  /// Runs [action] on a repository that holds [commit], or, without one,
  /// the commit [source]'s ref names now ([defaultBranch]: the one its
  /// default branch names). A source in the project's own Git storage is
  /// read where it is; any other through its mirror, fetched when it is
  /// missing, lacks [commit] or a ref must move.
  ///
  /// Missing borrowed objects may use an existing mirror at the same commit.
  /// [readOnlyMirror] skips checkout for reads of already-resolved pins.
  Future<T> withSource<T>(
    GitSource source,
    SourceSession session,
    Future<T> Function(Directory repository, String commit, bool borrowed)
    action, {
    String? commit,
    bool defaultBranch = false,
    bool readOnlyMirror = false,
  }) async {
    var at = commit;
    final borrowed = await _borrowedRepository(source, session);
    if (borrowed != null) {
      at ??= defaultBranch
          ? await _headCommit(borrowed, source, session, borrowed: true)
          : await _resolveRef(borrowed, source, session, borrowed: true);
      if (at != null &&
          await hasCommit(borrowed, at, session, borrowed: true)) {
        try {
          return await action(borrowed, at, true);
        } on BorrowedObjectUnavailable {
          // Retry the existing mirror.
        }
      }
    }
    return _withMirror(source, session, (location, mirror) async {
      if (borrowed != null) {
        // This is recovery from existing storage, never a new clone or a
        // refresh of a source already known to lack the required objects.
        if (await mirror.exists()) {
          at ??= defaultBranch
              ? await _headCommit(mirror, source, session, borrowed: true)
              : await _resolveRef(mirror, source, session, borrowed: true);
          if (at != null &&
              await hasCommit(mirror, at!, session, borrowed: true)) {
            try {
              return await action(mirror, at!, true);
            } on BorrowedObjectUnavailable {
              // Neither store has the objects.
            }
          }
        }
        throw WayfinderProfileResolutionException(
          '${source.noun} revision ${at ?? source.ref} or its objects in ${source.git} '
          'are unavailable locally and in the cached mirror. '
          'Make the required objects available in the source repository.',
        );
      }
      if (readOnlyMirror) return action(mirror, at!, false);
      final resolved = defaultBranch && at == null
          ? await _defaultBranchLocked(source, location, mirror, session)
          : await _checkoutLocked(
              source,
              location,
              mirror,
              session,
              commit: at,
            );
      return action(mirror, resolved, false);
    });
  }

  /// Canonical common directories identify shared Git storage, including
  /// gitfiles and linked worktrees. Keep the source worktree as the read
  /// context: its HEAD can differ from the project's. No Git locks or files
  /// are written here; external Git changes can make a later read fail.
  Future<Directory?> _borrowedRepository(
    GitSource source,
    SourceSession session,
  ) async {
    final location = session.locationOf(source.git);
    // Convert only native paths and file URLs for discovery. In particular a
    // Windows drive or UNC path must not become a relative path on POSIX.
    // The declared/resolved location still keys every managed mirror.
    Directory directory;
    if (p.isAbsolute(location)) {
      directory = Directory(location);
    } else {
      final uri = Uri.tryParse(location);
      if (uri == null || uri.scheme != 'file') return null;
      try {
        directory = Directory.fromUri(uri);
      } on ArgumentError {
        return null;
      }
    }
    if (!await directory.exists()) return null;
    Future<String?> commonDirectory(String directory) async {
      final result = await git(session, [
        'rev-parse',
        '--git-common-dir',
      ], workingDirectory: directory);
      if (result.exitCode != 0) return null;
      final path = p.normalize(p.join(directory, result.text.trim()));
      try {
        return await Directory(path).resolveSymbolicLinks();
      } on FileSystemException {
        return null;
      }
    }

    final projectCommon = await commonDirectory(session.projectRoot);
    if (projectCommon == null) return null;
    final sourceCommon = await commonDirectory(directory.path);
    if (sourceCommon == null || !p.equals(projectCommon, sourceCommon)) {
      return null;
    }
    final supported = await git(
      session,
      ['rev-parse', '--git-dir'],
      workingDirectory: directory.path,
      borrowed: true,
    );
    if (supported.exitCode != 0) return null;
    return directory;
  }

  Future<String?> _headCommit(
    Directory repository,
    GitSource source,
    SourceSession session, {
    bool borrowed = false,
  }) async {
    final result = await git(
      session,
      ['rev-parse', '--verify', 'HEAD^{commit}'],
      workingDirectory: repository.path,
      borrowed: borrowed,
    );
    if (result.exitCode == 0) return result.text.trim();
    if (borrowed) return null;
    throw WayfinderProfileResolutionException(
      '${source.noun} source ${source.git} has no default branch to resolve. Name a ref.',
    );
  }

  Future<String> _defaultBranchLocked(
    GitSource source,
    String location,
    Directory mirror,
    SourceSession session,
  ) async {
    if (!await mirror.exists()) {
      await _cloneMirror(
        source,
        location,
        mirror,
        session,
        defaultBranch: true,
      );
    } else if (!session.offline) {
      session.fetch(
        ProfileFetchKind.refresh,
        source,
        location,
        defaultBranch: true,
      );
      final result = await git(session, [
        'remote',
        'update',
        '--prune',
        'origin',
      ], workingDirectory: mirror.path);
      check(result, 'refresh ${source.noun} source ${source.git}');
      await _pinMirrorHead(mirror, source, session);
    }
    return (await _headCommit(mirror, source, session))!;
  }

  /// Points [mirror]'s HEAD at the default branch `origin` advertises now.
  Future<void> _pinMirrorHead(
    Directory mirror,
    GitSource source,
    SourceSession session,
  ) async {
    final listed = await git(session, [
      'ls-remote',
      '--symref',
      'origin',
      'HEAD',
    ], workingDirectory: mirror.path);
    check(
      listed,
      'read the default branch of ${source.noun} source ${source.git}',
    );
    final ref = _remoteHeadRef(listed.text);
    if (ref == null) {
      throw WayfinderProfileResolutionException(
        '${source.noun} source ${source.git} has no default branch to resolve. Name a ref.',
      );
    }
    final pinned = await git(session, [
      'symbolic-ref',
      'HEAD',
      ref,
    ], workingDirectory: mirror.path);
    check(
      pinned,
      'record the default branch of ${source.noun} source ${source.git}',
    );
  }

  /// Runs [action] on the mirror of [source]'s repository while holding the
  /// mirror's lock, so no other planner clones, refreshes or reads it
  /// meanwhile. Waits up to [WayfinderProfileResolver.mirrorLockTimeout] for another holder. Callers
  /// never nest it: one mirror's lock at a time cannot deadlock.
  Future<T> _withMirror<T>(
    GitSource source,
    SourceSession session,
    Future<T> Function(String location, Directory mirror) action,
  ) async {
    final location = session.locationOf(source.git);
    final root = mirrorOf(location);
    await root.parent.create(recursive: true);
    final WayfinderFileLock lock;
    try {
      lock = await WayfinderFileLock.exclusive(
        lockOf(root),
        timeout: WayfinderProfileResolver.mirrorLockTimeout,
        cancel: session.cancel,
      );
    } on TimeoutException {
      throw ProfileResolutionBusyException.source(
        source.git,
        WayfinderProfileResolver.mirrorLockTimeout,
      );
    }
    try {
      final result = await action(location, root);
      await cache.recordUse(root, location);
      return result;
    } finally {
      await lock.release();
    }
  }

  /// The lock beside [mirror] that guards it.
  static File lockOf(Directory mirror) => File('${mirror.path}.lock');

  /// The commit of [source] to read from its mirror [root], under the
  /// mirror's lock: [commit], or without one the commit its ref names.
  /// Fetches only when the mirror is missing or lacks [commit], or a ref
  /// must move.
  Future<String> _checkoutLocked(
    GitSource source,
    String location,
    Directory root,
    SourceSession session, {
    String? commit,
  }) async {
    if (!await root.exists()) {
      await _cloneMirror(source, location, root, session);
    } else if (commit == null &&
        !_commitRef.hasMatch(source.ref) &&
        !session.offline) {
      session.fetch(ProfileFetchKind.refresh, source, location);
      final result = await git(session, [
        'remote',
        'update',
        '--prune',
        'origin',
      ], workingDirectory: root.path);
      check(result, 'refresh ${source.noun} source ${source.git}');
    }
    if (commit == null) {
      return _resolveRefWithFetch(root, source, session);
    }
    if (!await hasCommit(root, commit, session)) {
      session.fetch(ProfileFetchKind.refresh, source, location);
      final result = await git(session, [
        'remote',
        'update',
        '--prune',
        'origin',
      ], workingDirectory: root.path);
      check(
        result,
        'refresh ${source.noun} source ${source.git} while finding locked commit '
        '$commit',
      );
      if (!await hasCommit(root, commit, session)) {
        throw WayfinderProfileResolutionException(
          'Locked commit $commit of ${source.git} is unavailable even '
          'after refreshing the source.',
          remedy: DiagnosticRemedy.upgradeProfiles,
        );
      }
    }
    return commit;
  }

  /// Clones [source]'s repository at [location] into the mirror [root],
  /// under the mirror's lock.
  Future<void> _cloneMirror(
    GitSource source,
    String location,
    Directory root,
    SourceSession session, {
    bool defaultBranch = false,
  }) async {
    session.fetch(
      ProfileFetchKind.clone,
      source,
      location,
      defaultBranch: defaultBranch,
    );
    final temporary = Directory(
      '${root.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
    );
    await cache.recordTemporary(temporary);
    try {
      // --progress keeps a long clone writing, so runGit's inactivity
      // timeout stops only a clone that stalls.
      final result = await git(session, [
        'clone',
        '--mirror',
        '--progress',
        '--',
        location,
        temporary.path,
      ]);
      check(result, 'clone ${source.noun} source ${source.git}');
      await temporary.rename(root.path);
    } on Object {
      if (await temporary.exists()) await temporary.delete(recursive: true);
      rethrow;
    } finally {
      // Retain ownership evidence if a partial clone cannot be deleted.
      if (!await temporary.exists()) {
        await cache.forgetTemporary(temporary);
      }
    }
  }

  /// Runs Git for [session], with the borrowed-read controls when
  /// [borrowed].
  Future<GitResult> git(
    SourceSession session,
    List<String> arguments, {
    String? workingDirectory,
    bool borrowed = false,
  }) {
    throwIfCancelled(session.cancel);
    return _runGit(
      [if (borrowed) ...wayfinderBorrowedGitOptions, ...arguments],
      workingDirectory: workingDirectory,
      cancel: session.cancel,
    );
  }

  /// Whether [repository] holds [commit].
  Future<bool> hasCommit(
    Directory repository,
    String commit,
    SourceSession session, {
    bool borrowed = false,
  }) async =>
      (await git(
        session,
        ['cat-file', '-e', '$commit^{commit}'],
        workingDirectory: repository.path,
        borrowed: borrowed,
      )).exitCode ==
      0;

  /// Whether [path] at [commit] is a `blob` or a `tree`, [expectedType].
  /// Distinguishes an absent or wrong-kind path from unavailable objects after
  /// a borrowed read fails. Walk parent trees: an entry records a child's type
  /// even when that child's object is missing. A missing parent tree, however,
  /// prevents deciding whether the requested path exists and needs recovery.
  Future<bool> pathHasType(
    Directory repository,
    String commit,
    String path,
    String expectedType,
    SourceSession session, {
    required bool borrowed,
  }) async {
    final segments = p.posix.split(p.posix.normalize(path));
    var tree = '$commit^{tree}';
    for (var index = 0; index < segments.length; index++) {
      final listing = await git(
        session,
        ['ls-tree', '--full-tree', '-z', tree],
        workingDirectory: repository.path,
        borrowed: borrowed,
      );
      if (borrowed && listing.exitCode != 0) {
        throw const BorrowedObjectUnavailable();
      }
      check(listing, 'read the files of $commit');
      // Other entries may have names that are not UTF-8; they never match.
      final names = utf8.decode(listing.stdout, allowMalformed: true);
      final entry = names.split('\x00').where((entry) {
        final tab = entry.indexOf('\t');
        return tab >= 0 && entry.substring(tab + 1) == segments[index];
      }).firstOrNull;
      if (entry == null) return false;
      final [_, type, object] = entry
          .substring(0, entry.indexOf('\t'))
          .split(' ');
      if (index == segments.length - 1) return type == expectedType;
      if (type != 'tree') return false;
      tree = object;
    }
    return false;
  }

  /// Every file under the directory [path] of [repository] at [commit].
  /// [origin] and [container] name that directory in a failure. Only regular
  /// files at plain relative paths are listed, because Wayfinder installs
  /// them: a symlink or submodule could point outside the directory, and
  /// Git stores tree entry names such as `..` or `.git` verbatim, so a
  /// crafted tree could name a path outside it or a repository inside it.
  Future<List<GitTreeFile>> listFiles(
    Directory repository,
    String commit,
    String path,
    SourceSession session, {
    required bool borrowed,
    required String origin,
    required String container,
  }) async {
    final listing = await git(
      session,
      ['ls-tree', '--full-tree', '-r', '-l', '-z', '$commit:$path'],
      workingDirectory: repository.path,
      borrowed: borrowed,
    );
    if (listing.exitCode != 0) {
      if (borrowed &&
          await pathHasType(
            repository,
            commit,
            path,
            'tree',
            session,
            borrowed: true,
          )) {
        throw const BorrowedObjectUnavailable();
      }
      throw WayfinderProfileResolutionException('$origin is not a directory.');
    }
    final String entries;
    try {
      entries = listing.text;
    } on FormatException {
      throw WayfinderProfileResolutionException(
        '$origin holds a file whose name is not UTF-8.',
      );
    }
    final files = <GitTreeFile>[];
    for (final entry in entries.split('\x00')) {
      if (entry.isEmpty) continue;
      final tab = entry.indexOf('\t');
      final [mode, _, object, size] = entry
          .substring(0, tab)
          .split(RegExp(' +'));
      final file = entry.substring(tab + 1);
      if (!_staysInside(file)) {
        throw WayfinderProfileResolutionException(
          '$origin holds ${jsonEncode(file)}, which is not a path inside the '
          '$container.',
        );
      }
      if (mode != '100644' && mode != '100755') {
        throw WayfinderProfileResolutionException(
          '$origin holds $file, which is not a regular file.',
        );
      }
      final bytes = int.tryParse(size);
      if (bytes == null) {
        // Git lists a blob it does not hold without a size.
        if (borrowed) throw const BorrowedObjectUnavailable();
        throw WayfinderProfileResolutionException(
          '$origin holds $file, whose content is missing.',
        );
      }
      files.add((
        path: file,
        object: object,
        size: bytes,
        executable: mode == '100755',
      ));
    }
    return files;
  }

  /// The path of every regular file under the directory [path] of
  /// [repository] at [commit], relative to it. Unlike [listFiles], it leaves
  /// out what Wayfinder would not install and needs no file's content.
  Future<List<String>> listPaths(
    Directory repository,
    String commit,
    String path,
    SourceSession session, {
    required bool borrowed,
  }) async {
    final listing = await git(
      session,
      ['ls-tree', '--full-tree', '-r', '-z', '$commit:$path'],
      workingDirectory: repository.path,
      borrowed: borrowed,
    );
    if (borrowed && listing.exitCode != 0) {
      throw const BorrowedObjectUnavailable();
    }
    check(listing, 'read the files of $path at $commit');
    return [
      for (final entry
          in utf8.decode(listing.stdout, allowMalformed: true).split('\x00'))
        if (entry.startsWith('100')) entry.substring(entry.indexOf('\t') + 1),
    ];
  }

  /// The bytes of each of [files], in order. [origin] names them in a
  /// failure.
  ///
  /// `git show` prints several blobs one after the other, so a few commands
  /// read thousands of files. The listed sizes split its output, and each
  /// part must have the hash that names its blob.
  Future<List<Uint8List>> readFiles(
    Directory repository,
    List<GitTreeFile> files,
    SourceSession session, {
    required bool borrowed,
    required String origin,
  }) async {
    final read = <Uint8List>[];
    while (read.length < files.length) {
      final batch = <GitTreeFile>[];
      var size = 0;
      for (final file in files.skip(read.length).take(_batchFiles)) {
        if (batch.isNotEmpty && size + file.size > _batchBytes) break;
        batch.add(file);
        size += file.size;
      }
      final shown = await git(
        session,
        ['show', for (final file in batch) file.object],
        workingDirectory: repository.path,
        borrowed: borrowed,
      );
      if (borrowed && shown.exitCode != 0) {
        throw const BorrowedObjectUnavailable();
      }
      check(shown, 'read $origin');
      final output = Uint8List.fromList(shown.stdout);
      var start = 0;
      for (final file in batch) {
        final end = start + file.size;
        if (end > output.length ||
            _blobHash(Uint8List.sublistView(output, start, end)) !=
                file.object) {
          throw WayfinderProfileResolutionException(
            '$origin holds ${file.path}, which Git did not return as listed.',
          );
        }
        read.add(Uint8List.sublistView(output, start, end));
        start = end;
      }
    }
    return read;
  }

  static const _batchFiles = 256;
  static const _batchBytes = 16 * 1024 * 1024;

  static String _blobHash(Uint8List bytes) => sha1.convert([
    ...ascii.encode('blob ${bytes.length}\x00'),
    ...bytes,
  ]).toString();

  static bool _staysInside(String path) =>
      !path.contains(r'\') &&
      !RegExp(r'^[A-Za-z]:').hasMatch(path) &&
      path
          .split('/')
          .every(
            (segment) =>
                !const {'', '.', '..', '.git'}.contains(segment.toLowerCase()),
          );

  Future<String> _resolveRefWithFetch(
    Directory repository,
    GitSource source,
    SourceSession session,
  ) async {
    final local = await _resolveRef(repository, source, session);
    if (local != null) return local;
    session.fetch(
      ProfileFetchKind.refresh,
      source,
      session.locationOf(source.git),
    );
    final result = await git(session, [
      'remote',
      'update',
      '--prune',
      'origin',
    ], workingDirectory: repository.path);
    check(
      result,
      'refresh ${source.noun} source ${source.git} while finding ref ${source.ref}',
    );
    final fetched = await _resolveRef(repository, source, session);
    if (fetched != null) return fetched;
    throw WayfinderProfileResolutionException(
      '${source.noun} ref ${source.ref} could not be resolved in ${source.git}.',
    );
  }

  Future<String?> _resolveRef(
    Directory repository,
    GitSource source,
    SourceSession session, {
    bool borrowed = false,
  }) async {
    final ref = source.ref;
    final candidates = _commitRef.hasMatch(ref)
        ? <String>['$ref^{commit}']
        : <String>['refs/heads/$ref^{commit}', 'refs/tags/$ref^{commit}'];
    final matches = <String>[];
    for (final candidate in candidates) {
      final result = await git(
        session,
        ['rev-parse', '--verify', candidate],
        workingDirectory: repository.path,
        borrowed: borrowed,
      );
      if (result.exitCode == 0) matches.add(result.text.trim());
    }
    if (matches.length == 1) return matches.single;
    if (matches.length > 1) {
      throw WayfinderProfileResolutionException(
        '${source.noun} ref $ref is ambiguous between a branch and a tag.',
      );
    }
    return null;
  }

  /// The mirror of the repository at [location].
  Directory mirrorOf(String location) => Directory(
    p.join(
      dataDirectory.path,
      'profiles',
      sha256.convert(utf8.encode(location)).toString(),
    ),
  );

  static final _commitRef = RegExp(r'^[0-9a-fA-F]{7,40}$');

  static void check(GitResult result, String action) {
    if (result.exitCode != 0) {
      throw WayfinderProfileResolutionException(
        '$action failed (git exit ${result.exitCode}). Check the source and ref.',
      );
    }
  }
}

/// `refs/heads/main` from `git ls-remote --symref`, or null when the remote
/// advertises no symbolic branch HEAD.
String? _remoteHeadRef(String text) {
  for (final line in const LineSplitter().convert(text)) {
    if (!line.startsWith('ref:')) continue;
    final tab = line.indexOf('\t');
    final ref = (tab == -1 ? line : line.substring(0, tab))
        .substring('ref:'.length)
        .trim();
    if (ref.startsWith('refs/heads/') &&
        !ref.contains('..') &&
        !ref.endsWith('/')) {
      return ref;
    }
  }
  return null;
}

/// A borrowed object disappeared or was never locally available. Only this
/// failure permits retrying object reads in an existing managed mirror.
final class BorrowedObjectUnavailable implements Exception {
  const BorrowedObjectUnavailable();
}
