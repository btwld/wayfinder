import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:okf/okf.dart';
import 'package:path/path.dart' as p;

import '../bundle_file_kind.dart';
import '../wayfinder_config.dart';
import 'cancellation.dart';
import 'exception.dart';
import 'knowledge_copy.dart';
import 'owned_directory.dart';
import 'profile_resolver.dart';
import 'source_mirrors.dart';

/// The most files Wayfinder copies from one knowledge source.
const knowledgeSourceMaxFiles = 5000;

/// The most bytes Wayfinder copies from one knowledge source, 64 MiB.
const knowledgeSourceMaxBytes = 64 * 1024 * 1024;

/// A knowledge bundle of a repository: its path there, and how many
/// documents a reader would list in it. `index.md`, `log.md` and hidden
/// files are not counted.
typedef KnowledgeRepositoryBundle = ({String path, int documents});

/// A repository [WayfinderKnowledgeSources.inspect] looked into, before a
/// project names it.
final class KnowledgeRepository {
  const KnowledgeRepository({
    required this.git,
    required this.ref,
    required this.commit,
    required this.bundles,
  });

  final String git;

  /// The requested ref, or the name of the repository's default branch.
  final String ref;
  final String commit;

  /// The knowledge bundles the repository has at [commit]: those its own
  /// `wayfinder.json` applies a Profile to, or its `knowledge/` directory.
  /// Empty when it has neither.
  final List<KnowledgeRepositoryBundle> bundles;
}

/// What moving a knowledge source to the newest commit of its ref would
/// change, from [WayfinderKnowledgeSources.planUpdate].
final class KnowledgeUpdate {
  KnowledgeUpdate._({
    required this.projectRoot,
    required this.id,
    required this.source,
    required this.from,
    required this.to,
    required this.changes,
  });

  final String projectRoot;
  final KnowledgeSourceId id;
  final WayfinderKnowledgeSource source;

  /// The commit `wayfinder.lock` pins; null when it pins none.
  final String? from;

  /// The newest commit of the source's ref.
  final String to;

  /// The documents that differ between [from] and [to]; null when [from] is
  /// unknown or no longer in the repository.
  final KnowledgeChanges? changes;

  /// Whether updating moves the source.
  bool get isNewer => from != to;
}

/// The Markdown documents two commits differ in, sorted by path.
typedef KnowledgeChanges = ({
  List<KnowledgeDocumentChange> added,
  List<KnowledgeDocumentChange> changed,
  List<KnowledgeDocumentChange> removed,
});

/// One document of [KnowledgeChanges]: its path in the source's repository
/// and its title in the new commit, or in the old one when it was removed.
/// [title] is null when the document has none or cannot be read.
typedef KnowledgeDocumentChange = ({String path, String? title});

/// The knowledge a project reads from other repositories: `get`, `restore`
/// and `update` for its `knowledge_sources`, and the edits that add, change
/// and remove one.
///
/// Each operation works on the sources only. It reads no Profile package,
/// keeps every Profile commit in `wayfinder.lock`, and does not need the
/// project's Profiles to be resolved; [WayfinderProfileResolver.resolve]
/// does both together. It uses the resolver's mirrors, its Git runner and
/// its lock on the project, so it throws `resolution-busy` while a `get`
/// or an apply changes the project.
///
/// Git reaches the network only as `allowFetch` allows, asked for the
/// source's [WayfinderProfileSource.locationOf]; null allows every fetch.
final class WayfinderKnowledgeSources {
  const WayfinderKnowledgeSources(this.resolver);

  final WayfinderProfileResolver resolver;

  /// Where each knowledge source of [project] stands on this machine, in id
  /// order. Runs no Git and writes nothing. Empty when the project has no
  /// `wayfinder.json`.
  static Future<List<KnowledgeSourceStatus>> status(String project) async {
    final files = await _ProjectFiles.read(project);
    return KnowledgeCopies.inspect(files.root, files.config, files.lock);
  }

