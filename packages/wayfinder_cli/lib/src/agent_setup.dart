import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:wayfinder/project.dart' show WayfinderException;

import 'version.dart';

/// Runs an external command; throws [ProcessException] when it is missing.
typedef RunProcess =
    Future<ProcessResult> Function(String executable, List<String> arguments);

const _plugin = 'wayfinder@wayfinder';
const _marketplace = 'btwld/wayfinder';

/// The session bootstrap names one entrypoint; its skill routes other work.
const wayfinderSessionContext =
    'Load the use-wayfinder skill for this project\'s knowledge. '
    'Follow its references to author-knowledge-bundle for writing, '
    'adopt-knowledge-bundle for adoption, and assess-knowledge-bundle for audits.';

const _hookSetup =
    'wayfinder setup --hooks at the Git root, '
    'using the same --bundle option if specified.';
const _sessionCommand = 'wayfinder session-context';
const _routingStart = '<!-- wayfinder:session-start -->';
const _routingEnd = '<!-- /wayfinder:session-start -->';

/// Marks a skill directory Wayfinder installed, so it never replaces or removes
/// a skill the user or another tool put there.
const skillMarker = '.wayfinder-skill';

/// Installs the runtime's bundled skill family for agents and configures a
/// project's MCP client file.
///
/// Claude Code prefers the `wayfinder` plugin, which also registers the MCP
/// server; personal skill copies are the fallback. Other agents read
/// `~/.agents/skills`. Skills are copied rather than linked because Windows
/// symbolic links need elevated rights; `wayfinder update` refreshes them.
class AgentSetup {
  AgentSetup({
    required void Function(String) out,
    String? home,
    String? skillsSource,
    RunProcess? run,
  }) : _out = out,
       _homeOverride = home,
       skillsSource = skillsSource ?? defaultSkillsSource(),
       _run = run ?? _runProcess;

  final void Function(String) _out;
  final String? _homeOverride;
  final RunProcess _run;

  /// The runtime's bundled `skills/` directory.
  final String skillsSource;

  static String defaultSkillsSource() =>
      p.join(File(Platform.resolvedExecutable).parent.parent.path, 'skills');

  String get _home {
    final home =
        _homeOverride ??
        Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
    if (home == null || home.isEmpty) {
      throw const WayfinderException(
        'setup-failed',
        'Cannot locate the home directory.',
      );
    }
    return home;
  }

  String get _claudeSkills => p.join(_home, '.claude', 'skills');
  String get _agentSkills => p.join(_home, '.agents', 'skills');

  Future<void> install(String agent) async {
    final names = await _bundledSkills();
    if (agent != 'agents') await _installClaude(names);
    if (agent != 'claude') {
      await _copyAll(_agentSkills, names, 'Agent Skills (~/.agents/skills)');
    }
  }

  Future<void> status(String agent) async {
    final names = await _bundledSkills();
    if (agent != 'agents') {
      if (await _pluginInstalled() == true) {
        _out('Claude Code: provided by the $_plugin plugin.');
      } else {
        await _report(_claudeSkills, names, 'Claude Code (~/.claude/skills)');
      }
    }
    if (agent != 'claude') {
      await _report(_agentSkills, names, 'Agent Skills (~/.agents/skills)');
    }
  }

  Future<void> remove(String agent) async {
    if (agent != 'agents') {
      await _removeManaged(_claudeSkills, 'Claude Code (~/.claude/skills)');
      if (await _pluginInstalled() == true) {
        _out(
          'Claude Code: the $_plugin plugin remains; remove it with '
          'claude plugin uninstall $_plugin.',
        );
      }
    }
    if (agent != 'claude') {
      await _removeManaged(_agentSkills, 'Agent Skills (~/.agents/skills)');
    }
  }

  /// Updates an installed Claude Code plugin to its marketplace version.
  Future<void> refreshPlugin() async {
    if (await _pluginInstalled() != true) return;
    await _claude(['plugin', 'marketplace', 'update', 'wayfinder']);
    _out(
      await _claude(['plugin', 'update', _plugin])
          ? 'Claude Code: updated the $_plugin plugin. Restart Claude Code to '
                'use it.'
          : 'Claude Code: could not update the plugin; run '
                'claude plugin update $_plugin.',
    );
  }

