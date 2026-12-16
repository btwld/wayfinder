import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:wayfinder_cli/src/cli.dart';
import 'package:wayfinder_cli/src/runtime_installation.dart';

Future<void> main(List<String> arguments) async {
  RandomAccessFile? lease;
  try {
    lease = RuntimeInstallation.holdRunningRuntime();
    if (arguments.firstOrNull == '--activate-runtime') {
      await _activate(arguments.skip(1).toList());
    } else if (arguments.firstOrNull == '--runtime-recovery') {
      await WayfinderCli(
        notices: false,
      ).runtimeRecovery(arguments.elementAtOrNull(1));
    } else {
      exitCode = await WayfinderCli().run(arguments);
    }
  } on Exception catch (error) {
    stderr.writeln('wayfinder: $error');
    exitCode = 2;
  } finally {
    lease?.closeSync();
  }
}

// Private handoff from install.sh and install.ps1 after archive verification.
Future<void> _activate(List<String> arguments) async {
  final [runtime, stage, id, skills, ...commands] = arguments;
  final root = installerDirectory(runtime);
  await RuntimeInstallation(
    root,
    executable: Platform.resolvedExecutable,
    out: stdout.writeln,
  ).activate(
    bundle: p.join(root, stage, 'bundle'),
    id: id,
    commandDirectory: commands.isEmpty
        ? null
        : installerDirectory(commands.single),
    reuseCurrent: Platform.environment['WAYFINDER_UPDATE_REUSE'] == '1',
    installed: (executable, managed) async {
      Future<int> run(List<String> args) async => (await Process.start(
        executable,
        args,
        mode: ProcessStartMode.inheritStdio,
        environment: const {'WAYFINDER_NO_UPDATE_CHECK': '1'},
      )).exitCode;
      if (skills != 'none' &&
          Directory(
            p.join(p.dirname(p.dirname(executable)), 'skills'),
          ).existsSync() &&
          await run(['skills', 'install', '--agent=$skills']) != 0) {
        stderr.writeln(
          'Skills were not installed. Run wayfinder skills install.',
        );
      }
      final selected = Platform.environment['WAYFINDER_UPDATE_BUNDLE'];
      final bundle = selected == null || selected.isEmpty ? null : selected;
      if (managed) {
        if (await run(['--runtime-recovery', ?bundle]) != 0) {
          stderr.writeln(
            'Project inspection failed. Run wayfinder status <bundle>.',
          );
        }
      } else if (bundle != null) {
        stdout.writeln(
          'Check this bundle with the installed release if it supports status. '
          'To rebuild its saved index, run wayfinder index "$bundle".',
        );
      }
    },
  );
}
