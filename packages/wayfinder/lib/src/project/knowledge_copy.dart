import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:path/path.dart' as p;

import '../wayfinder_config.dart';
import 'exception.dart';
import 'owned_directory.dart';
import 'profile_resolver.dart' show ProfileLock;

/// Where one knowledge source of a project stands on this machine.
final class KnowledgeSourceStatus {
  const KnowledgeSourceStatus({
    required this.id,
    required this.source,
    required this.commit,
    this.written = false,
    this.problem,
  });

  final KnowledgeSourceId id;

  /// The source as `wayfinder.json` names it.
  final WayfinderKnowledgeSource source;

  /// The commit `wayfinder.lock` pins for [source]; null when it pins none.
  final String? commit;

  /// Whether the operation that returned this wrote the copy.
  final bool written;

  /// Why the project cannot read the source; null when it can. The
  /// [WayfinderException.code] is stable:
  ///
  /// - `knowledge-source-unlocked`: the lock pins no commit for it yet;
  /// - `knowledge-copy-missing`: the project holds no copy of it;
  /// - `knowledge-copy-stale`: the copy holds another commit or other
  ///   bundles than the lock and `wayfinder.json` name;
  /// - `knowledge-copy-unowned`: something Wayfinder did not write is where
  ///   the copy goes, and Wayfinder does not replace it;
  /// - any other code is what stopped an operation, such as `fetch-required`,
  ///   `knowledge-source-unresolved` or `knowledge-source-too-large`.
  final WayfinderException? problem;

  /// The project-relative paths of the source's copied bundles; empty when
  /// it has a [problem].
  List<String> get bundles => problem == null
      ? [for (final path in source.bundles) KnowledgeCopies.pathOf(id, path)]
      : const [];

  Map<String, Object?> toJson() => {
    'id': id.value,
    'git': source.git,
    'ref': source.ref,
    'commit': commit,
    'bundles': bundles,
    'written': written,
    'problem': switch (problem) {
      null => null,
      final problem => {'code': problem.code, 'message': problem.message},
    },
  };
}

/// The copies of knowledge sources inside a project, one directory per
/// source, which Git ignores. Only a directory holding [marker] for the id
/// its name claims is ever replaced or removed.
abstract final class KnowledgeCopies {
  /// Project-relative.
  static const directory = '.wayfinder/knowledge';

  /// Inside each source's directory: the repository, commit and bundles it
  /// holds.
  static const marker = '.wayfinder-knowledge';

  /// What [directory]'s own `.gitignore` holds. `*` would also ignore the
  /// files inside a copy, and a search tool pointed at one that honors
  /// `.gitignore` would find nothing. These two patterns ignore the
  /// directories and this file, and leave their content searchable.
  static const ignore = '/*/\n/.gitignore\n';

  /// The project-relative path of the bundle [path] of source [id].
  static String pathOf(KnowledgeSourceId id, String path) =>
      p.posix.join(directory, id.value, path);

  /// Each knowledge source of [config] as [lock] and its copy have it, in
  /// id order. Reads only markers and directory entries.
  static Future<List<KnowledgeSourceStatus>> inspect(
    String projectRoot,
    WayfinderProjectConfig config,
    ProfileLock? lock,
  ) async => [
    for (final id in config.knowledgeSources.keys.sortedBy((id) => id.value))
      await _inspect(
        projectRoot,
        id,
        config.knowledgeSources[id]!,
        lock?.commitOf(id, config.knowledgeSources[id]!),
      ),
  ];

  static Future<KnowledgeSourceStatus> _inspect(
    String projectRoot,
    KnowledgeSourceId id,
    WayfinderKnowledgeSource source,
    String? commit,
  ) async => KnowledgeSourceStatus(
    id: id,
    source: source,
    commit: commit,
    problem:
        await refusal(projectRoot, id) ??
        (commit == null
            ? WayfinderException(
                'knowledge-source-unlocked',
                'wayfinder.lock pins no commit of knowledge source $id for '
                    '${source.git} at ${source.ref}.',
              )
            : await outdated(projectRoot, id, source, commit)),
  );

