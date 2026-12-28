import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'config_layout.dart';
import 'config_search.dart';
import 'diagnostics.dart';
import 'profile_package.dart';
import 'project/bundle_roots.dart';
import 'project/exception.dart';
import 'published_schemas.dart';
import 'rules/profile.dart';

/// A malformed or unsafe project configuration.
final class WayfinderConfigException implements Exception {
  const WayfinderConfigException(this.message);

  final String message;

  @override
  String toString() => message;
}

final class WayfinderDefinition {
  const WayfinderDefinition({required this.name, required this.description});

  /// Reads a schema-checked list of `{name, description}` objects. Throws
  /// [FormatException] whose source is the first name the list repeats.
  static List<WayfinderDefinition> parseList(Object? value) {
    final names = <String>{};
    final definitions = <WayfinderDefinition>[];
    for (final item
        in (value as List<Object?>? ?? const []).cast<Map<String, Object?>>()) {
      final name = item['name']! as String;
      if (!names.add(name)) throw FormatException('repeats a name', name);
      definitions.add(
        WayfinderDefinition(
          name: name,
          description: item['description']! as String,
        ),
      );
    }
    return List.unmodifiable(definitions);
  }

  final String name;
  final String description;

  Map<String, Object?> toJson() => {'name': name, 'description': description};
}

final class WayfinderActorMetadata {
  const WayfinderActorMetadata({
    required this.name,
    this.organization,
    this.role,
    this.side,
  });

  final String name;
  final String? organization;
  final String? role;
  final String? side;

  Map<String, Object?> toJson() => {
    'name': name,
    'organization': ?organization,
    'role': ?role,
    'side': ?side,
  };
}

/// A Profile package selected from a Git revision.
final class WayfinderProfileSource {
  const WayfinderProfileSource({
    required this.git,
    required this.ref,
    required this.path,
  });

  final String git;
  final String ref;
  final String path;

  Map<String, Object?> toJson() => {'git': git, 'ref': ref, 'path': path};

  /// Where Git reaches the source [git] of the project at [projectRoot], the
  /// absolute directory holding its `wayfinder.json`: [git] as written for a
  /// URL, an `scp`-style address such as `git@host:org/repo` or an absolute
  /// path, and [git] joined to [projectRoot] and normalized for a relative
  /// path. The resolver clones and refreshes exactly this location, names
  /// its cache directory and mirror lock after it, and reports it as a
  /// `ProfileFetch`'s `location`, so a host's consent gate compares it with
  /// the location of each source a person approved.
  static String locationOf(String git, {required String projectRoot}) =>
      p.isAbsolute(git) ||
          p.windows.isAbsolute(git) ||
          (Uri.tryParse(git)?.hasScheme ?? false) ||
          _scpAddress.hasMatch(git)
      ? git
      : p.normalize(p.join(projectRoot, git));

  static final _scpAddress = RegExp(r'^(?:[^/@:\\]+@)?[^/:\\]+:.+');

  /// Why [git] cannot be recorded as a source, or null. A drive-relative
  /// path changes meaning with the working directory, and a password or
  /// HTTP user-info would be copied into the lock.
  static String? locationProblem(String git) {
    if (RegExp(r'^[A-Za-z]:(?![/\\])').hasMatch(git)) {
      return 'must not be a drive-relative path';
    }
    final uri = Uri.tryParse(git);
    // A username-only SSH URL (for example ssh://git@host/repo) is a normal
    // Git transport form.
    if (uri != null &&
        uri.userInfo.isNotEmpty &&
        !(uri.scheme == 'ssh' &&
            RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(uri.userInfo))) {
      return 'must not contain credentials';
    }
    return null;
  }
}

/// One `profiles.<id>` entry: which package, which bundles, and what the
/// project adds. Nothing resolved lives here, and the project never wires a
/// chain: the package names its own parent.
final class WayfinderProfileBinding {
  const WayfinderProfileBinding({
    required this.id,
    required this.source,
    required this.appliesTo,
    this.project = ProjectVocabulary.none,
  });

  final ProfileId id;
  final WayfinderProfileSource source;

  /// Never empty: an entry exists to apply its Profile.
  final List<String> appliesTo;
  final ProjectVocabulary project;

