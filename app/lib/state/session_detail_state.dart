import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connection_state.dart';
import 'session_control_stream.dart';
import 'timeline_state.dart';

/// The session's goal (`goal` projection of dsh-goal), when one is set.
class SessionGoal {
  const SessionGoal({
    required this.objective,
    required this.phase,
    this.blockedReason,
    this.roundsStarted = 0,
    this.maxRounds,
  });

  /// Reads the projection value; null for `null` or an unknown shape.
  static SessionGoal? fromJson(Object? json) {
    if (json is! Map) return null;
    final goal = json['goal'];
    if (goal is! Map) return null;
    final objective = goal['objective'];
    if (objective is! String) return null;
    final blocked = goal['blockedReason'];
    final rounds = json['roundsStarted'];
    final max = goal['maxGoalRounds'];
    return SessionGoal(
      objective: objective,
      phase: goal['phase'] is String ? goal['phase'] as String : 'active',
      blockedReason: blocked is Map && blocked['message'] is String ? blocked['message'] as String : null,
      roundsStarted: rounds is num ? rounds.toInt() : 0,
      maxRounds: max is num ? max.toInt() : null,
    );
  }

  final String objective;

  /// `active`, `paused`, `blocked`, `complete`.
  final String phase;
  final String? blockedReason;
  final int roundsStarted;
  final int? maxRounds;
}

/// Session-level panels and continuation eligibility from DSH projections.
class SessionPanels {
  const SessionPanels({
    this.goal,
    this.planActive = false,
    this.planPending = false,
    this.todos,
    this.conversationContinuation,
    this.teamEnabled,
    this.agentPreset,
    this.agentPresetSelectable = false,
    this.timeline,
  });

  static const empty = SessionPanels();

  factory SessionPanels.fromProjections(Map<String, Object?> values) {
    final plan = values['plan'];
    final todos = values['todos'];
    final projections = SessionProjections(-1, values);
    return SessionPanels(
      agentPreset: projections.agentPreset,
      // The summary's blank flag clears when the prompt is accepted, before
      // the first turn/start changes these two projections together.
      agentPresetSelectable: values['agentPresetSelectable'] == true && projections.blank == false,
      teamEnabled: switch (values['agentTeam']) {
        {'enabled': final bool enabled} => enabled,
        _ => null,
      },
      goal: SessionGoal.fromJson(values['goal']),
      planActive: plan is Map && plan['active'] == true,
      planPending: plan is Map && plan['pending'] == true,
      todos: todos is List ? todos.map(TodoItem.fromJson).toList(growable: false) : null,
      conversationContinuation: projections.conversationContinuation,
      timeline: TimelineView.fromJson(values['timeline']),
    );
  }

  final SessionGoal? goal;
  final bool planActive;
  final bool planPending;

  /// Null when the projection has no todo list (the chat log may still).
  final List<TodoItem>? todos;

  /// Failed turn/end that the Host currently permits an empty prompt to retry.
  final int? conversationContinuation;
  final bool? teamEnabled;
  final String? agentPreset;
  final bool agentPresetSelectable;

  /// DSH 0.3's Timeline view; null when the plugin is off or the host is older.
  final TimelineView? timeline;
}

/// Live [SessionPanels]: seeded from `session/projections`, then kept current
/// by `session/control` frames for its keys.
class SessionPanelsController extends Notifier<SessionPanels> {
  SessionPanelsController(this.sessionId);

  final String sessionId;
  Map<String, Object?> _values = const {};

  /// Seq each key was last set at: an older seed or frame never overwrites it.
  final Map<String, int> _keySeq = {};

  bool _selectingPreset = false;

  Future<void> selectPreset(DshClient client, String id) async {
    if (_selectingPreset || !state.agentPresetSelectable || state.agentPreset == id) return;
    if (!identical(ref.read(activeConnectionProvider).value?.client, client)) return;
    final owner = ref;
    _selectingPreset = true;
    try {
      await client.selectAgentPreset(sessionId, id);
      // The authoritative id (including changes made elsewhere) comes from session/control.
    } finally {
      if (owner.mounted) _selectingPreset = false;
    }
  }

  int _seedTicket = 0;
  bool _hasControlCut = false;

  static const _actions = {'conversationContinuation', 'agentPresetSelectable'};
  static const _keys = {
    'goal',
    'plan',
    'todos',
    'timeline',
    'agentTeam',
    'agentPreset',
    'sessionListMetadata',
    ..._actions,
  };