  /// The knowledge bundles of the repository [git] at [ref], or at its
  /// default branch, so a person can choose which ones a project reads.
  /// Relative repositories resolve from [project]. Writes nothing in the
  /// project.
  Future<KnowledgeRepository> inspect(
    String project,
    String git, {
    String? ref,
    ProfileFetchPolicy? allowFetch,
    WayfinderCancellation? cancel,
  }) async {
    if (WayfinderProfileSource.locationProblem(git) case final problem?) {
      throw WayfinderException('config-invalid', 'The repository $problem.');
    }
    final session = SourceSession(
      projectRoot: _rootOf(project),
      cancel: cancel,
      allowFetch: allowFetch,
    );
    final mirrors = mirrorsOf(resolver);
    return _asKnowledge(
      () => mirrors.withSource(
        GitSource(git, ref ?? 'HEAD', noun: 'Knowledge'),
        session,
        (repository, commit, borrowed) async {
          var name = ref;
          if (name == null) {
            final head = await mirrors.git(
              session,
              ['symbolic-ref', '--short', 'HEAD'],
              workingDirectory: repository.path,
              borrowed: borrowed,
            );
            SourceMirrors.check(head, 'read the default branch of $git');
            name = head.text.trim();
          }
          return KnowledgeRepository(
            git: git,
            ref: name,
            commit: commit,
            bundles: List.unmodifiable(
              await _bundlesIn(repository, commit, session, borrowed: borrowed),
            ),
          );
        },
        defaultBranch: ref == null,
      ),
    );
  }

  Future<List<KnowledgeRepositoryBundle>> _bundlesIn(
    Directory repository,
    String commit,
    SourceSession session, {
    required bool borrowed,
  }) async {
    final mirrors = mirrorsOf(resolver);
    Future<bool> has(String path, String type) => mirrors.pathHasType(
      repository,
      commit,
      path,
      type,
      session,
      borrowed: borrowed,
    );
    Future<KnowledgeRepositoryBundle> counted(String path) async => (
      path: path,
      documents: (await mirrors.listPaths(
        repository,
        commit,
        path,
        session,
        borrowed: borrowed,
      )).where(_isListedDocument).length,
    );
    if (await has('wayfinder.json', 'blob')) {
      final file = await mirrors.git(
        session,
        ['show', '$commit:wayfinder.json'],
        workingDirectory: repository.path,
        borrowed: borrowed,
      );
      if (borrowed && file.exitCode != 0) {
        throw const BorrowedObjectUnavailable();
      }
      SourceMirrors.check(file, 'read wayfinder.json of the repository');
      final WayfinderProjectConfig config;
      try {
        config = WayfinderProjectConfig.parse(
          utf8.decode(file.stdout, allowMalformed: true),
        );
      } on WayfinderConfigException catch (error) {
        throw WayfinderException(
          'config-invalid',
          "The repository's own wayfinder.json is not valid: ${error.message}",
        );
      }
      if (config.bundles.isNotEmpty) {
        return [
          for (final bundle in config.bundles)
            if (await has(bundle.path, 'tree')) await counted(bundle.path),
        ];
      }
    }
    return [if (await has('knowledge', 'tree')) await counted('knowledge')];
  }

  /// Points the knowledge source [id] of [project] at [source] in
  /// `wayfinder.json`, adding it, or the file, when it is missing. Pins its
  /// commit in `wayfinder.lock` and writes its copy. A source the lock
  /// already pins at the same repository and ref keeps its commit. Throws
  /// what stops the source before anything is written. A copy that then
  /// cannot be written is the returned status's problem, and [restore]
  /// tries it again.
  Future<KnowledgeSourceStatus> put(
    String project,
    KnowledgeSourceId id,
    WayfinderKnowledgeSource source, {
    ProfileFetchPolicy? allowFetch,
    WayfinderCancellation? cancel,
  }) => _locked(project, (files) async {
    final next = files.edit((editor) => editor.setKnowledgeSource(id, source));
    final session = files.session(cancel, allowFetch);
    final resolved = await _resolveOne(next, id, session);
    if (resolved.status.problem case final problem?) throw problem;
    return _write(files, next, resolved);
  });

  /// Pins a commit for each source of [project] that has none and writes
  /// the copies that are missing or stale. A source that fails keeps its
  /// lock entry and copy, leaves the others, and says why in its
  /// [KnowledgeSourceStatus.problem]. Writes nothing when all are current.
  Future<List<KnowledgeSourceStatus>> get(
    String project, {
    ProfileFetchPolicy? allowFetch,
    WayfinderCancellation? cancel,
  }) => _locked(project, (files) async {
    final resolved = await resolveKnowledgeSources(
      mirrorsOf(resolver),
      files.session(cancel, allowFetch),
      files.config,
      files.lock,
      mode: KnowledgeResolutionMode.get,
    );
    await files.write(files, files.lockWith(resolved));
    return installKnowledgeSources(files.root, resolved);
  });