  /// The entry as `wayfinder.json` holds it, with each bundle path in the
  /// explicit `./` form and only the vocabulary the project declares.
  Map<String, Object?> toJson() => {
    'source': source.toJson(),
    'applies_to': [for (final path in appliesTo) explicitBundlePath(path)],
    ...project.toJson(),
  };

  /// [path] in the explicit form the configuration documents: `./knowledge`
  /// for `knowledge`.
  static String explicitBundlePath(String path) {
    final normalized = p.posix.normalize(path);
    return normalized.startsWith('./') ? normalized : './$normalized';
  }
}

/// The id of a [WayfinderKnowledgeSource]: its key in `wayfinder.json` and
/// `wayfinder.lock`. It follows [ProfileId]'s grammar and length, so it is
/// also a safe directory name, and reserves no names.
extension type const KnowledgeSourceId._(String value) implements Object {
  /// Throws [FormatException] for a malformed id.
  static KnowledgeSourceId parse(String value) {
    if (!ProfileId.grammar.hasMatch(value) ||
        value.length > ProfileId.maxLength) {
      throw FormatException(
        'a knowledge source id is lowercase kebab-case starting with a '
        'letter, of at most ${ProfileId.maxLength} characters',
        value,
      );
    }
    return KnowledgeSourceId._(value);
  }
}

/// One `knowledge_sources.<id>` entry: a repository and the knowledge
/// bundles the project reads from it. The commit it is read at is in
/// `wayfinder.lock`.
final class WayfinderKnowledgeSource {
  const WayfinderKnowledgeSource({
    required this.git,
    required this.ref,
    required this.bundles,
  });

  /// The repository, under the rules of [WayfinderProfileSource.git].
  final String git;

  /// The branch, tag or commit the project follows.
  final String ref;

  /// Bundle paths inside the repository. Never empty, repeated or nested.
  final List<String> bundles;

  Map<String, Object?> toJson() => {
    'git': git,
    'ref': ref,
    'bundles': [for (final path in bundles) p.posix.normalize(path)],
  };
}

final class WayfinderBundleBinding {
  const WayfinderBundleBinding({
    required this.id,
    required this.path,
    required this.profile,
  });

  final String id;
  final String path;
  final ProfileId profile;
}

final class WayfinderProjectConfig {
  const WayfinderProjectConfig({
    required this.version,
    required this.profiles,
    required this.bundles,
    this.knowledgeSources = const {},
  });

  final int version;

  /// Empty when the project only reads knowledge from other repositories.
  final Map<ProfileId, WayfinderProfileBinding> profiles;

  /// The project's own bundles that a Profile applies to.
  final List<WayfinderBundleBinding> bundles;

  /// The repositories the project reads knowledge from.
  final Map<KnowledgeSourceId, WayfinderKnowledgeSource> knowledgeSources;

  /// The configuration as JSON: [parse] of its encoding yields an equal
  /// configuration. It drops what parsing normalized away, such as a bundle
  /// path's spelling; [WayfinderConfigEditor] keeps a document's own text.
  Map<String, Object?> toJson() => {
    'version': version,
    if (profiles.isNotEmpty)
      'profiles': {
        for (final MapEntry(:key, :value) in profiles.entries)
          key.value: value.toJson(),
      },
    if (knowledgeSources.isNotEmpty)
      'knowledge_sources': {
        for (final MapEntry(:key, :value) in knowledgeSources.entries)
          key.value: value.toJson(),
      },
  };

  /// [toJson] as `wayfinder.json` text.
  String encode() => const WayfinderConfigEncoder().convert(toJson());

