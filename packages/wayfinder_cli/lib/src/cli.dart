import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ack/ack.dart';
import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:wayfinder/project.dart';
import 'package:wayfinder/wayfinder.dart'
    show internalErrorJson, internalErrorSarif, toSarif;
import 'package:wayfinder_embeddings/knowledge_store.dart';

import 'agent_setup.dart';
import 'mcp_server.dart';
import 'messages.dart';
import 'native_runtime.dart';
import 'runtime_installation.dart';
import 'update.dart';
import 'version.dart';

typedef WayfinderMcpServerFactory =
    WayfinderMcpServer Function({
      String? rootPath,
      Directory? workingDirectory,
      WayfinderKnowledgeStore? knowledge,
      WayfinderProfileResolver? profileResolver,
    });

/// CLI spelling, query JSON field and help for each filter. Query validates
/// duplicate values. Search intentionally collapses them into sets.
enum _Filter {
  tag('tag', 'tags', 'Match any exact tag'),
  requiredTag('require-tag', 'required_tags', 'Require every specified tag'),
  type('type', 'types', 'Match any exact concept type'),
  status(
    'status',
    'statuses',
    'Match any exact status; absent status is stable',
  ),
  prefix('path-prefix', 'path_prefixes', 'Match any concept path prefix'),
  title(
    'title-contains',
    'title_contains',
    'Literal case-insensitive title substring.',
    multiple: false,
  ),
  description(
    'description-contains',
    'description_contains',
    'Literal case-insensitive description substring.',
    multiple: false,
  );

  const _Filter(this.flag, this.field, this.help, {this.multiple = true});

  final String flag;
  final String field;
  final String help;
  final bool multiple;

  static void addTo(ArgParser parser) {
    for (final filter in values) {
      if (filter.multiple) {
        parser.addMultiOption(
          filter.flag,
          splitCommas: true,
          help: '${filter.help} (comma-separated or repeatable).',
        );
      } else {
        parser.addOption(filter.flag, help: filter.help);
      }
    }
  }
}

/// Wayfinder's application commands; validation shares the existing public API.
class WayfinderCli {
  WayfinderCli({
    void Function(String)? out,
    void Function(String)? err,
    WayfinderKnowledgeStore Function()? knowledge,
    WayfinderMcpServerFactory? mcpServer,
    AgentSetup Function(void Function(String) out)? agentSetup,
    Updater Function(void Function(String) out)? updater,
    ReleaseChecker Function()? releases,
    WayfinderProfileResolver Function()? profileResolver,
    Directory? workingDirectory,
    bool? notices,
    Future<void> Function(List<String> arguments)? spawnDetached,
    Duration? backgroundLimit,
    Duration? bundlePoll,
    Never Function(int code)? terminate,
  }) : _spawnDetached = spawnDetached ?? _startDetached,
       _backgroundLimit = backgroundLimit ?? _defaultBackgroundLimit,
       _bundlePoll = bundlePoll ?? const Duration(seconds: 5),
       _terminate = terminate ?? exit,
       _out = out ?? stdout.writeln,
       _err = err ?? stderr.writeln,
       _knowledgeOverride = knowledge,
       _mcpServer = mcpServer ?? WayfinderMcpServer.new,
       _agentSetup = agentSetup ?? ((out) => AgentSetup(out: out)),
       _updaterFactory = updater,
       _profileResolverFactory = profileResolver,
       _workingDirectory = workingDirectory ?? Directory.current,
       _releases = releases ?? _noticeReleases,
       _notices = notices ?? _interactive();

  final void Function(String) _out;
  final void Function(String) _err;
  final WayfinderKnowledgeStore Function()? _knowledgeOverride;
  final WayfinderMcpServerFactory _mcpServer;
  final AgentSetup Function(void Function(String) out) _agentSetup;
  final Updater Function(void Function(String) out)? _updaterFactory;
  final ReleaseChecker Function() _releases;
  final WayfinderProfileResolver Function()? _profileResolverFactory;
  final Directory _workingDirectory;
  final bool _notices;
  final Future<void> Function(List<String> arguments) _spawnDetached;
  final Duration _backgroundLimit;
  final Duration _bundlePoll;
  final Never Function(int code) _terminate;

  static const _defaultBackgroundLimit = Duration(minutes: 30);

  WayfinderKnowledgeStore _knowledge() =>
      _knowledgeOverride?.call() ?? openKnowledgeStore();

  WayfinderProfileResolver _profileResolver() =>
      _profileResolverFactory?.call() ??
      WayfinderProfileResolver(dataDirectory: WayfinderDataDirectory.resolve());

  /// Relaunches this command outside the caller's process group. A compiled
  /// executable reruns itself; `dart run` also needs its script.
  static Future<void> _startDetached(List<String> arguments) async {
    final script = Platform.script.toFilePath();
    final interpreted = ['.dart', '.dill', '.snapshot'].any(script.endsWith);
    await Process.start(Platform.resolvedExecutable, [
      if (interpreted) ...[...Platform.executableArguments, script],
      ...arguments,
    ], mode: ProcessStartMode.detached);
  }

  /// Runs the index `--detach` started. One runs per machine, and it stops
  /// once it outlives [_backgroundLimit] or its bundle directory disappears.
  /// Native embedding cannot be cancelled, so stopping ends the process; the
  /// next successful index reclaims the abandoned generation.
  Future<int> _indexInBackground(String bundle, {required bool force}) async {
    final knowledge = _knowledge();
    final slot = await _BackgroundSlot.claim(knowledge.dataDirectory);
    // Another background index started first; the next trigger refreshes.
    if (slot == null) return 0;
    final root = Directory(_resolvePath(bundle)).absolute;
    final stop = Completer<int>();
    final deadline = Timer(_backgroundLimit, () {
      if (!stop.isCompleted) stop.complete(124);
    });
    final watch = Timer.periodic(_bundlePoll, (_) {
      if (!stop.isCompleted && !root.existsSync()) stop.complete(2);
    });
    try {
      final code = await Future.any([
        knowledge.index(_explicitBundle(bundle), force: force).then((_) => 0),
        stop.future,
      ]);
      if (code != 0) _terminate(code);
      return 0;
    } finally {
      deadline.cancel();
      watch.cancel();
      await slot.release();
    }
  }

