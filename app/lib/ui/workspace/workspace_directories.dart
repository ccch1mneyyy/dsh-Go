import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/connection_state.dart';
import '../../state/workspaces_state.dart';
import '../common/app_sheet.dart';
import '../common/list_page_row.dart';
import '../common/sheet_navigator.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import 'directory_picker.dart';
import 'workspace_format.dart';

/// Edits a complete ordered list. Only workspace/follow publishes committed
/// changes, so a late save cannot restore a withdrawn environment.
class WorkspaceDirectories extends ConsumerStatefulWidget {
  const WorkspaceDirectories({super.key, required this.environment, required this.client});

  final WorkspaceEnvironment environment;
  final DshClient client;

  @override
  ConsumerState<WorkspaceDirectories> createState() => _WorkspaceDirectoriesState();
}

class _WorkspaceDirectoriesState extends ConsumerState<WorkspaceDirectories> {
  late final _paths = List.of(widget.environment.directories);
  bool _saving = false;
  String? _error;
  List<String> _missing = const [];

  Future<void> _add() async {
    final path = await showDirectoryPicker(context, title: context.l10n.workspaceAddDirectory);
    if (path == null || !mounted) return;
    setState(() {
      _error = null;
      if (_paths.contains(path)) {
        _error = context.l10n.workspaceDirectoriesInvalid;
      } else {
        _paths.add(path);
      }
    });
  }

  Future<void> _save() async {
    final id = widget.environment.environmentId;
    setState(() {
      _saving = true;
      _error = null;
      _missing = const [];
    });
    try {
      await widget.client.updateWorkspaceEnvironment(id, _paths);
      if (mounted) SheetNavigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      if (error is DshRemoteException && error.code == WorkspaceErrors.invalidResources) {
        _error = context.l10n.workspaceDirectoriesInvalid;
        try {
          _missing = await widget.client.checkWorkspaceResources(_paths);
        } catch (_) {
          // The optional global check can be refused. Keep the original write error.
        }
      } else {
        _error = workspaceErrorText(error, fallback: context.l10n.commonSaveFailedRetry);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final connection = ref.watch(activeConnectionProvider).value;
    final current = ref.watch(workspacesProvider.select((s) => s.environments[widget.environment.environmentId]));
    // A full replacement would otherwise discard edits made in another client.
    final stale =
        connection?.client != widget.client || !listEquals(current?.directories, widget.environment.directories);
    final enabled = !stale && !_saving;
    final error = stale ? l10n.workspaceDirectoriesChanged : _error;
    const inset = SheetTitleBar.inset;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetTitleBar(l10n.workspaceDirectories),
            Padding(
              padding: const EdgeInsets.fromLTRB(inset, 0, inset, 12),
              child: Text(l10n.workspaceDirectoriesHint, style: Theme.of(context).textTheme.bodySmall),
            ),
            SheetGroup(
              margin: const EdgeInsets.symmetric(horizontal: inset),
              children: [
                for (final (i, path) in _paths.indexed)
                  ListPageRow(
                    icon: _missing.contains(path) ? AppIcons.error : AppIcons.folderOpen,
                    title: displayPath(path, local: connection?.isLocal ?? false),
                    titleMaxLines: 3,
                    subtitle: i == 0 ? l10n.workspaceMainDirectory : l10n.workspaceMakeMain,
                    chevron: false,
                    onTap: !enabled || i == 0 ? null : () => setState(() => _paths.insert(0, _paths.removeAt(i))),
                    trailing: _paths.length == 1
                        ? null
                        : IconButton(
                            tooltip: l10n.remoteWorkspaceRemove,
                            icon: const Icon(AppIcons.remove, size: 18),
                            onPressed: !enabled ? null : () => setState(() => _paths.removeAt(i)),
                          ),
                  ),
                ListPageRow(icon: AppIcons.add, title: l10n.workspaceAddDirectory, onTap: enabled ? _add : null),
              ],
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(inset, 12, inset, 0),
                child: Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(inset, 16, inset, 0),
              child: FilledButton(
                onPressed: enabled && !listEquals(_paths, widget.environment.directories) ? _save : null,
                child: Text(l10n.commonSave),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
