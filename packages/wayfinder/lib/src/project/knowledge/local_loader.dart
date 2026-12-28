import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../bundle_file_kind.dart';
import '../../knowledge/captured_project.dart';
import '../../knowledge/manifest.dart';
import '../../knowledge/reader.dart';
import '../../wayfinder_config.dart';
import '../knowledge_copy.dart';
import '../knowledge_sources.dart';
import '../profile_resolver.dart' show parseProfileLock;
import 'projection.dart';

/// Filesystem loader for a granted project, captured read-only with no Profile resolution,
/// fetching, model, cache writes or symlink following. Markdown that fits the
/// capture limits retains exact bytes. Attachments and omitted documents retain
/// only path, size, modification time and a per-file refusal; reads never reload
/// them. Their metadata identity does not detect same-size/restored-mtime edits.
///
/// Bounds apply to raw capture allocation, not just individual read calls.
/// Initial/changed capture compares two inventory manifests, retrying once on
/// ordinary edits; idle refresh reuses the last capture after one matching scan.
/// This is not a filesystem transaction or an adversarial-race guarantee.
final class LocalKnowledgeProject extends CapturedKnowledgeProject {
  LocalKnowledgeProject._(super.id, this._source)
    : super(capture: _source.capture);
  final _LocalSource _source;

  /// Invalidates leases, drains work and drops the reusable capture.
  @override
  Future<void> close() async {
    await super.close();
    _source._previous = null;
  }

  /// [bundleIds] optionally binds project-relative bundle paths to host-stable
  /// identities. Otherwise IDs are explicitly location-bound, not portable.
  /// Browsing excludes every dot-prefixed bundle entry.
  /// The bundles of knowledge sources come from their copies in the project;
  /// one whose copy is missing or stale is left out, and
  /// [WayfinderKnowledgeSources.status] says why.
  /// Existing projects without bundles return an empty snapshot; absent roots
  /// and missing configured bundles fail with [KnowledgeFailureCode.notFound].
  static Future<LocalKnowledgeProject> open({
    required Directory root,
    required String id,
    Map<String, String> bundleIds = const {},
    int maxFileBytes = 16 * 1024 * 1024,
    int maxCaptureBytes = 64 * 1024 * 1024,
  }) async {
    knowledgeIdentifier(id, 'project');
    if (maxFileBytes <= 0 || maxCaptureBytes <= 0) {
      throw ArgumentError('Capture bounds must be positive.');
    }
    for (final entry in bundleIds.entries) {
      knowledgeRelativePath(entry.key);
      knowledgeIdentifier(entry.value, 'bundle');
    }
    try {
      final type = await FileSystemEntity.type(root.path, followLinks: false);
      if (type != FileSystemEntityType.directory) {
        throw KnowledgeFailure(
          type == FileSystemEntityType.notFound
              ? KnowledgeFailureCode.notFound
              : KnowledgeFailureCode.denied,
          'open',
          'The granted project root must be an existing directory, not a file or symbolic link.',
        );
      }
      final canonical = await root.resolveSymbolicLinks();
      return LocalKnowledgeProject._(
        id,
        _LocalSource(
          canonical,
          Map.unmodifiable(bundleIds),
          maxFileBytes,
          maxCaptureBytes,
        ),
      );
    } on FileSystemException {
      throw KnowledgeFailure(
        KnowledgeFailureCode.denied,
        'open',
        'The granted project directory is unavailable.',
      );
    }
  }
}