  // Agents, CI and MCP clients never trigger the network check.
  static bool _interactive() {
    final environment = Platform.environment;
    return stderr.hasTerminal &&
        !environment.containsKey('WAYFINDER_NO_UPDATE_CHECK') &&
        !environment.containsKey('CI');
  }

  static ReleaseChecker _noticeReleases() => ReleaseChecker(
    dataDirectory: WayfinderDataDirectory.resolve(),
    timeout: const Duration(seconds: 2),
  );

  Future<int> run(List<String> arguments) async {
    final code = await _run(arguments);
    final command = arguments.firstOrNull;
    if (_notices &&
        command != null &&
        !command.startsWith('-') &&
        !(command == 'validate' && _requestedOutput(arguments) != null) &&
        !{
          'mcp',
          'query',
          'lookup',
          'prune',
          'cleanup',
          'update',
          'session-context',
        }.contains(command)) {
      await _notifyNewerRelease();
    }
    return code;
  }

  // A parse failure has no ArgResults. Recover an unambiguous output
  // request, respecting option arguments and the positional delimiter.
  static String? _requestedOutput(List<String> arguments, [ArgParser? parser]) {
    final command = arguments.firstOrNull;
    if (command != 'validate' && command != 'query' && command != 'lookup') {
      return null;
    }
    final values = <String>{};
    for (var i = 1; i < arguments.length; i++) {
      final arg = arguments[i];
      if (arg == '--') break;
      if (arg == '--output' && i + 1 < arguments.length) {
        values.add(arguments[++i]);
      } else if (arg.startsWith('--output=')) {
        values.add(arg.substring('--output='.length));
      } else if (arg.startsWith('--') &&
          parser?.commands[command]?.options[arg.substring(2)]?.isFlag ==
              false) {
        i++;
      }
    }
    if (values.length != 1) return null;
    return switch (values.single) {
      'json' => 'json',
      'sarif' when command == 'validate' => 'sarif',
      _ => null,
    };
  }

  /// Mentions a newer release on stderr, at most one network check a day.
  Future<void> _notifyNewerRelease() async {
    try {
      final latest = await _releases().latest();
      if (latest != null && compareVersions(latest, wayfinderVersion) > 0) {
        _err(
          'A newer Wayfinder is available: $latest (current '
          '$wayfinderVersion). Run wayfinder update.',
        );
      }
    } on Object {
      // An update check never changes a command's result.
    }
  }