  /// Writes the copies of [project] that are missing or stale from the
  /// commits `wayfinder.lock` pins, as after a clone, a pull or a checkout.
  /// Never changes `wayfinder.json` or `wayfinder.lock`. Asks to fetch only
  /// a source whose commit is not on this machine. Runs no Git and takes no
  /// lock when every copy is current.
  Future<List<KnowledgeSourceStatus>> restore(
    String project, {
    ProfileFetchPolicy? allowFetch,
    WayfinderCancellation? cancel,
  }) async {
    final files = await _ProjectFiles.read(project);
    final keep = files.config.knowledgeSources.keys.toSet();
    final current = await KnowledgeCopies.inspect(
      files.root,
      files.config,
      files.lock,
    );
    if (current.every((status) => status.problem == null) &&
        (await KnowledgeCopies.prunable(files.root, keep)).isEmpty) {
      if (keep.isNotEmpty) await KnowledgeCopies.ensureIgnored(files.root);
      return current;
    }
    return _locked(
      project,
      (files) async => installKnowledgeSources(
        files.root,
        await resolveKnowledgeSources(
          mirrorsOf(resolver),
          files.session(cancel, allowFetch),
          files.config,
          files.lock,
          mode: KnowledgeResolutionMode.restore,
        ),
      ),
    );
  }

  /// Finds the newest commit of the ref that source [id] of [project]
  /// follows and the documents it changes. Fetches as [allowFetch] allows
  /// and writes nothing in the project.
  Future<KnowledgeUpdate> planUpdate(
    String project,
    KnowledgeSourceId id, {
    ProfileFetchPolicy? allowFetch,
    WayfinderCancellation? cancel,
  }) async {
    final files = await _ProjectFiles.read(project);
    final source = files.source(id);
    final session = files.session(cancel, allowFetch);
    final from = files.lock?.commitOf(id, source);
    final mirrors = mirrorsOf(resolver);
    return _asKnowledge(
      () => mirrors.withSource(_gitSource(source), session, (
        repository,
        to,
        borrowed,
      ) async {
        final after = await _listSource(
          mirrors,
          session,
          repository,
          id,
          source,
          to,
          borrowed: borrowed,
        );
        KnowledgeChanges? changes;
        if (from != null &&
            await mirrors.hasCommit(
              repository,
              from,
              session,
              borrowed: borrowed,
            )) {
          final compared = _compare(
            from == to
                ? after
                : await _listSource(
                    mirrors,
                    session,
                    repository,
                    id,
                    source,
                    from,
                    borrowed: borrowed,
                    allowMissing: true,
                  ),
            after,
          );
          Future<List<KnowledgeDocumentChange>> titled(
            List<GitTreeFile> files,
          ) => _withTitles(
            mirrors,
            session,
            repository,
            id,
            files,
            borrowed: borrowed,
          );
          changes = (
            added: await titled(compared.added),
            changed: await titled(compared.changed),
            removed: await titled(compared.removed),
          );
        }
        return KnowledgeUpdate._(
          projectRoot: files.root,
          id: id,
          source: source,
          from: from,
          to: to,
          changes: changes,
        );
      }),
    );
  }

  /// Moves the source to the commit [update] found: pins it in
  /// `wayfinder.lock` and writes its copy, without fetching. Throws
  /// `resolution-stale` when the project names or pins the source
  /// differently since [planUpdate].
  Future<KnowledgeSourceStatus> update(
    KnowledgeUpdate update, {
    WayfinderCancellation? cancel,
  }) => _locked(update.projectRoot, (files) async {
    final source = files.config.knowledgeSources[update.id];
    if (source == null ||
        jsonEncode(source.toJson()) != jsonEncode(update.source.toJson()) ||
        files.lock?.commitOf(update.id, source) != update.from) {
      throw WayfinderException(
        'resolution-stale',
        'Knowledge source ${update.id} changed after its update was planned.',
      );
    }
    final resolved = await _resolveOne(
      files,
      update.id,
      SourceSession(projectRoot: files.root, cancel: cancel, offline: true),
      commit: update.to,
    );
    if (resolved.status.problem case final problem?) throw problem;
    return _write(files, files, resolved);
  });

