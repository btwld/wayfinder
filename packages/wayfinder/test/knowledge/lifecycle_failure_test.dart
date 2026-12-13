import 'dart:async';
import 'package:test/test.dart';
import 'package:wayfinder/knowledge.dart';

import 'reader_test.dart' show fixture;

void main() {
  test(
    'failed capture after close reports authoritative closed state',
    () async {
      final capture = Completer<KnowledgeCapture>();
      final project = _ControlledProject(() => capture.future);
      final refresh = project.refresh();
      final assertion = expectLater(
        refresh,
        throwsA(
          isA<KnowledgeFailure>().having(
            (e) => e.code,
            'code',
            KnowledgeFailureCode.closed,
          ),
        ),
      );
      final closing = project.close();
      capture.completeError(StateError('source failed later'));
      await assertion;
      await closing;
    },
  );
  test(
    'failed capture after revoke reports authoritative denied state',
    () async {
      final capture = Completer<KnowledgeCapture>();
      final project = _ControlledProject(() => capture.future);
      final refresh = project.refresh();
      final assertion = expectLater(
        refresh,
        throwsA(
          isA<KnowledgeFailure>().having(
            (e) => e.code,
            'code',
            KnowledgeFailureCode.denied,
          ),
        ),
      );
      project.revoke();
      capture.completeError(StateError('source failed later'));
      await assertion;
      await project.close();
    },
  );
  test(
    'capture failure while open preserves the original error and permits retry',
    () async {
      final capture = Completer<KnowledgeCapture>();
      var attempts = 0;
      final project = _ControlledProject(
        () =>
            ++attempts == 1 ? capture.future : Future.value(fixture('retried')),
      );
      final failure = StateError('source failure');
      final assertion = expectLater(project.refresh(), throwsA(same(failure)));
      capture.completeError(failure);
      await assertion;
      final lease = await project.refresh();
      expect(attempts, 2);
      expect((await lease.read(lease.files.first.handle)).text, 'retried');
      await project.close();
    },
  );
}

final class _ControlledProject extends CapturedKnowledgeProject {
  _ControlledProject(Future<KnowledgeCapture> Function() capture)
    : super('test', capture: capture);
}
