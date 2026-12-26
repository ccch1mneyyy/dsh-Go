// The official agent-team options row and keyed pane belong to a root
// Session. Opening the pane must not itself change the current Team mode.
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/agents_state.dart';
import '../../state/connection_state.dart';
import '../../state/engine_settings_state.dart';
import '../../state/models_state.dart';
import '../../state/session_control_stream.dart';
import '../../state/sessions_state.dart';
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/list_page_row.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';

final modelTeamModeProvider = Provider.autoDispose.family<bool?, String>((ref, id) {
  if (ref.watch(sessionModelRouteProvider(id)) != null ||
      ref.watch(hostSessionsProvider.select((sessions) => sessions[id]?.isSubagent == true))) {
    return null;
  }
  return ref.watch(teamProvider(id).select((team) => team.value?.enabled));
});

class ModelTeamOption extends ConsumerWidget {
  const ModelTeamOption({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(modelTeamModeProvider(sessionId));
    if (enabled == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    return ListPageRow(
      key: const ValueKey('model-team-option'),
      icon: AppIcons.team,
      title: l10n.botsTeamModeTitle,
      meta: enabled ? l10n.engineFieldOn : l10n.engineFieldOff,
      chevron: true,
      onTap: () {
        final scope = ref.read(modelSelectionScopeProvider);
        showAppSheet<void>(
          context,
          builder: (_) => _TeamPane(id: sessionId, scope: scope),
        );
      },
    );
  }
}

final _paneProjection = FutureProvider.autoDispose.family<SessionProjections?, String>((ref, id) async {
  final client = ref.watch(activeConnectionProvider).value?.client;
  if (client == null || !client.supportsEndpoint('agentTeams/setEnabled')) return null;
  return ref.watch(sessionControlHubProvider(client)).projections(id);
});

class _TeamPane extends ConsumerStatefulWidget {
  const _TeamPane({required this.id, required this.scope});
  final String id;
  final Object scope;

  @override
  ConsumerState<_TeamPane> createState() => _TeamPaneState();
}

class _TeamPaneState extends ConsumerState<_TeamPane> {
  static const _default = FieldRef('agent-team', ['defaultEnabled']);
  bool _pending = false;
  String? _notice;

  bool get _current =>
      mounted &&
      identical(widget.scope, ref.read(modelSelectionScopeProvider)) &&
      widget.id == ref.read(currentSessionProvider) &&
      ref.read(modelTeamModeProvider(widget.id)) != null;

  Future<void> _change(bool enabled) async {
    if (_pending || !_current) return;
    final client = ref.read(activeConnectionProvider).value?.client;
    if (client == null) return;
    final l10n = context.l10n;
    setState(() {
      _pending = true;
      _notice = null;
    });
    var applied = false;
    try {
      // A turn can start while the menu is open. Confirm against the
      // latest persisted selection, never a default from the model catalog.
      final projection = await client.projections(widget.id);
      if (!mounted || !_current) return;
      if (projection == null || !projection.has('modelSelection') || projection.agentTeam?.enabled == null) {
        _notice = l10n.botsTeamModeUnsupported;
        return;
      }
      if (projection.agentTeam?.enabled == enabled) {
        await ref.read(teamProvider(widget.id).notifier).refresh();
        return;
      }
      if (!enabled && projection.lastUsedModel != null) {
        final confirmed = await showAppDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(l10n.botsTeamModeTurnOff),
            content: Text(l10n.botsTeamModeDisableWarning),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l10n.commonCancel)),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(l10n.botsTeamModeTurnOff)),
            ],
          ),
        );
        if (confirmed != true || !_current) return;
      }
      applied = await setTeamMode(client, widget.id, enabled: enabled);
      if (!mounted || !_current) return;
      if (!applied) {
        _notice = l10n.botsTeamModeUnsupported;
        return;
      }
      // Exactly as in the official menu, a failed default write does not
      // undo the session write or resend it.
      final refresh = ref.read(teamProvider(widget.id).notifier).refresh();
      final settings = await ref.read(engineSettingsProvider.future);
      if (!mounted || !_current) return;
      if (settings != null && settings[_default.ns] != null && settings.valueOf(_default) != enabled) {
        final saved = await ref.read(engineSettingsProvider.notifier).edit(settings).set(_default, enabled);
        if (!saved) _notice = l10n.botsTeamModeDefaultFailed;
      }
      await refresh;
    } catch (_) {
      _notice = applied ? l10n.botsTeamModeDefaultFailed : l10n.botsTeamModeFailed;
    } finally {
      if (mounted) setState(() => _pending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final current =
        identical(widget.scope, ref.watch(modelSelectionScopeProvider)) &&
        widget.id == ref.watch(currentSessionProvider);
    final enabled = current ? ref.watch(modelTeamModeProvider(widget.id)) : null;
    final projection = enabled == null ? null : ref.watch(_paneProjection(widget.id));
    final ready = projection?.value?.has('modelSelection') == true && projection?.value?.agentTeam?.enabled != null;
    final unavailable = !ready && projection?.isLoading != true;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetTitleBar(l10n.botsTeamModeTitle),
            if (enabled != null)
              SwitchListTile.adaptive(
                key: const ValueKey('model-team-switch'),
                contentPadding: const EdgeInsets.symmetric(horizontal: kSheetGutter),
                title: Text(l10n.botsTeamModeOn),
                subtitle: Text(l10n.botsTeamModeDetail),
                value: enabled,
                onChanged: _pending || !ready ? null : _change,
              ),
            if (unavailable || _notice != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: kSheetGutter, vertical: 8),
                child: Text(
                  unavailable ? l10n.botsTeamModeUnsupported : _notice!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