  /// Decodes [source], checks it against the published schema, then runs
  /// the cross-document checks the schema cannot express.
  static WayfinderProjectConfig parse(String source) {
    final Object? decoded;
    try {
      decoded = jsonDecode(source);
    } on FormatException catch (error) {
      // Not error.toString(): its source excerpt and caret differ by SDK.
      final at = error.offset == null ? '' : ' at offset ${error.offset}';
      final reason = error.message
          .split('\n')
          .first
          .replaceFirst(RegExp(r'\.$'), '');
      throw WayfinderConfigException(
        'wayfinder.json is not valid JSON$at: $reason.',
      );
    }
    // jsonDecode keeps only the last occurrence of an object key. Check the
    // source as well so duplicate binding or actor IDs cannot be overwritten.
    _JsonDuplicateKeyScanner(source).scan();
    if (configurationSchemaViolation(decoded) case final violation?) {
      throw WayfinderConfigException('wayfinder.json $violation.');
    }
    final json = decoded! as Map<String, Object?>;
    final profiles = {
      for (final MapEntry(:key, :value)
          in (json['profiles'] as Map<String, Object?>? ?? const {}).entries)
        if (_profileId(key) case final id)
          id: _parseDirectProfile(id, value! as Map<String, Object?>),
    };
    final bundles = <WayfinderBundleBinding>[];
    final paths = <String>{};
    for (final profile in profiles.values) {
      for (final (index, path) in profile.appliesTo.indexed) {
        if (!paths.add(path)) {
          throw WayfinderConfigException(
            'Bundle path $path is applied by more than one Profile.',
          );
        }
        bundles.add(
          WayfinderBundleBinding(
            id: '${profile.id}_$index',
            path: path,
            profile: profile.id,
          ),
        );
      }
    }
    _rejectNestedPaths(paths, 'Configured bundle paths');
    final knowledgeSources = {
      for (final MapEntry(:key, :value)
          in (json['knowledge_sources'] as Map<String, Object?>? ?? const {})
              .entries)
        KnowledgeSourceId.parse(key): _parseKnowledgeSource(
          key,
          value! as Map<String, Object?>,
        ),
    };
    return WayfinderProjectConfig(
      version: (json['version']! as num).toInt(),
      profiles: Map.unmodifiable(profiles),
      bundles: List.unmodifiable(bundles),
      knowledgeSources: Map.unmodifiable(knowledgeSources),
    );
  }

  /// The binding that applies to [bundlePath], read from [configPath] or
  /// from the nearest `wayfinder.json` above the bundle. Reads only the
  /// project directory, never a lock, cache or network. Throws
  /// [BundleBindingException] with the one diagnostic that explains why no
  /// binding applies.
  ///
  /// Without [configPath], the search starts in the bundle's parent
  /// directory and climbs towards the filesystem root. [projectRoot] bounds
  /// it: the search climbs the same directories but reads `wayfinder.json`
  /// only in those whose real path is [projectRoot] or inside it, and stops
  /// at [projectRoot] or at the first directory above it, so it finds none
  /// for a bundle outside [projectRoot]. Symbolic links are resolved only
  /// for that comparison: a bundle that is itself a symbolic link binds the
  /// same `wayfinder.json` with or without the bound, and one that resolves
  /// outside its project still reports `config-invalid`. An explicit
  /// [configPath] is read wherever it is.
  static Future<BoundBundle> bind(
    String bundlePath, {
    String? configPath,
    String? projectRoot,
  }) async {
    final File file;
    if (configPath != null) {
      file = File(configPath);
      if (!await file.exists()) {
        throw BundleBindingException(
          EngineDiagnostic(
            DiagnosticCode.configMissing,
            'Configuration file $configPath does not exist.',
            location: ProjectFileLocation(path: configPath, file: configPath),
          ),
        );
      }
    } else if ((await searchProjectConfig(
          bundlePath,
          projectRoot: projectRoot,
        )).found
        case final found?) {
      file = found;
    } else {
      throw BundleBindingException(
        EngineDiagnostic(
          DiagnosticCode.configMissing,
          projectRoot == null
              ? 'No wayfinder.json was found above the bundle.'
              : 'No wayfinder.json was found above the bundle within '
                    'the project root $projectRoot.',
        ),
      );
    }
    final location = ProjectFileLocation(
      path: configPath ?? p.basename(file.path),
      file: file.path,
    );
    Never unbound(DiagnosticCode code, String message) =>
        throw BundleBindingException(
          EngineDiagnostic(code, message, location: location),
        );

    final String source;
    final WayfinderProjectConfig config;
    try {
      source = await file.readAsString();
      config = parse(source);
    } on FileSystemException catch (error) {
      unbound(
        DiagnosticCode.configInvalid,
        'Cannot read ${file.path}: ${error.message}.',
      );
    } on WayfinderConfigException catch (error) {
      unbound(DiagnosticCode.configInvalid, error.message);
    }
    final String configRoot;
    final String requested;
    try {
      configRoot = await file.parent.resolveSymbolicLinks();
      requested = await Directory(bundlePath).resolveSymbolicLinks();
    } on FileSystemException catch (error) {
      unbound(
        DiagnosticCode.bundleUnbound,
        'Configured bundle path is not readable: ${error.message}.',
      );
    }
    WayfinderBundleBinding? selected;
    final Map<String, String> realPaths;
    try {
      realPaths = await resolveConfiguredBundleRoots(
        configRoot,
        config.bundles.map((bundle) => bundle.path),
      );
    } on WayfinderException catch (error) {
      unbound(DiagnosticCode.configInvalid, error.message);
    }
    for (final bundle in config.bundles) {
      if (p.equals(realPaths[bundle.path]!, requested)) selected = bundle;
    }
    if (selected == null) {
      unbound(
        DiagnosticCode.bundleUnbound,
        'Bundle $bundlePath is not listed in ${p.basename(file.path)}.',
      );
    }
    return BoundBundle(
      binding: config.profiles[selected.profile]!,
      config: location,
      projectRoot: p.normalize(file.absolute.parent.path),
      source: source,
    );
  }

