import 'package:dsh_app/state/agent_known_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const raw = KnownAgent(id: 'dsh', label: 'DSH', signInMissing: true);
  const acp = KnownAgent(id: 'acp:dsh', label: 'dsh');
  const claude = KnownAgent(id: 'acp:claude', label: 'Claude');
  const sameLabel = KnownAgent(id: 'custom:other', label: 'DSH');
  List<AgentEngineOption> options(bool native, List<KnownAgent> agents) =>
      resolveAgentEngineOptions(known: agents, hasNativeDsh: native, dshLabel: 'DSH');

  test('native web replaces both advertised aliases without swallowing another identically labeled backend', () {
    final out = options(true, [raw, sameLabel, acp, claude]);
    expect(out.map((o) => o.backendId), [null, sameLabel.id, claude.id]);
    expect(out.first.signInMissing, isFalse);
    expect(options(true, [raw, acp]), isEmpty, reason: 'no switcher when native DSH is the only option');
  });
  test('an agents-only host keeps the exact usable backend ID and its own sign-in flag', () {
    for (final permuted in [
      [raw, acp],
      [acp, raw],
      [raw, acp, raw],
    ]) {
      final out = options(false, permuted);
      expect(out.map((o) => o.backendId), [acp.id]);
      expect(out.single.signInMissing, isFalse);
    }
    final lone = options(false, [raw]).single;
    expect(lone.backendId, 'dsh', reason: 'null would open native DSH instead');
    expect(lone.signInMissing, isTrue);
    expect(options(false, [acp]).single.backendId, acp.id);
  });
  test('an old raw selection is not silently rerouted and can explicitly switch back to native', () {
    final out = resolveAgentEngineOptions(
      known: [raw, acp],
      hasNativeDsh: true,
      dshLabel: 'DSH',
      selectedBackend: raw.id,
    );
    expect(out.map((o) => o.backendId), [null]);
  });
  test('an unrelated agent is not a hidden alias, including DSH Desktop', () {
    const desktop = KnownAgent(id: 'dsh-desktop', label: 'DSH Desktop');
    expect(options(true, [sameLabel, desktop]).map((o) => o.backendId), [null, sameLabel.id, desktop.id]);
    expect(options(true, []), isEmpty);
  });
}