  /// Why Wayfinder may not write the copy of [id], or null.
  static Future<WayfinderException?> refusal(
    String projectRoot,
    KnowledgeSourceId id,
  ) async {
    final path = p.posix.join(directory, id.value);
    final root = await _root(projectRoot);
    if (root == null) {
      return WayfinderException(
        'knowledge-copy-unowned',
        '$directory passes through a symbolic link or a file, so wayfinder '
            'does not keep knowledge source $id there.',
      );
    }
    if (await _ignoreIsDirectory(root)) {
      return WayfinderException(
        'knowledge-copy-unowned',
        '$directory/.gitignore is a directory, so wayfinder cannot keep '
            'the copy of knowledge source $id out of Git.',
      );
    }
    final target = Directory(p.join(root, id.value));
    if (await FileSystemEntity.type(target.path, followLinks: false) ==
            FileSystemEntityType.notFound ||
        await _owner(target) == id.value) {
      return null;
    }
    return WayfinderException(
      'knowledge-copy-unowned',
      '$path already exists without a $marker marker, so wayfinder does not '
          'replace it.',
    );
  }

  /// Why the copy of [id] does not hold [commit] and the bundles of
  /// [source], or null when it does.
  static Future<WayfinderException?> outdated(
    String projectRoot,
    KnowledgeSourceId id,
    WayfinderKnowledgeSource source,
    String commit,
  ) async {
    final target = p.join(projectRoot, directory, id.value);
    final text = await readOwnedMarker(File(p.join(target, marker)));
    if (text == null) {
      return WayfinderException(
        'knowledge-copy-missing',
        'The project holds no copy of knowledge source $id.',
      );
    }
    if (const DeepCollectionEquality().equals(
          text,
          _markerJson(id, source, commit),
        ) &&
        await _hasBundles(target, source)) {
      return null;
    }
    return WayfinderException(
      'knowledge-copy-stale',
      'The copy of knowledge source $id does not hold the commit and bundles '
          'that wayfinder.lock and wayfinder.json name.',
    );
  }

  static Future<bool> _hasBundles(
    String target,
    WayfinderKnowledgeSource source,
  ) async {
    for (final path in source.bundles) {
      if (await FileSystemEntity.type(
            p.join(target, path),
            followLinks: false,
          ) !=
          FileSystemEntityType.directory) {
        return false;
      }
    }
    return true;
  }

  static Map<String, Object?> _markerJson(
    KnowledgeSourceId id,
    WayfinderKnowledgeSource source,
    String commit,
  ) => {
    'id': id.value,
    'git': source.git,
    'commit': commit,
    'bundles': source.bundles.sorted((left, right) => left.compareTo(right)),
  };

  static String _markerText(
    KnowledgeSourceId id,
    WayfinderKnowledgeSource source,
    String commit,
  ) =>
      '${const JsonEncoder.withIndent('  ').convert(_markerJson(id, source, commit))}\n';

  /// Whether the marker of this copy is short enough to be read back. A
  /// longer one would make the installed copy look like someone else's.
  static bool markerFits(
    KnowledgeSourceId id,
    WayfinderKnowledgeSource source,
    String commit,
  ) =>
      utf8.encode(_markerText(id, source, commit)).length <=
      ownedMarkerMaxBytes;

  /// The real path of [directory], or null when a link or a file is in its
  /// way, where a write would leave the project.
  static Future<String?> _root(String projectRoot) async {
    final expected = p.joinAll([
      await Directory(projectRoot).resolveSymbolicLinks(),
      ...p.posix.split(directory),
    ]);
    return await realPathOf(expected, directory: true) == expected
        ? expected
        : null;
  }

  /// The id that the marker of [target] records; null without one.
  static Future<String?> _owner(Directory target) async =>
      await FileSystemEntity.type(target.path, followLinks: false) ==
          FileSystemEntityType.directory
      ? switch (await readOwnedMarker(File(p.join(target.path, marker)))) {
          {'id': final String id} => id,
          _ => null,
        }
      : null;