  static ProfileId _profileId(String value) {
    try {
      return ProfileId.parse(value);
    } on FormatException catch (error) {
      throw WayfinderConfigException('profiles.$value: ${error.message}.');
    }
  }

  static WayfinderProfileBinding _parseDirectProfile(
    ProfileId id,
    Map<String, Object?> json,
  ) {
    final source = json['source']! as Map<String, Object?>;
    final git = source['git']! as String;
    if (WayfinderProfileSource.locationProblem(git) case final problem?) {
      throw WayfinderConfigException('profiles.$id.source.git $problem.');
    }
    final types = _definitions(id.value, 'type', json['types']);
    final tags = _definitions(id.value, 'tag', json['tags']);
    final relationships = _definitions(
      id.value,
      'relationship',
      json['relationships'],
    );
    final actors = json['actors'] as Map<String, Object?>? ?? const {};
    return WayfinderProfileBinding(
      id: id,
      source: WayfinderProfileSource(
        git: git,
        ref: source['ref']! as String,
        path: p.posix.normalize(source['path']! as String),
      ),
      appliesTo: List.unmodifiable(
        _bundlePaths(
          (json['applies_to']! as List<Object?>).cast<String>(),
          'profiles.$id.applies_to',
        ),
      ),
      project: ProjectVocabulary(
        types: types,
        tags: tags,
        relationships: relationships,
        actors: Map.unmodifiable({
          for (final MapEntry(:key, value: actor)
              in actors.cast<String, Map<String, Object?>>().entries)
            key: WayfinderActorMetadata(
              name: actor['name']! as String,
              organization: actor['organization'] as String?,
              role: actor['role'] as String?,
              side: actor['side'] as String?,
            ),
        }),
      ),
    );
  }

  static WayfinderKnowledgeSource _parseKnowledgeSource(
    String id,
    Map<String, Object?> json,
  ) {
    final git = json['git']! as String;
    if (WayfinderProfileSource.locationProblem(git) case final problem?) {
      throw WayfinderConfigException('knowledge_sources.$id.git $problem.');
    }
    final field = 'knowledge_sources.$id.bundles';
    final bundles = _bundlePaths(
      (json['bundles']! as List<Object?>).cast<String>(),
      field,
    );
    // The schema refuses `.` but not a longer spelling of it.
    if (bundles.contains('.')) {
      throw WayfinderConfigException(
        '$field must name a directory inside the repository.',
      );
    }
    _rejectNestedPaths(bundles.toSet(), 'The paths of $field');
    return WayfinderKnowledgeSource(
      git: git,
      ref: json['ref']! as String,
      bundles: List.unmodifiable(bundles),
    );
  }

  static List<String> _bundlePaths(List<String> paths, String field) {
    final normalized = <String>{};
    for (final path in paths) {
      if (!normalized.add(p.posix.normalize(path))) {
        throw WayfinderConfigException('$field contains duplicate path $path.');
      }
    }
    return normalized.toList();
  }

  static List<WayfinderDefinition> _definitions(
    String id,
    String noun,
    Object? value,
  ) {
    try {
      return WayfinderDefinition.parseList(value);
    } on FormatException catch (error) {
      throw WayfinderConfigException(
        'Profile $id declares a duplicate $noun ${error.source}.',
      );
    }
  }
}

final class BoundBundle {
  const BoundBundle({
    required this.binding,
    required this.config,
    required this.projectRoot,
    required this.source,
  });

