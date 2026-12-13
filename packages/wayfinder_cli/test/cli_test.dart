import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mcp_dart/mcp_dart.dart';
import 'package:okf/okf_io.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder/project.dart';
import 'package:wayfinder/wayfinder.dart';
import 'package:wayfinder_cli/src/cli.dart';
import 'package:wayfinder_cli/src/mcp_server.dart';
import 'package:wayfinder_cli/src/messages.dart';
import 'package:wayfinder_cli/src/update.dart';
import 'package:wayfinder_cli/src/version.dart';
import 'package:wayfinder_drift/wayfinder_drift.dart';
import 'package:wayfinder_embeddings/knowledge_store.dart';
import 'package:wayfinder_embeddings/testing.dart';

import 'support.dart';

void main() {
  late List<String> output;
  late List<String> errors;
  late WayfinderCli cli;
  late int retrievalOpens;
  WayfinderCli countingCli({Directory? workingDirectory}) => WayfinderCli(
    out: output.add,
    err: errors.add,
    workingDirectory: workingDirectory,
    knowledge: () {
      retrievalOpens++;
      throw StateError('Validation/help must not open retrieval.');
    },
  );
  setUp(() {
    output = [];
    errors = [];
    retrievalOpens = 0;
    cli = countingCli();
  });

  test('store failures name the command that fixes them', () {
    String message(String code, String text, {bool indexing = false}) =>
        commandMessage(WayfinderException(code, text), indexing: indexing);
    for (final code in ['index-missing', 'index-stale', 'index-incompatible']) {
      expect(message(code, 'Why.'), 'Why. Run wayfinder index <bundle>.');
    }
    expect(
      message('bundle-changed', 'Knowledge changed during search.'),
      'Knowledge changed during search. Run wayfinder index <bundle>.',
    );
    expect(
      message(
        'bundle-changed',
        'Knowledge changed while indexing.',
        indexing: true,
      ),
      'Knowledge changed while indexing. Run wayfinder index again.',
    );
    expect(
      message('model-missing', 'The model is missing (/m.gguf).'),
      'The model is missing (/m.gguf). Point WAYFINDER_EMBEDDING_MODEL at '
      'a verified copy of the model, reinstall the complete Wayfinder '
      'bundle, or for source development run melos run '
      'wayfinder_embeddings:prepare.',
    );
    expect(
      message('model-invalid', 'Bad model.'),
      'Bad model. Point WAYFINDER_EMBEDDING_MODEL at a verified copy of the '
      'model or reinstall the complete Wayfinder bundle.',
    );
    // The locator words its own remedy for what it searched.
    expect(
      commandMessage(
        const ModelLocationException(
          'model-missing',
          'Nothing at /a.',
          remedy: 'Put it there.',
        ),
      ),
      'Nothing at /a. Put it there.',
    );
    expect(message('index-busy', 'Index is busy.'), 'Index is busy.');
  });

  test('Profile resolution failures name the command that fixes them, as '
      'they did when the library named it', () {
    expect(
      commandMessage(
        const WayfinderException(
          'resolution-stale',
          'wayfinder.lock changed after resolution was planned.',
        ),
      ),
      'wayfinder.lock changed after resolution was planned. Run wayfinder '
      'get again.',
    );
    expect(
      commandMessage(
        ProfileResolutionBusyException.source(
          'https://example.test/p.git',
          const Duration(seconds: 120),
        ),
      ),
      'Another wayfinder process held the Profile source '
      'https://example.test/p.git for 120 seconds. Retry when it finishes.',
    );
    expect(
      commandMessage(ProfileResolutionBusyException.project('/work/app')),
      'Another wayfinder get is changing /work/app. Retry when it finishes.',
    );
    final both = ProfileSkillDirectoriesException([
      for (final root in ProfileSkills.roots)
        ProfileSkillDirectory(
          profile: ProfileId.parse('acme-notes'),
          root: root,
          path: '$root/acme-notes',
          state: ProfileSkillDirectoryState.outside,
        ),
    ]);
    expect(
      commandMessage(both),
      '.claude/skills and .agents/skills resolve outside the project through '
      'a symbolic link, so wayfinder did not install Profile skills there. '
      'Point them inside the project and run the command again.',
    );
    for (final remedy in DiagnosticRemedy.values) {
      final diagnostic = EngineDiagnostic(
        DiagnosticCode.profileUnresolved,
        'Why.',
        remedy: remedy,
      );
      expect(commandDiagnosticMessage(diagnostic), startsWith('Why. Run '));
    }
    expect(
      commandDiagnosticMessage(
        const EngineDiagnostic(DiagnosticCode.profileInvalid, 'Why.'),
      ),
      'Why.',
    );
    // A lock an edit of wayfinder.json made stale reads as it did when the
    // library named the command.
    expect(
      commandDiagnosticMessage(
        const EngineDiagnostic(
          DiagnosticCode.profileUnresolved,
          'Profile lock is stale: the configuration changed after the lock '
          'was written.',
          remedy: DiagnosticRemedy.resolveProfiles,
          lockChange: ProfileLockChangeKind.configurationChanged,
        ),
      ),
      'Profile lock is stale: the configuration changed after wayfinder get. '
      'Run wayfinder get.',
    );
    // Every other lock change keeps the library's reason.
    for (final kind in ProfileLockChangeKind.values) {
      if (kind == ProfileLockChangeKind.configurationChanged) continue;
      expect(
        commandDiagnosticMessage(
          EngineDiagnostic(
            DiagnosticCode.profileUnresolved,
            'Why.',
            remedy: DiagnosticRemedy.resolveProfiles,
            lockChange: kind,
          ),
        ),
        'Why. Run wayfinder get.',
      );
    }
  });

  test('root help exposes application commands and MCP transport', () async {
    expect(await cli.run(['--help']), 0);
    final help = output.join('\n');
    expect(help, contains('validate <bundle>'));
    expect(help, contains('index [<bundle>]'));
    expect(help, contains('search [<bundle>]'));
    expect(help, contains('graph <bundle>'));
    expect(help, contains('get [<project>]'));
    expect(help, contains('upgrade [<project>]'));
    expect(help, contains('mcp [<bundle>]'));
    expect(help, isNot(contains('--mode')));
    expect(help, isNot(contains('models prepare')));
  });

  test(
    'MCP command delegates its default retrieval lifetime to the server',
    () async {
      final working = Directory('test/fixtures/knowledge');
      final servers = <_CommandMcpServer>[];
      cli = WayfinderCli(
        out: output.add,
        err: errors.add,
        notices: false,
        workingDirectory: working,
        mcpServer: ({rootPath, workingDirectory, knowledge, profileResolver}) {
          // A nonnull default here was the production wiring bug: it disabled
          // both encoder retention and snapshot reuse before the server ran.
          expect(knowledge, isNull);
          expect(workingDirectory, same(working));
          expect(profileResolver, isNotNull);
          final server = _CommandMcpServer();
          servers.add(server);
          return server;
        },
      );
      expect(await cli.run(['mcp', working.path]), 0);
      expect(await cli.run(['mcp']), 0);
      expect(servers, hasLength(2));
      expect(servers.every((server) => server.served), isTrue);
      expect(errors, isEmpty);
    },
  );

  test(
    'MCP command preserves an explicit knowledge factory override',
    () async {
      final injected = _SearchKnowledge();
      final server = _CommandMcpServer();
      var factoryCalls = 0;
      cli = WayfinderCli(
        out: output.add,
        err: errors.add,
        notices: false,
        knowledge: () {
          factoryCalls++;
          return injected;
        },
        mcpServer: ({rootPath, workingDirectory, knowledge, profileResolver}) {
          expect(knowledge, same(injected));
          expect(
            knowledge!.retainEncoder,
            isFalse,
            reason: 'An explicit override must not be silently reconfigured.',
          );
          return server;
        },
      );
      expect(await cli.run(['mcp', '.']), 0);
      expect(factoryCalls, 1);
      expect(server.served, isTrue);
      expect(errors, isEmpty);
    },
  );

  test(
    'session hook emits model context without retrieval or network',
    () async {
      cli = WayfinderCli(
        out: output.add,
        err: errors.add,
        notices: true,
        knowledge: () => throw StateError('Startup must not open retrieval.'),
        releases: () => throw StateError('Startup must not check for updates.'),
      );
      expect(await cli.run(['session-context']), 0);
      final payload = jsonDecode(output.single) as Map;
      final context = payload['hookSpecificOutput'] as Map;
      expect(context['hookEventName'], 'SessionStart');
      expect(
        context['additionalContext'],
        contains('Load the use-wayfinder skill'),
      );
      expect(errors, isEmpty);
    },
  );

  for (final args in [
    <String>[],
    ['profile', 'validate', '../../examples/bitwild/knowledge'],
    ['knowledge', 'search', '.', 'query'],
    ['search', '.', 'query', '--mode=unknown'],
    ['search', '.', 'query', '--reranker=bge-v2-m3-metal'],
    ['search', '.', 'query', '--reranker=qwen3-0.6b-metal'],
    ['search', '.', 'query', '--research-context=dense'],
    ['search', '.', 'query', '--research-context=dense-sections'],
    ['search', '.', 'query', '--research-trace'],
    ['index'],
    ['search', '.'],
    ['search', '.', ''],
    ['search', '.', 'query', '--limit=0'],
    ['search', '.', 'query', '--limit=oops'],
    ['search', '.', 'query', '--limit=101'],
    ['search', '.', 'query', '--limit=2.0'],
    ['search', '.', '  \t'],
    ['search', '.', '\u0085'],
    ['mcp', ' '],
    ['mcp', '.', 'another-root'],
    ['mcp', '.', '--output=json'],
    ['mcp', '.', '--reranker=qwen3-0.6b-metal'],
    ['graph'],
    ['graph', '.', 'extra'],
    ['graph', '.', '--output=text'],
    ['graph', '.', '--resolution=nope'],
    ['get', '.', 'extra'],
    ['upgrade', '.', 'extra'],
    ['session-context', 'extra'],
  ]) {
    test('rejects invalid usage $args', () async {
      // An omitted or `.` bundle resolves here, away from any wayfinder.json.
      final working = await Directory.systemTemp.createTemp('wayfinder-usage-');
      addTearDown(() => working.delete(recursive: true));
      cli = countingCli(workingDirectory: working);
      expect(await cli.run(args), 2);
      expect(errors, isNotEmpty);
      expect(retrievalOpens, 0);
    });
  }

  for (final mode in ['dense', 'bm25', 'hybrid', 'unknown']) {
    test('rejects retired --mode=$mode with migration guidance', () async {
      expect(await cli.run(['search', '.', 'query', '--mode=$mode']), 2);
      expect(
        errors.single,
        contains(
          'Search uses dense retrieval only. Remove the retired --mode option.',
        ),
      );
      expect(retrievalOpens, 0);
    });
  }

  test(
    'search converts argv and shares defaults and bounds with MCP',
    () async {
      final knowledge = _SearchKnowledge();
      cli = WayfinderCli(
        out: output.add,
        err: errors.add,
        knowledge: () => knowledge,
      );
      for (final limit in [null, '1', '100']) {
        expect(
          await cli.run([
            'search',
            '.',
            'query',
            if (limit != null) '--limit=$limit',
            '--output=json',
          ]),
          0,
        );
      }
      expect(knowledge.limits, [5, 1, 100]);
      expect(errors, isEmpty);
      expect(
        output.map(jsonDecode),
        everyElement(<String, Object?>{
          'matches': <Object?>[],
          'context': <Object?>[],
          'notices': <Object?>[],
        }),
      );
    },
  );

  test('validate shares the full existing result and exit code', () async {
    const bundle = '../../examples/bitwild/knowledge';
    final expected = await validateWithProfileSources(
      bundle,
      resolver: _defaultResolver(),
    );
    expect(
      await cli.run(['validate', bundle, '--output=json']),
      expected.exitCode,
    );
    expect(jsonDecode(output.single), commandValidation(expected).toJson());
    expect(expected.diagnostics.map((d) => d.code), [
      DiagnosticCode.profileUnresolved,
    ]);
    // The library names no command; the command adds what to run.
    final [diagnostic] = expected.diagnostics;
    expect(diagnostic.remedy, isNotNull);
    expect(diagnostic.message, isNot(contains('wayfinder get')));
    expect(
      ((jsonDecode(output.single) as Map)['diagnostics'] as List).single,
      containsPair(
        'message',
        allOf(
          startsWith('${diagnostic.message} Run wayfinder get'),
          commandDiagnosticMessage(diagnostic),
        ),
      ),
    );
    expect(expected.toJson(), containsPair('gate', {'state': 'INCOMPLETE'}));
    expect(errors, isEmpty);
  });

  test(
    'validate sarif uses the bundle resolved from the working directory',
    () async {
      final working = await Directory.systemTemp.createTemp(
        'wayfinder-sarif-wd-',
      );
      addTearDown(() => working.delete(recursive: true));
      final bundle = Directory(p.join(working.path, 'knowledge'));
      await bundle.create();
      final source = Directory(
        '../../packages/wayfinder/test/fixtures/invalid-okf/knowledge',
      );
      await for (final entity in source.list()) {
        if (entity is File) {
          await entity.copy(p.join(bundle.path, p.basename(entity.path)));
        }
      }
      cli = WayfinderCli(
        out: output.add,
        err: errors.add,
        workingDirectory: working,
        knowledge: () {
          throw StateError('Validation must not open retrieval.');
        },
      );
      await cli.run(['validate', 'knowledge', '--output=sarif']);
      final document = Uri.file(p.join(bundle.path, 'untyped.md'));
      expect(output.single, contains(document.toString()));
    },
  );

  test('validate --output=sarif writes the result as a SARIF log', () async {
    const bundle = '../../examples/bitwild/knowledge';
    final expected = await validateWithProfileSources(
      bundle,
      resolver: _defaultResolver(),
    );
    expect(
      await cli.run(['validate', bundle, '--output=sarif']),
      expected.exitCode,
    );
    final sarif = toSarif(
      commandValidation(expected),
      bundlePath: bundle,
      toolVersion: wayfinderVersion,
    );
    expect(jsonDecode(output.single), jsonDecode(jsonEncode(sarif)));
    expect(
      jsonEncode(sarif),
      contains(
        jsonEncode(commandDiagnosticMessage(expected.diagnostics.single)),
      ),
    );
    expect(errors, isEmpty);

    output.clear();
    expect(await cli.run(['validate', '--help']), 0);
    expect(output.join('\n'), contains('sarif'));
  });

  for (final format in ['json', 'sarif']) {
    test(
      'validate emits one $format usage diagnostic for arity and parser errors',
      () async {
        for (final args in [
          ['--output=$format'],
          ['one', 'two', '--output', format],
          ['--mode=bad', '--output=$format'],
          ['--output', format, '--config'],
        ]) {
          errors.clear();
          output.clear();
          expect(await cli.run(['validate', ...args]), 2, reason: '$args');
          expect(
            errors.single,
            allOf(startsWith('wayfinder: '), isNot(contains('Search uses'))),
          );
          final report = jsonDecode(output.single) as Map;
          if (format == 'json') {
            expect(report['gate'], {'state': 'INCOMPLETE'});
            final diagnostic = (report['diagnostics'] as List).single as Map;
            expect(diagnostic['id'], 'wayfinder/internal-error');
            expect(errors.single, 'wayfinder: ${diagnostic['message']}');
          } else {
            final run = (report['runs'] as List).single as Map;
            expect(run['results'], isEmpty);
            final invocation = (run['invocations'] as List).single as Map;
            expect(invocation['executionSuccessful'], isFalse);
            final notification =
                (invocation['toolExecutionNotifications'] as List).single
                    as Map;
            expect(
              notification['descriptor']['id'],
              'wayfinder/internal-error',
            );
            expect(
              errors.single,
              'wayfinder: ${notification['message']['text']}',
            );
          }
        }
        expect(retrievalOpens, 0);
      },
    );
  }

  test(
    'parser ignores ambiguous, positional and consumed output flags',
    () async {
      for (final args in [
        ['--bad', '--', '--output=json'],
        ['--bad', '--output=sarif', '--output=json'],
        ['--bad', '--config', '--output=json'],
        ['--bad', '--output=yaml'],
      ]) {
        errors.clear();
        expect(await cli.run(['validate', ...args]), 2);
        expect(output, isEmpty);
        expect(errors, hasLength(1));
      }
    },
  );

  test(
    'search converts all seven metadata flags without query restrictions',
    () async {
      final store = _SearchKnowledge();
      final command = WayfinderCli(
        out: output.add,
        err: errors.add,
        knowledge: () => store,
      );
      expect(
        await command.run([
          'search',
          '.',
          'query',
          '--type=Guide,Report',
          '--type=Guide',
          '--tag=red,green',
          '--require-tag=green',
          '--require-tag=blue',
          '--status=stable',
          '--path-prefix=notes,docs',
          '--title-contains=one,two',
          '--description-contains=three,four',
        ]),
        0,
      );
      final filter = store.filtersSeen.single!;
      expect(filter.types, {'Guide', 'Report'});
      expect(filter.tags, {'red', 'green'});
      expect(filter.requiredTags, {'green', 'blue'});
      expect(filter.statuses, {'stable'});
      expect(filter.pathPrefixes, {'notes', 'docs'});
      expect(filter.titleContains, 'one,two');
      expect(filter.descriptionContains, 'three,four');
      expect(errors, isEmpty);
    },
  );

  test('a validate run that stops still writes a parseable json or sarif '
      'result', () async {
    const bundle = 'test/fixtures/does-not-exist';
    expect(await cli.run(['validate', bundle, '--output=json']), 2);
    final json = jsonDecode(output.single) as Map<String, Object?>;
    expect(json['gate'], {'state': 'INCOMPLETE'});
    final [diagnostic as Map<String, Object?>] = json['diagnostics']! as List;
    expect(diagnostic['id'], 'wayfinder/internal-error');
    expect(errors.single, 'wayfinder: ${diagnostic['message']}');

    output.clear();
    errors.clear();
    expect(await cli.run(['validate', bundle, '--output=sarif']), 2);
    final sarif = jsonDecode(output.single) as Map<String, Object?>;
    final [run as Map<String, Object?>] = sarif['runs']! as List;
    expect(run['results'], isEmpty);
    expect(run['invocations'], [
      {
        'executionSuccessful': false,
        'toolExecutionNotifications': [
          containsPair('descriptor', {
            'id': 'wayfinder/internal-error',
            'index': 0,
          }),
        ],
      },
    ]);

    output.clear();
    errors.clear();
    expect(await cli.run(['validate', bundle]), 2);
    expect(output, isEmpty);
    expect(errors, hasLength(1));
  });

  test(
    'validate reports an unprepared 2026.3 source without writing a lock',
    () async {
      const bundle =
          '../../packages/wayfinder/test/fixtures/configured-project/knowledge';
      const config =
          '../../packages/wayfinder/test/fixtures/configured-project/wayfinder.json';
      expect(
        await cli.run([
          'validate',
          bundle,
          '--config=$config',
          '--output=json',
        ]),
        2,
      );
      final report = jsonDecode(output.single) as Map<String, dynamic>;
      expect((report['okf'] as Map)['state'], 'PASS');
      expect((report['profile'] as Map)['state'], 'NOT ASSESSED');
      expect(report['diagnostics'], [
        {
          'id': 'wayfinder/profile-unresolved',
          'level': 'error',
          'message': isNotEmpty,
          'location': {'path': p.normalize(p.absolute(config))},
        },
      ]);
      expect(report['gate'], {'state': 'INCOMPLETE'});
      expect(
        await File(
          '../../packages/wayfinder/test/fixtures/configured-project/wayfinder.lock',
        ).exists(),
        isFalse,
      );
      expect(errors, isEmpty);
    },
  );

  test('validate --fix never writes an unconfigured bundle', () async {
    final copy = await Directory.systemTemp.createTemp('wayfinder-fix-');
    addTearDown(() => copy.delete(recursive: true));
    final source = Directory('test/fixtures/knowledge');
    final before = <String, List<int>>{};
    await for (final entity in source.list(recursive: true)) {
      if (entity is! File) continue;
      final relative = entity.path.substring(source.path.length + 1);
      final target = File('${copy.path}/$relative');
      await target.parent.create(recursive: true);
      await entity.copy(target.path);
      before[relative] = await entity.readAsBytes();
    }

    expect(await cli.run(['validate', copy.path, '--fix']), 2);
    expect(output.first, 'OKF: PASS');
    expect(output, contains('Profile: NOT ASSESSED'));
    expect(
      output,
      containsAll([
        'error wayfinder/config-missing: '
            'No wayfinder.json was found above the bundle.',
        'warning wayfinder/fix-not-applied: '
            'No Profile was selected.',
      ]),
    );
    await for (final entity in copy.list(recursive: true)) {
      if (entity is! File) continue;
      final relative = entity.path.substring(copy.path.length + 1);
      expect(
        await entity.readAsBytes(),
        before.remove(relative),
        reason: relative,
      );
    }
    expect(before, isEmpty);
  });

  test('command help and version require no local index or model', () async {
    expect(await cli.run(['index', '--help']), 0);
    expect(await cli.run(['search', '--help']), 0);
    expect(await cli.run(['validate', '--help']), 0);
    expect(await cli.run(['graph', '--help']), 0);
    expect(await cli.run(['get', '--help']), 0);
    expect(await cli.run(['upgrade', '--help']), 0);
    expect(await cli.run(['mcp', '--help']), 0);
    expect(await cli.run(['--version']), 0);
    expect(errors, isEmpty);
  });

  test('validate preserves an unconfigured result', () async {
    // A copy outside the checkout cannot find a wayfinder.json above it.
    final copy = await Directory.systemTemp.createTemp(
      'wayfinder-unconfigured-',
    );
    addTearDown(() => copy.delete(recursive: true));
    await for (final entity in Directory('test/fixtures/knowledge').list()) {
      if (entity is File) {
        await entity.copy(p.join(copy.path, p.basename(entity.path)));
      }
    }
    final bundle = copy.path;
    final expected = await validateWithProfileSources(
      bundle,
      resolver: _defaultResolver(),
    );
    expect(expected.exitCode, 2);
    expect(expected.diagnostics.map((d) => d.code), [
      DiagnosticCode.configMissing,
    ]);
    expect(
      await cli.run(['validate', bundle, '--output=json']),
      expected.exitCode,
    );
    expect(jsonDecode(output.single), expected.toJson());
  });

  test(
    'index and search ignore malformed neighboring Profile config',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'wayfinder-retrieval-',
      );
      addTearDown(() => project.delete(recursive: true));
      final bundle = await Directory('${project.path}/knowledge').create();
      await File('${project.path}/wayfinder.json').writeAsString('{}');
      final index = _IndexKnowledge('stale');
      final indexing = WayfinderCli(
        out: output.add,
        err: errors.add,
        knowledge: () => index,
      );
      expect(await indexing.run(['index', bundle.path, '--output=json']), 0);
      expect(index.forced, [false]);
      output.clear();
      final search = _SearchKnowledge();
      final searching = WayfinderCli(
        out: output.add,
        err: errors.add,
        knowledge: () => search,
      );
      expect(
        await searching.run(['search', bundle.path, 'query', '--output=json']),
        0,
      );
      expect(search.limits, [5]);
      expect(search.policies, [StaleIndexPolicy.serveWhileRefreshing]);
      expect(errors, isEmpty);
    },
  );

  group('index', () {
    late List<List<String>> spawned;
    late Directory data;
    WayfinderCli indexCli(
      _IndexKnowledge knowledge, {
      Duration? backgroundLimit,
      Duration? bundlePoll,
    }) => WayfinderCli(
      out: output.add,
      err: errors.add,
      knowledge: () => knowledge,
      notices: false,
      spawnDetached: (arguments) async => spawned.add(arguments),
      backgroundLimit: backgroundLimit,
      bundlePoll: bundlePoll,
      terminate: (code) => throw _Terminated(code),
    );
    _IndexKnowledge knowledgeIn(
      String state, {
      List<KnowledgeInputDiagnostic> warnings = const [],
      List<String> unindexed = const [],
      Completer<void>? hold,
    }) => _IndexKnowledge(
      state,
      warnings: warnings,
      unindexed: unindexed,
      hold: hold,
      dataDirectory: data,
    );
    setUp(() async {
      spawned = [];
      data = await Directory.systemTemp.createTemp('wayfinder-index-data-');
      addTearDown(() => data.delete(recursive: true));
    });

    test('a current index needs no work', () async {
      final knowledge = knowledgeIn('current');
      expect(await indexCli(knowledge).run(['index', '.']), 0);
      expect(output.single, contains('is current; nothing to update'));
      expect(await indexCli(knowledge).run(['index', '.', '--force']), 0);
      expect(knowledge.forced, [false, true]);
    });

    test('--progress is an index-only opt-in flag', () async {
      expect(await cli.run(['index', '--help']), 0);
      expect(output.single, contains('--progress'));
      expect(output.single, contains('stderr'));
      expect(await cli.run(['index', '.', '--no-progress']), 2);
      expect(await cli.run(['search', 'query', '--progress']), 2);
      expect(retrievalOpens, 0);
    });

    for (final format in ['text', 'json']) {
      test(
        '--progress streams before the $format result without changing it',
        () async {
          final args = ['index', 'odd\npath', '--force', '--output=$format'];
          final baseline = knowledgeIn('current', unindexed: ['only.pdf']);
          expect(await indexCli(baseline).run(args), 0);
          final expected = output.toList();
          final warnings = errors.toList();
          expect(warnings, format == 'json' ? isEmpty : hasLength(1));
          output.clear();
          errors.clear();

          final hold = Completer<void>();
          final store = knowledgeIn(
            'current',
            hold: hold,
            unindexed: ['only.pdf'],
          );
          final run = indexCli(store).run([...args, '--progress']);
          await store.started.future;
          const progress = [
            'Progress [1/1] scanning',
            'Progress [1/1] loading',
            'Progress [1/1] embedding 0/33',
            'Progress [1/1] embedding 32/33',
            'Progress [1/1] embedding 33/33',
            'Progress [1/1] publishing',
          ];
          try {
            expect(output, isEmpty);
            expect(errors, progress);
          } finally {
            hold.complete();
          }
          expect(await run, 0);
          expect(output, expected);
          expect(errors, [...progress, ...warnings]);
        },
      );
    }

    test('a current scan and release notice stay off JSON stdout', () async {
      final command = WayfinderCli(
        out: output.add,
        err: errors.add,
        notices: true,
        knowledge: () => knowledgeIn('current'),
        releases: () => ReleaseChecker(
          dataDirectory: data,
          fetch: () async => [
            {'tag_name': 'wayfinder-v99.0.0'},
          ],
        ),
      );
      expect(
        await command.run(['index', '.', '--progress', '--output=json']),
        0,
      );
      expect(jsonDecode(output.single), containsPair('current', true));
      expect(errors, ['Progress [1/1] scanning', contains('99.0.0')]);
    });

    test(
      'a failing progress sink is disabled without losing warnings',
      () async {
        var attempts = 0;
        final command = WayfinderCli(
          out: output.add,
          err: (line) {
            if (line.startsWith('Progress ')) {
              attempts++;
              throw StateError('Sink closed');
            }
            errors.add(line);
          },
          notices: false,
          knowledge: () => knowledgeIn('stale', unindexed: ['only.pdf']),
        );
        expect(await command.run(['index', '.', '--progress']), 0);
        expect(attempts, 1);
        expect(output.first, startsWith('Indexed '));
        expect(errors.single, contains('1 file is not indexed'));
      },
    );

    test('publishing can precede an error with no JSON result', () async {
      final hold = Completer<void>();
      final store = knowledgeIn('stale', hold: hold);
      final run = indexCli(
        store,
      ).run(['index', '.', '--progress', '--output=json']);
      await store.started.future;
      hold.completeError(StateError('Write failed.'));
      expect(await run, 2);
      expect(output, isEmpty);
      expect(errors, [
        'Progress [1/1] scanning',
        'Progress [1/1] loading',
        'Progress [1/1] embedding 0/0',
        'Progress [1/1] publishing',
        'wayfinder: Write failed.',
      ]);
    });

    for (final (state, message, starts) in [
      ('current', 'is current', false),
      ('stale', 'in the background', true),
      ('busy', 'already running', false),
    ]) {
      test('--detach on a $state index', () async {
        expect(
          await indexCli(
            knowledgeIn(state),
          ).run(['index', '.', '--detach', '--progress']),
          0,
        );
        expect(output.single, contains(message));
        expect(
          spawned,
          starts
              ? [
                  ['index', p.normalize(p.absolute('.')), '--background'],
                ]
              : isEmpty,
        );
        expect(errors, isEmpty);
      });
    }

    test('unindexed files print one stderr warning grouped by type; JSON '
        'lists every path; exit status is unchanged', () async {
      const files = [
        'a.json',
        'b.JSON',
        'notes.MD',
        'raw/Makefile',
        'specs/odd.p\ndf',
        'specs/vault-policy.pdf',
        'x.json',
      ];
      for (final state in ['stale', 'current']) {
        final knowledge = knowledgeIn(state, unindexed: files);
        output.clear();
        errors.clear();
        expect(await indexCli(knowledge).run(['index', '.']), 0);
        // `.json`/`.JSON` group; `.MD` keeps its case, since that is why it
        // was skipped; a control character inside an extension is escaped,
        // so the warning stays on one physical line.
        expect(
          errors.single,
          r'Warning: 7 files are not indexed (only .md files are): 3 .json, '
          r'1 (no extension), 1 .MD, 1 .p\ndf, 1 .pdf. '
          "Search can't find their content.",
        );
        expect(errors.single, isNot(contains('\n')));
        output.clear();
        errors.clear();
        expect(
          await indexCli(knowledge).run(['index', '.', '--output=json']),
          0,
        );
        expect(errors, isEmpty);
        expect((jsonDecode(output.join('\n')) as Map)['unindexedFiles'], files);
      }
      output.clear();
      errors.clear();
      final none = knowledgeIn('stale');
      expect(await indexCli(none).run(['index', '.']), 0);
      expect(errors, isEmpty);
      final one = knowledgeIn('stale', unindexed: ['only.pdf']);
      expect(await indexCli(one).run(['index', '.']), 0);
      expect(errors.single, contains('1 file is not indexed'));
    });

    test(
      'completed and current warnings use stderr; JSON stays structured',
      () async {
        const warning = KnowledgeInputDiagnostic(
          code: 'oversized_segment_split',
          sourcePath: 'odd\npath\t\u001b.md',
          lineStart: 4,
          lineEnd: 8,
          affectedChunks: 2,
        );
        for (final state in ['stale', 'current']) {
          final knowledge = knowledgeIn(state, warnings: [warning]);
          output.clear();
          errors.clear();
          expect(await indexCli(knowledge).run(['index', '.']), 0);
          expect(errors.single, contains(r'odd\npath\t\u{001b}.md:4-8'));
          expect(errors.single, isNot(contains('\n')));
          expect(errors.single, isNot(contains('\t')));
          output.clear();
          errors.clear();
          expect(
            await indexCli(knowledge).run(['index', '.', '--output=json']),
            0,
          );
          expect((jsonDecode(output.single) as Map)['warnings'], [
            warning.toJson(),
          ]);
          expect(errors, isEmpty);
          output.clear();
          expect(
            await indexCli(
              knowledge,
            ).run(['index', '.', '--detach', '--output=json']),
            0,
          );
          expect(
            (jsonDecode(output.single) as Map).containsKey('warnings'),
            isFalse,
          );
          expect(errors, isEmpty);
        }
        expect(
          (await _IndexKnowledge(
            'current',
          ).index(const ProjectBundle('.', '.', '.'))).toJson()['warnings'],
          isEmpty,
        );
      },
    );

    test('--detach --force always rebuilds and reports JSON', () async {
      expect(
        await indexCli(knowledgeIn('current')).run([
          'index',
          '.',
          '--detach',
          '--force',
          '--output=json',
          '--progress',
        ]),
        0,
      );
      expect(spawned, [
        ['index', p.normalize(p.absolute('.')), '--background', '--force'],
      ]);
      expect(jsonDecode(output.single), {'bundle': '.', 'detached': 'started'});
      expect(errors, isEmpty);
    });

    test('one background index runs per machine', () async {
      final running = knowledgeIn('stale', hold: Completer());
      final background = indexCli(running).run(['index', '.', '--background']);
      try {
        await running.started.future;

        expect(
          await indexCli(knowledgeIn('stale')).run(['index', '.', '--detach']),
          0,
        );
        expect(output.single, contains('already running'));
        expect(spawned, isEmpty);

        // A child that lost the race to start exits without indexing.
        final loser = knowledgeIn('stale');
        expect(await indexCli(loser).run(['index', '.', '--background']), 0);
        expect(loser.forced, isEmpty);
      } finally {
        running.hold!.complete();
      }
      expect(await background, 0);
      final next = knowledgeIn('stale');
      expect(
        await indexCli(next).run(['index', '.', '--background', '--progress']),
        0,
      );
      expect(next.forced, [false]);
      expect(errors, isEmpty);
    });

    test('a background index stops at its time limit', () async {
      await expectLater(
        indexCli(
          knowledgeIn('stale', hold: Completer()),
          backgroundLimit: const Duration(milliseconds: 20),
        ).run(['index', '.', '--background']),
        throwsA(isA<_Terminated>().having((t) => t.code, 'code', 124)),
      );
      expect(
        await indexCli(knowledgeIn('stale')).run(['index', '.', '--detach']),
        0,
      );
      expect(spawned, hasLength(1));
    });

    test(
      'a detached worker persists warnings for a foreground replay',
      () async {
        final temp = await Directory.systemTemp.createTemp('wayfinder-detach-');
        addTearDown(() => temp.delete(recursive: true));
        final bundle = await Directory(p.join(temp.path, 'knowledge')).create();
        for (final file in Directory(
          'test/fixtures/knowledge',
        ).listSync().whereType<File>()) {
          await file.copy(p.join(bundle.path, p.basename(file.path)));
        }
        await File(p.join(bundle.path, 'recovery.md')).writeAsString(
          '---\ntitle: Recovery\n---\nPassword recovery ${'-' * 700} done.',
        );
        final provider = DeterministicEncoderProvider(
          maxTokens: 80,
          countTokens: (text) async => text.length + 2,
        );
        WayfinderKnowledgeStore store() => WayfinderKnowledgeStore(
          dataDirectory: Directory(p.join(temp.path, 'data')),
          encoder: provider,
        );
        Future<int>? worker;
        final cli = WayfinderCli(
          out: output.add,
          err: errors.add,
          notices: false,
          knowledge: store,
          spawnDetached: (args) async {
            worker = WayfinderCli(
              out: (_) {},
              err: (_) {},
              notices: false,
              knowledge: store,
            ).run(args);
          },
        );
        expect(
          await cli.run(['index', bundle.path, '--detach', '--output=json']),
          0,
        );
        expect(jsonDecode(output.single), {
          'bundle': bundle.path,
          'detached': 'started',
        });
        expect(await worker, 0);
        final opened = provider.opened.length;
        output.clear();
        expect(await cli.run(['index', bundle.path, '--output=json']), 0);
        final result = jsonDecode(output.single) as Map;
        expect(result['current'], isTrue);
        expect(
          ((result['warnings'] as List).single as Map)['code'],
          'oversized_segment_split',
        );
        expect(provider.opened.length, opened, reason: 'no model was opened');
        expect(errors, isEmpty);
      },
    );

    test(
      'compiled index checks the model override and survives stderr failure',
      () async {
        final temp = await Directory.systemTemp.createTemp('wayfinder-model-');
        addTearDown(() => temp.delete(recursive: true));
        final bundle = await Directory(p.join(temp.path, 'knowledge')).create();
        for (final file in Directory(
          'test/fixtures/knowledge',
        ).listSync().whereType<File>()) {
          await file.copy(p.join(bundle.path, p.basename(file.path)));
        }
        final data = Directory(p.join(temp.path, 'data'));
        // An index that is current for the command's own model, built with
        // deterministic vectors under that model's identity.
        final store = WayfinderKnowledgeStore(
          dataDirectory: data,
          encoder: _InstalledIdentityProvider(),
          formats: const [SqliteGenerationFormat()],
        );
        final target = ProjectBundle(
          'knowledge',
          'knowledge',
          bundle.resolveSymbolicLinksSync(),
        );
        await store.index(target);
        expect(await store.status(target), isA<KnowledgeIndexCurrent>());
        await store.dispose();

        // Dart 3.11 stages JIT assets in the package's .dart_tool/lib. A
        // nested dart run can truncate libraries this test runner has already
        // mapped (dart-lang/native#2921). Build into a separate directory.
        final buildOutput = p.join(temp.path, 'app');
        final build = await Process.run(Platform.resolvedExecutable, [
          'build',
          'cli',
          '--target=bin/wayfinder.dart',
          '--output=$buildOutput',
        ]);
        expect(build.exitCode, 0, reason: '${build.stdout}\n${build.stderr}');
        final executable = p.join(
          buildOutput,
          'bundle',
          'bin',
          Platform.isWindows ? 'wayfinder.exe' : 'wayfinder',
        );
        final environment = {
          for (final entry in Platform.environment.entries)
            if (entry.key != 'KNOWLEDGE_EMBEDDING_MODEL' &&
                entry.key != 'WAYFINDER_EMBEDDING_MODEL')
              entry.key: entry.value,
          'WAYFINDER_DATA_DIR': data.path,
          'WAYFINDER_NO_UPDATE_CHECK': '1',
        };
        Future<ProcessResult> run(String flag, [String? model]) => Process.run(
          executable,
          ['index', bundle.path, flag, '--output=json'],
          environment: {...environment, 'WAYFINDER_EMBEDDING_MODEL': ?model},
          includeParentEnvironment: false,
        );
        final current = await run('--detach');
        expect(current.exitCode, 0, reason: '${current.stderr}');
        expect(
          jsonDecode(current.stdout as String),
          containsPair('detached', 'current'),
        );

        final missing = p.join(temp.path, 'missing.gguf');
        final result = await run('--detach', missing);
        expect(result.exitCode, 2, reason: '${result.stdout}');
        expect(result.stderr, contains('missing.gguf'));
        expect(result.stdout, isNot(contains('current')));
        final foreground = await run('--progress', missing);
        expect(foreground.exitCode, 2);
        expect(foreground.stderr, result.stderr);
        expect(foreground.stdout, isEmpty);

        // Fail stderr deterministically without racing a pipe close.
        if (Platform.isLinux && File('/dev/full').existsSync()) {
          final full = await Process.run(
            'sh',
            [
              '-c',
              r'exec "$@" 2>/dev/full',
              'sh',
              executable,
              'index',
              bundle.path,
              '--progress',
              '--output=json',
            ],
            environment: environment,
            includeParentEnvironment: false,
          );
          expect(full.exitCode, 0);
          expect(
            jsonDecode(full.stdout as String),
            containsPair('current', true),
          );
        }
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test('a background index stops when its bundle disappears', () async {
      final bundle = await Directory.systemTemp.createTemp('wayfinder-gone-');
      final run = indexCli(
        knowledgeIn('stale', hold: Completer()),
        bundlePoll: const Duration(milliseconds: 10),
      ).run(['index', bundle.path, '--background']);
      await bundle.delete();
      await expectLater(
        run,
        throwsA(isA<_Terminated>().having((t) => t.code, 'code', 2)),
      );
    });
  });

  group('read while indexing', () {
    test('search serves the published index with notices while another '
        'command indexes; a second index is busy', () async {
      final temp = await Directory.systemTemp.createTemp('wayfinder-refresh-');
      addTearDown(() => temp.delete(recursive: true));
      final bundle = await Directory(p.join(temp.path, 'knowledge')).create();
      for (final file in Directory(
        'test/fixtures/knowledge',
      ).listSync().whereType<File>()) {
        await file.copy(p.join(bundle.path, p.basename(file.path)));
      }
      WayfinderKnowledgeStore store() => WayfinderKnowledgeStore(
        dataDirectory: Directory(p.join(temp.path, 'data')),
        encoder: DeterministicEncoderProvider(
          create: () => DeterministicTestEmbedder(vectorOf: keywordVector),
        ),
      );
      final command = WayfinderCli(
        out: output.add,
        err: errors.add,
        notices: false,
        knowledge: store,
        spawnDetached: (arguments) async => fail('Nothing may start.'),
      );
      expect(await command.run(['index', bundle.path, '--output=json']), 0);
      final index = (jsonDecode(output.single) as Map)['index'] as String;
      output.clear();
      final recovery = File(p.join(bundle.path, 'recovery.md'));
      await recovery.writeAsString(
        '${await recovery.readAsString()}\nUse a backup code.\n',
      );
      // What another process's index holds while it runs.
      final writer = await WayfinderFileLock.tryExclusive(
        File(p.join(index, 'writer.lock')),
      );
      try {
        expect(await command.run(['index', bundle.path]), 2);
        expect(errors.single, contains('Index is busy'));
        final busy = errors.single;
        errors.clear();
        expect(
          await command.run([
            'index',
            bundle.path,
            '--progress',
            '--output=json',
          ]),
          2,
        );
        expect(errors, [busy]);
        expect(output, isEmpty);
        errors.clear();
        expect(
          await command.run([
            'search',
            bundle.path,
            'password',
            '--output=json',
          ]),
          0,
        );
        final result = jsonDecode(output.single) as Map;
        const refreshLine =
            'refresh-in-progress: An index refresh is running; these results '
            'come from the last completed index.';
        const changedLine =
            'source-changed: recovery.md changed after the served index was '
            'built; cited lines marked source changed may differ from the '
            'files.';
        const notices = [refreshLine, changedLine];
        expect(result['notices'], notices);
        final match = (result['matches'] as List).first as Map;
        expect((match['chunk'] as Map)['sourcePath'], 'recovery.md');
        expect(match['sourceChanged'], isTrue);
        output.clear();
        expect(await command.run(['search', bundle.path, 'password']), 0);
        expect(output.single, contains('match; source changed]'));
        expect(
          output.single,
          contains('\nNotice: ${notices.join('\nNotice: ')}\n'),
        );
        output.clear();
        expect(
          await command.run([
            'index',
            bundle.path,
            '--detach',
            '--output=json',
          ]),
          0,
        );
        expect(jsonDecode(output.single), {
          'bundle': bundle.path,
          'detached': 'running',
        });
        expect(errors, isEmpty);
      } finally {
        await writer!.release();
      }
      output.clear();
      expect(await command.run(['search', bundle.path, 'password']), 2);
      expect(errors.single, contains('Index is stale'));
    });
  });

  group('graph', () {
    test('ignores a malformed neighboring project configuration', () async {
      final project = await Directory.systemTemp.createTemp(
        'wayfinder-generic-graph-',
      );
      addTearDown(() => project.delete(recursive: true));
      final bundle = await Directory('${project.path}/knowledge').create();
      await File('${project.path}/wayfinder.json').writeAsString('{}');
      await File('${bundle.path}/concept.md').writeAsString('''
---
type: Guide
title: Generic concept
---

# Generic concept
''');
      expect(await cli.run(['graph', bundle.path]), 0);
      final graph = jsonDecode(output.single) as Map<String, Object?>;
      expect(graph['nodes'], isNotEmpty);
      expect(errors, isEmpty);
      expect(retrievalOpens, 0);
    });

    test('projects the ordinary OKF graph without retrieval', () async {
      const bundle = '../../examples/bitwild/knowledge';
      final expected = await _okfGraph(bundle);
      expect(await cli.run(['graph', bundle]), 0);
      final graph = jsonDecode(output.single) as Map<String, Object?>;
      final fieldEdges = graph.remove('field_edges')! as List<Object?>;
      expect(graph, expected.toJson());
      expect(
        fieldEdges.map((edge) => (edge! as Map<String, Object?>)['name']),
        unorderedEquals([
          'specified-by',
          'assessed-by',
          'refines',
          'constrained-by',
        ]),
      );
      expect(expected.toJson()['schema_version'], '1');
      expect(retrievalOpens, 0);
    });

    test('mermaid and DOT are text, not a rendered picture', () async {
      const bundle = '../../examples/bitwild/knowledge';
      expect(await cli.run(['graph', bundle, '--output=mermaid']), 0);
      expect(output.single, startsWith('flowchart LR'));
      output.clear();
      expect(await cli.run(['graph', bundle, '--output=dot']), 0);
      expect(output.single, startsWith('digraph okf {'));
      expect(retrievalOpens, 0);
    });

    test('type and path-prefix filters match OkfGraphQuery', () async {
      const bundle = '../../examples/bitwild/knowledge';
      final full = await _okfGraph(bundle);
      final requests = await _okfGraph(
        bundle,
        query: OkfGraphQuery(conceptTypes: ['Request']),
      );
      final reporting = await _okfGraph(
        bundle,
        query: OkfGraphQuery(pathPrefixes: ['reporting/']),
      );
      expect(await cli.run(['graph', bundle, '--type=Request']), 0);
      expect(
        (jsonDecode(output.single) as Map<String, Object?>)
          ..remove('field_edges'),
        requests.toJson(),
      );
      expect(requests.nodes.length, lessThan(full.nodes.length));
      output.clear();
      expect(await cli.run(['graph', bundle, '--path-prefix=reporting/']), 0);
      expect(
        (jsonDecode(output.single) as Map<String, Object?>)
          ..remove('field_edges'),
        reporting.toJson(),
      );
      expect(reporting.nodes.length, lessThan(full.nodes.length));
    });

    test('adds typed relationship edges beside the okf graph', () async {
      final bundle = await Directory.systemTemp.createTemp(
        'wayfinder-typed-graph-',
      );
      addTearDown(() => bundle.delete(recursive: true));
      await File('${bundle.path}/decision.md').writeAsString('''
---
type: Decision
title: Offline mode
relationships:
  - {relationship: depends|on, resource: /sync.md}
  - {relationship: tracked-by, resource: /missing.md}
---

See the [missing note](/missing.md).
''');
      await File('${bundle.path}/sync.md').writeAsString('''
---
type: Guide
title: Sync engine
---
''');
      final okf = await _okfGraph(bundle.path);
      expect(await cli.run(['graph', bundle.path]), 0);
      final graph = jsonDecode(output.single) as Map<String, Object?>;
      for (final MapEntry(:key, :value) in okf.toJson().entries) {
        expect(graph[key], jsonDecode(jsonEncode(value)), reason: key);
      }
      expect(graph['field_edges'], [
        {
          'source': 'decision',
          'field': 'relationships',
          'name': 'depends|on',
          'raw_target': '/sync.md',
          'resolution': 'resolved-concept',
          'resolved_path': 'sync.md',
          'target_concept': 'sync',
        },
        {
          'source': 'decision',
          'field': 'relationships',
          'name': 'tracked-by',
          'raw_target': '/missing.md',
          'resolution': 'unresolved',
          'resolved_path': 'missing.md',
        },
      ]);

      output.clear();
      expect(await cli.run(['graph', bundle.path, '--output=mermaid']), 0);
      final mermaid = output.single.split('\n');
      expect(mermaid.take(okf.toMermaid().trimRight().split('\n').length), [
        ...okf.toMermaid().trimRight().split('\n'),
      ]);
      expect(mermaid, contains('  n0 -->|"depends|on"| n1'));
      expect(mermaid, contains('  n0 -->|"tracked-by"| x0'));
      expect(
        mermaid.where((line) => line.contains('["/missing.md"]')),
        hasLength(1),
        reason: 'the body link and the relationship share one target node',
      );

      output.clear();
      expect(await cli.run(['graph', bundle.path, '--output=dot']), 0);
      final dot = output.single.split('\n');
      expect(dot.last, '}');
      expect(
        dot,
        containsAll([
          '  "concept:decision" -> "concept:sync" [label="depends|on"];',
          '  "concept:decision" -> "target:unresolved:0" '
              '[label="tracked-by"];',
        ]),
      );

      output.clear();
      expect(
        await cli.run(['graph', bundle.path, '--resolution=unresolved']),
        0,
      );
      final unresolved = jsonDecode(output.single) as Map<String, Object?>;
      expect(
        (unresolved['field_edges']! as List<Object?>).map(
          (edge) => (edge! as Map<String, Object?>)['name'],
        ),
        ['tracked-by'],
      );
      expect(retrievalOpens, 0);
    });

    test('load findings print a report and refuse a graph', () async {
      final temp = await Directory.systemTemp.createTemp('wayfinder-graph-');
      addTearDown(() => temp.delete(recursive: true));
      await File('${temp.path}/broken.md').writeAsBytes(const [0xff, 0xfe]);
      expect(await cli.run(['graph', temp.path]), 1);
      expect(output.join('\n'), contains('okf/invalid-utf8'));
      expect(output.join('\n'), isNot(contains('schema_version')));
      expect(output.join('\n'), isNot(contains('flowchart LR')));
      expect(retrievalOpens, 0);
    });
  });
}

class _CommandMcpServer extends WayfinderMcpServer {
  bool served = false;

  @override
  Future<void> serve({Transport? transport}) async {
    served = true;
  }
}

Future<OkfGraph> _okfGraph(String bundle, {OkfGraphQuery? query}) async {
  final loaded = await const OkfBundleLoader().inspect(bundle);
  expect(loaded.hasFindings, isFalse);
  return OkfGraph.fromBundle(loaded.bundle, query: query);
}

/// Stands in for `exit`, which a test run cannot survive.
class _Terminated extends Error {
  _Terminated(this.code);
  final int code;
}

/// Reports a fixed index state without opening storage or a model. An index
/// with [hold] does not finish until the test completes it.
class _IndexKnowledge extends WayfinderKnowledgeStore {
  _IndexKnowledge(
    this.state, {
    this.warnings = const [],
    this.unindexed = const [],
    this.hold,
    Directory? dataDirectory,
  }) : super(
         dataDirectory: dataDirectory ?? Directory.systemTemp,
         encoder: DeterministicEncoderProvider(),
       );
  final List<KnowledgeInputDiagnostic> warnings;
  final List<String> unindexed;
  final String state;
  final Completer<void>? hold;
  final started = Completer<void>();
  final forced = <bool>[];

  @override
  Future<KnowledgeIndexStatus> verify(ProjectBundle bundle) async {
    if (state == 'busy') {
      return const KnowledgeIndexRefreshing(KnowledgeIndexCurrent());
    }
    return state == 'current'
        ? const KnowledgeIndexCurrent()
        : const KnowledgeIndexStale([]);
  }

  @override
  Future<WayfinderIndexResult> index(
    ProjectBundle bundle, {
    bool force = false,
    void Function(IndexProgress progress)? onProgress,
    WayfinderCancellation? cancel,
  }) async {
    forced.add(force);
    final current = state == 'current' && !force;
    final total = force ? 33 : 0;
    onProgress?.call(const IndexProgress(IndexPhase.scanning));
    if (!current) {
      onProgress?.call(const IndexProgress(IndexPhase.loading));
      for (final completed in force ? [0, 32, 33] : [0]) {
        onProgress?.call(
          IndexProgress(
            IndexPhase.embedding,
            completed: completed,
            total: total,
          ),
        );
      }
      onProgress?.call(const IndexProgress(IndexPhase.publishing));
    }
    if (!started.isCompleted) started.complete();
    await hold?.future;
    return WayfinderIndexResult(
      bundle: bundle.root,
      index: 'saved',
      warnings: warnings,
      unindexedFiles: unindexed,
      embeddedChunks: total,
      removedChunks: 0,
      writtenChunks: total,
      elapsedMs: 0,
      current: current,
    );
  }
}

class _SearchKnowledge extends WayfinderKnowledgeStore {
  _SearchKnowledge()
    : super(
        dataDirectory: Directory.systemTemp,
        encoder: DeterministicEncoderProvider(),
      );
  final limits = <int>[];
  final policies = <StaleIndexPolicy>[];
  final filtersSeen = <KnowledgeMetadataFilter?>[];

  @override
  Future<KnowledgeBundleSearch> searchBundle(
    ProjectBundle bundle,
    String query, {
    int limit = 5,
    KnowledgeMetadataFilter? filters,
    StaleIndexPolicy stale = StaleIndexPolicy.refuse,
    WayfinderCancellation? cancel,
  }) async {
    limits.add(limit);
    policies.add(stale);
    filtersSeen.add(filters);
    return KnowledgeBundleSearch(
      bundle,
      KnowledgeSearchResponse(matches: [], context: [], notices: []),
    );
  }
}

/// The resolver the command uses by default.
WayfinderProfileResolver _defaultResolver() =>
    WayfinderProfileResolver(dataDirectory: WayfinderDataDirectory.resolve());

/// Deterministic vectors under the identity of the command's own model, so
/// the command finds the index current without loading a model.
final class _InstalledIdentityProvider implements WayfinderEncoderProvider {
  @override
  WayfinderEncoderIdentity get identity =>
      LocalModelEncoderProvider.identityFor(localEmbeddingModel);

  @override
  Future<WayfinderEncoder> open() async => WayfinderEncoder(
    _NamedEmbedder(identity),
    (text) async => text.split(' ').length,
    512,
  );
}

class _NamedEmbedder extends DeterministicTestEmbedder {
  _NamedEmbedder(this.identity) : super(modelName: identity.model);

  final WayfinderEncoderIdentity identity;

  @override
  String get sourceName => identity.source;
}
