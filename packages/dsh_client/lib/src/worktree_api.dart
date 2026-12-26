/// The optional Forge bundle exposes the checkout separately from forgePanel
/// since DSH 0.3.0-rc.4. A request is for the next turn, not a local Git edit.
library;

import 'json.dart';
import 'session_api.dart';

class WorktreeSnapshot {
  WorktreeSnapshot.fromJson(Object? value)
    : _checkout = asMapOrEmpty(asMap(value)?['checkout']),
      _tree = asMapOrEmpty(asMap(value)?['worktree']),
      directory = asString(asMap(value)?['directory']) ?? '';

  final JsonMap _checkout;
  final JsonMap _tree;
  final String directory;

  String? get blocker => asString(_tree['blocker']);
  bool get inspecting => _tree['editable'] == true && _checkout['state'] == 'pending' && !active;
  bool get editable => _tree['editable'] == true && _checkout['state'] == 'ready' && blocker == null;
  String? get currentBranch => asString(asMap(_checkout['checkout'])?['branch']);
  String? get commit => asString(asMap(_checkout['checkout'])?['commit']);
  String? get namePrefix => asString(_tree['namePrefix']);
  // RC1 retains the original request as provenance after creating the checkout.
  bool get requested => _tree['request'] is Map && _tree['created'] == null;
  String? get base => asString(asMap(_tree['request'])?['from']);
  String? get name => asString(asMap(_tree['request'])?['name']);
  String? get path => asString(asMap(_tree['created'])?['path']);
  String? get branch =>
      asString(asMap(_tree['created'])?['branch']) ?? asString(asMap(_tree['creation'])?['branch']) ?? name;
  bool get creating => _tree['creation'] is Map;
  bool get canStop => asMap(_tree['creation'])?['held'] == true;
  bool get waiting => _tree['waiting'] == 'creation';
  bool get fetchFailed => asMap(_tree['failure'])?['phase'] == 'fetch';
  bool get nameTaken => asMap(_tree['failure'])?['exists'] == true;
  String? get failure => asString(asMap(_tree['failure'])?['message']) ?? asString(_checkout['message']);
  bool get missing => _tree['missing'] is Map;
  bool get restoring => _tree['restoration'] is Map;
  bool get active => requested || creating || waiting || missing || restoring;
}

/// A base is sent as a full Git ref. Two remotes may have identically named branches.
typedef WorktreeBase = ({String ref, String name});
typedef WorktreeCleanup = ({int revision, String status});

extension WorktreeApi on DshClient {
  Future<WorktreeSnapshot?> revisitWorktree(String sessionId) async {
    final state = await rpc.call('worktreeUi/revisit', {'sessionId': sessionId});
    return state == null ? null : WorktreeSnapshot.fromJson(state);
  }

  Future<List<WorktreeBase>> worktreeBases(String sessionId, {String query = ''}) async {
    final data = asMapOrEmpty(await rpc.call('worktreeUi/worktreeBases', {'sessionId': sessionId, 'query': query}));
    final rows = <String, WorktreeBase>{};
    void add(Object? entry) {
      final row = asMap(entry);
      final ref = asString(row?['ref']);
      final name = asString(row?['name']);
      if (ref == null || name == null) return;
      rows[ref] = (ref: ref, name: name);
    }

    add(data['current']);
    for (final field in ['defaults', 'local']) {
      for (final entry in asListOrEmpty(data[field])) {
        add(entry);
      }
    }
    for (final remote in asListOrEmpty(data['remotes']).map(asMapOrEmpty)) {
      for (final entry in asListOrEmpty(remote['branches'])) {
        add(entry);
      }
    }
    return rows.values.toList(growable: false);
  }

  // Null is required on the wire for HEAD and for a Host-generated name.
  Future<void> requestWorktree(String sessionId, {String? from, String? name}) async {
    await rpc.call('worktreeUi/requestWorktree', {'sessionId': sessionId, 'from': from, 'name': name});
  }

  Future<void> cancelWorktree(String sessionId) async {
    await rpc.call('worktreeUi/cancelWorktree', {'sessionId': sessionId});
  }

  Future<void> stopWorktreeCreation(String sessionId) async {
    await rpc.call('worktreeUi/stopCreation', {'sessionId': sessionId});
  }

  Future<void> retryWorktree(String sessionId, {bool fetch = true}) async {
    await rpc.call('worktreeUi/retryWorktree', {'sessionId': sessionId, 'fetch': fetch});
  }

  Future<void> restoreWorktree(String sessionId) async {
    await rpc.call('worktreeUi/restoreWorktree', {'sessionId': sessionId});
  }

  Future<void> continueInProject(String sessionId) async {
    await rpc.call('worktreeUi/continueInProject', {'sessionId': sessionId});
  }

  /// Null reads the archive result. A concrete revision waits only for that cleanup.
  Future<WorktreeCleanup?> worktreeCleanup(String sessionId, {int? revision}) async {
    final data = asMap(await rpc.call('worktreeUi/worktreeCleanup', {'sessionId': sessionId, 'revision': revision}));
    final version = asInt(data?['revision']);
    final status = asString(data?['status']);
    return version == null || status == null ? null : (revision: version, status: status);
  }
}