  final WayfinderProfileBinding binding;

  final ProjectFileLocation config;

  /// The directory holding the configuration, where the lock lives and
  /// relative Git sources resolve.
  final String projectRoot;

  /// The configuration text the lock's hash covers.
  final String source;
}

/// Writes `wayfinder.json` text the way the documentation shows it: objects
/// indented by two spaces, a list of plain values such as `applies_to` on
/// one line, keys in the order given, and a final newline. The same JSON
/// always encodes to the same bytes.
final class WayfinderConfigEncoder extends Converter<Object?, String> {
  const WayfinderConfigEncoder();

  @override
  String convert(Object? input) {
    final buffer = StringBuffer();
    writeConfigJson(buffer, input, '');
    buffer.write('\n');
    return buffer.toString();
  }
}

/// Which project vocabulary list of a Profile entry an edit changes.
enum WayfinderVocabulary {
  types('types'),
  tags('tags'),
  relationships('relationships');

  const WayfinderVocabulary(this.key);

  /// The entry's field.
  final String key;
}

/// Structured edits to a `wayfinder.json` document that keep everything
/// they do not change: other fields, including ones this release does not
/// model, their values as written, such as `./knowledge`, and the order of
/// keys. Edits change the decoded document; [config] checks it against the
/// schema, and [encode] writes it with [WayfinderConfigEncoder], or with
/// `minimal` changes only the members the edits touched.
final class WayfinderConfigEditor {
  WayfinderConfigEditor._(this._document, this._source);

  /// A version 1 document with no entries yet; add one with [setProfile] or
  /// [setKnowledgeSource] before reading [config].
  factory WayfinderConfigEditor.empty() =>
      WayfinderConfigEditor._({'version': 1}, null);

  /// Edits [source]. Throws [WayfinderConfigException] unless it is a JSON
  /// object without a repeated key, which an edit would silently drop; it
  /// need not be a valid configuration until [config] is read.
  factory WayfinderConfigEditor.parse(String source) {
    final Object? decoded;
    try {
      decoded = jsonDecode(source);
    } on FormatException catch (error) {
      throw WayfinderConfigException(
        'wayfinder.json is not valid JSON: ${error.message.split('\n').first}',
      );
    }
    if (decoded is! Map<String, Object?>) {
      throw const WayfinderConfigException(
        'wayfinder.json must hold a JSON object.',
      );
    }
    _JsonDuplicateKeyScanner(source).scan();
    return WayfinderConfigEditor._(
      _copy(decoded)! as Map<String, Object?>,
      source,
    );
  }

  final Map<String, Object?> _document;

  /// The text [WayfinderConfigEditor.parse] read; null for an empty editor.
  final String? _source;

  /// A copy of the edited document.
  Map<String, Object?> toJson() => _copy(_document)! as Map<String, Object?>;

  /// The edited document as `wayfinder.json` text.
  ///
  /// By default the whole document is written with
  /// [WayfinderConfigEncoder], in the documented layout. With [minimal],
  /// the text the editor parsed is kept and only the JSON members the edits
  /// changed are rewritten, so a host that adds one actor changes only
  /// those bytes, and every other byte stays: indentation, key order, line
  /// endings, and values as written. A member it adds goes after the last
  /// member of its object, on lines of its own at that member's indentation
  /// and in the documented layout, with the file's own indentation step and
  /// line ending; in an object or list written on one line, it goes on that
  /// line. A member or item it removes is cut out with its separator, and a
  /// changed value is written in its place.
  ///
  /// The full encoder writes an object or list whole instead where an edit
  /// cannot be spliced: when it is new, when an edit reorders the members
  /// that remain or puts a new one before them, and when a list both gains
  /// and loses items. The result is checked by parsing it: when it does not
  /// decode to exactly the edited document, keys in order, or repeats a key,
  /// the whole document is written with the full encoder. An editor made
  /// with [WayfinderConfigEditor.empty] has no text to keep and encodes in
  /// full.
  String encode({bool minimal = false}) {
    final source = _source;
    if (minimal && source != null) {
      final text = spliceJsonChecked(source, _document, accept: _repeatsNoKey);
      if (text != null) return text;
    }
    return const WayfinderConfigEncoder().convert(_document);
  }