  Future<int> _run(List<String> arguments) async {
    final parser = ArgParser()
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addFlag('version', negatable: false);
    for (final name in ['validate', 'index', 'status', 'search']) {
      final command = ArgParser()
        ..addFlag('help', abbr: 'h', negatable: false)
        ..addOption(
          'output',
          allowed: ['text', 'json', if (name == 'validate') 'sarif'],
          defaultsTo: 'text',
          help: name == 'validate'
              ? 'Output format; sarif is a SARIF 2.1.0 log for code scanning.'
              : null,
        );
      if (name == 'validate') {
        command
          ..addOption(
            'config',
            help: 'Project wayfinder.json path (defaults beside the bundle).',
          )
          ..addFlag(
            'fix',
            negatable: false,
            help:
                "Write the files the selected Profile's fixable rules "
                'generate, then validate. Never writes when OKF fails.',
          );
      }
      if (name == 'index') {
        command
          ..addOption('bundle', help: 'Index only this project bundle name.')
          ..addFlag(
            'force',
            negatable: false,
            help: 'Discard the saved index and re-embed every passage.',
          )
          ..addFlag(
            'progress',
            negatable: false,
            help: 'Show foreground indexing progress on stderr.',
          )
          ..addFlag(
            'detach',
            negatable: false,
            help:
                'Return at once; index in the background if anything changed. '
                'One background index runs at a time, for at most '
                '${_defaultBackgroundLimit.inMinutes} minutes.',
          )
          // The process --detach starts; not for direct use.
          ..addFlag('background', negatable: false, hide: true);
      }
      if (name == 'search') {
        command.addOption(
          'bundle',
          help: 'Search only this project bundle name.',
        );
        _Filter.addTo(command);
        command.addOption(
          'limit',
          help: 'Maximum context passages (1–100; default 5).',
        );
      }
      parser.addCommand(name, command);
    }
    parser.addCommand(
      'lookup',
      ArgParser()
        ..addFlag('help', abbr: 'h', negatable: false)
        ..addOption('output', allowed: ['text', 'json'], defaultsTo: 'text')
        ..addOption('bundle', help: 'Look up only this project bundle name.')
        ..addFlag(
          'cell',
          negatable: false,
          help: 'Match a whole Markdown table cell instead of an identifier.',
        )
        ..addMultiOption(
          'status',
          splitCommas: true,
          help: 'Match any exact status (repeatable). Absent status is stable.',
        )
        ..addOption(
          'limit',
          defaultsTo: '20',
          help: 'Maximum matching lines (1–100).',
        ),
    );
    final queryCommand = ArgParser()
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addOption('output', allowed: ['text', 'json'], defaultsTo: 'text')
      ..addOption('bundle')
      ..addOption('saved')
      ..addOption('limit', defaultsTo: '100')
      ..addOption('offset', defaultsTo: '0')
      ..addMultiOption('select')
      ..addMultiOption('order-by', help: 'field[:asc|desc], repeatable.')
      ..addOption('group-by', allowed: ['type', 'effective_status']);
    _Filter.addTo(queryCommand);
    parser.addCommand('query', queryCommand);
    parser.addCommand(
      'graph',
      ArgParser()
        ..addFlag('help', abbr: 'h', negatable: false)
        ..addOption(
          'output',
          allowed: wayfinderGraphOutputs,
          defaultsTo: 'json',
          help:
              'Graph output format. mermaid and dot are text for an external '
              'preview.',
        )
        ..addMultiOption(
          'type',
          valueHelp: 'TYPE',
          splitCommas: false,
          help: 'Include concepts with these types.',
        )
        ..addMultiOption(
          'path-prefix',
          valueHelp: 'PREFIX',
          splitCommas: false,
          help: 'Include concepts under these bundle path prefixes.',
        )
        ..addMultiOption(
          'resolution',
          valueHelp: 'STATE',
          allowed: wayfinderGraphResolutions(),
          help: 'Include edges with these resolution states.',
        ),
    );
    parser.addCommand(
      'prune',
      ArgParser()
        ..addFlag('help', abbr: 'h', negatable: false)
        ..addFlag(
          'dry-run',
          negatable: false,
          help: 'Required. Inspect only Profile mirrors and clone staging.',
        )
        ..addOption('output', allowed: ['text', 'json'], defaultsTo: 'text'),
    );
    for (final name in ['get', 'upgrade']) {
      parser.addCommand(
        name,
        ArgParser()
          ..addFlag('help', abbr: 'h', negatable: false)
          ..addOption('output', allowed: ['text', 'json'], defaultsTo: 'text'),
      );
    }
    parser.addCommand(
      'mcp',
      ArgParser()..addFlag('help', abbr: 'h', negatable: false),
    );
    final skills = ArgParser()..addFlag('help', abbr: 'h', negatable: false);
    for (final action in ['install', 'status', 'remove']) {
      skills.addCommand(
        action,
        ArgParser()
          ..addFlag('help', abbr: 'h', negatable: false)
          ..addOption(
            'agent',
            allowed: ['all', 'claude', 'agents'],
            defaultsTo: 'all',
            help:
                'Claude Code, ~/.agents/skills readers such as Codex, or both.',
          ),
      );
    }
    parser.addCommand('skills', skills);
    // Hook adapters need the same JSON on every platform, without retrieval
    // or an update check merely to supply model instructions.
    parser.addCommand(
      'session-context',
      ArgParser()..addFlag('help', abbr: 'h', negatable: false),
    );
    parser.addCommand(
      'setup',
      ArgParser()
        ..addFlag('help', abbr: 'h', negatable: false)
        ..addOption(
          'bundle',
          help: 'Bind MCP to one bundle path instead of all project bundles.',
        )
        ..addFlag(
          'force',
          negatable: false,
          help: 'Replace a different wayfinder server entry.',
        )
        ..addFlag(
          'session-hooks',
          negatable: false,
          help:
              'Prompt agents to load use-wayfinder at session start '
              '(Claude, Codex, Gemini hooks; Grok via AGENTS.md).',
        )
        ..addFlag(
          'hooks',
          negatable: false,
          help:
              'Refresh the index after pulls, branch switches, rebases and amendments '
              'that change the bundle.',
        ),
    );
    parser.addCommand(
      'cleanup',
      ArgParser()
        ..addFlag('help', abbr: 'h', negatable: false)
        ..addFlag(
          'dry-run',
          negatable: false,
          help:
              'Show eligible and retained runtimes without removing anything.',
        ),
    );
    parser.addCommand(
      'update',
      ArgParser()
        ..addFlag('help', abbr: 'h', negatable: false)
        ..addFlag(
          'check',
          negatable: false,
          help:
              'Only report whether a newer release exists. Cannot be combined with --version.',
        )
        ..addOption(
          'version',
          help: 'Install or repair this published version.',
        )
        ..addOption(
          'bundle',
          help: 'Check the saved index for this bundle after installing.',
        ),
    );
    String? structuredOutput;
    String message;
    var indexing = false;
    try {
      final options = parser.parse(arguments);
      if (options.flag('version')) {
        _out('wayfinder $wayfinderVersion');
        return 0;
      }
      if (options.flag('help')) {
        _out(
          'Wayfinder — local knowledge tools\n\n'
          'Usage: wayfinder <command> [arguments]\n\n'
          '  validate <bundle>          Check OKF and the selected Profile\n'
          '  index [<bundle>]          Update saved local embeddings for changes\n'
          '  status <bundle>           Verify the saved index without loading a model\n'
          '  query [<bundle>]        Query concept metadata or a saved view\n'
          '  lookup [<bundle>] <literal> Find exact identifiers or table cells in live files\n'
          '  search [<bundle>] <query> Search project bundles or an explicit path\n'
          '  graph <bundle>             Project the ordinary OKF relationship graph\n'
          '  get [<project>]            Resolve Profile sources and install their skills\n'
          '  upgrade [<project>]       Advance mutable Profile refs\n'
          '  prune --dry-run            Review Profile mirror candidates without deleting anything\n'
          '  mcp [<bundle>]             Serve project or single-bundle tools over MCP stdio\n'
          '  skills <install|status|remove>\n'
          '                             Manage the agent skills for this runtime\n'
          '  setup [<project>]          Configure the MCP server in .mcp.json\n'
          '  cleanup [--dry-run]        Remove obsolete installer-managed runtimes\n'
          '  update [--check]           Upgrade Wayfinder and its agent skills\n\n'
          'Run wayfinder <command> --help for options.',
        );
        return 0;
      }
      final command = options.command;
      if (command == null || options.rest.isNotEmpty) {
        throw const WayfinderException(
          'usage',
          'Choose validate, index, status, search, query, lookup, graph, get, upgrade, prune, cleanup, mcp, skills, setup or '
              'update. Run wayfinder --help.',
        );
      }
      final name = command.name!;
      indexing = name == 'index';
      if (name == 'prune') {
        if (command.flag('help')) {
          _out(
            'Usage: wayfinder prune --dry-run [options]\n\n'
            '${parser.commands[name]!.usage}',
          );
          return 0;
        }
        final json = command.option('output') == 'json';
        structuredOutput = json ? 'json' : null;
        if (!command.flag('dry-run') || command.rest.isNotEmpty) {
          throw const WayfinderException(
            'usage',
            'Use wayfinder prune --dry-run without a path. Only a Profile mirror preview is available.',
          );
        }
        return await _previewMirrors(json: json);
      }
      if (name == 'validate' || name == 'query' || name == 'lookup') {
        final output = command.option('output');
        structuredOutput = output == 'text' ? null : output;
      }
      if (name == 'session-context') {
        if (command.flag('help')) {
          _out('Usage: wayfinder session-context\n\nAgent startup context.');
          return 0;
        }
        if (command.rest.isNotEmpty) {
          throw const WayfinderException(
            'usage',
            'session-context accepts no arguments.',
          );
        }
        _json({
          'hookSpecificOutput': {
            'hookEventName': 'SessionStart',
            'additionalContext': wayfinderSessionContext,
          },
        });
        return 0;
      }
      if (name == 'get' || name == 'upgrade') {
        if (command.flag('help')) {
          _out(
            'Usage: wayfinder $name [<project>] [options]\n\n'
            '${parser.commands[name]!.usage}',
          );
          return 0;
        }
        if (command.rest.length > 1) {
          throw WayfinderException(
            'usage',
            '$name accepts at most one project.',
          );
        }
        final result = await _profileResolver().resolve(
          _resolvePath(command.rest.firstOrNull ?? '.'),
          upgrade: name == 'upgrade',
        );
        if (command.option('output') == 'json') {
          _json(result.toJson());
        } else {
          final state = result.upgraded
              ? 'upgraded'
              : result.reused
              ? 'already current'
              : 'resolved';
          final sources = result.packages.isEmpty ? 'Knowledge' : 'Profile';
          _out('$sources sources $state for ${_safe(result.projectRoot)}.');
          _out('Lock: ${_safe(result.lockPath)}');
          for (final skill in result.skills) {
            _out(
              '${skill.written ? 'Installed' : 'Current'} skill ${skill.id} '
              '→ ${skill.directories.join(', ')}',
            );
          }
          for (final directory in result.removedSkills) {
            _out('Removed skill $directory');
          }
          for (final source in result.knowledgeSources) {
            if (source.problem != null) continue;
            _out(
              '${source.written ? 'Copied' : 'Current'} knowledge source '
              '${source.id} → ${_safe(source.bundles.join(', '))}',
            );
          }
          for (final directory in result.removedKnowledge) {
            _out('Removed knowledge copy $directory');
          }
        }
        final problems = knowledgeSourceProblems(result.knowledgeSources);
        for (final message in problems) {
          _err('wayfinder: ${_safe(message)}');
        }
        return problems.isEmpty ? 0 : 2;
      }
      if (name == 'skills') {
        final action = command.command;
        if (command.flag('help') || action?.flag('help') == true) {
          _out(
            'Usage: wayfinder skills <install|status|remove> [options]\n\n'
            '${skills.commands['install']!.usage}',
          );
          return 0;
        }
        if (action == null ||
            command.rest.isNotEmpty ||
            action.rest.isNotEmpty) {
          throw const WayfinderException(
            'usage',
            'Choose skills install, status or remove.',
          );
        }
        final setup = _agentSetup(_out);
        final agent = action.option('agent')!;
        await switch (action.name) {
          'install' => setup.install(agent),
          'status' => setup.status(agent),
          _ => setup.remove(agent),
        };
        return 0;
      }
      if (name == 'cleanup') {
        if (command.flag('help')) {
          _out(
            'Usage: wayfinder cleanup [--dry-run]\n\n'
            'Keep the active and previous working native runtimes.\n\n'
            '${parser.commands[name]!.usage}',
          );
          return 0;
        }
        if (command.rest.isNotEmpty) {
          throw const WayfinderException(
            'usage',
            'cleanup accepts no arguments.',
          );
        }
        await RuntimeInstallation.running(
          _out,
        ).cleanup(dryRun: command.flag('dry-run'));
        return 0;
      }
      if (name == 'update') {
        if (command.flag('help')) {
          _out(
            'Usage: wayfinder update [options]\n\n'
            'Upgrades an installer-managed runtime and refreshes agent skills.\n\n'
            '${parser.commands['update']!.usage}',
          );
          return 0;
        }
        if (command.rest.isNotEmpty) {
          throw const WayfinderException(
            'usage',
            'update accepts no arguments.',
          );
        }
        final updater =
            _updaterFactory?.call(_out) ??
            Updater(
              out: _out,
              checker: ReleaseChecker(
                dataDirectory: WayfinderDataDirectory.resolve(),
              ),
              setup: _agentSetup(_out),
            );
        await updater.run(
          check: command.flag('check'),
          version: command.option('version'),
          bundle: switch (command.option('bundle')) {
            final String bundle when bundle.trim().isNotEmpty => _resolvePath(
              bundle,
            ),
            null => null,
            _ => throw const WayfinderException(
              'usage',
              '--bundle must be a bundle path.',
            ),
          },
        );
        return 0;
      }
      if (name == 'setup') {
        if (command.flag('help')) {
          _out(
            'Usage: wayfinder setup [<project>] [options]\n\n'
            'Adds the Wayfinder MCP server to <project>/.mcp.json (default: .).\n\n'
            '${parser.commands['setup']!.usage}',
          );
          return 0;
        }
        if (command.rest.length > 1) {
          throw const WayfinderException(
            'usage',
            'setup accepts at most one project.',
          );
        }
        await _agentSetup(_out).configureProject(
          _resolvePath(command.rest.firstOrNull ?? '.'),
          bundle: command.option('bundle'),
          force: command.flag('force'),
          hooks: command.flag('hooks'),
          sessionHooks: command.flag('session-hooks'),
        );
        return 0;
      }
      if (name == 'lookup') {
        if (command.flag('help')) {
          _out(
            'Usage: wayfinder lookup [<bundle>] <literal> [options]\n\n'
            'Find a case-sensitive whole identifier in live concepts. Quote literals containing spaces.\n'
            '${parser.commands[name]!.usage}',
          );
          return 0;
        }
        return await _lookup(command);
      }
      if (command.flag('help')) {
        _out(
          'Usage: wayfinder $name ${{'search', 'index', 'mcp', 'query'}.contains(name) ? '[<bundle>]' : '<bundle>'}${name == 'search' ? ' <query>' : ''} [options]\n\n${parser.commands[name]!.usage}',
        );
        return 0;
      }
      if (name == 'query') {
        return await _query(command);
      }
      if (name == 'search') {
        return await _search(command);
      }
      if (name == 'mcp') {
        if (command.rest.length > 1 ||
            (command.rest.isNotEmpty && command.rest.first.trim().isEmpty)) {
          throw const WayfinderException(
            'usage',
            'mcp accepts at most one bundle path.',
          );
        }
        final override = Platform.environment['WAYFINDER_KNOWLEDGE_DIR'];
        final rootPath =
            command.rest.firstOrNull ??
            (override == null || override.trim().isEmpty ? null : override);
        // Without an injected store, the server retains its encoder.
        await _mcpServer(
          rootPath: rootPath == null ? null : _resolvePath(rootPath),
          workingDirectory: _workingDirectory,
          knowledge: _knowledgeOverride?.call(),
          profileResolver: _profileResolver(),
        ).serve();
        return 0;
      }
      if (name == 'index' && command.rest.isEmpty) {
        if (command.flag('background') || command.flag('detach')) {
          throw const WayfinderException(
            'usage',
            'Background indexing requires an explicit bundle path.',
          );
        }
        final bundles = await _projectBundles(command.option('bundle'));
        final results = <Map<String, Object?>>[];
        final knowledge = _knowledge();
        await verifyModelOverride();
        for (final (i, bundle) in bundles.indexed) {
          final result = await knowledge.index(
            bundle,
            force: command.flag('force'),
            onProgress: _indexProgress(command, i + 1, bundles.length),
          );
          results.add({
            'name': bundle.name,
            'path': bundle.path,
            ...result.toJson(),
          });
          if (command.option('output') != 'json') {
            _printIndex(result);
          }
        }
        if (command.option('output') == 'json') _json({'bundles': results});
        return 0;
      }
      if (name == 'index' && command.option('bundle') != null) {
        throw const WayfinderException(
          'usage',
          'Use either an explicit bundle path or --bundle, not both.',
        );
      }
      if (command.rest.length != 1 || command.rest.first.trim().isEmpty) {
        throw WayfinderException('usage', '$name requires an explicit bundle.');
      }
      final bundle = command.rest.first;
      if (name == 'graph') {
        final result = await projectWayfinderGraph(
          _resolvePath(bundle),
          types: command.multiOption('type'),
          pathPrefixes: command.multiOption('path-prefix'),
          resolutions: command.multiOption('resolution'),
        );
        if (result.graph == null) {
          result.report!.toTextLines().forEach(_out);
          return result.exitCode;
        }
        _out(result.render(command.option('output')!));
        return 0;
      }
      final output = command.option('output');
      final json = output == 'json';
      if (name == 'status') {
        if (json) structuredOutput = 'json';
        final knowledge = _knowledge();
        final state = await knowledge.verify(_explicitBundle(bundle));
        final report = _indexStatus(state);
        if (json) {
          _json({'bundle': bundle, ...report});
        } else {
          final detail = report['reason'];
          _out(
            'Index for ${_safe(bundle)}: ${report['status']}.${detail == null ? '' : ' $detail'}',
          );
        }
        return 0;
      }
      if (name == 'validate') {
        final rawConfig = command.option('config');
        final result = commandValidation(
          await validateWithProfileSources(
            _resolvePath(bundle),
            configPath: rawConfig == null ? null : _resolvePath(rawConfig),
            resolver: _profileResolver(),
            fix: command.flag('fix'),
          ),
        );
        switch (output) {
          case 'json':
            _json(result.toJson());
          case 'sarif':
            _json(
              toSarif(
                result,
                bundlePath: _resolvePath(bundle),
                toolVersion: wayfinderVersion,
              ),
            );
          default:
            result.toTextLines().forEach(_out);
        }
        return result.exitCode;
      }
      if (name == 'index') {
        final force = command.flag('force');
        if (command.flag('background')) {
          return await _indexInBackground(bundle, force: force);
        }
        if (command.flag('detach')) {
          final knowledge = _knowledge();
          // An invalid explicit model fails here, as in the foreground,
          // rather than reporting a current index or a background failure.
          await verifyModelOverride();
          var state = switch (await knowledge.verify(_explicitBundle(bundle))) {
            KnowledgeIndexRefreshing() => 'running',
            KnowledgeIndexCurrent() when !force => 'current',
            _ => 'started',
          };
          if (state == 'started') {
            final slot = await _BackgroundSlot.claim(knowledge.dataDirectory);
            if (slot == null) {
              state = 'running';
            } else {
              await slot.release();
              await _spawnDetached([
                'index',
                p.absolute(_resolvePath(bundle)),
                '--background',
                if (force) '--force',
              ]);
            }
          }
          if (json) {
            _json({'bundle': bundle, 'detached': state});
          } else {
            _out(switch (state) {
              'current' => 'Index for ${_safe(bundle)} is current.',
              'running' =>
                'An index is already running; ${_safe(bundle)} was not '
                    'started.',
              _ => 'Indexing ${_safe(bundle)} in the background.',
            });
          }
          return 0;
        }
        final knowledge = _knowledge();
        await verifyModelOverride();
        final result = await knowledge.index(
          _explicitBundle(bundle),
          force: force,
          onProgress: _indexProgress(command, 1, 1),
        );
        if (json) {
          _json(result.toJson());
        } else {
          _printIndex(result);
        }
        return 0;
      }
      throw const WayfinderException('usage', 'Unknown command.');
    } on ArgParserException catch (error) {
      structuredOutput = _requestedOutput(arguments, parser);
      message =
          arguments.firstOrNull == 'search' &&
              arguments.any(
                (value) => value == '--mode' || value.startsWith('--mode='),
              )
          ? 'Search uses dense retrieval only. Remove the retired --mode option.'
          : error.message;
    } on WayfinderQueryRefused catch (error) {
      if (structuredOutput == 'json') {
        _json({'error': error.code, 'report': error.report.toJson()});
      }
      _err(_safe(error.message));
      return 1;
    } on WayfinderException catch (error) {
      message = commandMessage(error, indexing: indexing);
    } on FileSystemException catch (error) {
      message = '${error.message} (${error.path ?? ''})';
    } on FormatException catch (error) {
      message = error.message;
    } on Exception catch (error) {
      message = error.toString();
    } on ArgumentError catch (error) {
      message = error.message.toString();
    } on StateError catch (error) {
      message = error.message;
    }
    _err('wayfinder: ${_safe(message)}');
    switch (structuredOutput) {
      case 'json':
        _json(internalErrorJson(message));
      case 'sarif':
        _json(internalErrorSarif(message, toolVersion: wayfinderVersion));
    }
    return 2;
  }