final class _LocalSource {
  _LocalSource(
    this._root,
    this.bundleIds,
    this.maxFileBytes,
    this.maxCaptureBytes,
  );
  final String _root;
  final Map<String, String> bundleIds;
  final int maxFileBytes;
  final int maxCaptureBytes;
  ({KnowledgeCapture capture, String fingerprint})? _previous;
  Future<KnowledgeCapture> capture() async {
    try {
      if (await FileSystemEntity.type(_root, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw KnowledgeFailure(
          KnowledgeFailureCode.notFound,
          'refresh',
          'The granted project directory no longer exists.',
        );
      }
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final first = await _scan();
          // Captured bytes are hashed; uncaptured files contribute metadata only.
          // A matching inventory needs neither another scan nor projection.
          if (_previous?.fingerprint == first.fingerprint) {
            return _previous!.capture;
          }
          final second = await _scan();
          if (first.fingerprint != second.fingerprint) continue;
          final capture = KnowledgeCapture(
            files: first.files,
            bundles: [
              for (final bundle in first.bundles)
                projectCapturedBundle(
                  id: bundle.id,
                  path: bundle.path,
                  files: first.files
                      .where((f) => f.bundle == bundle.id)
                      .toList(),
                ),
            ],
          );
          _previous = (capture: capture, fingerprint: first.fingerprint);
          return capture;
        } on _SourceChanged {
          continue;
        }
      }
      throw KnowledgeFailure(
        KnowledgeFailureCode.sourceChanged,
        'refresh',
        'Source files changed during capture; refresh again.',
      );
    } on FileSystemException {
      throw KnowledgeFailure(
        KnowledgeFailureCode.unavailable,
        'refresh',
        'A source file became unreadable during capture.',
      );
    } on WayfinderConfigException {
      throw KnowledgeFailure(
        KnowledgeFailureCode.invalidContent,
        'refresh',
        'Project configuration is invalid.',
        path: 'wayfinder.json',
      );
    }
  }

  Future<_Scan> _scan() async {
    final files = <KnowledgeCapturedFile>[];
    var total = 0;
    Future<void> add(
      String projectPath,
      String? bundle,
      String relative,
    ) async {
      _relativePath(projectPath);
      await _regular(projectPath);
      final file = File(p.join(_root, projectPath));
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) throw const _SourceChanged();
      final attachment =
          bundle != null &&
          classifyBundleFile(relative) == BundleFileKind.asset;
      Future<void> omit(
        FileStat identity,
        KnowledgeFailureCode code,
        String message,
      ) async {
        await _regular(projectPath);
        if (bundle == null) {
          // Discovery inputs must belong to the capture, even under tight budgets.
          throw KnowledgeFailure(
            code,
            'capture',
            '$projectPath cannot be captured: $message',
            path: projectPath,
          );
        }
        files.add(
          KnowledgeCapturedFile.metadata(
            bundle: bundle,
            path: relative,
            sizeBytes: identity.size,
            modifiedAt: identity.modified,
            mediaType: _media(relative),
            code: code,
            reason: message,
          ),
        );
      }

      String limitMessage(int size) => size > maxFileBytes
          ? 'Too large to open here: exceeds the per-file capture limit.'
          : 'Not captured: exceeds the remaining project capture budget.';
      if (attachment) {
        await omit(
          stat,
          KnowledgeFailureCode.unavailable,
          'Attachment not captured; only its metadata is available.',
        );
        return;
      }
      if (stat.size > maxFileBytes || stat.size > maxCaptureBytes - total) {
        await omit(
          stat,
          KnowledgeFailureCode.tooLarge,
          limitMessage(stat.size),
        );
        return;
      }
      // Read at most the bound even if a writer grows a file after stat.
      final remaining = maxCaptureBytes - total;
      final limit = remaining < maxFileBytes ? remaining : maxFileBytes;
      final reader = await file.open();
      late final List<int> bytes;
      try {
        bytes = await reader.read(limit + 1);
      } finally {
        await reader.close();
      }
      if (bytes.length > limit) {
        final after = await file.stat();
        if (after.type != FileSystemEntityType.file || after.size <= limit) {
          throw const _SourceChanged();
        }
        await omit(
          after,
          KnowledgeFailureCode.tooLarge,
          limitMessage(after.size),
        );
        return;
      }
      await _regular(projectPath);
      total += bytes.length;
      files.add(
        KnowledgeCapturedFile(
          bundle: bundle,
          path: relative,
          bytes: bytes,
          mediaType: _media(relative),
        ),
      );
    }

    var paths = <String>[];
    WayfinderProjectConfig? config;
    final configType = await _type('wayfinder.json');
    if (configType != FileSystemEntityType.notFound) {
      await add('wayfinder.json', null, 'wayfinder.json');
      try {
        config = WayfinderProjectConfig.parse(utf8.decode(files.last.bytes!));
        paths = config.bundles.map((b) => b.path).toList();
      } on FormatException {
        throw KnowledgeFailure(
          KnowledgeFailureCode.invalidContent,
          'discovery',
          'Project configuration is not valid UTF-8 JSON.',
          path: 'wayfinder.json',
        );
      }
    }
    if (paths.isEmpty &&
        await _type('knowledge') == FileSystemEntityType.directory) {
      paths = ['knowledge'];
    }
    if (await _type('wayfinder.lock') != FileSystemEntityType.notFound) {
      await add('wayfinder.lock', null, 'wayfinder.lock');
    }
    final copies = config == null
        ? const <String>{}
        : {
            for (final source in await KnowledgeCopies.inspect(
              _root,
              config,
              files
                  .where((file) => file.path == 'wayfinder.lock')
                  .map((file) => parseProfileLock(file.bytes))
                  .firstOrNull,
            ))
              ...source.bundles,
          };
    final bundles = <({String id, String path})>[];
    // The project's own bundles come first, so that a large copy never takes
    // the capture budget they need.
    for (final path in {...paths..sort(), ...copies.sorted()}) {
      _relativePath(path);
      final bundleId =
          bundleIds[path] ??
          'local:${sha256.convert(utf8.encode(_root)).toString()}:$path';
      bundles.add((id: bundleId, path: path));
      Future<void> visit(String relative) async {
        final projectPath = relative.isEmpty ? path : '$path/$relative';
        try {
          await _directory(projectPath);
        } on KnowledgeFailure {
          // An operation replaces a copy whole, so it can go for a moment.
          if (copies.contains(path)) throw const _SourceChanged();
          rethrow;
        }
        final children = await Directory(
          p.join(_root, projectPath),
        ).list(followLinks: false).toList();
        children.sort((a, b) => a.path.compareTo(b.path));
        for (final child in children) {
          final name = p.basename(child.path);
          // For browsing, hidden means any entry whose name starts with a dot.
          if (name.startsWith('.')) continue;
          final childRelative = relative.isEmpty ? name : '$relative/$name';
          final kind = await _type('$path/$childRelative');
          if (kind == FileSystemEntityType.directory) {
            await visit(childRelative);
          } else if (kind == FileSystemEntityType.file) {
            await add('$path/$childRelative', bundleId, childRelative);
          }
          // Symlinks and nonregular devices are outside the granted inventory.
        }
      }

      await visit('');
    }
    return _Scan(files, bundles);
  }

  Future<FileSystemEntityType> _type(String relative) async {
    _relativePath(relative);
    var current = _root;
    final segments = relative.split('/');
    for (var i = 0; i < segments.length; i++) {
      current = p.join(current, segments[i]);
      final type = await FileSystemEntity.type(current, followLinks: false);
      if (type == FileSystemEntityType.link) {
        // The inventory excludes links; direct traversal/config access refuses.
        if (i == segments.length - 1) return type;
        throw KnowledgeFailure(
          KnowledgeFailureCode.denied,
          'access',
          'Source paths may not traverse symbolic links.',
          path: relative,
        );
      }
      if (i == segments.length - 1) return type;
      if (type != FileSystemEntityType.directory) {
        return FileSystemEntityType.notFound;
      }
    }
    return FileSystemEntityType.notFound;
  }

  Future<void> _regular(String path) async {
    final type = await _type(path);
    if (type == FileSystemEntityType.notFound) throw const _SourceChanged();
    if (type != FileSystemEntityType.file) {
      throw KnowledgeFailure(
        type == FileSystemEntityType.link
            ? KnowledgeFailureCode.denied
            : KnowledgeFailureCode.unavailable,
        'capture',
        'Only granted regular files can be captured.',
        path: path,
      );
    }
    final canonical = await File(p.join(_root, path)).resolveSymbolicLinks();
    if (!p.isWithin(_root, canonical) ||
        !p.equals(canonical, p.join(_root, path))) {
      throw KnowledgeFailure(
        KnowledgeFailureCode.denied,
        'capture',
        'The file is outside the granted source path.',
        path: path,
      );
    }
  }

  Future<void> _directory(String path) async {
    final type = await _type(path);
    if (type != FileSystemEntityType.directory) {
      throw KnowledgeFailure(
        type == FileSystemEntityType.link
            ? KnowledgeFailureCode.denied
            : KnowledgeFailureCode.notFound,
        'inventory',
        'The bundle directory is unavailable or symbolic.',
        path: path,
      );
    }
    final canonical = await Directory(
      p.join(_root, path),
    ).resolveSymbolicLinks();
    if (!p.isWithin(_root, canonical) ||
        !p.equals(canonical, p.join(_root, path))) {
      throw KnowledgeFailure(
        KnowledgeFailureCode.denied,
        'inventory',
        'The directory is outside the granted source path.',
        path: path,
      );
    }
  }
}

final class _SourceChanged implements Exception {
  const _SourceChanged();
}

final class _Scan {
  _Scan(this.files, this.bundles);
  final List<KnowledgeCapturedFile> files;
  final List<({String id, String path})> bundles;
  late final String fingerprint = knowledgeManifestFingerprint(
    files: files,
    bundles: [for (final b in bundles) (b.id, b.path)],
  );
}

String? _media(String path) => switch (p.posix.extension(path).toLowerCase()) {
  '.md' => 'text/markdown',
  '.json' => 'application/json',
  '.txt' => 'text/plain',
  '.png' => 'image/png',
  '.jpg' || '.jpeg' => 'image/jpeg',
  '.pdf' => 'application/pdf',
  _ => null,
};

void _relativePath(String path) {
  try {
    knowledgeRelativePath(path);
  } on ArgumentError {
    throw KnowledgeFailure(
      KnowledgeFailureCode.invalidContent,
      'capture',
      'The source path cannot be represented as a portable relative address.',
      path: path,
    );
  }
}
