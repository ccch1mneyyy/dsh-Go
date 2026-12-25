// The agents the active Host was last seen to have, kept on the phone. The
// places that only name them (the drawer's engine bar) read this instead of
// asking the Host: asking detects every agent again, and detecting an ACP
// agent starts it.

import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'hosts_state.dart';

/// The ACP wrapper id that agent-host exposes for DSH when running without a bridge.
const acpDshBackendId = 'acp:dsh';

/// Whether the active host offers native DSH web (local/SSH/relay, or a computer
/// whose active connection includes DSH). Falls back to true while disconnected.
bool hostHasNativeDsh({required bool? connectionHasDsh}) => connectionHasDsh ?? true;

/// One engine capsule in the switcher (DSH or an installed external agent).
@immutable
class AgentEngineOption {
  const AgentEngineOption({
    required this.backendId,
    required this.iconId,
    required this.label,
    this.signInMissing = false,
  });

  /// Passed to `agentBackendChoiceProvider.notifier.select`; null is native DSH.
  final String? backendId;

  /// Passed to `AgentGlyph` / `AgentMark` (`'dsh'`, `'claude'`, `'acp:agy'`, ...).
  final String iconId;
  final String label;
  final bool signInMissing;

  @override
  bool operator ==(Object other) =>
      other is AgentEngineOption &&
      other.backendId == backendId &&
      other.iconId == iconId &&
      other.label == label &&
      other.signInMissing == signInMissing;

  @override
  int get hashCode => Object.hash(backendId, iconId, label, signInMissing);
}

/// Converts settled, available backends into [KnownAgent] entries.
List<KnownAgent> knownAgentsFromBackends(Iterable<AgentBackendInfo> backends) => [
  for (final b in backends)
    if (b.installed && b.isReady) KnownAgent(id: b.id, label: b.label, signInMissing: b.signInMissing),
];

/// Builds the deduplicated switcher list: one DSH entry plus each non-DSH known agent.
///
/// When native DSH web is present (`hasNativeDsh`), `acp:dsh` is omitted so DSH never
/// appears twice. When native DSH is unavailable on a computer and `acp:dsh` is
/// installed, the single DSH entry targets `acp:dsh` directly.
List<AgentEngineOption> resolveAgentEngineOptions({
  required List<KnownAgent> known,
  required String dshLabel,
  required bool hasNativeDsh,
}) {
  if (known.isEmpty) return const [];
  KnownAgent? acpDsh;
  final others = <KnownAgent>[];
  for (final agent in known) {
    if (agent.id == acpDshBackendId) {
      acpDsh ??= agent;
    } else {
      others.add(agent);
    }
  }
  if (others.isEmpty && (hasNativeDsh || acpDsh == null)) return const [];
  return [
    if (!hasNativeDsh && acpDsh != null)
      AgentEngineOption(
        backendId: acpDsh.id,
        iconId: acpDsh.id,
        label: dshLabel,
        signInMissing: acpDsh.signInMissing,
      )
    else
      AgentEngineOption(backendId: null, iconId: 'dsh', label: dshLabel),
    for (final agent in others)
      AgentEngineOption(
        backendId: agent.id,
        iconId: agent.id,
        label: agent.label,
        signInMissing: agent.signInMissing,
      ),
  ];
}

@immutable
class KnownAgent {
  const KnownAgent({required this.id, required this.label, this.signInMissing = false});

  final String id;
  final String label;
  final bool signInMissing;

  @override
  bool operator ==(Object other) =>
      other is KnownAgent && other.id == id && other.label == label && other.signInMissing == signInMissing;

  @override
  int get hashCode => Object.hash(id, label, signInMissing);
}

/// The last confirmed available agents of the active Host. The detection
/// detail snapshot also contains provisional rows and locally synthesized
/// errors; it is not itself a record of installed agents.
class KnownAgents extends Notifier<List<KnownAgent>> {
  late HostRef _host;
  final _records = <HostRef, List<KnownAgent>>{};
  final _stored = <HostRef>{};
  var _epoch = 0;
  var _fullRevision = 0;
  var _restoring = false;
  Future<void> _ready = Future.value();
  Future<void> _writes = Future.value();

  static String _key(HostRef host) => 'agent_known.${host.kind.name}.${host.id}';

