import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/models_state.dart';
import '../../../state/sessions_state.dart';
import '../../../state/worktree_state.dart';
import '../../common/app_sheet.dart';
import '../../common/sheet_title_bar.dart';
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import 'dock_pill.dart';

String _status(BuildContext context, WorktreeSnapshot state) {
  final l = context.l10n;
  if (state.creating || state.restoring) return l.worktreeCreating;
  if (state.missing) return l.worktreeMissing;
  if (state.waiting) return l.worktreeWaiting;
  if (state.requested) return l.worktreePending;
  return l.pluginConfigNameWorktree;
}

Future<void> showWorktreeSheet(BuildContext context, String id) =>
    showAppSheet<void>(context, isScrollControlled: true, builder: (_) => WorktreeSheet(sessionId: id));

class WorktreeDockSlot extends ConsumerWidget {
  const WorktreeDockSlot({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(sessionWorktreeProvider(sessionId)).value;
    if (state == null || (!state.active && !state.editable)) return const DockSlot();
    final color = Theme.of(context).colorScheme.onSurface;
    return DockSlot(
      child: GlassSurface(
        tier: GlassTier.chrome,
        borderRadius: DockMetrics.shape,
        grouped: true,
        onTap: () => showWorktreeSheet(context, sessionId),
        child: DockRow(
          leading: DockGlyph.icon(AppIcons.fork, color: color),
          content: Text(
            [_status(context, state), ?state.branch, if (!state.active) ?state.currentBranch].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DockText.title(context),
          ),
          trailing: DockGlyph.icon(AppIcons.expand, color: color),
        ),
      ),
    );
  }
}

class WorktreeSheet extends ConsumerStatefulWidget {
  const WorktreeSheet({super.key, required this.sessionId});
  final String sessionId;

  @override
  ConsumerState<WorktreeSheet> createState() => _WorktreeSheetState();
}

class _WorktreeSheetState extends ConsumerState<WorktreeSheet> {
  late final _scope = ref.read(modelSelectionScopeProvider);
  String get id => widget.sessionId;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  Future<void> _refresh() async {
    if (!_current || !ref.read(sessionWorktreeProvider(id)).hasValue) return;
    // Revisit only refreshes an existing watch. The stream owns the snapshot.
    try {
      await ref.read(worktreeClientProvider)?.revisitWorktree(id);
    } on DshException {
      if (_current) ref.invalidate(sessionWorktreeProvider(id));
    }
  }

  bool get _current =>
      mounted && identical(_scope, ref.read(modelSelectionScopeProvider)) && ref.read(currentSessionProvider) == id;

  Future<void> _run(Future<void> Function(DshClient) action) async {
    if (_busy || !_current) return;
    final client = ref.read(worktreeClientProvider);
    if (client == null) return;
    final l = context.l10n;
    final route = ModalRoute.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action(client);
      if (mounted && _current && route?.isCurrent == true) Navigator.of(context).pop();
    } catch (e) {
      _error = switch (e) {
        DshRemoteException(code: 'worktreeUi/branch-exists') => l.worktreeNameTaken,
        DshRemoteException(code: 'worktreeUi/invalid-name') => l.worktreeInvalidName,
        DshRemoteException(:final code) => '${l.worktreeFailed} ($code)',
        _ => l.worktreeFailed,
      };
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final current =
        identical(_scope, ref.watch(modelSelectionScopeProvider)) &&
        ref.watch(currentSessionProvider) == id &&
        ref.watch(worktreeClientProvider) != null;
    final result = current ? ref.watch(sessionWorktreeProvider(id)) : null;
    final state = result?.hasError == true ? null : result?.value;
    Widget action(String text, Future<void> Function(DshClient) call) =>
        OutlinedButton(onPressed: _busy ? null : () => _run(call), child: Text(text));
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(kSheetGutter, 0, kSheetGutter, 24 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetTitleBar(state == null ? l.pluginConfigNameWorktree : _status(context, state)),
            if (_busy || (state == null && result?.isLoading == true)) const LinearProgressIndicator(),
            if (state == null && result?.isLoading != true) ...[
              Text(l.worktreeUnavailable),
              if (current)
                TextButton(onPressed: () => ref.invalidate(sessionWorktreeProvider(id)), child: Text(l.commonRetry)),
            ],
            if (state != null) ...[
              Text(state.path ?? state.directory, style: Theme.of(context).textTheme.bodySmall),
              if (state.branch case final branch?) Text(branch),
              if (state.failure case final failure?) Text(failure),
              if (state.inspecting)
                const LinearProgressIndicator()
              else if (state.restoring || state.creating) ...[
                const LinearProgressIndicator(),
                if (state.canStop) action(l.worktreeStop, (c) => c.stopWorktreeCreation(id)),
              ] else if (state.missing) ...[
                action(l.worktreeRestore, (c) => c.restoreWorktree(id)),
                action(l.worktreeLeave, (c) => c.continueInProject(id)),
              ] else ...[
                if (state.editable || (state.waiting && state.nameTaken))
                  _RequestForm(
                    key: ValueKey((state.base, state.name)),
                    id: id,
                    state: state,
                    busy: _busy,
                    submit: (base, name) => _run((client) async {
                      await client.requestWorktree(id, from: base, name: name);
                      if (state.waiting && _current && identical(ref.read(worktreeClientProvider), client)) {
                        await client.retryWorktree(id);
                      }
                    }),
                  )
                else if (!state.active && state.path == null)
                  Text(
                    state.blocker == 'read-only' || state.blocker == 'outside-writable-root'
                        ? l.worktreeBlocked
                        : l.worktreeUnavailable,
                  ),
                if (state.waiting) ...[
                  action(l.commonRetry, (c) => c.retryWorktree(id)),
                  if (state.fetchFailed) action(l.worktreeFetched, (c) => c.retryWorktree(id, fetch: false)),
                ],
                if (state.requested || state.waiting) action(l.worktreeCancel, (c) => c.cancelWorktree(id)),
              ],
            ],
            if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ),
      ),
    );
  }
}