  /// Adds the Wayfinder stdio server to `<project>/.mcp.json`.
  ///
  /// The entry matches the plugin's default command, so Claude Code treats a
  /// plugin server and this project server as one endpoint.
  Future<void> configureProject(
    String project, {
    String? bundle,
    bool force = false,
    bool hooks = false,
    bool sessionHooks = false,
  }) async {
    if (!await Directory(project).exists()) {
      throw const WayfinderException(
        'setup-failed',
        'The project must be an existing directory.',
      );
    }
    final relative = p.posix.normalize(
      (bundle ?? 'knowledge').replaceAll(r'\', '/'),
    );
    if (bundle != null &&
        (bundle.trim().isEmpty ||
            p.isAbsolute(bundle) ||
            p.posix.isAbsolute(relative) ||
            relative == '..' ||
            relative.startsWith('../') ||
            relative.startsWith('-') ||
            bundle.runes.any((rune) => rune < 0x20 || rune == 0x7F))) {
      throw const WayfinderException(
        'setup-failed',
        '--bundle must be a path inside the project.',
      );
    }
    final root = Directory(project).resolveSymbolicLinksSync();
    final plan = _SetupPlan(root, _run, _out);
    final file = plan.read('.mcp.json');
    final config = file.json();
    final servers = config['mcpServers'] ?? <String, Object?>{};
    if (servers is! Map<String, Object?>) {
      _fail('.mcp.json mcpServers must be an object.');
    }
    final entry = {
      'type': 'stdio',
      'command': 'wayfinder',
      'args': ['mcp', if (bundle != null) relative],
    };
    if (_equal(servers['wayfinder'], entry)) {
      plan.messages.add(
        '.mcp.json already configures the Wayfinder MCP server.',
      );
    } else if (servers.containsKey('wayfinder') && !force) {
      _fail(
        '.mcp.json already has a different wayfinder server. '
        'Rerun with --force to replace it.',
      );
    } else {
      config['mcpServers'] = {...servers, 'wayfinder': entry};
      file.setJson(config);
      plan.messages.add('Configured the Wayfinder MCP server in ${file.path}.');
    }
    if ((bundle != null ||
            !File(p.join(root, 'wayfinder.json')).existsSync()) &&
        !Directory(p.join(root, relative)).existsSync()) {
      plan.messages.add(
        'Note: $relative does not exist yet. Adopt a knowledge bundle before '
        'using the tools.',
      );
    }
    if (hooks || sessionHooks) {
      _planAgentHooks(plan, cleanup: hooks, startup: sessionHooks);
    }
    if (hooks) _planGitHooks(plan, relative);
    final activation = hooks ? await _gitActivation(root) : null;
    await plan.apply(() async {
      if (hooks) {
        final current = await _gitActivation(root);
        if (current != activation) {
          _fail('Git hooks configuration changed during setup. Retry setup.');
        }
        plan.verify();
        if (activation == null) {
          final set = await _run('git', [
            '-C',
            root,
            'config',
            'core.hooksPath',
            '.githooks',
          ]);
          if (set.exitCode != 0) {
            _fail('Could not set core.hooksPath. ${set.stderr}');
          }
          plan.messages.add(
            'Enabled Git hooks for this clone (core.hooksPath=.githooks). '
            'In other clones, run $_hookSetup',
          );
        } else {
          plan.messages.add(activation);
        }
      }
    });
    _out(
      'Commit .mcp.json to share the server. Claude Code asks you to approve '
      'project servers before first use.',
    );
  }

  /// Compose both edits in memory, including when cleanup removes the last
  /// existing handler from a file that will also get a startup hook.
  void _planAgentHooks(
    _SetupPlan plan, {
    required bool cleanup,
    required bool startup,
  }) {
    for (final (directory, filename, timeout) in [
      ('.claude', 'settings.json', 5),
      ('.codex', 'hooks.json', 5),
      if (startup) ('.gemini', 'settings.json', 5000),
    ]) {
      final file = plan.read(p.join(directory, filename));
      final config = file.json();
      final hooks = config.containsKey('hooks')
          ? config['hooks']
          : <String, Object?>{};
      if (hooks is! Map<String, Object?>) {
        if (!startup) continue;
        _fail('${file.path} hooks must be an object.');
      }
      var changed = false;
      if (cleanup && directory != '.gemini' && hooks['Stop'] is List) {
        final stop = hooks['Stop'] as List;
        final kept = _withoutHandlers(stop, (handler) {
          if (_legacyIndexHook(handler)) return true;
          if (handler is Map &&
              '${handler['command']}'.contains('wayfinder index ')) {
            plan.messages.add('Kept a customized Stop hook in ${file.path}.');
          }
          return false;
        });
        if (!_equal(stop, kept)) {
          changed = true;
          hooks.remove('Stop');
          if (kept.isNotEmpty) hooks['Stop'] = kept;
        }
      }
      if (startup) {
        final start = hooks.containsKey('SessionStart')
            ? hooks['SessionStart']
            : <Object?>[];
        if (start is! List) {
          _fail('${file.path} SessionStart must be an array.');
        }
        const command = {'type': 'command', 'command': _sessionCommand};
        final handler = {...command, 'timeout': timeout};
        // The installer emits only standalone, unconditional groups.
        // Moving a scoped command to a new group would widen its matcher.
        final managed = {
          'hooks': [handler],
        };
        final updated = [
          for (final group in start)
            if (!_equal(group, managed) &&
                !_equal(group, {
                  'hooks': [command],
                }))
              group,
        ];
        // Don't run the same command twice when a user has edited our
        // timeout or given the handler its own group settings.
        if (!updated.any(
          (group) =>
              group is Map &&
              group['hooks'] is List &&
              (group['hooks'] as List).any(
                (item) =>
                    item is Map &&
                    item['type'] == 'command' &&
                    item['command'] == _sessionCommand,
              ),
        )) {
          updated.add(managed);
        }
        if (!_equal(start, updated)) {
          changed = true;
          hooks['SessionStart'] = updated;
        }
      }
      if (changed) {
        if (hooks.isEmpty) {
          config.remove('hooks');
        } else {
          config['hooks'] = hooks;
        }
        if (config.isEmpty) {
          file.after = null;
        } else {
          file.setJson(config);
        }
      }
    }
    if (!startup) return;
    final instructions = plan.read('AGENTS.md');
    final existing = instructions.after ?? '';
    const block = '$_routingStart\n$wayfinderSessionContext\n$_routingEnd';
    if (existing.contains(_routingStart) || existing.contains(_routingEnd)) {
      if (_routingStart.allMatches(existing).length != 1 ||
          _routingEnd.allMatches(existing).length != 1 ||
          !existing.replaceAll('\r\n', '\n').contains(block)) {
        _fail(
          'AGENTS.md contains an incomplete or edited Wayfinder session block.',
        );
      }
    } else {
      final separator = existing.isEmpty || existing.endsWith('\n\n')
          ? ''
          : existing.endsWith('\n')
          ? '\n'
          : '\n\n';
      instructions.after = '$existing$separator$block\n';
    }
    plan.messages.add(
      'Configured session context for Claude, Codex and Gemini; '
      'AGENTS.md supplies startup instructions for Grok. '
      'Review and trust the hooks in each client before use.',
    );
  }

  List<Object?> _withoutHandlers(
    List<Object?> groups,
    bool Function(Object?) remove,
  ) {
    final kept = <Object?>[];
    for (final group in groups) {
      if (group case {'hooks': final List<Object?> handlers}) {
        final remaining = handlers.where((entry) => !remove(entry)).toList();
        if (remaining.length != handlers.length) {
          if (remaining.isNotEmpty) {
            kept.add({...group, 'hooks': remaining});
          } else if (group.length != 1) {
            // Dropping the last handler would also discard user group settings.
            kept.add(group);
          }
          continue;
        }
      }
      kept.add(group);
    }
    return kept;
  }

  // The old installer interpolated bundle paths without quoting. Only a
  // single unambiguous path argument and the original suffixes are ours.
  static bool _legacyIndexHook(Object? entry) {
    if (entry case {'type': 'command', 'command': final String command}) {
      const claude = r'cd "$CLAUDE_PROJECT_DIR" && wayfinder index ';
      const codex =
          r'cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)" && wayfinder index ';
      for (final (prefix, suffix, field, value) in [
        (claude, ' --detach', 'async', true),
        (codex, ' --detach --output=json', 'timeout', 10),
        (codex, ' --detach --output=json || printf "{}"', 'timeout', 10),
      ]) {
        if (command.startsWith(prefix) &&
            command.length > prefix.length + suffix.length &&
            command.endsWith(suffix) &&
            (entry.length == 2 || entry.length == 3 && entry[field] == value)) {
          final path = command.substring(
            prefix.length,
            command.length - suffix.length,
          );
          return _simpleBundle(path);
        }
      }
    }
    return false;
  }

  static bool _simpleBundle(String path) =>
      RegExp(r'^[a-zA-Z0-9_.][a-zA-Z0-9_./-]*$').hasMatch(path) &&
      !path.split('/').contains('..') &&
      p.posix.normalize(path) == path;

  void _planGitHooks(_SetupPlan plan, String bundle) {
    final quoted = "'${bundle.replaceAll("'", r"'\''")}'";
    for (final (name, change) in [
      ('post-merge', 'a pull or merge'),
      ('post-checkout', 'a checkout'),
      ('post-rewrite', 'a rebase or amend'),
    ]) {
      String script(
        String argument, {
        bool legacy = false,
        bool unguarded = false,
      }) {
        final sinceMerge =
            'git diff --quiet ORIG_HEAD HEAD -- $argument 2>/dev/null && exit 0\n';
        final guard = switch (name) {
          'post-checkout' =>
            '[ "\$3" = 1 ] || exit 0\n'
                'case "\$1" in *[!0]*) ;; *) exit 0 ;; esac\n'
                'git diff --quiet "\$1" "\$2" -- $argument && exit 0\n',
          'post-rewrite' when !legacy =>
            'if [ "\$1" = amend ]; then\n'
                '  read -r old new rest || exit 0\n'
                '  git diff --quiet "\$old" "\$new" -- $argument && exit 0\n'
                'else\n'
                '  $sinceMerge'
                'fi\n',
          _ => sinceMerge,
        };
        return '#!/bin/sh\n'
            '# Refresh the Wayfinder index when $change changed the bundle.\n'
            'command -v wayfinder >/dev/null 2>&1 || exit 0\n'
            '${unguarded ? '' : guard}'
            'wayfinder index $argument --detach >/dev/null 2>&1 || true\n';
      }

      final hook = plan.read(p.join('.githooks', name));
      final expected = script(quoted);
      if (hook.after != null &&
          !{
            expected,
            if (name == 'post-rewrite') script(quoted, legacy: true),
            if (_simpleBundle(bundle)) ...[
              script(bundle, legacy: true),
              script(bundle, unguarded: true),
            ],
          }.contains(hook.after)) {
        _fail(
          'Refusing to replace unmanaged hook ${hook.path}. '
          'Move it aside or run setup without --hooks.',
        );
      }
      hook.after = expected;
      hook.executable = !Platform.isWindows;
    }
    plan.messages.add('Configured index refresh hooks for git (.githooks/).');
  }

  /// Returns a reason to leave Git alone, or null to enable the new hooks.
  Future<String?> _gitActivation(String project) async {
    try {
      final root = await _run('git', [
        '-C',
        project,
        'rev-parse',
        '--show-prefix',
      ]);
      if (root.exitCode != 0) {
        return 'Git worktree unavailable. Once you have a worktree, rerun $_hookSetup';
      }
      if ('${root.stdout}'.replaceFirst(RegExp(r'\r?\n$'), '').isNotEmpty) {
        return 'Nested project: left core.hooksPath unchanged. Run setup --hooks '
            'at the Git root with --bundle=<project>/<bundle>, or index explicitly.';
      }
      final current = await _run('git', [
        '-C',
        project,
        'config',
        '--get',
        'core.hooksPath',
      ]);
      if (current.exitCode == 1) {
        // A new core.hooksPath would also turn off every default Git
        // hook, including those shared across linked worktrees.
        final result = await _run('git', [
          '-C',
          project,
          'rev-parse',
          '--git-path',
          'hooks',
        ]);
        if (result.exitCode != 0) {
          _fail('Cannot locate the default Git hooks. ${result.stderr}');
        }
        final location = '${result.stdout}'.replaceFirst(RegExp(r'\r?\n$'), '');
        final hooks = Directory(
          p.join(project, location.isEmpty ? '.git/hooks' : location),
        );
        final type = _type(hooks.path);
        if (type == FileSystemEntityType.notFound) return null;
        if (type != FileSystemEntityType.directory ||
            hooks
                .listSync(followLinks: false)
                .any(
                  (entry) =>
                      !entry.path.endsWith('.sample') &&
                      (entry is Link ||
                          entry is File &&
                              (Platform.isWindows ||
                                  entry.statSync().mode & 0x49 != 0)),
                )) {
          return 'Kept existing Git hooks in ${hooks.path}. Call the corresponding '
              '.githooks/ scripts from those hooks to refresh the index.';
        }
        return null;
      }
      if (current.exitCode != 0) {
        _fail('Cannot inspect core.hooksPath. ${current.stderr}');
      }
      final path = '${current.stdout}'.trimRight();
      if (path == '.githooks') return 'Git hooks already enabled.';
      return 'Note: core.hooksPath is $path; call .githooks/ from those hooks to '
          'refresh the index.';
    } on ProcessException {
      return 'Git is unavailable. Once Git is available, rerun $_hookSetup';
    }
  }

  Future<List<String>> _bundledSkills() async {
    final source = Directory(skillsSource);
    final names = <String>[
      if (await source.exists())
        await for (final entry in source.list(followLinks: false))
          if (entry is Directory &&
              await File(p.join(entry.path, 'SKILL.md')).exists())
            p.basename(entry.path),
    ]..sort();
    if (names.isEmpty) {
      throw const WayfinderException(
        'setup-failed',
        'This Wayfinder installation has no bundled skills. Reinstall the '
            'complete runtime, or install the Claude Code plugin.',
      );
    }
    return names;
  }

  Future<void> _installClaude(List<String> names) async {
    final plugin = await _pluginInstalled();
    if (plugin == true) {
      _out('Claude Code: provided by the $_plugin plugin.');
      return;
    }
    if (plugin == false) {
      // Adding an already-registered marketplace fails harmlessly; install
      // then reports whether the plugin is really available.
      await _claude(['plugin', 'marketplace', 'add', _marketplace]);
      if (await _claude(['plugin', 'install', _plugin, '--scope', 'user'])) {
        _out(
          'Claude Code: installed the $_plugin plugin with its skills and MCP '
          'server. Restart Claude Code or run /reload-plugins.',
        );
        return;
      }
      _out(
        'Claude Code: plugin installation failed; installing skills instead.',
      );
    }
    await _copyAll(_claudeSkills, names, 'Claude Code (~/.claude/skills)');
  }

  /// Whether the plugin is installed, or null when the claude CLI is unusable.
  Future<bool?> _pluginInstalled() async {
    final ProcessResult result;
    try {
      result = await _run('claude', ['plugin', 'list', '--json']);
    } on ProcessException {
      return null;
    }
    if (result.exitCode != 0) return null;
    try {
      final plugins = jsonDecode(result.stdout as String);
      return plugins is List &&
          plugins.any((plugin) => plugin is Map && plugin['id'] == _plugin);
    } on FormatException {
      return null;
    }
  }

  Future<bool> _claude(List<String> arguments) async {
    try {
      return (await _run('claude', arguments)).exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  Future<void> _copyAll(String base, List<String> names, String label) async {
    await Directory(base).create(recursive: true);
    final installed = <String>[];
    final kept = <String>[];
    for (final name in names) {
      final target = Directory(p.join(base, name));
      if (await target.exists() &&
          !await File(p.join(target.path, skillMarker)).exists()) {
        kept.add(name);
        continue;
      }
      final staged = Directory(p.join(base, '.$name.wayfinder-$pid'));
      if (await staged.exists()) await staged.delete(recursive: true);
      await _copyTree(Directory(p.join(skillsSource, name)), staged);
      await File(
        p.join(staged.path, skillMarker),
      ).writeAsString('$wayfinderVersion\n');
      if (await target.exists()) await target.delete(recursive: true);
      await staged.rename(target.path);
      installed.add(name);
    }
    // A skill dropped from the family must not linger at an old version.
    for (final name in await _managed(base)) {
      if (!names.contains(name)) {
        await Directory(p.join(base, name)).delete(recursive: true);
      }
    }
    _out(
      '$label: installed ${installed.isEmpty ? 'no skills' : installed.join(', ')} '
      '($wayfinderVersion).',
    );
    for (final name in kept) {
      _out(
        '$label: kept $name, which Wayfinder did not install. The skills '
        'reference each other, so replace it to keep the family consistent.',
      );
    }
  }

  Future<void> _report(String base, List<String> names, String label) async {
    for (final name in names) {
      final target = Directory(p.join(base, name));
      final marker = File(p.join(target.path, skillMarker));
      final state = await marker.exists()
          ? (await marker.readAsString()).trim()
          : await target.exists()
          ? 'not installed by Wayfinder'
          : 'not installed';
      _out('$label: $name $state');
    }
  }

  Future<void> _removeManaged(String base, String label) async {
    final managed = await _managed(base);
    for (final name in managed) {
      await Directory(p.join(base, name)).delete(recursive: true);
    }
    _out(
      '$label: removed ${managed.isEmpty ? 'no skills' : managed.join(', ')}.',
    );
  }

  Future<List<String>> _managed(String base) async {
    final directory = Directory(base);
    if (!await directory.exists()) return [];
    return [
      await for (final entry in directory.list(followLinks: false))
        if (entry is Directory &&
            !p.basename(entry.path).startsWith('.') &&
            await File(p.join(entry.path, skillMarker)).exists())
          p.basename(entry.path),
    ]..sort();
  }
}

Never _fail(String message) =>
    throw WayfinderException('setup-failed', message);

bool _equal(Object? left, Object? right) {
  if (left is Map && right is Map) {
    return left.length == right.length &&
        left.keys.every(
          (key) => right.containsKey(key) && _equal(left[key], right[key]),
        );
  }
  if (left is List && right is List) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (!_equal(left[i], right[i])) return false;
    }
    return true;
  }
  return left == right;
}

FileSystemEntityType _type(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false);

void _checkDirectory(String path) {
  final type = _type(path);
  if (type == FileSystemEntityType.notFound) {
    final parent = p.dirname(path);
    if (parent != path) _checkDirectory(parent);
    return;
  }
  if (type != FileSystemEntityType.directory ||
      !p.equals(Directory(path).resolveSymbolicLinksSync(), path)) {
    _fail('Expected an unlinked directory at $path.');
  }
}

typedef _Snapshot = ({String text, int mode});

/// Only setup's known UTF-8 text files participate. Reject a BOM on a hook
/// as an edit and preserve it on other files, including changed documents.
_Snapshot? _snapshot(File file) {
  _checkDirectory(file.parent.path);
  final type = _type(file.path);
  if (type == FileSystemEntityType.notFound) return null;
  if (type != FileSystemEntityType.file) {
    _fail('Expected an unlinked regular file at ${file.path}.');
  }
  final bytes = file.readAsBytesSync();
  final bom =
      bytes.length >= 3 &&
      bytes[0] == 0xef &&
      bytes[1] == 0xbb &&
      bytes[2] == 0xbf;
  try {
    return (
      text: '${bom ? '\ufeff' : ''}${utf8.decode(bytes)}',
      mode: file.statSync().mode,
    );
  } on FormatException {
    _fail('${file.path} is not valid UTF-8.');
  }
}

class _SetupFile {
  _SetupFile(this.file) : before = _snapshot(file);
  final File file;
  String get path => file.path;
  final _Snapshot? before;
  late String? after = before?.text;
  bool executable = false;
  bool get changed =>
      before?.text != after || (executable && (before!.mode & 0x40) == 0);