  static bool _repeatsNoKey(String text) {
    try {
      _JsonDuplicateKeyScanner(text).scan();
      return true;
    } on WayfinderConfigException {
      return false;
    }
  }

  /// The edited document, parsed and checked as [WayfinderProjectConfig.parse]
  /// checks a file. Throws [WayfinderConfigException].
  WayfinderProjectConfig get config => WayfinderProjectConfig.parse(encode());

  /// Points the entry [id] at [source]. Creates the entry when it is
  /// missing, with [appliesTo] (required then); otherwise replaces only its
  /// `source`, and its `applies_to` when [appliesTo] is given.
  void setProfile(
    ProfileId id,
    WayfinderProfileSource source, {
    List<String>? appliesTo,
  }) {
    final existing = _member('profiles')?[id.value];
    if (existing == null && appliesTo == null) {
      throw ArgumentError.value(
        appliesTo,
        'appliesTo',
        'is required for a new Profile entry',
      );
    }
    final entry = switch (existing) {
      null => <String, Object?>{},
      final Map<String, Object?> map => map,
      _ => throw WayfinderConfigException('profiles.$id must be an object.'),
    };
    final previous = entry['source'];
    entry['source'] = {
      if (previous is Map<String, Object?>) ...previous,
      ...source.toJson(),
    };
    if (appliesTo != null) {
      entry['applies_to'] = [
        for (final path in appliesTo)
          WayfinderProfileBinding.explicitBundlePath(path),
      ];
    }
    _put('profiles', id.value, entry);
  }

  /// Removes the entry [id], if present; drops an emptied `profiles`.
  void removeProfile(ProfileId id) => _remove('profiles', id.value);

  /// Points the knowledge source [id] at [source], adding it when it is
  /// missing.
  void setKnowledgeSource(
    KnowledgeSourceId id,
    WayfinderKnowledgeSource source,
  ) {
    final previous = _member('knowledge_sources')?[id.value];
    _put('knowledge_sources', id.value, {
      if (previous is Map<String, Object?>) ...previous,
      ...source.toJson(),
    });
  }

  /// Removes the knowledge source [id], if present; drops an emptied
  /// `knowledge_sources`.
  void removeKnowledgeSource(KnowledgeSourceId id) =>
      _remove('knowledge_sources', id.value);

  /// Adds [path] to the entry's `applies_to` unless it lists it already.
  void addBundle(ProfileId id, String path) {
    final list = _list(_entry(id), 'applies_to');
    final normalized = p.posix.normalize(path);
    if (list.any(
      (item) => item is String && p.posix.normalize(item) == normalized,
    )) {
      return;
    }
    list.add(WayfinderProfileBinding.explicitBundlePath(path));
  }

  /// Removes [path] from the entry's `applies_to`, however it is spelled.
  void removeBundle(ProfileId id, String path) {
    final normalized = p.posix.normalize(path);
    _list(_entry(id), 'applies_to').removeWhere(
      (item) => item is String && p.posix.normalize(item) == normalized,
    );
  }

  /// Adds [definition] to the entry's [kind] list, or replaces the one with
  /// its name in place.
  void putDefinition(
    ProfileId id,
    WayfinderVocabulary kind,
    WayfinderDefinition definition,
  ) {
    final list = _list(_entry(id), kind.key);
    final index = list.indexWhere(
      (item) => item is Map && item['name'] == definition.name,
    );
    if (index < 0) {
      list.add(definition.toJson());
    } else {
      list[index] = {
        ...(list[index]! as Map<String, Object?>),
        ...definition.toJson(),
      };
    }
  }

  /// Removes the [kind] definition named [name]; drops an emptied list.
  void removeDefinition(ProfileId id, WayfinderVocabulary kind, String name) {
    final entry = _entry(id);
    if (entry[kind.key] == null) return;
    final list = _list(entry, kind.key)
      ..removeWhere((item) => item is Map && item['name'] == name);
    if (list.isEmpty) entry.remove(kind.key);
  }

  /// Registers [actorId] with [actor], replacing the fields [actor] sets
  /// and keeping any others the existing record has.
  void putActor(ProfileId id, String actorId, WayfinderActorMetadata actor) {
    final entry = _entry(id);
    final actors = switch (entry['actors'] ??= <String, Object?>{}) {
      final Map<String, Object?> map => map,
      _ => throw WayfinderConfigException(
        'profiles.$id.actors must be an object.',
      ),
    };
    final previous = actors[actorId];
    actors[actorId] = {
      if (previous is Map<String, Object?>) ...previous,
      ...actor.toJson(),
    };
  }