class _RequestForm extends ConsumerStatefulWidget {
  const _RequestForm({super.key, required this.id, required this.state, required this.busy, required this.submit});
  final String id;
  final WorktreeSnapshot state;
  final bool busy;
  final void Function(String?, String?) submit;

  @override
  ConsumerState<_RequestForm> createState() => _RequestFormState();
}

class _RequestFormState extends ConsumerState<_RequestForm> {
  late String _base = widget.state.base ?? '';
  String? _selectedName;
  bool _expanded = false;
  String _query = '';
  Timer? _debounce;

  void _select(String ref, String label) {
    _debounce?.cancel();
    setState(() {
      _base = ref;
      _selectedName = ref.isEmpty ? null : label;
      _expanded = false;
      _query = '';
    });
  }

  late final _name = TextEditingController(text: widget.state.name);
  @override
  void dispose() {
    _debounce?.cancel();
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final provider = worktreeBasesProvider((widget.id, _query));
    final list = _expanded ? ref.watch(provider) : null;
    final head = ['HEAD', ?widget.state.currentBranch ?? widget.state.commit].join(' · ');
    final options = [if (_query.isEmpty) (ref: '', name: head), ...?list?.value];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l.worktreeBase),
          subtitle: Text(_selectedName ?? (_base.isEmpty ? head : _base)),
          trailing: const Icon(Icons.arrow_drop_down),
          onTap: widget.busy
              ? null
              : () {
                  _debounce?.cancel();
                  setState(() {
                    _expanded = !_expanded;
                    _query = '';
                  });
                },
        ),
        if (list != null) ...[
          TextField(
            enabled: !widget.busy,
            autocorrect: false,
            decoration: InputDecoration(labelText: l.worktreeSearch),
            onChanged: (value) {
              _debounce?.cancel();
              _debounce = Timer(const Duration(milliseconds: 200), () => setState(() => _query = value.trim()));
            },
          ),
          if (list.isLoading) const LinearProgressIndicator(),
          if (list.hasError) TextButton(onPressed: () => ref.invalidate(provider), child: Text(l.commonRetry)),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 200),
            child: ListView.builder(
              shrinkWrap: true,
              primary: false,
              itemCount: options.length,
              itemBuilder: (context, index) {
                final branch = options[index];
                return ListTile(
                  title: Text(branch.name),
                  selected: branch.ref == _base,
                  onTap: widget.busy ? null : () => _select(branch.ref, branch.name),
                );
              },
            ),
          ),
        ],
        TextField(
          controller: _name,
          enabled: !widget.busy,
          autocorrect: false,
          decoration: InputDecoration(labelText: l.worktreeName, hintText: widget.state.namePrefix),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: widget.busy
              ? null
              : () {
                  final name = _name.text.trim();
                  widget.submit(_base.isEmpty ? null : _base, name.isEmpty ? null : name);
                },
          child: Text(l.worktreeUse),
        ),
      ],
    );
  }
}