  /// Removes the source [id] from `wayfinder.json`, `wayfinder.lock` and
  /// the project's copies. When it was all that `wayfinder.json` named,
  /// both files go too, because a project without Profiles and sources needs
  /// neither. Runs no Git.
  Future<void> remove(String project, KnowledgeSourceId id) =>
      _locked(project, (files) async {
        files.source(id);
        final next = files.edit((editor) => editor.removeKnowledgeSource(id));
        await files.write(next, next.lockWith(await _pinned(next)));
        await KnowledgeCopies.prune(
          files.root,
          next.config.knowledgeSources.keys.toSet(),
        );
      });

  /// The other sources stay as the lock and their copies have them.
  Future<List<KnowledgeResolution>> _pinned(_ProjectFiles files) async => [
    for (final status in await KnowledgeCopies.inspect(
      files.root,
      files.config,
      files.lock,
    ))
      KnowledgeResolution(status),
  ];

  Future<KnowledgeResolution> _resolveOne(
    _ProjectFiles files,
    KnowledgeSourceId id,
    SourceSession session, {
    String? commit,
  }) async {
    final source = files.config.knowledgeSources[id]!;
    return _resolve(
      mirrorsOf(resolver),
      session,
      id,
      source,
      pinned: files.lock?.commitOf(id, source),
      commit: commit ?? files.lock?.commitOf(id, source),
    );
  }

  Future<KnowledgeSourceStatus> _write(
    _ProjectFiles files,
    _ProjectFiles next,
    KnowledgeResolution resolved,
  ) async {
    final id = resolved.status.id;
    await files.write(
      next,
      next.lockWith([
        for (final other in await _pinned(next))
          other.status.id == id ? resolved : other,
      ]),
    );
    final [status] = await installKnowledgeSources(files.root, [
      resolved,
    ], keep: next.config.knowledgeSources.keys.toSet());
    return status;
  }

  Future<T> _locked<T>(
    String project,
    Future<T> Function(_ProjectFiles files) action,
  ) => withProjectLock(
    resolver,
    _rootOf(project),
    () async => action(await _ProjectFiles.read(project)),
  );
}

String _rootOf(String project) => p.normalize(Directory(project).absolute.path);

GitSource _gitSource(WayfinderKnowledgeSource source) =>
    GitSource(source.git, source.ref, noun: 'Knowledge');

/// Runs [action] and gives what the shared mirrors report as a Profile
/// failure the code of a knowledge source.
Future<T> _asKnowledge<T>(Future<T> Function() action) async {
  try {
    return await action();
  } on WayfinderProfileResolutionException catch (error) {
    throw WayfinderException(
      error.remedy == null
          ? 'knowledge-source-unresolved'
          : 'knowledge-commit-unavailable',
      error.message,
    );
  }
}

/// How far [resolveKnowledgeSources] goes for each source.
enum KnowledgeResolutionMode {
  /// Keep the locked commit, and resolve the ref of a source without one.
  get,

  /// Keep the locked commit, and leave a source without one.
  restore,

  /// Resolve every ref again.
  upgrade,
}

/// What an operation found for one source: its [status] once
/// [installKnowledgeSources] ran, and the [files] of the copy it writes,
/// null when it writes none.
final class KnowledgeResolution {
  const KnowledgeResolution(this.status, [this.files]);

  final KnowledgeSourceStatus status;
  final List<InstalledFile>? files;
}

/// The lock's `knowledge_sources` for [resolved].
Map<KnowledgeSourceId, LockedKnowledgeSource> pinnedKnowledgeSources(
  List<KnowledgeResolution> resolved,
) => {
  for (final KnowledgeResolution(:status) in resolved)
    if (status.commit case final commit?)
      status.id: LockedKnowledgeSource(
        git: status.source.git,
        requestedRef: status.source.ref,
        commit: commit,
      ),
};