  Map<String, Object?> json() {
    if (after == null) return {};
    try {
      final text = after!;
      final decoded = jsonDecode(
        text.startsWith('\ufeff') ? text.substring(1) : text,
      );
      if (decoded is! Map<String, Object?>) {
        _fail('$path must contain a JSON object.');
      }
      return decoded;
    } on FormatException {
      _fail('$path is not valid JSON.');
    }
  }

  void setJson(Map<String, Object?> config) {
    final bom = before?.text.startsWith('\ufeff') == true ? '\ufeff' : '';
    after = '$bom${const JsonEncoder.withIndent('  ').convert(config)}\n';
  }

  Directory? scratch;
  File get backup => File(p.join(scratch!.path, 'before'));
  File get staged => File(p.join(scratch!.path, 'after'));
  _Snapshot? written;
  bool applied = false;
  bool retain = false;

  void check() {
    if (_snapshot(file) != (applied ? written : before)) {
      _fail('$path changed during setup. Retry setup.');
    }
  }

  // A restrictive umask can strip group or other bits during File.copy.
  // Restore them only on our private copy, never on the live destination.
  Future<void> _copy(File target, RunProcess run) async {
    file.copySync(target.path);
    final mode = before!.mode;
    if (!Platform.isWindows && target.statSync().mode != mode) {
      final result = await run('chmod', [
        (mode & 0x1ff).toRadixString(8),
        target.path,
      ]);
      if (result.exitCode != 0 || _snapshot(target) != before) {
        _fail('Could not preserve permissions for $path.');
      }
      check();
    }
  }