  @override
  List<KnownAgent> build() {
    final host = _host = ref.watch(activeHostProvider);
    final epoch = ++_epoch;
    if (_records[host] case final cached?) {
      _restoring = false;
      _ready = Future.value();
      return cached;
    }
    _restoring = true;
    _ready = _restore(host, epoch);
    return const [];
  }

  Future<void> get ready => _ready;

  Future<void> _restore(HostRef host, int epoch) async {
    try {
      final stored = (await SharedPreferences.getInstance()).getString(_key(host));
      // In particular, a newer confirmed empty set is still a record.
      if (stored == null ||
          !ref.mounted ||
          _epoch != epoch ||
          ref.read(activeHostProvider) != host ||
          _records.containsKey(host)) {
        return;
      }
      final restored = List<KnownAgent>.unmodifiable([
        for (final row in jsonDecode(stored) as List)
          KnownAgent(
            id: (row as Map)['id'] as String,
            label: row['label'] as String,
            signInMissing: row['signInMissing'] == true,
          ),
      ]);
      _records[host] = restored;
      _stored.add(host);
      state = restored;
    } catch (_) {
      // No usable remembered record.
    } finally {
      if (_epoch == epoch) _restoring = false;
    }
  }

  /// Compatibility with an older installation that only saved the detection
  /// summary. A cached summary never replaces a known record (even empty).
  void seedCached(List<AgentBackendInfo> backends) {
    if (_records.containsKey(_host)) return;
    final cached = List<KnownAgent>.unmodifiable(knownAgentsFromBackends(backends));
    _records[_host] = cached;
    state = cached;
  }

  /// One complete Host catalog. Checking is an observation of uncertainty,
  /// not evidence that a previously confirmed agent has disappeared.
  void keep(List<AgentBackendInfo> backends) {
    _fullRevision++;
    final previous = {for (final agent in state) agent.id: agent};
    _commit([
      for (final b in backends)
        if (b.isChecking) ...[
          if (previous[b.id] case final agent?) agent,
        ] else if (b.installed && b.isReady)
          KnownAgent(id: b.id, label: b.label, signInMissing: b.signInMissing),
    ]);
  }

  /// A successful individual probe or manual update only observes that row.
  /// Do not re-interpret other rows (which may contain provisional or locally
  /// synthesized errors). Catalog order is presentation metadata, not proof.
  void keepOne(AgentBackendInfo backend, {Iterable<String> order = const []}) {
    if (backend.isChecking) return;
    if (_restoring) {
      final epoch = _epoch;
      final host = _host;
      final fullRevision = _fullRevision;
      final ids = order.toList();
      unawaited(
        _ready.then((_) {
          if (ref.mounted && _epoch == epoch && ref.read(activeHostProvider) == host && _fullRevision == fullRevision) {
            keepOne(backend, order: ids);
          }
        }),
      );
      return;
    }
    final next = {for (final agent in state) agent.id: agent};
    if (backend.installed && backend.isReady) {
      next[backend.id] = KnownAgent(id: backend.id, label: backend.label, signInMissing: backend.signInMissing);
    } else {
      next.remove(backend.id);
    }
    // An incomplete detail snapshot must not reorder unrelated agents.
    final ids = order.toSet();
    _commit(
      next.keys.every(ids.contains)
          ? [
              for (final id in ids)
                if (next[id] case final agent?) agent,
            ]
          : next.values.toList(),
    );
  }

  void _commit(List<KnownAgent> agents) {
    final host = _host;
    final changed = !listEquals(agents, state);
    final next = !changed && _records.containsKey(host) ? _records[host]! : List<KnownAgent>.unmodifiable(agents);
    _records[host] = next;
    if (changed) state = next;
    if (!changed && _stored.contains(host)) return;
    _stored.add(host);
    // Serialize asynchronous writes so a late preference write cannot
    // overwrite a newer observation, including when revisiting a Host.
    _writes = _writes.then((_) async {
      try {
        final ok = await (await SharedPreferences.getInstance()).setString(
          _key(host),
          jsonEncode([
            for (final a in next) {'id': a.id, 'label': a.label, if (a.signInMissing) 'signInMissing': true},
          ]),
        );
        if (!ok && identical(_records[host], next)) _stored.remove(host);
      } catch (_) {
        if (identical(_records[host], next)) _stored.remove(host);
      }
    });
  }
}

final knownAgentsProvider = NotifierProvider<KnownAgents, List<KnownAgent>>(KnownAgents.new);
