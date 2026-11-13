import 'dart:async';
import 'dart:io';

import 'package:maprisma_mail_core/maprisma_mail_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  final fake = '${Directory.current.path}/test/support/fake_backend.py';
  setUp(() => tmp = Directory.systemTemp.createTempSync('mail-supervisor-'));
  tearDown(() => tmp.deleteSync(recursive: true));

  BackendSupervisor make({Map<String, String> env = const {}}) => BackendSupervisor(
        executable: fake,
        environment: {'FAKE_STARTS': '${tmp.path}/starts', ...env},
        restartDelays: const [Duration(milliseconds: 50), Duration(milliseconds: 100)],
      );

  Future<BackendState> until(BackendSupervisor s, bool Function(BackendState) ok) async {
    if (ok(s.state)) return s.state;
    return s.states.firstWhere(ok).timeout(const Duration(seconds: 10));
  }

  List<String> starts() => File('${tmp.path}/starts').existsSync() ? File('${tmp.path}/starts').readAsLinesSync() : [];

  test('starts, checks the handshake and answers calls', () async {
    final s = make();
    final state = await s.start();
    expect(state.phase, BackendPhase.ready);
    expect(state.version, '0.11.0');
    expect(await s.call('echo', {'a': 1}), {'a': 1});
    await s.stop();
    expect(s.state.phase, BackendPhase.stopped);
  });

  test('restarts after a crash and is usable again; stderr only goes to the log', () async {
    final s = make();
    await s.start();
    final first = s.pid;
    await expectLater(s.call('crash'), throwsA(isA<RpcError>()));
    await until(s, (st) => st.phase == BackendPhase.restarting);
    final again = await until(s, (st) => st.ready);
    expect(again.restarts, 1);
    expect(s.pid, isNot(first));
    expect(starts(), hasLength(2));
    expect(await s.call('echo', {'b': 2}), {'b': 2});
    expect(s.log, contains('fake backend starting'));
    await s.stop();
  });

  test('a call during the restart waits for the new process', () async {
    final s = make();
    await s.start();
    unawaited(s.call('crash').catchError((_) => null));
    await until(s, (st) => !st.ready);
    expect(await s.call('echo', {'c': 3}), {'c': 3});
    await s.stop();
  });

  test('a backend speaking another API is refused and not restarted', () async {
    final s = make(env: {'FAKE_API': '6'});
    final state = await s.start();
    expect(state.phase, BackendPhase.failed);
    expect(state.reason, 'backend_api_mismatch');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(starts(), hasLength(1));
    await expectLater(s.call('echo'), throwsA(isA<RpcError>()));
  });

  test('a missing backend fails at once', () async {
    final s = BackendSupervisor(executable: '${tmp.path}/nothing');
    expect((await s.start()).reason, 'backend_missing');
  });

  test('a backend that keeps dying gives up after a bounded number of tries', () async {
    final s = make(env: {'FAKE_DIE_AT_START': '1'});
    unawaited(s.start());
    final state = await until(s, (st) => st.phase == BackendPhase.failed);
    expect(state.reason, isNotEmpty);
    expect(starts().length, inInclusiveRange(2, 6));
  });

  test('a chunked reply comes through the real pipe', () async {
    final s = make();
    await s.start();
    final big = await s.call('big') as Map;
    expect(big['text'], '合成 📨' * 40000);
    await s.stop();
  });

  test('a broken protocol stream with a live process: that backend goes and a new one starts', () async {
    final s = make();
    await s.start();
    final first = s.pid;
    await expectLater(s.call('garble', const {}, const Duration(seconds: 5)), throwsA(isA<RpcError>()));
    final again = await until(s, (st) => st.ready && s.pid != first);
    expect(again.restarts, 1);
    expect(starts(), hasLength(2));
    expect(await s.call('echo', {'d': 4}), {'d': 4});
    await s.stop();
  });

  test('stderr without newlines stays within the log limit', () async {
    final s = BackendSupervisor(executable: fake, environment: {'FAKE_STARTS': '${tmp.path}/starts'}, logLimit: 4096);
    await s.start();
    expect(await s.call('noisy', {'bytes': 1 << 20}), {'ok': true});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    // The unfinished line is held as its bounded tail while it comes in, never whole.
    expect(s.log.last, 'x' * 4096);
    expect(s.log.every((line) => line.length <= 4096), isTrue);
    await s.stop();
  });

  test('handshake verdicts', () {
    expect(handshakeProblem({'name': 'omamail', 'protocol': 1, 'apiVersion': 7}), isNull);
    expect(handshakeProblem({'name': 'omamail', 'protocol': 2, 'apiVersion': 7}), 'backend_protocol_mismatch');
    expect(handshakeProblem({'name': 'other', 'protocol': 1, 'apiVersion': 7}), 'backend_not_omamail');
    expect(handshakeProblem(null), 'backend_handshake_invalid');
  });
}