  /// Removes [actorId]; drops an emptied `actors` object.
  void removeActor(ProfileId id, String actorId) {
    final entry = _entry(id);
    if (entry['actors'] case final Map<String, Object?> actors) {
      actors.remove(actorId);
      if (actors.isEmpty) entry.remove('actors');
    }
  }

  /// The document's object [name], or null when it has none.
  Map<String, Object?>? _member(String name) => switch (_document[name]) {
    final Map<String, Object?>? map => map,
    _ => throw WayfinderConfigException(
      'wayfinder.json $name must be an object.',
    ),
  };

  void _put(String name, String key, Object? value) {
    final member = _member(name) ?? (_document[name] = <String, Object?>{});
    member[key] = value;
  }

  void _remove(String name, String key) {
    final member = _member(name);
    if (member == null) return;
    member.remove(key);
    if (member.isEmpty) _document.remove(name);
  }

  Map<String, Object?> _entry(ProfileId id) =>
      switch (_member('profiles')?[id.value]) {
        final Map<String, Object?> map => map,
        null => throw WayfinderConfigException('No Profile entry $id to edit.'),
        _ => throw WayfinderConfigException('profiles.$id must be an object.'),
      };

  static List<Object?> _list(Map<String, Object?> entry, String key) =>
      switch (entry[key] ??= <Object?>[]) {
        final List<Object?> list => list,
        _ => throw WayfinderConfigException('$key must be a list.'),
      };

  static Object? _copy(Object? value) => switch (value) {
    final Map<Object?, Object?> map => <String, Object?>{
      for (final MapEntry(:key, :value) in map.entries)
        key.toString(): _copy(value),
    },
    final List<Object?> list => <Object?>[for (final item in list) _copy(item)],
    _ => value,
  };
}

/// No binding applies to a bundle; [diagnostic] says why.
final class BundleBindingException implements Exception {
  const BundleBindingException(this.diagnostic);

  final EngineDiagnostic diagnostic;

  @override
  String toString() => diagnostic.message;
}

void _rejectNestedPaths(Set<String> paths, String subject) {
  for (final path in paths) {
    if (paths.any((other) => other != path && p.posix.isWithin(other, path))) {
      throw WayfinderConfigException('$subject must not be nested.');
    }
  }
}

/// Checks object-key identity after JSON string escapes have been decoded.
/// Syntax is already checked by jsonDecode before this scanner runs.
final class _JsonDuplicateKeyScanner {
  _JsonDuplicateKeyScanner(this.source);

  final String source;
  int offset = 0;

  void scan() {
    _whitespace();
    if (source[offset] == '{') {
      _object();
    } else if (source[offset] == '[') {
      _array();
    } else if (source[offset] == '"') {
      _string();
    } else {
      while (offset < source.length &&
          !const {',', '}', ']'}.contains(source[offset])) {
        offset++;
      }
    }
  }

  void _object() {
    offset++;
    _whitespace();
    final keys = <String>{};
    if (source[offset] == '}') {
      offset++;
      return;
    }
    while (true) {
      final key = _string();
      if (!keys.add(key)) {
        throw WayfinderConfigException(
          'wayfinder.json declares duplicate JSON property $key.',
        );
      }
      _whitespace();
      offset++; // Colon.
      scan();
      _whitespace();
      if (source[offset] == '}') {
        offset++;
        return;
      }
      offset++; // Comma.
      _whitespace();
    }
  }

  void _array() {
    offset++;
    _whitespace();
    if (source[offset] == ']') {
      offset++;
      return;
    }
    while (true) {
      scan();
      _whitespace();
      if (source[offset] == ']') {
        offset++;
        return;
      }
      offset++; // Comma.
    }
  }

  String _string() {
    final start = offset;
    offset++; // Opening quote.
    while (true) {
      if (source[offset] == '\\') {
        offset += 2;
      } else if (source[offset] == '"') {
        offset++;
        return jsonDecode(source.substring(start, offset)) as String;
      } else {
        offset++;
      }
    }
  }

  void _whitespace() {
    while (offset < source.length &&
        const {' ', '\n', '\r', '\t'}.contains(source[offset])) {
      offset++;
    }
  }
}
