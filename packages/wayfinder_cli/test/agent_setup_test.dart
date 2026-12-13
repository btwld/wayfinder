import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder_cli/src/agent_setup.dart';
import 'package:wayfinder_cli/src/cli.dart';
import 'package:wayfinder_cli/src/version.dart';

void main() {
  late Directory root;
  late String home;
  late String source;
  late List<String> output;
  late List<List<String>> calls;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('wayfinder agents ');
    home = p.join(root.path, 'home');
    source = p.join(root.path, 'runtime', 'skills');
    for (final name in ['alpha', 'beta']) {
      final skill = await Directory(
        p.join(source, name, 'references'),
      ).create(recursive: true);
      await File(p.join(skill.parent.path, 'SKILL.md')).writeAsString(name);
      await File(p.join(skill.path, 'notes.md')).writeAsString('$name notes');
    }
    await File(p.join(source, 'README.md')).writeAsString('family');
    output = [];
    calls = [];
  });
  tearDown(() => root.delete(recursive: true));

  AgentSetup setup({RunProcess? run}) => AgentSetup(
    out: output.add,
    home: home,
    skillsSource: source,
    run:
        run ??
        (executable, arguments) async {
          calls.add([executable, ...arguments]);
          throw const ProcessException('claude', [], 'not found');
        },
  );

  String skill(String base, String name, [String file = 'SKILL.md']) =>
      p.join(home, base, 'skills', name, file);

  test('installs every bundled skill for Claude Code and agents', () async {
    await setup().install('all');
    for (final base in ['.claude', '.agents']) {
      for (final name in ['alpha', 'beta']) {
        expect(File(skill(base, name)).readAsStringSync(), name);
        expect(
          File(skill(base, name, 'references/notes.md')).readAsStringSync(),
          '$name notes',
        );
        expect(
          File(skill(base, name, skillMarker)).readAsStringSync().trim(),
          wayfinderVersion,
        );
      }
      expect(
        File(p.join(home, base, 'skills', 'README.md')).existsSync(),
        isFalse,
      );
    }
  });

  test(
    'refreshes its own skills and never replaces or removes others',
    () async {
      final owned = await Directory(
        p.dirname(skill('.agents', 'beta')),
      ).create(recursive: true);
      await File(p.join(owned.path, 'SKILL.md')).writeAsString('mine');
      await setup().install('agents');
      File(skill('.agents', 'alpha')).writeAsStringSync('stale');
      final retired = await Directory(
        p.dirname(skill('.agents', 'retired')),
      ).create(recursive: true);
      await File(p.join(retired.path, skillMarker)).writeAsString('0.0.0');

      await setup().install('agents');
      expect(File(skill('.agents', 'alpha')).readAsStringSync(), 'alpha');
      expect(File(skill('.agents', 'beta')).readAsStringSync(), 'mine');
      expect(retired.existsSync(), isFalse);
      expect(output.last, contains('kept beta'));
      expect(Directory(p.join(home, '.claude')).existsSync(), isFalse);

      output.clear();
      await setup().status('agents');
      expect(output, [
        'Agent Skills (~/.agents/skills): alpha $wayfinderVersion',
        'Agent Skills (~/.agents/skills): beta not installed by Wayfinder',
      ]);
      await setup().remove('agents');
      expect(File(skill('.agents', 'alpha')).existsSync(), isFalse);
      expect(File(skill('.agents', 'beta')).readAsStringSync(), 'mine');
    },
  );

  test('leaves Claude Code skills to an installed plugin', () async {
    await setup(
      run: (executable, arguments) async {
        calls.add([executable, ...arguments]);
        return ProcessResult(
          0,
          0,
          jsonEncode([
            {'id': 'wayfinder@wayfinder', 'enabled': true},
          ]),
          '',
        );
      },
    ).install('claude');
    expect(calls, [
      ['claude', 'plugin', 'list', '--json'],
    ]);
    expect(Directory(p.join(home, '.claude')).existsSync(), isFalse);
    expect(output.single, contains('wayfinder@wayfinder plugin'));
  });

  for (final installs in [true, false]) {
    test(
      'installs the plugin through the claude CLI '
      '${installs ? 'when it succeeds' : 'or falls back to copies'}',
      () async {
        await setup(
          run: (executable, arguments) async {
            calls.add([executable, ...arguments]);
            if (arguments.contains('list')) {
              return ProcessResult(0, 0, '[]', '');
            }
            final ok = installs || !arguments.contains('install');
            return ProcessResult(0, ok ? 0 : 1, '', '');
          },
        ).install('claude');
        expect(calls.skip(1), [
          ['claude', 'plugin', 'marketplace', 'add', 'btwld/wayfinder'],
          [
            'claude',
            'plugin',
            'install',
            'wayfinder@wayfinder',
            '--scope',
            'user',
          ],
        ]);
        expect(File(skill('.claude', 'alpha')).existsSync(), !installs);
      },
    );
  }

  test('reports a runtime without bundled skills', () async {
    await Directory(source).delete(recursive: true);
    expect(
      () => setup().install('all'),
      throwsA(predicate((e) => e.toString().contains('no bundled skills'))),
    );
  });

  group('project MCP configuration', () {
    late String project;
    setUp(() async {
      // Setup uses the resolved project path in Git calls and rollback errors.
      final directory = await Directory(p.join(root.path, 'project')).create();
      project = await directory.resolveSymbolicLinks();
    });
    Map<String, Object?> config() =>
        jsonDecode(File(p.join(project, '.mcp.json')).readAsStringSync())
            as Map<String, Object?>;
    const entry = {
      'type': 'stdio',
      'command': 'wayfinder',
      'args': ['mcp'],
    };

    test('reads and preserves a UTF-8 BOM on settings', () async {
      final file = File(p.join(project, '.mcp.json'))
        ..writeAsStringSync('\ufeff{"other":true}');
      await setup().configureProject(project);
      final bytes = file.readAsBytesSync();
      expect(bytes.take(3), [0xef, 0xbb, 0xbf]);
      expect(config()['other'], isTrue);
      await setup().configureProject(project);
      expect(file.readAsBytesSync(), bytes);
    });

    test('MCP ignores object order and honors argument order', () async {
      final file = File(p.join(project, '.mcp.json'));
      const original =
          '{"mcpServers":{"wayfinder":{"args":["mcp","manual"],'
          '"command":"wayfinder","type":"stdio"}}}';
      file.writeAsStringSync(original);
      await setup().configureProject(project, bundle: 'manual');
      expect(file.readAsStringSync(), original);
      final reversed = original.replaceFirst(
        '"mcp","manual"',
        '"manual","mcp"',
      );
      file.writeAsStringSync(reversed);
      await expectLater(
        setup().configureProject(project, bundle: 'manual'),
        throwsA(predicate((e) => '$e'.contains('--force'))),
      );
      expect(file.readAsStringSync(), reversed);
    });

    Future<ProcessResult> git(List<String> args) => Process.run(
      'git',
      ['-C', project, ...args],
      environment: {
        'GIT_CONFIG_NOSYSTEM': '1',
        'GIT_CONFIG_GLOBAL': p.join(root.path, 'empty'),
      },
    );

    Future<ProcessResult> localRun(String exe, List<String> args) =>
        exe == 'git' ? git(args.skip(2).toList()) : Process.run(exe, args);

    for (final conflict in ['post-merge', 'gemini', 'AGENTS.md']) {
      test(
        'combined forced setup preflights $conflict before any write',
        () async {
          expect((await git(['init', '-q'])).exitCode, 0);
          final mcp = File(p.join(project, '.mcp.json'))
            ..writeAsStringSync('{"mcpServers":{"wayfinder":{}}}');
          final hook = File(p.join(project, '.githooks', 'post-merge'));
          if (conflict == 'post-merge') {
            hook.createSync(recursive: true);
            hook.writeAsStringSync('#!/bin/sh\necho mine\n');
            if (!Platform.isWindows) {
              expect(
                (await Process.run('chmod', ['751', hook.path])).exitCode,
                0,
              );
            }
          } else if (conflict == 'gemini') {
            File(p.join(project, '.gemini', 'settings.json'))
              ..createSync(recursive: true)
              ..writeAsStringSync('{"hooks":{"SessionStart":false}}');
          } else {
            File(p.join(project, 'AGENTS.md')).writeAsStringSync(
              '<!-- wayfinder:session-start -->\ncustom\n<!-- /wayfinder:session-start -->',
            );
          }
          Map<String, Object> snapshot() => {
            for (final f in Directory(
              project,
            ).listSync(recursive: true).whereType<File>())
              f.path: [f.statSync().mode, f.readAsBytesSync()],
          };
          final before = snapshot();
          await expectLater(
            setup(run: localRun).configureProject(
              project,
              force: true,
              hooks: true,
              sessionHooks: true,
            ),
            throwsA(predicate((e) => '$e'.contains(conflict))),
          );
          expect(snapshot(), before);
          expect(mcp.existsSync(), isTrue);
          expect(
            (await git([
              'config',
              '--local',
              '--get',
              'core.hooksPath',
            ])).exitCode,
            1,
          );
        },
      );
    }

    test(
      'refuses linked hooks and directories without following them',
      () async {
        final target = File(p.join(root.path, 'unrelated'))
          ..writeAsStringSync('mine');
        final hooks = Directory(p.join(project, '.githooks'))..createSync();
        final link = Link(p.join(hooks.path, 'post-checkout'))
          ..createSync(target.path);
        for (final isDirectory in [false, true]) {
          if (isDirectory) {
            link.deleteSync();
            hooks.deleteSync();
            Link(hooks.path).createSync(root.path);
          }
          await expectLater(
            setup(run: localRun).configureProject(project, hooks: true),
            throwsA(predicate((e) => '$e'.contains('unlinked'))),
          );
          expect(target.readAsStringSync(), 'mine');
          expect(File(p.join(project, '.mcp.json')).existsSync(), isFalse);
        }
      },
      testOn: '!windows',
    );

    test(
      'migrates the previous rewrite script and composes Stop and startup edits',
      () async {
        final rewrite = File(p.join(project, '.githooks', 'post-rewrite'))
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '#!/bin/sh\n'
            '# Refresh the Wayfinder index when a rebase or amend changed the bundle.\n'
            'command -v wayfinder >/dev/null 2>&1 || exit 0\n'
            "git diff --quiet ORIG_HEAD HEAD -- 'manual' 2>/dev/null && exit 0\n"
            "wayfinder index 'manual' --detach >/dev/null 2>&1 || true\n",
          );
        final settings = File(p.join(project, '.claude', 'settings.json'))
          ..createSync(recursive: true)
          ..writeAsStringSync(
            jsonEncode({
              'hooks': {
                'Stop': [
                  {
                    'hooks': [
                      {
                        'type': 'command',
                        'command':
                            r'cd "$CLAUDE_PROJECT_DIR" && wayfinder index manual --detach',
                        'async': true,
                      },
                    ],
                  },
                ],
              },
            }),
          );
        for (var i = 0; i < 2; i++) {
          await setup(run: localRun).configureProject(
            project,
            bundle: 'manual',
            hooks: true,
            sessionHooks: true,
          );
          expect(rewrite.readAsStringSync(), contains('read -r old new'));
          if (!Platform.isWindows) {
            expect(rewrite.statSync().mode & 0x40, isNonZero);
          }
          expect(
            (jsonDecode(settings.readAsStringSync())['hooks'] as Map).keys,
            ['SessionStart'],
          );
          expect(
            (jsonDecode(settings.readAsStringSync())['hooks']['SessionStart']
                as List),
            hasLength(1),
          );
        }
        expect(output, contains(contains('Git worktree unavailable')));
      },
    );

    test(
      'failed activation restores unchanged writes and preserves concurrent edits',
      () async {
        final mcp = File(p.join(project, '.mcp.json'))
          ..writeAsStringSync('{"other":1}');
        final instructions = File(p.join(project, 'AGENTS.md'))
          ..writeAsStringSync('keep me');
        if (!Platform.isWindows) {
          expect(
            (await Process.run('chmod', ['640', instructions.path])).exitCode,
            0,
          );
        }
        final mode = instructions.statSync().mode;
        final hook = File(p.join(project, '.githooks', 'post-merge'));
        final settings = File(p.join(project, '.codex', 'hooks.json'))
          ..createSync(recursive: true)
          ..writeAsStringSync('{}');
        final tool = setup(
          run: (exe, args) async {
            if (exe != 'git') return Process.run(exe, args);
            if (args.last == '.githooks') {
              expect(hook.existsSync(), isTrue);
              expect(instructions.statSync().mode, mode);
              mcp.writeAsStringSync('changed later');
              hook.writeAsStringSync('my hook');
              return ProcessResult(0, 1, '', 'locked config');
            }
            return ProcessResult(0, args.contains('--get') ? 1 : 0, '', '');
          },
        );
        await expectLater(
          tool.configureProject(project, hooks: true, sessionHooks: true),
          throwsA(
            predicate(
              (e) =>
                  '$e'.contains('locked config') &&
                  '$e'.contains('Partial setup') &&
                  '$e'.contains(mcp.path) &&
                  '$e'.contains(hook.path),
            ),
          ),
        );
        expect(mcp.readAsStringSync(), 'changed later');
        expect(hook.readAsStringSync(), 'my hook');
        expect(instructions.readAsStringSync(), 'keep me');
        expect(instructions.statSync().mode, mode);
        expect(settings.readAsStringSync(), '{}');
        expect(Directory(p.join(project, '.gemini')).existsSync(), isFalse);
        expect(hook.parent.listSync().map((e) => e.path), [hook.path]);
        final backup = Directory(project)
            .listSync(recursive: true)
            .whereType<File>()
            .singleWhere((f) => p.basename(f.path) == 'before');
        expect(backup.readAsStringSync(), '{"other":1}');
      },
    );

    test(
      'a Git configuration lock restores modes and leaves no temporary files',
      () async {
        expect((await git(['init', '-q'])).exitCode, 0);
        final mcp = File(p.join(project, '.mcp.json'))
          ..writeAsStringSync('{"other":1}');
        final original = mcp.readAsBytesSync();
        expect((await Process.run('chmod', ['640', mcp.path])).exitCode, 0);
        final mode = mcp.statSync().mode;
        final lock = File(p.join(project, '.git', 'config.lock'))
          ..writeAsStringSync('busy');
        await expectLater(
          setup(
            run: localRun,
          ).configureProject(project, hooks: true, sessionHooks: true),
          throwsA(
            predicate((e) => '$e'.contains('Could not set core.hooksPath')),
          ),
        );
        expect(mcp.readAsBytesSync(), original);
        expect(mcp.statSync().mode, mode);
        expect(
          Directory(project).listSync().map((e) => p.basename(e.path)),
          unorderedEquals(['.git', '.mcp.json']),
        );
        expect(lock.readAsStringSync(), 'busy');
        lock.deleteSync();
        await setup(
          run: localRun,
        ).configureProject(project, hooks: true, sessionHooks: true);
        expect(mcp.statSync().mode, mode);
        expect(
          (await git([
            'config',
            '--local',
            '--get',
            'core.hooksPath',
          ])).stdout.toString().trim(),
          '.githooks',
        );
      },
      testOn: '!windows',
    );

    test('rechecks the hook destination before replacing it', () async {
      final hook = File(p.join(project, '.githooks', 'post-merge'));
      final tool = setup(
        run: (exe, args) async {
          if (exe == 'chmod') {
            hook.writeAsStringSync('changed during setup');
            return Process.run(exe, args);
          }
          return ProcessResult(0, args.contains('--get') ? 1 : 0, '', '');
        },
      );
      await expectLater(
        tool.configureProject(project, hooks: true),
        throwsA(predicate((e) => '$e'.contains('changed during setup'))),
      );
      expect(hook.readAsStringSync(), 'changed during setup');
      expect(File(p.join(project, '.mcp.json')).existsSync(), isFalse);
    }, testOn: '!windows');

    test(
      'cleanup tolerates an unfamiliar shape but startup refuses it',
      () async {
        final settings = File(p.join(project, '.claude', 'settings.json'))
          ..createSync(recursive: true)
          ..writeAsStringSync('{"hooks":false}');
        await setup(run: localRun).configureProject(project, hooks: true);
        expect(settings.readAsStringSync(), '{"hooks":false}');
        await expectLater(
          setup(
            run: localRun,
          ).configureProject(project, hooks: true, sessionHooks: true),
          throwsA(predicate((e) => '$e'.contains('hooks must be an object'))),
        );
        expect(settings.readAsStringSync(), '{"hooks":false}');
      },
    );

    test(
      'keeps customized session handlers without scheduling a second copy',
      () async {
        const original =
            '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"wayfinder session-context","timeout":9}]}]}}';
        final settings = File(p.join(project, '.claude', 'settings.json'))
          ..createSync(recursive: true)
          ..writeAsStringSync(original);
        await setup().configureProject(project, sessionHooks: true);
        expect(settings.readAsStringSync(), original);
      },
    );

    test(
      'a hooks path selected during setup survives without any setup files',
      () async {
        var reads = 0;
        final tool = setup(
          run: (exe, args) async {
            if (exe != 'git') return Process.run(exe, args);
            if (args.contains('--get')) {
              return ++reads == 1
                  ? ProcessResult(0, 1, '', '')
                  : ProcessResult(0, 0, 'custom\n', '');
            }
            expect(args.last, isNot('.githooks'));
            return ProcessResult(0, 0, '', '');
          },
        );
        await expectLater(
          tool.configureProject(project, hooks: true, sessionHooks: true),
          throwsA(
            predicate((e) => '$e'.contains('Git hooks configuration changed')),
          ),
        );
        expect(reads, 2);
        expect(Directory(project).listSync(), isEmpty);
      },
    );

    test(
      'clean setup recommends the same checked setup for other clones',
      () async {
        expect((await git(['init', '-q'])).exitCode, 0);
        for (var i = 0; i < 2; i++) {
          output.clear();
          await setup(run: localRun).configureProject(project, hooks: true);
          final path = await git([
            'config',
            '--local',
            '--get',
            'core.hooksPath',
          ]);
          expect(path.exitCode, 0);
          expect(path.stdout.toString().trim(), '.githooks');
          expect(
            output.join('\n'),
            isNot(contains('git config core.hooksPath')),
          );
          if (i == 0) {
            expect(
              output,
              contains(contains('wayfinder setup --hooks at the Git root')),
            );
          } else {
            expect(output, contains(contains('already enabled')));
          }
        }
      },
    );

    test(
      'leaves the default hooks path active when Git already has a hook',
      () async {
        expect((await git(['init', '-q'])).exitCode, 0);
        final preCommit = File(p.join(project, '.git', 'hooks', 'pre-commit'))
          ..createSync(recursive: true)
          ..writeAsStringSync('#!/bin/sh\necho mine\n');
        if (!Platform.isWindows) {
          expect(
            (await Process.run('chmod', ['755', preCommit.path])).exitCode,
            0,
          );
        }
        final mode = preCommit.statSync().mode;
        final original = preCommit.readAsBytesSync();
        Future<void> checkHandler() async {
          final result = await git(['hook', 'run', 'pre-commit']);
          expect(result.exitCode, 0, reason: '${result.stderr}');
          expect('${result.stdout}${result.stderr}', contains('mine'));
        }

        await checkHandler();
        final withoutGit = setup(
          run: (exe, args) async {
            if (exe == 'git') {
              throw const ProcessException('git', [], 'not found');
            }
            return Process.run(exe, args);
          },
        );
        await withoutGit.configureProject(project, hooks: true);
        expect(output, contains(contains('Git is unavailable')));
        expect(output.join('\n'), isNot(contains('git config core.hooksPath')));
        expect(
          output,
          contains(contains('wayfinder setup --hooks at the Git root')),
        );
        await checkHandler();

        // Follow the fallback advice once Git is available, then repeat.
        for (var i = 0; i < 2; i++) {
          await setup(run: localRun).configureProject(project, hooks: true);
          expect(
            (await git([
              'config',
              '--local',
              '--get',
              'core.hooksPath',
            ])).exitCode,
            1,
          );
          expect(preCommit.readAsBytesSync(), original);
          expect(preCommit.statSync().mode, mode);
          await checkHandler();
          expect(
            File(p.join(project, '.githooks', 'post-merge')).existsSync(),
            isTrue,
          );
        }
        expect(output, contains(contains('Kept existing Git hooks')));
      },
    );

    test(
      'unscoped startup installs once, scoped handlers retain their matcher',
      () async {
        final settings = File(p.join(project, '.claude', 'settings.json'))
          ..createSync(recursive: true);
        const command = {
          'type': 'command',
          'command': 'wayfinder session-context',
        };
        const installed = {...command, 'timeout': 5};
        settings.writeAsStringSync(
          jsonEncode({
            'hooks': {
              'SessionStart': [
                {
                  'hooks': [command],
                },
              ],
            },
          }),
        );
        for (var i = 0; i < 2; i++) {
          await setup().configureProject(project, sessionHooks: true);
          expect(
            jsonDecode(settings.readAsStringSync())['hooks']['SessionStart'],
            [
              {
                'hooks': [installed],
              },
            ],
          );
        }
        final custom = jsonEncode({
          'hooks': {
            'SessionStart': [
              {
                'matcher': 'resume',
                'hooks': [
                  installed,
                  {'type': 'command', 'command': 'echo mine'},
                ],
              },
            ],
          },
        });
        settings.writeAsStringSync(custom);
        await setup().configureProject(project, sessionHooks: true);
        expect(settings.readAsStringSync(), custom);
      },
    );

    test('nested setup leaves the parent hooks path unset', () async {
      expect((await git(['init', '-q'])).exitCode, 0);
      final child = Directory(p.join(project, 'tool'))..createSync();
      await AgentSetup(
        out: output.add,
      ).configureProject(child.path, hooks: true);
      expect(
        (await git(['config', '--local', '--get', 'core.hooksPath'])).exitCode,
        1,
      );
      expect(output, contains(contains('Git root')));
    });

    test('writes the plugin-equivalent server and is idempotent', () async {
      await setup().configureProject(project);
      expect(config(), {
        'mcpServers': {'wayfinder': entry},
      });
      expect(output, contains(contains('knowledge does not exist yet')));
      final bytes = File(p.join(project, '.mcp.json')).readAsStringSync();
      output.clear();
      await setup().configureProject(project);
      expect(File(p.join(project, '.mcp.json')).readAsStringSync(), bytes);
      expect(output.first, contains('already configures'));
    });

    test('preserves other servers and settings', () async {
      File(p.join(project, '.mcp.json')).writeAsStringSync(
        jsonEncode({
          'mcpServers': {
            'other': {'command': 'other'},
          },
          'extra': true,
        }),
      );
      await Directory(p.join(project, 'docs', 'kb')).create(recursive: true);
      await setup().configureProject(project, bundle: r'docs\kb');
      expect(config(), {
        'mcpServers': {
          'other': {'command': 'other'},
          'wayfinder': {
            ...entry,
            'args': ['mcp', 'docs/kb'],
          },
        },
        'extra': true,
      });
    });

    test('replaces a different entry only with force', () async {
      File(p.join(project, '.mcp.json')).writeAsStringSync(
        jsonEncode({
          'mcpServers': {
            'wayfinder': {
              ...entry,
              'args': ['mcp', 'knowledge'],
            },
          },
        }),
      );
      await expectLater(
        () => setup().configureProject(project),
        throwsA(predicate((e) => e.toString().contains('--force'))),
      );
      await setup().configureProject(project, force: true);
      expect((config()['mcpServers'] as Map)['wayfinder'], entry);
    });

    test(
      'writes only git hooks and removes earlier agent Stop hooks',
      () async {
        Map<String, Object?> stopHooks(List<String> commands) => {
          'hooks': {
            'Stop': [
              for (final command in commands)
                {
                  'hooks': [
                    {'type': 'command', 'command': command},
                  ],
                },
            ],
          },
        };
        final claude = File(p.join(project, '.claude', 'settings.json'));
        final codex = File(p.join(project, '.codex', 'hooks.json'));
        await claude.parent.create();
        await codex.parent.create();
        claude.writeAsStringSync(
          jsonEncode({
            'model': 'kept',
            ...stopHooks([
              'echo other',
              'cd "\$CLAUDE_PROJECT_DIR" && wayfinder index knowledge --detach',
            ]),
          }),
        );
        codex.writeAsStringSync(
          jsonEncode(
            stopHooks([
              'cd "\$(git rev-parse --show-toplevel 2>/dev/null || pwd)" && '
                  'wayfinder index knowledge --detach --output=json',
            ]),
          ),
        );
        AgentSetup hooked() => setup(
          run: (executable, arguments) async {
            calls.add([executable, ...arguments]);
            return ProcessResult(
              0,
              arguments.contains('--get') ? 1 : 0,
              '',
              '',
            );
          },
        );
        await hooked().configureProject(project, hooks: true);
        await hooked().configureProject(project, hooks: true);

        final kept = jsonDecode(claude.readAsStringSync()) as Map;
        expect(kept['model'], 'kept');
        expect(
          jsonEncode((kept['hooks'] as Map)['Stop']),
          allOf(contains('echo other'), isNot(contains('wayfinder'))),
        );
        expect(codex.existsSync(), isFalse);
        for (final name in ['post-merge', 'post-checkout', 'post-rewrite']) {
          expect(
            File(p.join(project, '.githooks', name)).readAsStringSync(),
            contains("wayfinder index 'knowledge' --detach"),
          );
        }
        expect(
          calls,
          contains(
            equals([
              'git',
              '-C',
              project,
              'config',
              'core.hooksPath',
              '.githooks',
            ]),
          ),
        );
      },
    );

    test('hooks create no agent settings', () async {
      await setup(
        run: (executable, arguments) async =>
            ProcessResult(0, arguments.contains('--get') ? 1 : 0, '', ''),
      ).configureProject(project, hooks: true);
      expect(
        File(p.join(project, '.claude', 'settings.json')).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(project, '.codex', 'hooks.json')).existsSync(),
        isFalse,
      );
    });

    test('session hooks preserve grouped handlers and install once', () async {
      final claude = File(p.join(project, '.claude', 'settings.json'));
      await claude.parent.create();
      const other = {'type': 'command', 'command': 'echo other'};
      const grouped = {
        'matcher': 'startup',
        'hooks': [
          other,
          {'type': 'command', 'command': 'wayfinder session-context'},
        ],
      };
      claude.writeAsStringSync(
        jsonEncode({
          'model': 'kept',
          'hooks': {
            'SessionStart': [grouped],
            'PostToolUse': [
              {
                'hooks': [other],
              },
            ],
          },
        }),
      );
      final instructions = File(p.join(project, 'AGENTS.md'));
      instructions.writeAsStringSync('# Project\n\nKeep this instruction.\n');
      await setup().configureProject(project, sessionHooks: true);
      final paths = [
        claude.path,
        p.join(project, '.codex', 'hooks.json'),
        p.join(project, '.gemini', 'settings.json'),
        instructions.path,
      ];
      final first = [for (final path in paths) File(path).readAsStringSync()];
      await setup().configureProject(project, sessionHooks: true);
      expect([for (final path in paths) File(path).readAsStringSync()], first);
      final kept = jsonDecode(first[0]) as Map;
      expect(kept['model'], 'kept');
      expect((kept['hooks'] as Map)['PostToolUse'], [
        {
          'hooks': [other],
        },
      ]);
      expect((kept['hooks'] as Map)['SessionStart'], [grouped]);
      expect((kept['hooks'] as Map).containsKey('Stop'), isFalse);
      for (final (index, timeout) in [(1, 5), (2, 5000)]) {
        final config = jsonDecode(first[index]) as Map;
        final groups = (config['hooks'] as Map)['SessionStart'] as List;
        final handler = ((groups.last as Map)['hooks'] as List).single as Map;
        expect(handler['command'], 'wayfinder session-context');
        expect(handler['timeout'], timeout);
        expect((config['hooks'] as Map).containsKey('Stop'), isFalse);
      }
      expect(first.last, startsWith('# Project\n\nKeep this instruction.\n'));
      expect(first.last, contains(wayfinderSessionContext));
      expect(Directory(p.join(project, '.githooks')).existsSync(), isFalse);
      expect(Directory(p.join(project, '.grok')).existsSync(), isFalse);
      expect(calls, isEmpty);
    });

    test('invalid startup settings leave agent configuration intact', () async {
      final claude = File(p.join(project, '.claude', 'settings.json'));
      await claude.parent.create();
      claude.writeAsStringSync('{"model":"kept"}');
      final gemini = File(p.join(project, '.gemini', 'settings.json'));
      await gemini.parent.create();
      gemini.writeAsStringSync('{"hooks":{"SessionStart":false}}');
      await expectLater(
        () => setup().configureProject(project, sessionHooks: true),
        throwsA(predicate((e) => e.toString().contains('must be an array'))),
      );
      expect(claude.readAsStringSync(), '{"model":"kept"}');
      expect(gemini.readAsStringSync(), '{"hooks":{"SessionStart":false}}');
      expect(
        File(p.join(project, '.codex', 'hooks.json')).existsSync(),
        isFalse,
      );
      expect(File(p.join(project, 'AGENTS.md')).existsSync(), isFalse);
    });

    test(
      'incomplete routing marker is preserved without installing hooks',
      () async {
        final instructions = File(p.join(project, 'AGENTS.md'));
        const original =
            '# Project\n<!-- wayfinder:session-start -->\nCustom text';
        instructions.writeAsStringSync(original);
        await expectLater(
          () => setup().configureProject(project, sessionHooks: true),
          throwsA(predicate((e) => e.toString().contains('incomplete'))),
        );
        expect(instructions.readAsStringSync(), original);
        expect(Directory(p.join(project, '.claude')).existsSync(), isFalse);
      },
    );

    test('git hooks index only after a change to the bundle', () async {
      final log = File(p.join(root.path, 'indexed.log'));
      final bin = await Directory(p.join(root.path, 'bin')).create();
      final fake = File(
        p.join(bin.path, 'wayfinder'),
      )..writeAsStringSync('#!/bin/sh\necho "\$*" >> "\$WAYFINDER_TEST_LOG"\n');
      await Process.run('chmod', ['+x', fake.path]);
      final environment = {
        'PATH': '${bin.path}:${Platform.environment['PATH']}',
        'WAYFINDER_TEST_LOG': log.path,
        'GIT_CONFIG_GLOBAL': p.join(root.path, 'gitconfig'),
        'GIT_CONFIG_NOSYSTEM': '1',
      };
      Future<void> git(List<String> arguments) async {
        final result = await Process.run(
          'git',
          [
            '-c',
            'user.name=Wayfinder',
            '-c',
            'user.email=wayfinder@example.com',
            ...arguments,
          ],
          workingDirectory: project,
          environment: environment,
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
      }

      List<String> indexed() =>
          log.existsSync() ? log.readAsLinesSync() : const [];
      final concept = File(p.join(project, 'knowledge', 'a.md'));
      final notes = File(p.join(project, 'notes.txt'));

      await git(['init', '-q', '-b', 'main']);
      await concept.create(recursive: true);
      concept.writeAsStringSync('a\n');
      notes.writeAsStringSync('n\n');
      await setup(
        run: (executable, arguments) async => executable == 'chmod'
            ? Process.run(executable, arguments)
            : ProcessResult(0, arguments.contains('--get') ? 1 : 0, '', ''),
      ).configureProject(project, hooks: true);
      await git(['config', 'core.hooksPath', '.githooks']);
      await git(['add', '.']);
      await git(['commit', '-qm', 'start']);

      await git(['commit', '--amend', '-qm', 'message only']);
      expect(indexed(), isEmpty);
      // A new worktree or a restored file never starts an index.
      await git(['worktree', 'add', '-q', p.join(root.path, 'worktree')]);
      concept.writeAsStringSync('edit\n');
      await git(['checkout', '--', 'knowledge/a.md']);
      // Nor does moving between commits that leave the bundle alone.
      await git(['checkout', '-qb', 'notes']);
      notes.writeAsStringSync('more\n');
      await git(['commit', '-qam', 'notes']);
      await git(['checkout', '-q', 'main']);
      await git(['merge', '-q', '--ff-only', 'notes']);
      expect(indexed(), isEmpty);

      // ORIG_HEAD still points to the pre-merge commit with 'a' in the bundle.
      concept.writeAsStringSync('temporary\n');
      await git(['commit', '-qam', 'change bundle']);
      concept.writeAsStringSync('a\n');
      notes.writeAsStringSync('amended\n');
      await git(['commit', '--amend', '-qam', 'restore bundle']);
      expect(indexed(), ['index knowledge --detach']);
      log.deleteSync();

      await git(['checkout', '-qb', 'bundle']);
      concept.writeAsStringSync('b\n');
      await git(['commit', '-qam', 'bundle']);
      await git(['checkout', '-q', 'main']);
      expect(indexed(), ['index knowledge --detach']);
      await git(['merge', '-q', '--ff-only', 'bundle']);
      expect(indexed(), hasLength(2));
      await git(['checkout', '-qb', 'notes-rebase', 'main~1']);
      notes.writeAsStringSync('another edit\n');
      await git(['commit', '-qam', 'more notes']);
      log.deleteSync();
      await git(['rebase', '-q', 'main']);
      expect(indexed(), contains('index knowledge --detach'));
    }, testOn: '!windows');

    test(
      'quotes a bundle path in git hooks so metacharacters stay data',
      () async {
        const bundle = "docs/o'brien;touch injected";
        const quoted = r"'docs/o'\''brien;touch injected'";
        final log = File(p.join(root.path, 'wayfinder-args'));
        final bin = await Directory(p.join(root.path, 'quote-bin')).create();
        final fake = File(p.join(bin.path, 'wayfinder'))
          ..writeAsStringSync(
            '#!/bin/sh\nprintf \'%s\\n\' "\$@" >> "\$WAYFINDER_TEST_LOG"\n',
          );
        await Process.run('chmod', ['+x', fake.path]);
        final environment = {
          'PATH': '${bin.path}:${Platform.environment['PATH']}',
          'WAYFINDER_TEST_LOG': log.path,
          'GIT_CONFIG_GLOBAL': p.join(root.path, 'gitconfig'),
          'GIT_CONFIG_NOSYSTEM': '1',
        };
        Future<void> git(List<String> arguments) async {
          final result = await Process.run(
            'git',
            [
              '-c',
              'user.name=Wayfinder',
              '-c',
              'user.email=wayfinder@example.com',
              ...arguments,
            ],
            workingDirectory: project,
            environment: environment,
          );
          expect(result.exitCode, 0, reason: '${result.stderr}');
        }

        await setup(
          run: (executable, arguments) async => executable == 'chmod'
              ? Process.run(executable, arguments)
              : ProcessResult(0, arguments.contains('--get') ? 1 : 0, '', ''),
        ).configureProject(project, bundle: bundle, hooks: true);

        for (final name in ['post-merge', 'post-checkout', 'post-rewrite']) {
          final hook = File(p.join(project, '.githooks', name));
          final text = hook.readAsStringSync();
          expect(text, contains('-- $quoted'));
          expect(text, contains('wayfinder index $quoted --detach'));
          expect(text, isNot(contains(bundle)));
          final syntax = await Process.run('sh', ['-n', hook.path]);
          expect(syntax.exitCode, 0, reason: '${syntax.stderr}');
        }

        final concept = File(p.join(project, bundle));
        await concept.parent.create(recursive: true);
        await concept.writeAsString('v1\n');
        await git(['init', '-q', '-b', 'main']);
        await git(['add', '--', bundle]);
        await git(['commit', '-qm', 'start']);
        await concept.writeAsString('v2\n');
        await git(['add', '--', bundle]);
        await git(['commit', '-qm', 'edit']);
        await git(['update-ref', 'ORIG_HEAD', 'HEAD~1']);

        final merge = File(
          p.join(project, '.githooks', 'post-merge'),
        ).readAsStringSync();
        final diffLine = merge
            .split('\n')
            .firstWhere((line) => line.startsWith('git diff'));
        final diff = await Process.run(
          'sh',
          ['-c', diffLine],
          workingDirectory: project,
          environment: environment,
        );
        expect(diff.exitCode, 1, reason: '${diff.stdout}${diff.stderr}');
        expect(File(p.join(project, 'injected')).existsSync(), isFalse);

        final indexLine = merge
            .split('\n')
            .firstWhere((line) => line.startsWith('wayfinder '));
        final index = await Process.run(
          'sh',
          ['-c', indexLine],
          workingDirectory: project,
          environment: environment,
        );
        expect(index.exitCode, 0, reason: '${index.stdout}${index.stderr}');
        expect(log.readAsLinesSync(), ['index', bundle, '--detach']);
        expect(File(p.join(project, 'injected')).existsSync(), isFalse);
      },
      testOn: '!windows',
    );

    for (final (contents, bundle, message) in [
      ('[]', 'knowledge', 'JSON object'),
      ('{', 'knowledge', 'not valid JSON'),
      ('{"mcpServers": []}', 'knowledge', 'must be an object'),
      (null, '../outside', 'inside the project'),
      (null, '/absolute', 'inside the project'),
      (null, r'\outside\project', 'inside the project'),
      (null, 'has\nnewline', 'inside the project'),
      (null, 'has\ttab', 'inside the project'),
      (null, 'has\rreturn', 'inside the project'),
      (null, 'has\x1bescape', 'inside the project'),
      (null, 'has\x7fdelete', 'inside the project'),
      (null, '-hidden', 'inside the project'),
    ]) {
      test('rejects $message', () async {
        if (contents != null) {
          File(p.join(project, '.mcp.json')).writeAsStringSync(contents);
        }
        expect(
          () => setup().configureProject(project, bundle: bundle),
          throwsA(predicate((e) => e.toString().contains(message))),
        );
      });
    }
  });

  group('command line', () {
    late List<String> errors;
    late WayfinderCli cli;
    setUp(() {
      errors = [];
      cli = WayfinderCli(
        out: output.add,
        err: errors.add,
        knowledge: () => throw StateError('Setup must not open retrieval.'),
        agentSetup: (out) => AgentSetup(
          out: out,
          home: home,
          skillsSource: source,
          run: (executable, arguments) async =>
              throw const ProcessException('claude', [], 'not found'),
        ),
      );
    });

    test('installs agent skills and configures a project', () async {
      expect(await cli.run(['skills', 'install', '--agent=agents']), 0);
      expect(File(skill('.agents', 'alpha')).existsSync(), isTrue);
      final project = await Directory(p.join(root.path, 'p')).create();
      expect(await cli.run(['setup', project.path]), 0);
      expect(File(p.join(project.path, '.mcp.json')).existsSync(), isTrue);
      expect(errors, isEmpty);
    });

    test('session setup is opt-in and does not start retrieval', () async {
      final project = await Directory(p.join(root.path, 'p')).create();
      expect(await cli.run(['setup', project.path, '--session-hooks']), 0);
      expect(
        File(p.join(project.path, '.codex', 'hooks.json')).existsSync(),
        isTrue,
      );
      expect(File(p.join(project.path, 'AGENTS.md')).existsSync(), isTrue);
      expect(
        Directory(p.join(project.path, '.githooks')).existsSync(),
        isFalse,
      );
      expect(errors, isEmpty);
    });

    for (final args in [
      ['skills'],
      ['skills', 'install', 'extra'],
      ['skills', 'install', '--agent=cursor'],
      ['setup', 'a', 'b'],
    ]) {
      test('rejects invalid usage $args', () async {
        expect(await cli.run(args), 2);
        expect(errors, isNotEmpty);
      });
    }

    test('prints help for the new commands', () async {
      expect(await cli.run(['skills', '--help']), 0);
      expect(await cli.run(['setup', '--help']), 0);
      expect(
        output.join('\n'),
        allOf(contains('--agent'), contains('--bundle')),
      );
    });
  });
}