  Future<int> _previewMirrors({required bool json}) async {
    const threshold = Duration(days: 30);
    final result = await _profileResolver().pruneMirrors(
      unusedFor: threshold,
      dryRun: true,
    );
    // Metadata and Git errors can contain private origins. Only display
    // validated cache entry names, never raw exceptions or source locations.
    String kind(ProfileMirrorPruneEntry entry) =>
        entry.reason == ProfileMirrorPruneReason.abandonedTemporary
        ? 'cloneStaging'
        : 'mirror';
    final busy = result.busy.map(p.basename).toList();
    final errors = [for (final error in result.errors) p.basename(error.path)];
    if (json) {
      _json({
        'dryRun': true,
        'scope': 'profileMirrors',
        'unusedDays': threshold.inDays,
        'candidates': [
          for (final entry in result.candidates)
            {
              'key': p.basename(entry.path),
              'kind': kind(entry),
              'reason': entry.reason.name,
              'evidence': {
                'inspection': entry.locked ? 'locked' : 'provisional',
                'pendingDeletion': entry.pendingDeletion,
                if (!entry.pendingDeletion &&
                    entry.reason == ProfileMirrorPruneReason.missingSource)
                  'missingChild': true,
                'firstObservation': entry.firstObservation,
                'lastUsed': entry.lastUsed?.toIso8601String(),
                'observedAt': entry.observedAt?.toIso8601String(),
                'createdAt': entry.createdAt?.toIso8601String(),
              },
              'estimatedLogicalBytes': entry.estimatedLogicalBytes,
              'retainedCopy': 'unknown',
            },
        ],
        'busy': busy,
        'errors': errors,
        'removed': [],
        'packageSnapshots': 'preserved',
        'installedSkills': 'preserved',
        'skillReinstall': 'mayRequireFetchOrFail',
      });
    } else {
      _out(
        'Profile mirrors and clone staging only. Age threshold is ${threshold.inDays} days.',
      );
      for (final entry in result.candidates) {
        final bytes = entry.estimatedLogicalBytes;
        _out(
          '${p.basename(entry.path)}  ${kind(entry)}  ${entry.reason.name}  '
          '${entry.locked ? 'locked' : 'provisional'}  '
          '${bytes == null ? 'size unknown' : '$bytes logical bytes'}',
        );
        if (entry.pendingDeletion) {
          _out('  Pending retry from a previous deletion attempt.');
        } else if (entry.reason == ProfileMirrorPruneReason.missingSource) {
          _out('  Local source absent from a readable parent directory.');
        }
        if (entry.firstObservation) {
          _out('  First observation. No usage record written.');
        }
        if (entry.lastUsed case final used?) {
          _out('  Last used ${used.toIso8601String()}');
        }
        if (entry.observedAt case final observed?) {
          _out('  First observed ${observed.toIso8601String()}');
        }
        if (entry.createdAt case final created?) {
          _out('  Staging created ${created.toIso8601String()}');
        }
      }
      for (final key in busy) {
        _out('$key  busy, skipped');
      }
      for (final key in errors) {
        _out('$key  inspection failed');
      }
      final count = result.candidates.length;
      _out(
        '$count ${count == 1 ? 'candidate' : 'candidates'}. Nothing removed.',
      );
      if (result.candidates.isNotEmpty) {
        _out(
          'Retained Git copies are unknown. Package snapshots and installed '
          'skills survive eviction. Reinstalling a skill may require a fetch '
          'and can fail if the locked commit is gone.',
        );
      }
    }
    return errors.isEmpty ? 0 : 2;
  }