  /// Replaces the copy of [id] with [files], by their paths in the source's
  /// repository. Throws `knowledge-copy-unowned` when [refusal] would.
  static Future<void> install(
    String projectRoot,
    KnowledgeSourceId id,
    WayfinderKnowledgeSource source,
    String commit,
    List<InstalledFile> files,
  ) async {
    Future<void> check() async {
      if (await refusal(projectRoot, id) case final problem?) throw problem;
    }

    await check();
    final root = (await _root(projectRoot))!;
    await Directory(root).create(recursive: true);
    // Before the copy, so Git never lists one as untracked.
    await ensureIgnored(projectRoot);
    final target = Directory(p.join(root, id.value));
    await StagedDirectory(target, files).install(
      marker: (name: marker, text: _markerText(id, source, commit)),
      checkTarget: () async {
        await check();
        return target.exists();
      },
    );
  }

  /// Writes [ignore] in [directory] when that exists and holds other text.
  /// Leaves a directory of that name, which [refusal] reports.
  static Future<void> ensureIgnored(String projectRoot) async {
    final root = await _root(projectRoot);
    if (root == null || !await Directory(root).exists()) return;
    final file = File(p.join(root, '.gitignore'));
    if (await _ignoreIsDirectory(root)) return;
    if (await isRegularFile(file.path) && await _reads(file, ignore)) return;
    await replaceFile(file, utf8.encode(ignore));
  }

  static Future<bool> _ignoreIsDirectory(String root) async =>
      await FileSystemEntity.type(
        p.join(root, '.gitignore'),
        followLinks: false,
      ) ==
      FileSystemEntityType.directory;

  static Future<bool> _reads(File file, String text) async {
    final (:bytes, more: _) = await readFilePrefix(file, text.length);
    return const ListEquality<int>().equals(bytes, utf8.encode(text));
  }

  /// The project-relative directories [prune] would delete and report.
  static Future<List<String>> prunable(
    String projectRoot,
    Set<KnowledgeSourceId> keep,
  ) async => [
    for (final (:entry, :reported) in await _prunable(projectRoot, keep))
      if (reported) p.posix.join(directory, p.basename(entry.path)),
  ];

  /// Deletes the marked copy of every source not in [keep], and what an
  /// interrupted [install] left. Deletes [directory] with the last copy.
  /// Returns the deleted copies.
  static Future<List<String>> prune(
    String projectRoot,
    Set<KnowledgeSourceId> keep,
  ) async {
    final removed = <String>[];
    for (final (:entry, :reported) in await _prunable(projectRoot, keep)) {
      await entry.delete(recursive: true);
      if (reported) {
        removed.add(p.posix.join(directory, p.basename(entry.path)));
      }
    }
    if (removed.isEmpty || keep.isNotEmpty) return removed;
    final root = Directory(p.join(projectRoot, directory));
    final left = await root.list(followLinks: false).toList();
    if (left.every((entry) => p.basename(entry.path) == '.gitignore')) {
      await root.delete(recursive: true);
    }
    return removed;
  }

  static Future<List<({Directory entry, bool reported})>> _prunable(
    String projectRoot,
    Set<KnowledgeSourceId> keep,
  ) async {
    final root = await _root(projectRoot);
    if (root == null || !await Directory(root).exists()) return const [];
    final entries = await Directory(root).list(followLinks: false).toList();
    entries.sort((left, right) => left.path.compareTo(right.path));
    return [
      for (final entry in entries)
        if (entry is Directory)
          if (StagedDirectory.interrupted(p.basename(entry.path)) case final id?
              when await _owner(entry) == id)
            (entry: entry, reported: false)
          else if (!keep.any((id) => id.value == p.basename(entry.path)) &&
              await _owner(entry) == p.basename(entry.path))
            (entry: entry, reported: true),
    ];
  }
}