/// Resolves each knowledge source of [config] and reads the files of every
/// copy that is missing or stale. Writes nothing in the project. A source
/// that fails keeps the commit [lock] pins and carries its problem; only
/// cancelling stops the others.
Future<List<KnowledgeResolution>> resolveKnowledgeSources(
  SourceMirrors mirrors,
  SourceSession session,
  WayfinderProjectConfig config,
  ProfileLock? lock, {
  required KnowledgeResolutionMode mode,
}) async => [
  for (final status in await KnowledgeCopies.inspect(
    session.projectRoot,
    config,
    lock,
  ))
    if (mode != KnowledgeResolutionMode.upgrade && status.problem == null ||
        mode == KnowledgeResolutionMode.restore && status.commit == null)
      KnowledgeResolution(status)
    else
      await _resolve(
        mirrors,
        session,
        status.id,
        status.source,
        pinned: status.commit,
        commit: mode == KnowledgeResolutionMode.upgrade ? null : status.commit,
      ),
];

/// Reads [source] at [commit], or at the commit its ref names now. The
/// result keeps [pinned] when that fails.
Future<KnowledgeResolution> _resolve(
  SourceMirrors mirrors,
  SourceSession session,
  KnowledgeSourceId id,
  WayfinderKnowledgeSource source, {
  required String? pinned,
  required String? commit,
}) async {
  final root = session.projectRoot;
  try {
    if (await KnowledgeCopies.refusal(root, id) case final refusal?) {
      throw refusal;
    }
    return await _asKnowledge(
      () => mirrors.withSource(_gitSource(source), session, (
        repository,
        at,
        borrowed,
      ) async {
        if (await KnowledgeCopies.outdated(root, id, source, at) == null) {
          return KnowledgeResolution(
            KnowledgeSourceStatus(id: id, source: source, commit: at),
          );
        }
        final files = await _listSource(
          mirrors,
          session,
          repository,
          id,
          source,
          at,
          borrowed: borrowed,
        );
        final bytes = await mirrors.readFiles(
          repository,
          files,
          session,
          borrowed: borrowed,
          origin: 'Knowledge source $id',
        );
        return KnowledgeResolution(
          KnowledgeSourceStatus(
            id: id,
            source: source,
            commit: at,
            written: true,
          ),
          [
            for (final (index, file) in files.indexed)
              (
                path: file.path,
                bytes: bytes[index],
                executable: file.executable,
              ),
          ],
        );
      }, commit: commit),
    );
  } on WayfinderException catch (error) {
    if (error.code == 'cancelled') rethrow;
    return KnowledgeResolution(
      KnowledgeSourceStatus(
        id: id,
        source: source,
        commit: pinned,
        problem: error,
      ),
    );
  }
}

/// Writes the copies [resolved] holds files for, and deletes the copies of
/// sources not in [keep], by default those of [resolved]. A copy that
/// cannot be written leaves the others.
Future<List<KnowledgeSourceStatus>> installKnowledgeSources(
  String projectRoot,
  List<KnowledgeResolution> resolved, {
  Set<KnowledgeSourceId>? keep,
}) async {
  final statuses = <KnowledgeSourceStatus>[];
  for (final KnowledgeResolution(:status, :files) in resolved) {
    if (files == null) {
      statuses.add(status);
      continue;
    }
    WayfinderException? problem;
    try {
      await KnowledgeCopies.install(
        projectRoot,
        status.id,
        status.source,
        status.commit!,
        files,
      );
    } on WayfinderException catch (error) {
      problem = error;
    } on FileSystemException catch (error) {
      problem = WayfinderException(
        'knowledge-copy-failed',
        'The copy of knowledge source ${status.id} could not be written: '
            '${error.message}'
            '${error.osError == null ? '' : ': ${error.osError!.message}'}.',
      );
    }
    statuses.add(
      problem == null
          ? status
          : KnowledgeSourceStatus(
              id: status.id,
              source: status.source,
              commit: status.commit,
              problem: problem,
            ),
    );
  }
  final kept =
      keep ?? {for (final KnowledgeResolution(:status) in resolved) status.id};
  if (kept.isNotEmpty) await KnowledgeCopies.ensureIgnored(projectRoot);
  await KnowledgeCopies.prune(projectRoot, kept);
  return statuses;
}

