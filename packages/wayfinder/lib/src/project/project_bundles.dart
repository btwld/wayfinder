import 'dart:io';

import 'package:path/path.dart' as p;

import '../wayfinder_config.dart';
import 'bundle_roots.dart';
import 'exception.dart';
import 'knowledge_copy.dart';
import 'knowledge_sources.dart';

/// A configured bundle: its folder [name], its project-relative [path], which
/// prefixes citations, and its canonical [root]. The name of a bundle that
/// belongs to a knowledge [source] starts with the source's id, as in
/// `handbook/product`, so it never takes the name of an own bundle.
final class ProjectBundle {
  const ProjectBundle(this.name, this.path, this.root, {this.source});

  final String name;
  final String path;
  final String root;

  /// The knowledge source whose copy holds the bundle; null for a bundle of
  /// the project's own.
  final KnowledgeSourceId? source;

  Map<String, String> toJson() => {
    'name': name,
    'path': path,
    'source': ?source?.value,
  };
}

/// A project and the bundles it configures. Discovery reads existing
/// Profile application paths and the copies of knowledge sources; it never
/// fetches either.
final class WayfinderProject {
  const WayfinderProject._(
    this.root,
    this.config,
    this.bundles,
    this.knowledgeSources,
  );

  /// The canonical directory holding `wayfinder.json`, or, when there is
  /// none, the one holding the conventional `knowledge/` directory.
  final String root;

  /// The project's `wayfinder.json`; null for a project without one.
  final File? config;

  /// Every bundle the project reads, in path order, one per canonical root:
  /// its own and those of each knowledge source whose copy is current.
  final List<ProjectBundle> bundles;

  /// Where each knowledge source stands, in id order. One with a problem
  /// has no bundle in [bundles] and says why.
  final List<KnowledgeSourceStatus> knowledgeSources;

  /// The [bundles] that belong to the project. Its Profiles apply to these
  /// only: the repository of a knowledge source validates its own.
  List<ProjectBundle> get ownBundles => [
    for (final bundle in bundles)
      if (bundle.source == null) bundle,
  ];

  /// Finds a project's bundles from [from].
  ///
  /// With [searchAncestors] false, the default, [from] is the project root,
  /// as a host knows the workspace or worktree it opens, and discovery reads
  /// nothing above it, not even to find a Git boundary: the bundles are the
  /// `applies_to` paths of its own `wayfinder.json`, or, without one or when
  /// it names no Profile, its `knowledge/` directory.
  ///
  /// With [searchAncestors] true, as the `wayfinder` command searches from
  /// its working directory, discovery finds the nearest `wayfinder.json` at
  /// or above [from] and its `applies_to` paths, or the `knowledge/`
  /// directory beside it when it names no Profile. Without one, the nearest
  /// `knowledge/` directory below the Git repository boundary is the
  /// project's one bundle.
  ///
  /// Either way, the bundles of the project's knowledge sources come from
  /// their copies, and [knowledgeSources] says which copies are missing.
  ///
  /// [bundleName] keeps only the bundle whose folder has that name. A
  /// [from] that does not exist or cannot be read is `bundles-missing`.
  static Future<WayfinderProject> discover(
    Directory from, {
    String? bundleName,
    bool searchAncestors = false,
  }) async {
    if (bundleName != null && bundleName.trim().isEmpty) {
      throw const WayfinderException(
        'bundle-name-invalid',
        '--bundle must be a nonblank bundle name.',
      );
    }
    final Directory start;
    try {
      start = Directory(await from.resolveSymbolicLinks());
    } on FileSystemException catch (error) {
      throw WayfinderException(
        'bundles-missing',
        'No project bundles found in ${from.path}: it does not exist or '
            'cannot be read (${error.osError?.message ?? error.message}).',
      );
    }
    final (directory, config, own) = searchAncestors
        ? await _nearest(start)
        : await _atRoot(start);
    final sources = config == null
        ? const <KnowledgeSourceStatus>[]
        : await WayfinderKnowledgeSources.status(directory.path);
    final found = [
      for (final path in own)
        (name: p.basename(path), path: path, source: null),
      for (final source in sources)
        for (final path in source.bundles)
          (
            name: '${source.id}/${p.basename(path)}',
            path: path,
            source: source.id,
          ),
    ]..sort((left, right) => left.path.compareTo(right.path));
    if (found.isEmpty) {
      throw WayfinderException(
        'bundles-missing',
        [
          'No project bundles found in ${directory.path}: its wayfinder.json '
              'names no Profile and there is no knowledge/ directory.',
          for (final source in sources) source.problem!.message,
        ].join(' '),
      );
    }
    final selected = found
        .where((bundle) => bundleName == null || bundle.name == bundleName)
        .toList();
    if (selected.isEmpty) {
      throw WayfinderException(
        'bundle-unknown',
        'Unknown bundle "$bundleName". Available: '
            '${found.map((bundle) => bundle.name).join(', ')}.',
      );
    }
    if (bundleName != null && selected.length > 1) {
      throw WayfinderException(
        'bundle-ambiguous',
        'Bundle name "$bundleName" is ambiguous: '
            '${selected.map((bundle) => bundle.path).join(', ')}. '
            'Pass an explicit bundle path.',
      );
    }
    final roots = await resolveConfiguredBundleRoots(
      directory.path,
      found.map((bundle) => bundle.path),
      selected: selected.map((bundle) => bundle.path),
    );
    return WayfinderProject._(
      directory.path,
      config,
      List.unmodifiable([
        for (final (:name, :path, :source) in selected)
          ProjectBundle(name, path, roots[path]!, source: source),
      ]),
      List.unmodifiable(sources),
    );
  }