  @override
  SessionPanels build() {
    final conn = ref.watch(activeConnectionProvider).value;
    _values = const {};
    _keySeq.clear();
    _selectingPreset = false;
    _hasControlCut = false;
    if (conn == null) return SessionPanels.empty;
    final hub = ref.watch(sessionControlHubProvider(conn.client));
    final owner = ref;
    final cancel = hub.subscribe(
      sessionId,
      (update) => _onControl(update, hub),
      onReset: () {
        if (!owner.mounted) return;
        _values = {..._values}..removeWhere((key, _) => _actions.contains(key));
        final resetScope = hub.resetScope;
        // Reconciliation can run inside build. Retire the private action value
        // now, then publish current values only if this cut still owns the reset.
        scheduleMicrotask(() {
          if (owner.mounted && identical(resetScope, hub.resetScope)) {
            state = SessionPanels.fromProjections(_values);
          }
        });
      },
    );
    ref.onDispose(cancel);
    if (!hub.hasResidentBaseline(sessionId)) unawaited(_seed(hub));
    return SessionPanels.empty;
  }

  Future<void> _seed(SessionControlHub hub) async {
    // Notifier.ref changes when dependencies rebuild; this read belongs to this build.
    final r = ref;
    final client = hub.client;
    final ticket = ++_seedTicket;
    final readyGeneration = client.mux.lastReadyGenerationNumber;
    try {
      final pending = hub.projections(sessionId);
      final resetScope = hub.resetScope;
      final projections = await pending;
      if (!r.mounted ||
          ticket != _seedTicket ||
          client.mux.lastReadyGenerationNumber != readyGeneration ||
          projections == null) {
        return;
      }
      _merge(
        projections,
        acceptActions: identical(resetScope, hub.resetScope) && client.mux.state == DshConnectionState.connected,
      );
    } catch (_) {
      // Quiet: the control stream fills it in.
    }
  }

  void _onControl(SessionControlUpdate update, SessionControlHub hub) {
    if (!ref.mounted) return;
    switch (update) {
      case SessionControlBaseline(:final projections):
        if (_hasControlCut) ++_seedTicket;
        _hasControlCut = true;
        final mine = projections[sessionId];
        if (mine != null) {
          _replace(mine, acceptActions: hub.client.mux.state == DshConnectionState.connected);
        } else {
          // A baseline lists resident sessions. Keep a cold session's cache
          // while querying its current projections under the new cut.
          _keySeq.clear();
          _clearActions();
          unawaited(_seed(hub));
        }
      case SessionControlProjection(:final sessionId, :final key, :final value, :final seq)
          when sessionId == this.sessionId && _keys.contains(key):
        if (_actions.contains(key) && hub.client.mux.state != DshConnectionState.connected) return;
        if (seq <= (_keySeq[key] ?? -1)) return;
        _keySeq[key] = seq;
        _values = {..._values, key: value};
        state = SessionPanels.fromProjections(_values);
      default:
        break;
    }
  }

  void _clearActions() {
    if (!_actions.any(_values.containsKey)) return;
    _values = {..._values}..removeWhere((key, _) => _actions.contains(key));
    state = SessionPanels.fromProjections(_values);
  }

  void _replace(SessionProjections projections, {required bool acceptActions}) {
    for (final key in _keys) {
      _keySeq[key] = projections.asOfSeq;
    }
    _values = {
      for (final key in _keys)
        if (projections.values.containsKey(key) && (!_actions.contains(key) || acceptActions))
          key: projections.values[key],
    };
    state = SessionPanels.fromProjections(_values);
  }

  /// A seed: only keys no newer frame has set yet.
  void _merge(SessionProjections projections, {required bool acceptActions}) {
    final values = {..._values};
    for (final key in _keys) {
      if (_actions.contains(key) && !acceptActions) continue;
      final seen = _keySeq[key];
      if (seen != null && projections.asOfSeq <= seen) continue;
      _keySeq[key] = projections.asOfSeq;
      if (projections.values.containsKey(key)) {
        values[key] = projections.values[key];
      } else {
        values.remove(key);
      }
    }
    _values = values;
    state = SessionPanels.fromProjections(_values);
  }
}

final sessionPanelsProvider = NotifierProvider.autoDispose.family<SessionPanelsController, SessionPanels, String>(
  SessionPanelsController.new,
);