  Future<void> apply(RunProcess run) async {
    check();
    if (!changed) return;
    scratch = file.parent.createTempSync('.wayfinder-setup-');
    if (before != null) await _copy(backup, run);
    if (after != null) {
      // Copy first so settings and instructions keep their permissions.
      if (before != null) await _copy(staged, run);
      staged.writeAsStringSync(after!);
      if (executable) {
        final chmod = await run('chmod', ['+x', staged.path]);
        if (chmod.exitCode != 0) {
          _fail('Could not make $path executable. ${chmod.stderr}');
        }
      }
      written = _snapshot(staged);
      if (written?.text != after) _fail('Staged contents changed for $path.');
    }
    if (before != null && _snapshot(backup) != before) {
      _fail('Could not save a matching backup for $path.');
    }
    check();
    if (after == null) {
      file.deleteSync();
    } else {
      staged.renameSync(path);
    }
    applied = true;
  }

  void undo() {
    if (!applied) return;
    check();
    if (before == null) {
      file.deleteSync();
    } else {
      if (_snapshot(backup) != before) _fail('Backup changed for $path.');
      backup.renameSync(path);
    }
  }

  void discard() {
    if (scratch == null || retain) return;
    _checkDirectory(file.parent.path);
    _checkDirectory(scratch!.path);
    if (_type(staged.path) == FileSystemEntityType.file &&
        _snapshot(staged)?.text == after) {
      staged.deleteSync();
    }
    if (_type(backup.path) == FileSystemEntityType.file &&
        _snapshot(backup) == before) {
      backup.deleteSync();
    }
    scratch!.deleteSync();
  }
}

/// Preflight every input, publish only changed files, then activate Git last.
/// A later failure rolls back independent files only while their installed
/// bytes and permissions still match. Keep backups on incomplete recovery.
class _SetupPlan {
  _SetupPlan(this.root, this.run, this.out);
  final String root;
  final RunProcess run;
  final void Function(String) out;
  final messages = <String>[];
  final files = <_SetupFile>[];

