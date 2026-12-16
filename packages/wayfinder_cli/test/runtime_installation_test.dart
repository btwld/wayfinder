@TestOn('posix')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:wayfinder_cli/src/runtime_installation.dart';

void main() {
  test('keeps activation order across releases and a downgrade', () async {
    final temporary = Directory.systemTemp.createTempSync('wayfinder-history-');
    addTearDown(() => temporary.deleteSync(recursive: true));
    final root = temporary.resolveSymbolicLinksSync();
    final runtimes = Directory(p.join(root, 'runtime'))..createSync();
    final commands = Directory(p.join(root, 'commands'))..createSync();
    final messages = <String>[];
    final installation = RuntimeInstallation(runtimes.path, out: messages.add);

    Future<String> install(String version) async {
      final stage = runtimes.createTempSync('.install.');
      final bundle = Directory(p.join(stage.path, 'bundle'))..createSync();
      final files = {
        'bin/wayfinder': version,
        'install/runtime-protocol': '1\n',
      };
      final sums = StringBuffer();
      for (final MapEntry(:key, :value) in files.entries) {
        final file = File(p.joinAll([bundle.path, ...key.split('/')]));
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(value);
        sums.writeln('${sha256.convert(utf8.encode(value))}  $key');
      }
      File(p.join(bundle.path, 'SHA256SUMS')).writeAsStringSync('$sums');
      final executable = await installation.activate(
        bundle: bundle.path,
        id: '$version-${p.basename(stage.path)}',
        commandDirectory: commands.path,
        installed: (_, _) async {},
      );
      stage.deleteSync();
      return executable;
    }

    final first = await install('1.0.0');
    final second = await install('2.0.0');
    final third = await install('3.0.0');
    expect(File(first).existsSync(), isFalse);
    expect(File(second).existsSync(), isTrue);
    expect(File(third).existsSync(), isTrue);
    final rolledBack = await install('1.0.0');
    expect(Link(p.join(commands.path, 'wayfinder')).targetSync(), rolledBack);
    expect(File(rolledBack).existsSync(), isTrue);
    expect(File(third).existsSync(), isTrue);
    expect(File(second).existsSync(), isFalse);
    await installation.cleanup(dryRun: true);
    expect(messages.join('\n'), contains('Estimated reclaimable bytes: 0.'));
  });
}