  /// The bundles [root] itself configures, reading nothing above it.
  static Future<(Directory, File?, List<String>)> _atRoot(
    Directory root,
  ) async {
    final candidate = File(p.join(root.path, 'wayfinder.json'));
    if (await candidate.exists()) {
      return (root, candidate, await _configuredPaths(candidate));
    }
    if (await Directory(p.join(root.path, 'knowledge')).exists()) {
      return (root, null, ['knowledge']);
    }
    throw WayfinderException(
      'bundles-missing',
      'No project bundles found in ${root.path}: it holds neither '
          'wayfinder.json nor a knowledge/ directory.',
    );
  }

  /// The nearest configured project at or above [from], or the nearest
  /// `knowledge/` directory below the Git repository boundary.
  static Future<(Directory, File?, List<String>)> _nearest(
    Directory from,
  ) async {
    var directory = from;
    Directory? legacyProject;
    while (true) {
      final candidate = File(p.join(directory.path, 'wayfinder.json'));
      if (await candidate.exists()) {
        return (directory, candidate, await _configuredPaths(candidate));
      }
      if (await Directory(p.join(directory.path, 'knowledge')).exists()) {
        legacyProject ??= directory;
      }
      if (await FileSystemEntity.type(p.join(directory.path, '.git')) !=
              FileSystemEntityType.notFound ||
          directory.parent.path == directory.path) {
        if (legacyProject != null) return (legacyProject, null, ['knowledge']);
        throw const WayfinderException(
          'bundles-missing',
          'No project bundles found. Configure wayfinder.json, create '
              'knowledge/, or pass an explicit bundle path.',
        );
      }
      directory = directory.parent;
    }
  }

  /// The project's own bundles by [config]: its `applies_to` paths, or the
  /// conventional `knowledge/` directory beside a file that only names
  /// knowledge sources.
  static Future<List<String>> _configuredPaths(File config) async {
    final List<String> paths;
    try {
      paths = [
        for (final bundle in WayfinderProjectConfig.parse(
          await config.readAsString(),
        ).bundles)
          bundle.path,
      ];
    } on WayfinderConfigException catch (error) {
      throw WayfinderException('config-invalid', error.message);
    } on FileSystemException catch (error) {
      throw WayfinderException(
        'config-invalid',
        'Cannot read ${config.path}: ${error.message}.',
      );
    }
    if (paths.isNotEmpty) return paths;
    final conventional = Directory(p.join(config.parent.path, 'knowledge'));
    return [if (await conventional.exists()) 'knowledge'];
  }
}

/// The citation prefix of an explicitly selected bundle [bundleRoot] when
/// launched from [workingDirectory]: its path relative to the enclosing
/// project, or to [workingDirectory], with a trailing `/`; empty when the
/// bundle is outside both.
Future<String> explicitBundlePrefix(
  Directory workingDirectory,
  String bundleRoot,
) async {
  final workingRoot = await workingDirectory.exists()
      ? await workingDirectory.resolveSymbolicLinks()
      : p.normalize(workingDirectory.absolute.path);
  final rawBundle = p.isAbsolute(bundleRoot)
      ? bundleRoot
      : p.join(workingRoot, bundleRoot);
  final bundleDir = Directory(rawBundle);
  final resolvedBundle = await bundleDir.exists()
      ? await bundleDir.resolveSymbolicLinks()
      : p.normalize(bundleDir.absolute.path);
  var directory = Directory(workingRoot);
  Directory? legacyProject;
  Directory? projectRoot;
  while (true) {
    if (await File(p.join(directory.path, 'wayfinder.json')).exists()) {
      projectRoot = directory;
      break;
    }
    if (await Directory(p.join(directory.path, 'knowledge')).exists()) {
      legacyProject ??= directory;
    }
    final hasGit =
        await FileSystemEntity.type(p.join(directory.path, '.git')) !=
        FileSystemEntityType.notFound;
    if (hasGit || directory.parent.path == directory.path) {
      projectRoot = legacyProject ?? (hasGit ? directory : null);
      break;
    }
    directory = directory.parent;
  }
  final base =
      projectRoot != null &&
          (p.equals(projectRoot.path, resolvedBundle) ||
              p.isWithin(projectRoot.path, resolvedBundle))
      ? projectRoot.path
      : workingRoot;
  return p.isWithin(base, resolvedBundle)
      ? '${p.posix.joinAll(p.split(p.relative(resolvedBundle, from: base)))}/'
      : '';
}