/// The files of [source]'s bundles at [commit], by their paths in the
/// repository. Throws `knowledge-source-too-large` above the limits. With
/// [allowMissing], a bundle the commit does not have adds no files.
Future<List<GitTreeFile>> _listSource(
  SourceMirrors mirrors,
  SourceSession session,
  Directory repository,
  KnowledgeSourceId id,
  WayfinderKnowledgeSource source,
  String commit, {
  required bool borrowed,
  bool allowMissing = false,
}) async {
  if (!KnowledgeCopies.markerFits(id, source, commit)) {
    throw WayfinderException(
      'knowledge-source-too-large',
      'Knowledge source $id names too many bundles for the '
          '${KnowledgeCopies.marker} marker of its copy, which wayfinder '
          'reads up to 64 KiB.',
    );
  }
  final files = <GitTreeFile>[];
  for (final bundle in source.bundles) {
    if (allowMissing &&
        !await mirrors.pathHasType(
          repository,
          commit,
          bundle,
          'tree',
          session,
          borrowed: borrowed,
        )) {
      continue;
    }
    for (final file in await mirrors.listFiles(
      repository,
      commit,
      bundle,
      session,
      borrowed: borrowed,
      origin: 'Knowledge bundle $bundle at ${source.git} ($commit)',
      container: 'bundle',
    )) {
      files.add((
        path: p.posix.join(bundle, file.path),
        object: file.object,
        size: file.size,
        executable: file.executable,
      ));
    }
  }
  final bytes = files.fold(0, (sum, file) => sum + file.size);
  if (files.length > knowledgeSourceMaxFiles ||
      bytes > knowledgeSourceMaxBytes) {
    throw WayfinderException(
      'knowledge-source-too-large',
      'Knowledge source $id holds ${files.length} files with '
          '${(bytes / (1024 * 1024)).ceil()} MiB in its bundles; wayfinder '
          'copies at most $knowledgeSourceMaxFiles files and '
          '${knowledgeSourceMaxBytes ~/ (1024 * 1024)} MiB.',
    );
  }
  return files;
}

/// Whether a reader lists the file [path] of a bundle as a document.
bool _isListedDocument(String path) =>
    classifyBundleFile(path) == BundleFileKind.concept &&
    !path.split('/').any((segment) => segment.startsWith('.'));

/// The Markdown documents that differ between two listings of a source: the
/// added and changed ones as [after] has them, the removed ones as [before]
/// had them.
({
  List<GitTreeFile> added,
  List<GitTreeFile> changed,
  List<GitTreeFile> removed,
})
_compare(List<GitTreeFile> before, List<GitTreeFile> after) {
  Map<String, GitTreeFile> documents(List<GitTreeFile> files) => {
    for (final file in files.sortedBy((file) => file.path))
      if (classifyBundleFile(file.path) != BundleFileKind.asset)
        file.path: file,
  };
  final old = documents(before);
  final now = documents(after);
  return (
    added: [
      for (final file in now.values)
        if (!old.containsKey(file.path)) file,
    ],
    changed: [
      for (final file in now.values)
        if (old[file.path] case final previous?
            when previous.object != file.object)
          file,
    ],
    removed: [
      for (final file in old.values)
        if (!now.containsKey(file.path)) file,
    ],
  );
}

/// [files] by path, each with the title its content has. A title only helps
/// a person to recognize a document, so content that Git cannot give leaves
/// it out and does not stop the plan.
Future<List<KnowledgeDocumentChange>> _withTitles(
  SourceMirrors mirrors,
  SourceSession session,
  Directory repository,
  KnowledgeSourceId id,
  List<GitTreeFile> files, {
  required bool borrowed,
}) async {
  List<Uint8List>? contents;
  try {
    contents = await mirrors.readFiles(
      repository,
      files,
      session,
      borrowed: borrowed,
      origin: 'Knowledge source $id',
    );
  } on BorrowedObjectUnavailable {
    contents = null;
  } on WayfinderProfileResolutionException {
    contents = null;
  }
  return [
    for (final (index, file) in files.indexed)
      (
        path: file.path,
        title: contents == null ? null : _titleOf(contents[index]),
      ),
  ];
}

String? _titleOf(Uint8List content) {
  try {
    final title = OkfDocument.parse(utf8.decode(content)).title?.trim();
    return title == null || title.isEmpty ? null : title;
  } on FormatException {
    return null;
  }
}

/// `wayfinder.json` and `wayfinder.lock` of one project as one read found
/// them, or as an edit would leave them.
final class _ProjectFiles {
  _ProjectFiles._(this.root, this._text, this._lockBytes)
    : config = _text == null ? _noConfig : _parse(_text),
      lock = parseProfileLock(_lockBytes);