  Future<int> _lookup(ArgResults command) async {
    final args = command.rest;
    if (args.isEmpty || args.length > 2 || args.first.trim().isEmpty) {
      throw const WayfinderException(
        'usage',
        'lookup requires one literal, with an optional explicit bundle path.',
      );
    }
    final limit = int.tryParse(command.option('limit')!, radix: 10);
    if (limit == null || limit < 1 || limit > 100) {
      throw const WayfinderException(
        'usage',
        '--limit must be an integer from 1 to 100.',
      );
    }
    final filter = KnowledgeMetadataFilter(
      statuses: command.multiOption('status').toSet(),
    );
    final bundles = await _queryBundles(
      args.length == 2 ? args.first : null,
      command.option('bundle'),
    );
    final result = await lookupWayfinderLiteral(
      bundles,
      args.last,
      tableCell: command.flag('cell'),
      filters: filter,
      limit: limit,
    );
    final returned = result.matches.length;
    if (command.option('output') == 'json') {
      _json({
        'schema_version': '1',
        'literal': args.last,
        'cell': command.flag('cell'),
        'total': result.total,
        'returned': returned,
        'has_more': returned < result.total,
        'matches': [
          for (final match in result.matches)
            {
              'bundle': match.bundle,
              'path': match.path,
              'line': match.line,
              'status': match.status,
              'text': match.text,
            },
        ],
      });
    } else {
      _out(
        [
          '$returned of ${result.total} matching lines.',
          for (final match in result.matches)
            '${_singleLine(match.bundle)}/${_singleLine(match.path)}:${match.line}: ${_singleLine(match.text)}',
        ].join('\n'),
      );
    }
    return 0;
  }