  _SetupFile read(String relative) {
    final file = _SetupFile(File(p.join(root, relative)));
    files.add(file);
    return file;
  }

  void verify() {
    for (final file in files) {
      file.check();
    }
  }

  Future<void> apply(Future<void> Function() activate) async {
    final created = <Directory>[];
    try {
      verify();
      for (final file in files) {
        final parent = file.file.parent;
        if (file.changed &&
            _type(parent.path) == FileSystemEntityType.notFound) {
          _checkDirectory(parent.path);
          parent.createSync();
          created.add(parent);
        }
        await file.apply(run);
      }
      verify();
      await activate();
    } catch (error) {
      final partial = <String>[];
      for (final file in files.reversed) {
        try {
          file.undo();
        } catch (_) {
          file.retain = file.before != null;
          partial.add(
            file.retain
                ? '${file.path} (backup ${file.backup.path})'
                : file.path,
          );
        }
      }
      if (partial.isNotEmpty) {
        _fail('$error Partial setup: could not restore ${partial.join(', ')}.');
      }
      rethrow;
    } finally {
      for (final file in files) {
        try {
          file.discard();
        } catch (_) {
          out('Check temporary setup files in ${file.scratch?.path}.');
        }
      }
      for (final directory in created.reversed) {
        try {
          if (_type(directory.path) == FileSystemEntityType.directory &&
              directory.listSync(followLinks: false).isEmpty) {
            directory.deleteSync();
          }
        } on FileSystemException {
          out('Check setup directory ${directory.path}.');
        }
      }
    }
    messages.forEach(out);
  }
}

Future<void> _copyTree(Directory source, Directory target) async {
  await for (final entry in source.list(recursive: true, followLinks: false)) {
    if (entry is! File) continue;
    final destination = File(
      p.join(target.path, p.relative(entry.path, from: source.path)),
    );
    await destination.parent.create(recursive: true);
    await entry.copy(destination.path);
  }
}

Future<ProcessResult> _runProcess(String executable, List<String> arguments) =>
    Process.run(executable, arguments, runInShell: Platform.isWindows);