  static Future<_ProjectFiles> read(String project) async {
    final root = _rootOf(project);
    Future<List<int>?> bytes(String name) async {
      try {
        return await File(p.join(root, name)).readAsBytes();
      } on PathNotFoundException {
        return null;
      } on FileSystemException catch (error) {
        throw WayfinderException(
          'config-invalid',
          'Cannot read ${p.join(root, name)}: ${error.message}.',
        );
      }
    }

    final config = await bytes('wayfinder.json');
    try {
      return _ProjectFiles._(
        root,
        config == null ? null : utf8.decode(config),
        await bytes('wayfinder.lock'),
      );
    } on FormatException {
      throw WayfinderException(
        'config-invalid',
        '${p.join(root, 'wayfinder.json')} is not UTF-8 text.',
      );
    }
  }

  static const _noConfig = WayfinderProjectConfig(
    version: 1,
    profiles: {},
    bundles: [],
  );

  static WayfinderProjectConfig _parse(String text) {
    try {
      return WayfinderProjectConfig.parse(text);
    } on WayfinderConfigException catch (error) {
      throw WayfinderException('config-invalid', error.message);
    }
  }

  final String root;

  /// Null without a `wayfinder.json`.
  final String? _text;
  final List<int>? _lockBytes;
  final WayfinderProjectConfig config;
  final ProfileLock? lock;

  WayfinderKnowledgeSource source(KnowledgeSourceId id) =>
      config.knowledgeSources[id] ??
      (throw WayfinderException(
        'knowledge-source-unknown',
        'wayfinder.json names no knowledge source $id.',
      ));

  SourceSession session(
    WayfinderCancellation? cancel,
    ProfileFetchPolicy? allowFetch,
  ) => SourceSession(projectRoot: root, cancel: cancel, allowFetch: allowFetch);

  /// These files after [change] to `wayfinder.json`, which keeps every
  /// other byte of it. A file left with neither Profiles nor sources goes,
  /// and the lock with it.
  _ProjectFiles edit(void Function(WayfinderConfigEditor editor) change) {
    final WayfinderConfigEditor editor;
    try {
      editor = _text == null
          ? WayfinderConfigEditor.empty()
          : WayfinderConfigEditor.parse(_text);
      change(editor);
    } on WayfinderConfigException catch (error) {
      throw WayfinderException('config-invalid', error.message);
    }
    final json = editor.toJson();
    final empty =
        !json.containsKey('profiles') && !json.containsKey('knowledge_sources');
    return _ProjectFiles._(
      root,
      empty ? null : editor.encode(minimal: true),
      empty ? null : _lockBytes,
    );
  }

  /// The lock's bytes with the commits of [resolved] and every Profile
  /// package it already pins. It gets this configuration's hash when it
  /// pins what the configured Profiles need; otherwise they still wait for
  /// a resolution, and the lock keeps saying so. A lock whose last pin was a
  /// source goes with it. Without `wayfinder.json` the lock stays as it is.
  List<int>? lockWith(List<KnowledgeResolution> resolved) {
    final text = _text;
    if (text == null) return _lockBytes;
    ProfileLock locked(String sha) => ProfileLock(
      configurationSha256: sha,
      packages: config.profiles.isEmpty ? const {} : lock?.packages ?? const {},
      knowledgeSources: pinnedKnowledgeSources(resolved),
    );
    final current = locked(
      WayfinderProfileResolver.canonicalConfigurationSha256(text),
    );
    final next = lock == null || pinsProfilesOf(text, current)
        ? current
        : locked(lock!.configurationSha256);
    if (next.packages.isNotEmpty || next.knowledgeSources.isNotEmpty) {
      return utf8.encode(profileLockText(next));
    }
    return lock?.knowledgeSources.isNotEmpty ?? false ? null : _lockBytes;
  }

  /// Replaces these files with [next]'s `wayfinder.json` and [lock], where
  /// they differ.
  Future<void> write(_ProjectFiles next, List<int>? lock) =>
      replaceProjectFiles([
        (
          file: File(p.join(root, 'wayfinder.json')),
          from: _text == null ? null : utf8.encode(_text),
          to: next._text == null ? null : utf8.encode(next._text),
        ),
        (
          file: File(p.join(root, 'wayfinder.lock')),
          from: _lockBytes,
          to: lock,
        ),
      ]);
}