  Future<int> _query(ArgResults command) async {
    if (command.rest.length > 1) {
      throw const WayfinderException(
        'usage',
        'query accepts at most one bundle path.',
      );
    }
    final inlineFlags = [
      for (final filter in _Filter.values) filter.flag,
      'select',
      'order-by',
      'group-by',
    ];
    if (command.option('saved') != null && inlineFlags.any(command.wasParsed)) {
      throw const WayfinderException(
        'query-invalid',
        'Saved queries cannot be combined with inline filters, columns or ordering.',
      );
    }
    final query = <String, Object?>{
      'where': <String, Object?>{
        for (final filter in _Filter.values)
          if (command.wasParsed(filter.flag))
            filter.field: filter.multiple
                ? command.multiOption(filter.flag)
                : command.option(filter.flag),
      },
      if (command.wasParsed('select')) 'select': command.multiOption('select'),
      if (command.wasParsed('order-by'))
        'order_by': [
          for (final raw in command.multiOption('order-by')) _queryOrder(raw),
        ],
      if (command.wasParsed('group-by')) 'group_by': command.option('group-by'),
    };
    final bundles = await _queryBundles(
      command.rest.firstOrNull,
      command.option('bundle'),
    );
    final saved = command.option('saved');
    final selected = saved != null
        ? await loadWayfinderSavedQuery(_workingDirectory, bundles, saved)
        : WayfinderQuery.fromJson(query);
    final limit = int.tryParse(command.option('limit')!);
    final offset = int.tryParse(command.option('offset')!);
    if (limit == null || offset == null) {
      throw const WayfinderException(
        'query-invalid',
        'limit and offset must be integers.',
      );
    }
    final result = await queryWayfinderBundles(
      bundles,
      selected,
      offset: offset,
      limit: limit,
    );
    if (command.option('output') == 'json') {
      _json(result.toJson());
    } else {
      _out(result.toText());
    }
    return 0;
  }

