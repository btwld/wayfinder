import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'agent_setup.dart';

/// Only these files from the runtime may become MCP resources. Never scan
/// the working tree, a user's installed skills, or project Profile packages.
/// The relocated bundle check compares this list with the shipping family.
const _support = {
  'adopt-knowledge-bundle': ['agents/openai.yaml', 'SEEDING.md'],
  'assess-knowledge-bundle': ['agents/openai.yaml'],
  'author-knowledge-bundle': [
    'references/OKF-0.2.md',
    'references/bundle-distribution.md',
    'references/okf-authoring.md',
    'references/profile-assessment.md',
  ],
  'create-profile': [
    'agents/openai.yaml',
    'references/builtins.md',
    'references/package-format.md',
    'references/questions.md',
  ],
  'use-wayfinder': ['references/operations.md'],
};

/// SEP-2640. One snapshot for the server lifetime keeps the listed digests
/// and subsequent reads consistent, even during a runtime update.
final class McpSkills {
  McpSkills._();

  final _entries = <String, Map<String, Object>>{};
  final _files = <String, String>{};

  static Future<McpSkills?> load({Directory? source}) async {
    final root = source ?? Directory(AgentSetup.defaultSkillsSource());
    final catalog = McpSkills._();
    // Skills refer to one another. Leave the original tools available if
    // running from source or if the installed family is incomplete.
    try {
      if (!await _directory(root.path)) return null;
      for (final entry in _support.entries) {
        final name = entry.key;
        final directory = p.join(root.path, name);
        if (!await _directory(directory)) return null;
        final uri = 'skill://wayfinder/$name/SKILL.md';
        final resources = <Map<String, Object>>[];
        var total = 0;
        for (final path in ['SKILL.md', ...entry.value]) {
          final file = File(p.joinAll([directory, ...path.split('/')]));
          if (!await _directory(file.parent.path) ||
              await FileSystemEntity.type(file.path, followLinks: false) !=
                  FileSystemEntityType.file) {
            return null;
          }
          total += await file.length();
          if (total > 16 * 1024 * 1024) return null;
          final bytes = await file.readAsBytes();
          final resource = 'skill://wayfinder/$name/$path';
          final content = utf8.decode(bytes);
          // Dart's UTF-8 decoder consumes a BOM. Never advertise bytes
          // that a text resource cannot round-trip.
          if (utf8.encode(content).length != bytes.length) return null;
          catalog._files[resource] = content;
          resources.add({
            'uri': resource,
            'size': bytes.length,
            'digest': 'sha256:${sha256.convert(bytes)}',
          });
        }
        final text = catalog._files[uri]!;
        final header = RegExp(
          r'^---\r?\n([\s\S]*?)\r?\n---\r?\n',
        ).firstMatch(text);
        if (header == null) return null;
        final fields = loadYaml(header.group(1)!);
        if (fields is! YamlMap || fields['name'] != name) return null;
        final description = fields['description'];
        if (description is! String ||
            description.trim().isEmpty ||
            description.length > 1024 ||
            fields.keys.any((key) => key is! String)) {
          return null;
        }
        catalog._entries[uri] = {
          'uri': uri,
          'frontmatter': Map<String, Object?>.from(fields),
          'resources': resources,
        };
      }
      return catalog;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  static Future<bool> _directory(String path) async =>
      await FileSystemEntity.type(path, followLinks: false) ==
      FileSystemEntityType.directory;

  void register(McpServer server) {
    server.server.registerCapabilities(
      const ServerCapabilities(
        extensions: {'io.modelcontextprotocol/skills': {}},
      ),
    );
    for (final file in _files.entries) {
      final uri = file.key;
      final fields = _entries[uri]?['frontmatter'] as Map<String, Object?>?;
      final mime = uri.endsWith('.md') ? 'text/markdown' : 'application/yaml';
      server.registerResource(
        fields?['name'] as String? ?? uri.split('/').last,
        uri,
        (description: fields?['description'] as String?, mimeType: mime),
        (_, _) => ReadResourceResult(
          contents: [
            TextResourceContents(uri: uri, text: file.value, mimeType: mime),
          ],
        ),
      );
    }
    // The complete family fits in one page. No cursor is ever issued.
    for (final method in ['skills/list', 'skills/get']) {
      server.server.setRequestHandler<JsonRpcRequest>(
        method,
        (request, _) async {
          if (method == 'skills/list') {
            if (request.params?.containsKey('cursor') == true) {
              throw McpError(
                ErrorCode.invalidParams.value,
                'Invalid skills cursor.',
              );
            }
            return _SkillResult('skills', _entries.values.toList());
          }
          final entry = _entries[request.params?['uri']];
          if (entry == null) {
            throw McpError(ErrorCode.invalidParams.value, 'Unknown skill URI.');
          }
          return _SkillResult('skill', entry);
        },
        (id, params, meta) =>
            JsonRpcRequest(id: id, method: method, params: params, meta: meta),
      );
    }
  }
}

final class _SkillResult implements BaseResultData {
  const _SkillResult(this.key, this.value);

  final String key;
  final Object value;

  @override
  Map<String, dynamic>? get meta => null;

  @override
  Map<String, dynamic> toJson() => {
    'resultType': 'complete',
    'ttlMs': 0,
    'cacheScope': 'private',
    key: value,
  };
}