  Map<String, Object?> _queryOrder(String raw) {
    final parts = raw.split(':');
    if (parts.length > 2) {
      throw const WayfinderException(
        'query-invalid',
        'Order is field[:asc|desc].',
      );
    }
    return {
      'field': parts.first,
      'direction': parts.length == 2 ? parts.last : 'asc',
    };
  }

  Future<int> _search(ArgResults command) async {
    if (command.rest.isEmpty ||
        command.rest.length > 2 ||
        command.rest.first.trim().isEmpty) {
      throw const WayfinderException(
        'usage',
        'search requires one quoted query, with an optional explicit bundle path.',
      );
    }
    final explicit = command.rest.length == 2;
    if (explicit && command.option('bundle') != null) {
      throw const WayfinderException(
        'usage',
        'Use either an explicit bundle path or --bundle, not both.',
      );
    }
    KnowledgeMetadataFilter filters;
    try {
      filters = KnowledgeMetadataFilter(
        tags: command.multiOption(_Filter.tag.flag).toSet(),
        requiredTags: command.multiOption(_Filter.requiredTag.flag).toSet(),
        types: command.multiOption(_Filter.type.flag).toSet(),
        statuses: command.multiOption(_Filter.status.flag).toSet(),
        pathPrefixes: command.multiOption(_Filter.prefix.flag).toSet(),
        titleContains: command.option(_Filter.title.flag),
        descriptionContains: command.option(_Filter.description.flag),
      );
    } on ArgumentError catch (error) {
      throw WayfinderException('usage', error.message.toString());
    }
    final rawLimit = command.option('limit');
    final convertedLimit = rawLimit == null ? null : int.tryParse(rawLimit);
    if (rawLimit != null && convertedLimit == null) {
      throw const WayfinderException(
        'usage',
        '--limit must be an integer from 1 to 100.',
      );
    }
    final parsed = wayfinderSearchInput.safeParse({
      'query': command.rest.last,
      'limit': ?convertedLimit,
    });
    if (parsed case Fail(:final error)) {
      final errors = error is SchemaNestedError ? error.errors : [error];
      throw WayfinderException(
        'usage',
        errors.map((e) => e.toErrorString()).join('; '),
      );
    }
    final input = parsed.getOrThrow()!;
    final query = input['query']! as String;
    final limit = input['limit']! as int;
    final json = command.option('output') == 'json';
    if (!explicit) {
      final bundles = await _projectBundles(command.option('bundle'));
      final result = await _knowledge().search(
        bundles,
        query,
        limit: limit,
        filters: filters,
        stale: StaleIndexPolicy.serveWhileRefreshing,
      );
      if (json) {
        _json(result.toJson());
      } else {
        _out(result.toMarkdown());
      }
      return 0;
    }
    final bundle = command.rest.first;
    final result = await _knowledge().searchBundle(
      _explicitBundle(bundle),
      query,
      limit: limit,
      filters: filters,
      stale: StaleIndexPolicy.serveWhileRefreshing,
    );
    if (json) {
      _json(result.toJson());
    } else {
      _out(
        result.toMarkdown(
          prefix: await explicitBundlePrefix(_workingDirectory, bundle),
        ),
      );
    }
    return 0;
  }

  /// The project's bundles, or the one named [bundleName]. Warns about each
  /// knowledge source whose bundles are missing from them.
  Future<List<ProjectBundle>> _projectBundles(String? bundleName) async {
    final project = await WayfinderProject.discover(
      _workingDirectory,
      bundleName: bundleName,
      searchAncestors: true,
    );
    if (bundleName == null) {
      for (final message in knowledgeSourceProblems(project.knowledgeSources)) {
        _err('Warning: ${_safe(message)}');
      }
    }
    return project.bundles;
  }

  Future<List<ProjectBundle>> _queryBundles(
    String? explicitPath,
    String? bundleName,
  ) async => explicitPath == null
      ? _projectBundles(bundleName)
      : discoverWayfinderQueryBundles(
          _workingDirectory,
          explicitPath: explicitPath,
          bundleName: bundleName,
        );

  /// Inspect an explicit bundle or the caller's configured project after
  /// switching runtimes. Uses the same status and Profile inspection paths
  /// as the CLI, with no model load or project writes.
  Future<void> runtimeRecovery(String? bundle) async {
    WayfinderProject? project;
    try {
      project = await WayfinderProject.discover(
        bundle == null ? _workingDirectory : Directory(_resolvePath(bundle)),
        searchAncestors: true,
      );
    } on WayfinderException catch (error) {
      if (error.code != 'bundles-missing') {
        _err('Project could not be discovered: ${error.message}');
      }
    }
    final selected = bundle == null
        ? (project?.config == null ? const <ProjectBundle>[] : project!.bundles)
        : [_explicitBundle(bundle)];
    if (selected.isEmpty) return;
    final knowledge = _knowledge();
    try {
      for (final target in selected) {
        try {
          final report = _indexStatus(await knowledge.verify(target));
          final state = report['status'];
          final reason = report['reason'];
          _out(
            'Index for ${_safe(target.root)}: $state.${reason == null ? '' : ' $reason'}',
          );
          if (state != 'current' && state != 'refreshing') {
            _out(
              'To build or refresh this index, run wayfinder index ${_shellPath(target.root)}.',
            );
          }
        } on WayfinderException catch (error) {
          _err(
            'Could not check the index for ${_safe(target.root)}: ${error.message}',
          );
        }
      }
    } finally {
      await knowledge.dispose();
    }
    if (project?.config != null) {
      final status = await _profileResolver().status(project!.root);
      if (status.bindings.any(
        (binding) =>
            binding.diagnostic?.message.contains(
              'package format 2 is not supported',
            ) ??
            false,
      )) {
        _out(
          'This project has a locked Profile in format 2. Migrate the Profile '
          'and all parents to format 3, update the binding and pinned '
          'parent references, then run wayfinder upgrade ${_shellPath(project.root)}.',
        );
      }
    }
  }

  static String _shellPath(String path) => Platform.isWindows
      ? "'${_safe(path).replaceAll("'", "''")}'"
      : "'${_safe(path).replaceAll("'", "'\\''")}'";

  String _resolvePath(String path) => p.isAbsolute(path)
      ? path
      : p.normalize(p.join(_workingDirectory.path, path));

  /// A bundle named by its path on the command line.
  ProjectBundle _explicitBundle(String path) =>
      ProjectBundle(p.basename(p.normalize(path)), path, _resolvePath(path));

  void Function(IndexProgress)? _indexProgress(
    ArgResults command,
    int ordinal,
    int total,
  ) {
    if (!command.flag('progress')) return null;
    // The native sink can report a broken pipe after writeln has returned.
    if (ordinal == 1 && _err == stderr.writeln) stderr.done.ignore();
    var enabled = true;
    return (event) {
      if (!enabled) return;
      final count = event.phase == IndexPhase.embedding
          ? ' ${event.completed}/${event.total}'
          : '';
      try {
        _err('Progress [$ordinal/$total] ${event.phase.name}$count');
      } on Object {
        // A throwing callback would abort indexing while the writer is locked.
        enabled = false;
      }
    };
  }

  void _printIndex(WayfinderIndexResult result) {
    if (result.current) {
      _out('Index for ${_safe(result.bundle)} is current; nothing to update.');
    } else {
      _out(
        'Indexed ${_safe(result.bundle)}: ${result.embeddedChunks} embedded, '
        '${result.removedChunks} removed, ${result.writtenChunks} passages updated.',
      );
      _out('Saved locally: ${_safe(result.index)}');
    }
    for (final warning in result.warnings) {
      _err(
        'Warning: ${warning.code}: '
        '${_singleLine(warning.sourcePath)}:${warning.lineStart}-${warning.lineEnd} '
        '(${warning.affectedChunks} original chunks)',
      );
    }
    if (result.unindexedFiles.isNotEmpty) {
      _err(_unindexedWarning(result.unindexedFiles));
    }
  }

  /// One stderr line for the files an index holds no passages for, counted by
  /// extension, most frequent first. Extensions group case-insensitively,
  /// except a suffix that differs from `.md` only by case (such as `.MD`),
  /// which keeps its spelling: that spelling is why the file was skipped.
  static String _unindexedWarning(List<String> files) {
    final counts = <String, int>{};
    for (final file in files) {
      final extension = p.extension(file);
      final lowercase = extension.toLowerCase();
      final kind = extension.isEmpty
          ? '(no extension)'
          : lowercase == '.md'
          ? extension
          : lowercase;
      counts[kind] = (counts[kind] ?? 0) + 1;
    }
    final kinds = counts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    final summary = kinds
        .map((e) => '${e.value} ${_singleLine(e.key)}')
        .join(', ');
    final noun = files.length == 1 ? 'file is' : 'files are';
    // Not "not Markdown": `.MD` and `.markdown` files are Markdown too; only
    // names ending in lowercase `.md` are read.
    return 'Warning: ${files.length} $noun not indexed (only .md files are): '
        "$summary. Search can't find their content.";
  }

  void _json(Object? value) =>
      _out(const JsonEncoder.withIndent('  ').convert(value));
}

Map<String, Object?> _indexStatus(KnowledgeIndexStatus state) =>
    switch (state) {
      KnowledgeIndexMissing() => {'status': 'missing'},
      KnowledgeIndexCurrent(:final warnings) => {
        'status': 'current',
        'warnings': [for (final warning in warnings) warning.toJson()],
      },
      KnowledgeIndexStale(:final changedPaths) => {
        'status': 'stale',
        'changedPaths': changedPaths,
      },
      KnowledgeIndexIncompatible(:final reason) => {
        'status': 'incompatible',
        'reason': reason,
      },
      KnowledgeIndexRefreshing(:final previous) => {
        'status': 'refreshing',
        'previous': _indexStatus(previous),
      },
    };

/// The machine-wide right to run a background index: an exclusive
/// [WayfinderFileLock] on `background-index.lock` in the Wayfinder data
/// directory, which excludes other processes and other isolates alike.
class _BackgroundSlot {
  _BackgroundSlot._(this._lock);

  final WayfinderFileLock _lock;

  /// Returns null while another background index holds the slot.
  static Future<_BackgroundSlot?> claim(Directory data) async {
    final lock = await WayfinderFileLock.tryExclusive(
      File(p.join(data.absolute.path, 'background-index.lock')),
    );
    return lock == null ? null : _BackgroundSlot._(lock);
  }

  Future<void> release() => _lock.release();
}

String _safe(String value) => value.replaceAllMapped(
  RegExp(r'[\x00-\x08\x0b-\x1f\x7f-\x9f]'),
  (match) =>
      '\\u{${match[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}}',
);

String _singleLine(String value) => _safe(value)
    .replaceAll('\t', r'\t')
    .replaceAll('\n', r'\n')
    .replaceAll('\u2028', r'\u2028')
    .replaceAll('\u2029', r'\u2029');
